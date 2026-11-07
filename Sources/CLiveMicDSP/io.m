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
    free(io->micView);
    io->micView = NULL;
    free(io->appView);
    io->appView = NULL;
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

bool lm_io_allocate(LMIO *io, uint32_t deviceInputChannels, uint32_t micOffset, uint32_t micChannels,
                    uint32_t appOffset, uint32_t appChannels, uint32_t maxFrames, double sampleRate) {
    free_capture(io);
    if (deviceInputChannels == 0 || deviceInputChannels > LM_MAX_CHANNELS || micChannels == 0 || micChannels > 2 ||
        micOffset + micChannels > deviceInputChannels || maxFrames == 0 || appChannels > 2 ||
        (appChannels > 0 && appOffset + appChannels > deviceInputChannels)) {
        return false;
    }
    io->appOffset = appOffset;
    io->appChannels = appChannels;
    io->sampleRate = sampleRate > 0 ? sampleRate : 48000.0;
    io->micOffset = micOffset;
    io->micChannels = micChannels;
    io->hasExpected = 0;
    bool ok = alloc_buffer(&io->capture, deviceInputChannels, maxFrames) && alloc_buffer(&io->engineOut, 2, maxFrames);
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
    AudioBufferList *capture = lm_inbuffer_prepare(&io->capture, frames);
    AudioBufferList *engineOut = lm_inbuffer_prepare(&io->engineOut, frames);
    if (!blockPtr || !capture || !engineOut || !io->micView) {
        zero_abl(ioData, frames);
        return noErr;
    }

    // 1. Mic: pull the device's input element (bus 1) for this same cycle.
    OSStatus st = AudioUnitRender(io->unit, flags, ts, 1, frames, capture);
    if (st != noErr) {
        lm_add_u64(&io->inputErrors, 1);
        zero_abl(capture, frames);
    }
    for (uint32_t c = 0; c < io->micChannels; c++) {
        io->micView->mBuffers[c] = capture->mBuffers[io->micOffset + c];
    }
    if (io->appView) {
        for (uint32_t c = 0; c < io->appChannels; c++) io->appView->mBuffers[c] = capture->mBuffers[io->appOffset + c];
        io->appView->mNumberBuffers = io->appChannels;
    }

    // 2. Run the AVAudioEngine graph (it pulls micView through the input block).
    __unsafe_unretained AVAudioEngineManualRenderingBlock render = (__bridge AVAudioEngineManualRenderingBlock)blockPtr;
    OSStatus err = noErr;
    AVAudioEngineManualRenderingStatus status = render(frames, engineOut, &err);
    if (status != AVAudioEngineManualRenderingStatusSuccess) {
        lm_add_u64(&io->renderErrors, 1);
        zero_abl(engineOut, frames);
    }

    // 3. Sub out (on the post-master mix; may high-pass the main pair in place), then
    //    engine stereo → device outputs 1-2 (the output device is the first sub-device); silence the rest.
    uint32_t nOut = ioData->mNumberBuffers;
    float *subA = NULL, *subB = NULL;
    if (io->sub && io->subChannels > 0 && io->subOffset < nOut) {
        subA = (float *)ioData->mBuffers[io->subOffset].mData;
        if (io->subChannels > 1 && io->subOffset + 1 < nOut) subB = (float *)ioData->mBuffers[io->subOffset + 1].mData;
    }
    if (io->sub) {
        lm_sub_process(io->sub, (float *)engineOut->mBuffers[0].mData, (float *)engineOut->mBuffers[1].mData,
                       subA, subB, frames);
    }
    for (uint32_t c = 0; c < nOut; c++) {
        float *dst = (float *)ioData->mBuffers[c].mData;
        if (!dst || dst == subA || dst == subB) continue;
        if (c < 2) memcpy(dst, engineOut->mBuffers[c].mData, frames * sizeof(float));
        else memset(dst, 0, frames * sizeof(float));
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
        return ioPtr->micView;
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
