#import "LMIO.h"

#import <AVFoundation/AVFoundation.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#if __has_feature(objc_arc)
#define LM_RETAIN_BLOCK(b) ((__bridge_retained void *)[(b) copy])
#define LM_RELEASE_BLOCK(p) do { (void)(__bridge_transfer id)(p); } while (0)
#else
#define LM_RETAIN_BLOCK(b) ((void *)Block_copy(b))
#define LM_RELEASE_BLOCK(p) Block_release(p)
#endif

void lm_io_init(LMIO *io) {
    memset(io, 0, sizeof(*io));
    io->sampleRate = 48000.0;
    io->secondsPerTick = lm_ticks_to_seconds();
}

static void free_capture(LMIO *io) {
    free(io->capture.abl);
    free(io->capture.storage);
    memset(&io->capture, 0, sizeof(io->capture));
    free(io->engineOut.abl);
    free(io->engineOut.storage);
    memset(&io->engineOut, 0, sizeof(io->engineOut));
    free(io->micSilence.abl);
    free(io->micSilence.storage);
    memset(&io->micSilence, 0, sizeof(io->micSilence));
    free(io->micView);
    io->micView = NULL;
    free(io->appView);
    io->appView = NULL;
    free(io->mainView);
    io->mainView = NULL;
    free(io->fxView);
    io->fxView = NULL;
    io->mixer = NULL;
    io->monitor = NULL;
    io->monOffset = io->monChannels = 0;
    io->testCapture = 0;
}

static bool alloc_buffer(LMInBuffer *b, uint32_t channels, uint32_t capacity) {
    memset(b, 0, sizeof(*b));
    b->abl = (AudioBufferList *)calloc(1, offsetof(AudioBufferList, mBuffers) + sizeof(AudioBuffer) * channels);
    b->storage = (float *)calloc((size_t)channels * capacity, sizeof(float));
    if (!b->abl || !b->storage) return false;
    b->channels = channels;
    b->storageChannels = channels;
    b->capacity = capacity;
    b->abl->mNumberBuffers = channels;
    return true;
}

bool lm_io_allocate(LMIO *io, uint32_t deviceInputChannels, bool micFromDevice, uint32_t micOffset, uint32_t micChannels,
                    uint32_t appOffset, uint32_t appChannels, uint32_t maxFrames, double sampleRate) {
    free_capture(io);
    if (deviceInputChannels > LM_MAX_CAPTURE_CHANNELS || micChannels == 0 || micChannels > 2 || maxFrames == 0 || appChannels > 2 ||
        (micFromDevice && micOffset + micChannels > deviceInputChannels) ||
        (appChannels > 0 && appOffset + appChannels > deviceInputChannels)) {
        return false;
    }
    io->appOffset = appOffset;
    io->appChannels = appChannels;
    io->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    io->inputChannels = deviceInputChannels;
    io->micFromDevice = micFromDevice;
    io->micOffset = micFromDevice ? micOffset : 0;
    io->micChannels = micChannels;
    io->hasExpected = 0;
    bool ok = alloc_buffer(&io->engineOut, 2, maxFrames);
    if (ok && deviceInputChannels > 0) ok = alloc_buffer(&io->capture, deviceInputChannels, maxFrames);
    if (ok && !micFromDevice) ok = alloc_buffer(&io->micSilence, micChannels, maxFrames);
    io->micView = (AudioBufferList *)calloc(1, offsetof(AudioBufferList, mBuffers) + sizeof(AudioBuffer) * micChannels);
    io->appView = (AudioBufferList *)calloc(1, offsetof(AudioBufferList, mBuffers) + sizeof(AudioBuffer) * 2);
    if (!ok || !io->micView || !io->appView) {
        free_capture(io);
        return false;
    }
    io->micView->mNumberBuffers = micChannels;
    return true;
}

void lm_io_deallocate(LMIO *io) { free_capture(io); }

