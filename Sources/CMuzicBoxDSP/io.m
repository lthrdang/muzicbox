#import "MBIO.h"

#import <AVFoundation/AVFoundation.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#if __has_feature(objc_arc)
#define MB_RETAIN_BLOCK(b) ((__bridge_retained void *)[(b) copy])
#define MB_RELEASE_BLOCK(p) do { (void)(__bridge_transfer id)(p); } while (0)
#else
#define MB_RETAIN_BLOCK(b) ((void *)Block_copy(b))
#define MB_RELEASE_BLOCK(p) Block_release(p)
#endif

void mb_io_init(MBIO *io) {
    memset(io, 0, sizeof(*io));
    io->sampleRate = 48000.0;
    io->secondsPerTick = mb_ticks_to_seconds();
}

static void free_capture(MBIO *io) {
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
    free(io->reverbView);
    io->reverbView = NULL;
    free(io->echoView);
    io->echoView = NULL;
    io->mixer = NULL;
    io->monitor = NULL;
    io->monOffset = io->monChannels = 0;
    io->testCapture = 0;
}

static bool alloc_buffer(MBInBuffer *b, uint32_t channels, uint32_t capacity) {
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

bool mb_io_allocate(MBIO *io, uint32_t deviceInputChannels, bool micFromDevice, uint32_t micOffset, uint32_t micChannels,
                    uint32_t appOffset, uint32_t appChannels, uint32_t maxFrames, double sampleRate) {
    free_capture(io);
    if (deviceInputChannels > MB_MAX_CAPTURE_CHANNELS || micChannels == 0 || micChannels > 2 || maxFrames == 0 || appChannels > 2 ||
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

void mb_io_deallocate(MBIO *io) { free_capture(io); }

static inline void zero_abl(AudioBufferList *abl, uint32_t frames) {
    for (uint32_t c = 0; c < abl->mNumberBuffers; c++) {
        if (abl->mBuffers[c].mData) memset(abl->mBuffers[c].mData, 0, frames * sizeof(float));
    }
}

// MARK: - Real-time callback

OSStatus mb_io_render(void *refCon, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts,
                      UInt32 bus, UInt32 frames, AudioBufferList *ioData) {
    (void)bus;
    MBIO *io = (MBIO *)refCon;
    uint64_t start = mb_now();
    mb_add_u64(&io->cycles, 1);

    // Recorder: one cycle per IO cycle, opened before anything can return early. With an idle
    // recorder this is a single atomic load of its state.
    MBRecorder *rec = __atomic_load_n(&io->recorder, __ATOMIC_ACQUIRE);
    if (rec) mb_rec_begin(rec, frames);

    if (ts && (ts->mFlags & kAudioTimeStampSampleTimeValid)) {
        if (io->hasExpected && fabs(ts->mSampleTime - io->expectedSampleTime) > 0.5) {
            mb_add_u64(&io->discontinuities, 1);
        }
        io->expectedSampleTime = ts->mSampleTime + frames;
        io->hasExpected = 1;
    }

    void *blockPtr = io->renderBlock;
    MBMixer *mixer = io->mixer;
    // No inputs captured (MIC OFF, no tap): there is no capture buffer and the AUHAL's input element
    // is disabled, so AudioUnitRender(bus 1) must not be called at all. The configuration is read
    // once per cycle so every decision below sees the same values.
    const bool captures = io->inputChannels > 0, micFromDevice = io->micFromDevice;
    AudioBufferList *capture = captures ? mb_inbuffer_prepare(&io->capture, frames) : NULL;
    AudioBufferList *engineOut = mb_inbuffer_prepare(&io->engineOut, frames);
    AudioBufferList *silence = (mixer || micFromDevice) ? NULL : mb_inbuffer_prepare(&io->micSilence, frames);
    bool ready = blockPtr && (!captures || capture) && engineOut;
    if (mixer) ready = ready && io->mainView && io->reverbView && io->echoView && frames <= mixer->maxFrames;
    else ready = ready && io->micView && (micFromDevice ? capture != NULL : silence != NULL);
    if (!ready) {
        if (rec) mb_rec_commit(rec, false);   // no tap ran: the take gets `frames` of silence
        zero_abl(ioData, frames);
        return noErr;
    }

    // 1. Inputs (mic and/or app taps): pull the device's input element (bus 1) for this same cycle.
    // The HAL always passes a timestamp; without one there is nothing to pull, so count an input error.
    if (capture && !io->testCapture) {
        OSStatus st = ts ? AudioUnitRender(io->unit, flags, ts, 1, frames, capture) : kAudio_ParamError;
        if (st != noErr) {
            mb_add_u64(&io->inputErrors, 1);
            zero_abl(capture, frames);
        }
    }
    if (mixer) {
        // 2. The 8 strips and the bus sums, before the engine: the engine (MAIN via the input node,
        //    REVERB / ECHO via their source stages) and the post-engine outputs (SUB, MON) all read this
        //    cycle's buses.
        mb_mixer_process(mixer, capture, frames);
        AudioBufferList *views[3] = {io->mainView, io->reverbView, io->echoView};
        const int32_t buses[3] = {MBBusMain, MBBusReverb, MBBusEcho};
        for (int v = 0; v < 3; v++) {
            for (uint32_t c = 0; c < 2; c++) {
                AudioBuffer *b = &views[v]->mBuffers[c];
                b->mNumberChannels = 1;
                b->mDataByteSize = frames * sizeof(float);
                b->mData = (void *)mb_mixer_bus(mixer, buses[v], (int32_t)c);
            }
            views[v]->mNumberBuffers = 2;
        }
    } else if (micFromDevice) {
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
        mb_add_u64(&io->renderErrors, 1);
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
        mb_sub_process_aux(io->sub, (float *)engineOut->mBuffers[0].mData, (float *)engineOut->mBuffers[1].mData,
                           mixer ? mb_mixer_bus(mixer, MBBusSub, 0) : NULL, subA, subB, frames);
    }
    for (uint32_t c = 0; c < nOut; c++) {
        float *dst = (float *)ioData->mBuffers[c].mData;
        if (!dst || dst == subA || dst == subB || dst == monL || dst == monR) continue;
        if (c < 2) memcpy(dst, engineOut->mBuffers[c].mData, frames * sizeof(float));
        else memset(dst, 0, frames * sizeof(float));
    }
    if (monL) {
        const float *bl = mb_mixer_bus(mixer, MBBusMon, 0), *br = mb_mixer_bus(mixer, MBBusMon, 1);
        if (monR) {
            memcpy(monL, bl, frames * sizeof(float));
            memcpy(monR, br, frames * sizeof(float));
        } else {
            // Mono monitor device (one output): fold the pair down without changing a centred level.
            for (uint32_t i = 0; i < frames; i++) monL[i] = 0.5f * (bl[i] + br[i]);
        }
        mb_monitor_process(io->monitor, monL, monR, frames);
    }

    // Recorder: zero-fill what no tap wrote (e.g. MIX after a failed engine render) and publish.
    if (rec) mb_rec_commit(rec, true);

    double elapsed = (double)(mb_now() - start) * io->secondsPerTick;
    float load = (float)(elapsed * io->sampleRate / (double)frames);
    if (load > 1.0f) mb_add_u64(&io->overBudget, 1);
    float avg = mb_load_f(&io->cpuLoad);
    mb_store_f(&io->cpuLoad, avg + 0.05f * (load - avg));
    float pk = mb_load_f(&io->cpuPeak) * 0.995f;
    mb_store_f(&io->cpuPeak, load > pk ? load : pk);
    return noErr;
}

AURenderCallback mb_io_render_callback(void) { return mb_io_render; }

const AudioBufferList *mb_io_app_view(const MBIO *io) { return io->appView; }
const AudioBufferList *mb_io_mic_view(const MBIO *io) { return io->micView; }
const AudioBufferList *mb_io_reverb_view(const MBIO *io) { return io->reverbView; }
const AudioBufferList *mb_io_echo_view(const MBIO *io) { return io->echoView; }
const AudioBufferList *mb_io_main_view(const MBIO *io) { return io->mainView; }

static AudioBufferList *alloc_view(void) {
    AudioBufferList *v = (AudioBufferList *)calloc(1, offsetof(AudioBufferList, mBuffers) + sizeof(AudioBuffer) * 2);
    if (v) v->mNumberBuffers = 2;
    return v;
}

static void free_views(MBIO *io) {
    free(io->mainView);
    free(io->reverbView);
    free(io->echoView);
    io->mainView = io->reverbView = io->echoView = NULL;
}

bool mb_io_set_mixer(MBIO *io, MBMixer *mixer) {
    free_views(io);
    io->mixer = NULL;
    if (!mixer) return true;
    io->mainView = alloc_view();
    io->reverbView = alloc_view();
    io->echoView = alloc_view();
    if (!io->mainView || !io->reverbView || !io->echoView) {
        free_views(io);
        return false;
    }
    // Valid pointers from the start (a source stage may be pulled before the first cycle fills them).
    for (uint32_t c = 0; c < 2; c++) {
        io->mainView->mBuffers[c] = (AudioBuffer){1, 0, (void *)mb_mixer_bus(mixer, MBBusMain, (int32_t)c)};
        io->reverbView->mBuffers[c] = (AudioBuffer){1, 0, (void *)mb_mixer_bus(mixer, MBBusReverb, (int32_t)c)};
        io->echoView->mBuffers[c] = (AudioBuffer){1, 0, (void *)mb_mixer_bus(mixer, MBBusEcho, (int32_t)c)};
    }
    io->mixer = mixer;
    return true;
}

void mb_io_set_monitor(MBIO *io, MBMonitorStage *monitor, uint32_t monOffset, uint32_t monChannels) {
    io->monitor = monitor;
    io->monOffset = monOffset;
    io->monChannels = monitor ? monChannels : 0;
}

bool mb_io_test_inject_capture(MBIO *io, const float *samples, uint32_t channels, uint32_t frames) {
    if (!io->capture.storage || channels > io->capture.channels || frames > io->capture.capacity) return false;
    for (uint32_t c = 0; c < channels; c++) {
        memcpy(io->capture.storage + (size_t)c * io->capture.capacity, samples + (size_t)c * frames, frames * sizeof(float));
    }
    io->testCapture = 1;
    return true;
}

void mb_io_set_recorder(MBIO *io, MBRecorder *recorder) {
    __atomic_store_n(&io->recorder, recorder, __ATOMIC_RELEASE);
}

void mb_io_set_sub(MBIO *io, MBSubStage *sub, uint32_t subOffset, uint32_t subChannels) {
    io->sub = sub;
    io->subOffset = subOffset;
    io->subChannels = subChannels;
}

uint64_t mb_io_cycles(const MBIO *io) { return mb_load_u64(&io->cycles); }
uint64_t mb_io_discontinuities(const MBIO *io) { return mb_load_u64(&io->discontinuities); }
uint64_t mb_io_input_errors(const MBIO *io) { return mb_load_u64(&io->inputErrors); }
uint64_t mb_io_render_errors(const MBIO *io) { return mb_load_u64(&io->renderErrors); }
uint64_t mb_io_over_budget(const MBIO *io) { return mb_load_u64(&io->overBudget); }
float mb_io_cpu_load(const MBIO *io) { return mb_load_f(&io->cpuLoad); }
float mb_io_cpu_peak(const MBIO *io) { return mb_load_f(&io->cpuPeak); }

// MARK: - Engine binding (not real-time)

bool mb_io_bind_engine(MBIO *io, AVAudioEngine *engine, AVAudioFormat *micFormat) {
    MBIO *ioPtr = io;
    BOOL ok = [engine.inputNode setManualRenderingInputPCMFormat:micFormat
                                                      inputBlock:^const AudioBufferList *(AVAudioFrameCount frameCount) {
        (void)frameCount;
        return ioPtr->mixer ? ioPtr->mainView : ioPtr->micView;
    }];
    if (!ok) return false;
    if (io->renderBlock) MB_RELEASE_BLOCK(io->renderBlock);
    io->renderBlock = MB_RETAIN_BLOCK(engine.manualRenderingBlock);
    return io->renderBlock != NULL;
}

void mb_io_unbind_engine(MBIO *io) {
    if (io->renderBlock) {
        void *p = io->renderBlock;
        io->renderBlock = NULL;
        MB_RELEASE_BLOCK(p);
    }
}