static inline void zero_abl(AudioBufferList *abl, uint32_t frames) {
    for (uint32_t c = 0; c < abl->mNumberBuffers; c++) {
        if (abl->mBuffers[c].mData) memset(abl->mBuffers[c].mData, 0, frames * sizeof(float));
    }
}

// MARK: - Real-time callback

OSStatus lm_io_render(void *refCon, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts,
                      UInt32 bus, UInt32 frames, AudioBufferList *ioData) {
    (void)bus;
    LMIO *io = (LMIO *)refCon;
    uint64_t start = lm_now();
    lm_add_u64(&io->cycles, 1);

    if (ts && (ts->mFlags & kAudioTimeStampSampleTimeValid)) {
        if (io->hasExpected && fabs(ts->mSampleTime - io->expectedSampleTime) > 0.5) {
            lm_add_u64(&io->discontinuities, 1);
        }
        io->expectedSampleTime = ts->mSampleTime + frames;
        io->hasExpected = 1;
    }

    void *blockPtr = io->renderBlock;
    LMMixer *mixer = io->mixer;
    // No inputs captured (MIC OFF, no tap): there is no capture buffer and the AUHAL's input element
    // is disabled, so AudioUnitRender(bus 1) must not be called at all.
    AudioBufferList *capture = io->inputChannels > 0 ? lm_inbuffer_prepare(&io->capture, frames) : NULL;
    AudioBufferList *engineOut = lm_inbuffer_prepare(&io->engineOut, frames);
    AudioBufferList *silence = (mixer || io->micFromDevice) ? NULL : lm_inbuffer_prepare(&io->micSilence, frames);
    bool ready = blockPtr && (io->inputChannels == 0 || capture) && engineOut;
    if (mixer) ready = ready && io->mainView && io->fxView && frames <= mixer->maxFrames;
    else ready = ready && io->micView && (io->micFromDevice ? capture != NULL : silence != NULL);
    if (!ready) {
        zero_abl(ioData, frames);
        return noErr;
    }

    // 1. Inputs (mic and/or app taps): pull the device's input element (bus 1) for this same cycle.
    if (capture && !io->testCapture) {
        OSStatus st = AudioUnitRender(io->unit, flags, ts, 1, frames, capture);
        if (st != noErr) {
            lm_add_u64(&io->inputErrors, 1);
            zero_abl(capture, frames);
        }
    }
    if (mixer) {
        // 2. The 8 strips and the bus sums, before the engine: the engine (MAIN via the input node, FX
        //    via the FX source stage) and the post-engine outputs (SUB, MON) all read this cycle's buses.
        lm_mixer_process(mixer, capture, frames);
        for (uint32_t c = 0; c < 2; c++) {
            AudioBuffer *m = &io->mainView->mBuffers[c], *f = &io->fxView->mBuffers[c];
            m->mNumberChannels = f->mNumberChannels = 1;
            m->mDataByteSize = f->mDataByteSize = frames * sizeof(float);
            m->mData = (void *)lm_mixer_bus(mixer, LMBusMain, (int32_t)c);
            f->mData = (void *)lm_mixer_bus(mixer, LMBusFX, (int32_t)c);
        }
        io->mainView->mNumberBuffers = 2;
        io->fxView->mNumberBuffers = 2;
    } else if (io->micFromDevice) {
        for (uint32_t c = 0; c < io->micChannels; c++) {
            io->micView->mBuffers[c] = capture->mBuffers[io->micOffset + c];
        }
    } else {
        // Re-zeroed every cycle: an engine node could in principle process its input in place.
        zero_abl(silence, frames);
        for (uint32_t c = 0; c < io->micChannels; c++) io->micView->mBuffers[c] = silence->mBuffers[c];
    }
    if (io->appView && !mixer) {
        uint32_t n = capture ? io->appChannels : 0;
        for (uint32_t c = 0; c < n; c++) io->appView->mBuffers[c] = capture->mBuffers[io->appOffset + c];
        io->appView->mNumberBuffers = n;
    }

    // 3. Run the AVAudioEngine graph (it pulls MAIN / micView through the input block).
    __unsafe_unretained AVAudioEngineManualRenderingBlock render = (__bridge AVAudioEngineManualRenderingBlock)blockPtr;
    OSStatus err = noErr;
    AVAudioEngineManualRenderingStatus status = render(frames, engineOut, &err);
    if (status != AVAudioEngineManualRenderingStatusSuccess) {
        lm_add_u64(&io->renderErrors, 1);
        zero_abl(engineOut, frames);
    }

    // 4. Sub out (crossover: on the post-master mix, may high-pass the main pair in place; aux: from
    //    the mixer SUB bus), then engine stereo → device outputs 1-2 (the output device is the first
    //    sub-device), the monitor → its outputs; silence the rest.
    uint32_t nOut = ioData->mNumberBuffers;
    float *subA = NULL, *subB = NULL, *monL = NULL, *monR = NULL;
    if (io->sub && io->subChannels > 0 && io->subOffset < nOut) {
        subA = (float *)ioData->mBuffers[io->subOffset].mData;
        if (io->subChannels > 1 && io->subOffset + 1 < nOut) subB = (float *)ioData->mBuffers[io->subOffset + 1].mData;
    }
    if (mixer && io->monitor && io->monChannels > 0 && io->monOffset < nOut) {
        monL = (float *)ioData->mBuffers[io->monOffset].mData;
        if (io->monChannels > 1 && io->monOffset + 1 < nOut) monR = (float *)ioData->mBuffers[io->monOffset + 1].mData;
    }
    if (io->sub) {
        lm_sub_process_aux(io->sub, (float *)engineOut->mBuffers[0].mData, (float *)engineOut->mBuffers[1].mData,
                           mixer ? lm_mixer_bus(mixer, LMBusSub, 0) : NULL, subA, subB, frames);
    }
    for (uint32_t c = 0; c < nOut; c++) {
        float *dst = (float *)ioData->mBuffers[c].mData;
        if (!dst || dst == subA || dst == subB || dst == monL || dst == monR) continue;
        if (c < 2) memcpy(dst, engineOut->mBuffers[c].mData, frames * sizeof(float));
        else memset(dst, 0, frames * sizeof(float));
    }
    if (monL) {
        const float *bl = lm_mixer_bus(mixer, LMBusMon, 0), *br = lm_mixer_bus(mixer, LMBusMon, 1);
        if (monR) {
            memcpy(monL, bl, frames * sizeof(float));
            memcpy(monR, br, frames * sizeof(float));
        } else {
            // Mono monitor device (one output): fold the pair down without changing a centred level.
            for (uint32_t i = 0; i < frames; i++) monL[i] = 0.5f * (bl[i] + br[i]);
        }
        lm_monitor_process(io->monitor, monL, monR, frames);
    }

    double elapsed = (double)(lm_now() - start) * io->secondsPerTick;
    float load = (float)(elapsed * io->sampleRate / (double)frames);
    if (load > 1.0f) lm_add_u64(&io->overBudget, 1);
    float avg = lm_load_f(&io->cpuLoad);
    lm_store_f(&io->cpuLoad, avg + 0.05f * (load - avg));
    float pk = lm_load_f(&io->cpuPeak) * 0.995f;
    lm_store_f(&io->cpuPeak, load > pk ? load : pk);
    return noErr;
}

AURenderCallback lm_io_render_callback(void) { return lm_io_render; }

const AudioBufferList *lm_io_app_view(const LMIO *io) { return io->appView; }
const AudioBufferList *lm_io_mic_view(const LMIO *io) { return io->micView; }
const AudioBufferList *lm_io_fx_view(const LMIO *io) { return io->fxView; }
const AudioBufferList *lm_io_main_view(const LMIO *io) { return io->mainView; }

static AudioBufferList *alloc_view(void) {
    AudioBufferList *v = (AudioBufferList *)calloc(1, offsetof(AudioBufferList, mBuffers) + sizeof(AudioBuffer) * 2);
    if (v) v->mNumberBuffers = 2;
    return v;
}

bool lm_io_set_mixer(LMIO *io, LMMixer *mixer) {
    free(io->mainView);
    free(io->fxView);
    io->mainView = io->fxView = NULL;
    io->mixer = NULL;
    if (!mixer) return true;
    io->mainView = alloc_view();
    io->fxView = alloc_view();
    if (!io->mainView || !io->fxView) {
        free(io->mainView);
        free(io->fxView);
        io->mainView = io->fxView = NULL;
        return false;
    }
    // Valid pointers from the start (the FX source may be pulled before the first cycle fills them).
    for (uint32_t c = 0; c < 2; c++) {
        io->mainView->mBuffers[c] = (AudioBuffer){1, 0, (void *)lm_mixer_bus(mixer, LMBusMain, (int32_t)c)};
        io->fxView->mBuffers[c] = (AudioBuffer){1, 0, (void *)lm_mixer_bus(mixer, LMBusFX, (int32_t)c)};
    }
    io->mixer = mixer;
    return true;
}

void lm_io_set_monitor(LMIO *io, LMMonitorStage *monitor, uint32_t monOffset, uint32_t monChannels) {
    io->monitor = monitor;
    io->monOffset = monOffset;
    io->monChannels = monitor ? monChannels : 0;
}

bool lm_io_test_inject_capture(LMIO *io, const float *samples, uint32_t channels, uint32_t frames) {
    if (!io->capture.storage || channels > io->capture.channels || frames > io->capture.capacity) return false;
    for (uint32_t c = 0; c < channels; c++) {
        memcpy(io->capture.storage + (size_t)c * io->capture.capacity, samples + (size_t)c * frames, frames * sizeof(float));
    }
    io->testCapture = 1;
    return true;
}

void lm_io_set_sub(LMIO *io, LMSubStage *sub, uint32_t subOffset, uint32_t subChannels) {
    io->sub = sub;
    io->subOffset = subOffset;
    io->subChannels = subChannels;
}

uint64_t lm_io_cycles(const LMIO *io) { return lm_load_u64(&io->cycles); }
uint64_t lm_io_discontinuities(const LMIO *io) { return lm_load_u64(&io->discontinuities); }
uint64_t lm_io_input_errors(const LMIO *io) { return lm_load_u64(&io->inputErrors); }
uint64_t lm_io_render_errors(const LMIO *io) { return lm_load_u64(&io->renderErrors); }
uint64_t lm_io_over_budget(const LMIO *io) { return lm_load_u64(&io->overBudget); }
float lm_io_cpu_load(const LMIO *io) { return lm_load_f(&io->cpuLoad); }
float lm_io_cpu_peak(const LMIO *io) { return lm_load_f(&io->cpuPeak); }

// MARK: - Engine binding (not real-time)

bool lm_io_bind_engine(LMIO *io, AVAudioEngine *engine, AVAudioFormat *micFormat) {
    LMIO *ioPtr = io;
    BOOL ok = [engine.inputNode setManualRenderingInputPCMFormat:micFormat
                                                      inputBlock:^const AudioBufferList *(AVAudioFrameCount frameCount) {
        (void)frameCount;
        return ioPtr->mixer ? ioPtr->mainView : ioPtr->micView;
    }];
    if (!ok) return false;
    if (io->renderBlock) LM_RELEASE_BLOCK(io->renderBlock);
    io->renderBlock = LM_RETAIN_BLOCK(engine.manualRenderingBlock);
    return io->renderBlock != NULL;
}

void lm_io_unbind_engine(LMIO *io) {
    if (io->renderBlock) {
        void *p = io->renderBlock;
        io->renderBlock = NULL;
        LM_RELEASE_BLOCK(p);
    }
}
