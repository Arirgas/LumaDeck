#import "AudioMixer.h"
#import <Foundation/Foundation.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/AudioHardwareTapping.h>
#include <stdatomic.h>
#include <math.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>

// The IOProc reads a coherent set of five linear gains using one lock-free
// load. Power functions, HAL calls, Objective-C and allocation are off the
// rendering path. Mutable filters and smoothing state belong to the IOProc.
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2 && ATOMIC_INT_LOCK_FREE == 2,
               "The audio path requires lock-free 32- and 64-bit atomics.");
typedef struct { float low, highCut; } LDChannel;
struct LDAudioEngine {
    _Atomic(unsigned long long) targets;
    _Atomic(unsigned int) badBuffers;
    _Atomic(unsigned int) cancelled;
    _Atomic(unsigned int) peak;
    double rate;
    float smoothed[5];
    float lowCoefficient, highCoefficient, ramp;
    LDChannel filters[2];
    UInt32 left, right;
    AudioDeviceID output, aggregate;
    AudioObjectID tap;
    AudioDeviceIOProcID proc;
    bool started;
};

static inline float bounded(float value, float minimum, float maximum) {
    return isfinite(value) ? fminf(maximum, fmaxf(minimum, value)) : 0;
}

static uint64_t packGains(LDAudioControls controls) {
    float volume = bounded(controls.volume, 0, 1);
    float pan = bounded(controls.balance, -1, 1);
    float gains[] = {
        volume * (1 - fmaxf(pan, 0)), volume * (1 + fminf(pan, 0)),
        powf(10, bounded(controls.bass, -12, 12) / 20),
        powf(10, bounded(controls.mid, -12, 12) / 20),
        powf(10, bounded(controls.treble, -12, 12) / 20)
    };
    uint64_t result = 0;
    for (unsigned i = 0; i < 5; ++i) {
        result |= ((uint64_t)lrintf(gains[i] * 1024) & 0xFFF) << (12 * i);
    }
    return result;
}

static inline void unpackGains(uint64_t packed, float gains[5]) {
    for (unsigned i = 0; i < 5; ++i) gains[i] = ((packed >> (12 * i)) & 0xFFF) / 1024.0f;
}

LDAudioEngine *LDAudioCreate(double sampleRate, LDAudioControls controls) {
    if (!(sampleRate >= 22050 && sampleRate <= 384000)) return NULL;
    LDAudioEngine *engine = calloc(1, sizeof(*engine));
    if (!engine) return NULL;
    engine->rate = sampleRate;
    engine->right = 1;
    engine->lowCoefficient = (float)(1 - exp(-2 * M_PI * 220 / sampleRate));
    engine->highCoefficient = (float)(1 - exp(-2 * M_PI * 3200 / sampleRate));
    engine->ramp = (float)(1 - exp(-1 / (0.004 * sampleRate)));
    uint64_t packed = packGains(controls);
    atomic_init(&engine->targets, packed);
    atomic_init(&engine->badBuffers, 0);
    atomic_init(&engine->peak, 0);
    atomic_init(&engine->cancelled, 0);
    unpackGains(packed, engine->smoothed);
    return engine;
}

void LDAudioAdjust(LDAudioEngine *engine, LDAudioControls controls) {
    atomic_store_explicit(&engine->targets, packGains(controls), memory_order_relaxed);
}

typedef struct {
    float *data;
    UInt32 frames, stride;
} LDSamples;

static inline bool channel(const AudioBufferList *buffers, UInt32 index, LDSamples *result) {
    if (!buffers || buffers->mNumberBuffers > 64) return false;
    for (UInt32 i = 0; i < buffers->mNumberBuffers; ++i) {
        const AudioBuffer *buffer = &buffers->mBuffers[i];
        UInt32 channels = buffer->mNumberChannels;
        if (index >= channels) { index -= channels; continue; }
        if (!buffer->mData || channels > 64 || buffer->mDataByteSize % (channels * sizeof(float))) return false;
        UInt32 frames = buffer->mDataByteSize / (channels * sizeof(float));
        if (frames == 0) return false;
        *result = (LDSamples){ (float *)buffer->mData + index, frames, channels };
        return true;
    }
    return false;
}

static inline float equalize(LDAudioEngine *engine, unsigned side, float sample) {
    LDChannel *history = &engine->filters[side];
    // Two complementary one-pole crossovers. With all gain controls at
    // unity the coefficients cancel and the unchanged input is returned.
    float x = bounded(sample, -8, 8);
    history->low += engine->lowCoefficient * (x - history->low);
    history->highCut += engine->highCoefficient * (x - history->highCut);
    if (fabsf(history->low) < 1e-20f) history->low = 0;
    if (fabsf(history->highCut) < 1e-20f) history->highCut = 0;
    float *g = engine->smoothed;
    float mixed = g[4] * x + (g[2] - g[3]) * history->low + (g[3] - g[4]) * history->highCut;
    return bounded(g[side] * mixed, -1, 1);
}

bool LDAudioRender(LDAudioEngine *engine, const AudioBufferList *input, AudioBufferList *output) {
    // HAL provides separate input and output buffers. Clear unused channels
    // (e.g. HDMI 7.1) and any output frames after a short input block.
    if (!output || output->mNumberBuffers > 64) return false;
    for (UInt32 i = 0; i < output->mNumberBuffers; ++i) {
        AudioBuffer b = output->mBuffers[i];
        if (b.mData) memset(b.mData, 0, b.mDataByteSize);
    }
    LDSamples inL, inR, outL, outR;
    if (!channel(input, 0, &inL) || !channel(input, 1, &inR) ||
        !channel(output, engine->left, &outL) || !channel(output, engine->right, &outR) ||
        inL.frames != inR.frames || outL.frames != outR.frames) return false;
    UInt32 frames = inL.frames < outL.frames ? inL.frames : outL.frames;
    float target[5], peak = 0;
    unpackGains(atomic_load_explicit(&engine->targets, memory_order_relaxed), target);
    for (UInt32 frame = 0; frame < frames; ++frame) {
        for (unsigned i = 0; i < 5; ++i) {
            float delta = target[i] - engine->smoothed[i];
            engine->smoothed[i] += fabsf(delta) < 0.00005f ? delta : engine->ramp * delta;
        }
        float left = equalize(engine, 0, inL.data[frame * inL.stride]);
        float right = equalize(engine, 1, inR.data[frame * inR.stride]);
        outL.data[frame * outL.stride] = left;
        outR.data[frame * outR.stride] = right;
        peak = fmaxf(peak, fmaxf(fabsf(left), fabsf(right)));
    }
    unsigned int previous = atomic_load_explicit(&engine->peak, memory_order_relaxed);
    unsigned int level = (unsigned int)(peak * 65535);
    if (level > previous) atomic_store_explicit(&engine->peak, level, memory_order_relaxed);
    return true;
}

float LDAudioPeak(LDAudioEngine *engine) {
    return atomic_exchange_explicit(&engine->peak, 0, memory_order_relaxed) / 65535.0f;
}

static OSStatus mixIO(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                      const AudioTimeStamp *inputTime, AudioBufferList *output,
                      const AudioTimeStamp *outputTime, void *client) {
    LDAudioEngine *engine = client;
    if (!LDAudioRender(engine, input, output)) {
        atomic_fetch_add_explicit(&engine->badBuffers, 1, memory_order_relaxed);
    } else {
        atomic_store_explicit(&engine->badBuffers, 0, memory_order_relaxed);
    }
    return noErr;
}

static OSStatus property(AudioObjectID object, AudioObjectPropertySelector selector,
                         AudioObjectPropertyScope scope, void *result, UInt32 size) {
    AudioObjectPropertyAddress addr = { selector, scope, kAudioObjectPropertyElementMain };
    UInt32 actual = size;
    OSStatus status = AudioObjectGetPropertyData(object, &addr, 0, NULL, &actual, result);
    if (status != noErr) return status;
    return actual == size ? noErr : kAudioHardwareBadPropertySizeError;
}

#define GLOBAL kAudioObjectPropertyScopeGlobal
#define INPUT kAudioObjectPropertyScopeInput
#define OUTPUT kAudioObjectPropertyScopeOutput

static NSString *uidFor(AudioObjectID object, AudioObjectPropertySelector selector) {
    CFStringRef uid = NULL;
    if (property(object, selector, GLOBAL, &uid, sizeof(uid)) != noErr) return nil;
    return CFBridgingRelease(uid);
}

static OSStatus defaultOutput(AudioDeviceID *output) {
    *output = kAudioObjectUnknown;
    OSStatus status = property(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice,
                               GLOBAL, output, sizeof(*output));
    if (status != noErr) return status;
    return *output != kAudioObjectUnknown ? noErr : LDMixNoOutput;
}

static OSStatus streamChannels(AudioDeviceID device, AudioObjectPropertyScope scope,
                               double rate, UInt32 *channels) {
    *channels = 0;
    const AudioObjectPropertyAddress addr = { kAudioDevicePropertyStreams, scope, kAudioObjectPropertyElementMain };
    UInt32 size = 0;
    OSStatus status = AudioObjectGetPropertyDataSize(device, &addr, 0, NULL, &size);
    if (status != noErr) return status;
    if (size == 0) return noErr;
    if (scope == INPUT && rate == 0) return LDMixHasInput;
    AudioStreamID streams[64];
    if (size > sizeof(streams) || size % sizeof(AudioStreamID)) return LDMixFormat;
    status = AudioObjectGetPropertyData(device, &addr, 0, NULL, &size, streams);
    if (status != noErr) return status;
    for (UInt32 i = 0; i < size / sizeof(AudioStreamID); ++i) {
        AudioStreamBasicDescription fmt = {0};
        status = property(streams[i], kAudioStreamPropertyVirtualFormat, GLOBAL, &fmt, sizeof(fmt));
        if (status != noErr) return status;
        bool planar = (fmt.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
        UInt32 width = fmt.mChannelsPerFrame;
        if (fmt.mFormatID != kAudioFormatLinearPCM || !(fmt.mFormatFlags & kAudioFormatFlagIsFloat) ||
            (fmt.mFormatFlags & kAudioFormatFlagIsBigEndian) || fmt.mBitsPerChannel != 32 ||
            width == 0 || width > 64 || *channels > 64 - width || fmt.mSampleRate != rate ||
            fmt.mBytesPerFrame != (planar ? 1 : width) * sizeof(float)) return LDMixFormat;
        *channels += width;
    }
    return noErr;
}

OSStatus LDAudioInspect(AudioDeviceID *output, double *sampleRate) {
    if (@available(macOS 14.2, *)) {
        OSStatus status = defaultOutput(output);
        if (status != noErr) return status;
        status = property(*output, kAudioDevicePropertyNominalSampleRate, GLOBAL, sampleRate, sizeof(*sampleRate));
        if (status != noErr) return status;
        if (!(*sampleRate >= 22050 && *sampleRate <= 384000)) return LDMixFormat;
        // Never attach a physical input, even if an audio interface serves
        // both speakers and a microphone. The sole input must be our tap.
        UInt32 channels = 0;
        status = streamChannels(*output, INPUT, 0, &channels);
        if (status != noErr) return status;
        status = streamChannels(*output, OUTPUT, *sampleRate, &channels);
        if (status != noErr) return status;
        return channels >= 2 ? noErr : LDMixFormat;
    }
    return LDMixUnavailable;
}

void LDAudioCancelStart(LDAudioEngine *engine) {
    atomic_store_explicit(&engine->cancelled, 1, memory_order_release);
}

OSStatus LDAudioCheck(LDAudioEngine *engine) {
    if (atomic_load_explicit(&engine->cancelled, memory_order_acquire)) return LDMixCancelled;
    AudioDeviceID current = 0;
    OSStatus status = defaultOutput(&current);
    if (status != noErr || current != engine->output) return LDMixOutputChanged;
    UInt32 alive = 0;
    if (property(current, kAudioDevicePropertyDeviceIsAlive, GLOBAL, &alive, sizeof(alive)) != noErr || !alive)
        return LDMixNoOutput;
    double rate = 0;
    if (property(current, kAudioDevicePropertyNominalSampleRate, GLOBAL, &rate, sizeof(rate)) != noErr ||
        rate != engine->rate) return LDMixFormat;
    if (atomic_load_explicit(&engine->badBuffers, memory_order_relaxed) > 5) return LDMixBadBuffer;
    return noErr;
}

OSStatus LDAudioStart(LDAudioEngine *engine, AudioDeviceID output) {
    if (@available(macOS 14.2, *)) {
        if (engine->aggregate || engine->tap || engine->proc) return kAudioHardwareIllegalOperationError;
        AudioDeviceID current = 0;
        double rate = 0;
        OSStatus status = LDAudioInspect(&current, &rate);
        if (status != noErr) return status;
        if (current != output || rate != engine->rate) return LDMixOutputChanged;
        engine->output = output;
        if (atomic_load_explicit(&engine->cancelled, memory_order_acquire)) return LDMixCancelled;
        NSString *uid = uidFor(output, kAudioDevicePropertyDeviceUID);
        if (!uid.length) return LDMixNoOutput;

        // Exclude the player itself. Without this exclusion the monitor
        // stream could feed back into the global stereo mix.
        AudioObjectPropertyAddress pidAddress = {
            kAudioHardwarePropertyTranslatePIDToProcessObject, GLOBAL, kAudioObjectPropertyElementMain
        };
        pid_t pid = getpid();
        AudioObjectID ownProcess = kAudioObjectUnknown;
        UInt32 size = sizeof(ownProcess);
        status = AudioObjectGetPropertyData(kAudioObjectSystemObject, &pidAddress, sizeof(pid),
                                            &pid, &size, &ownProcess);
        if (status != noErr || !ownProcess) return LDMixProcessUnavailable;
        CATapDescription *description =
            [[CATapDescription alloc] initStereoGlobalTapButExcludeProcesses:@[@(ownProcess)]];
        if (!description) return LDMixUnavailable;
        description.name = @"LumaDeck · Системный звук";
        description.privateTap = YES;
        description.muteBehavior = CATapMutedWhenTapped;
        status = AudioHardwareCreateProcessTap(description, &engine->tap);
        if (status != noErr) return status;
        if (atomic_load_explicit(&engine->cancelled, memory_order_acquire)) return LDMixCancelled;
        NSString *tapUID = uidFor(engine->tap, kAudioTapPropertyUID);
        if (!tapUID.length) return LDMixUnsupported;

        NSDictionary *graph = @{
            @kAudioAggregateDeviceUIDKey: [@"LumaDeck.Mixer." stringByAppendingString:NSUUID.UUID.UUIDString],
            @kAudioAggregateDeviceNameKey: @"LumaDeck · Микшер",
            @kAudioAggregateDeviceIsPrivateKey: @YES,
            @kAudioAggregateDeviceIsStackedKey: @NO,
            @kAudioAggregateDeviceTapAutoStartKey: @NO,
            @kAudioAggregateDeviceMainSubDeviceKey: uid,
            @kAudioAggregateDeviceSubDeviceListKey: @[@{ @kAudioSubDeviceUIDKey: uid }],
            @kAudioAggregateDeviceTapListKey: @[@{
                @kAudioSubTapUIDKey: tapUID, @kAudioSubTapDriftCompensationKey: @YES
            }]
        };
        status = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)graph, &engine->aggregate);
        if (status != noErr) return status;

        UInt32 inputs = 0, outputs = 0;
        // The new private device can briefly exist before its streams appear.
        // This runs only on the setup worker, before any IOProc is installed.
        for (int attempt = 0; attempt < 10; ++attempt) {
            if (atomic_load_explicit(&engine->cancelled, memory_order_acquire)) return LDMixCancelled;
            status = streamChannels(engine->aggregate, INPUT, rate, &inputs);
            if (status == noErr && inputs == 2) {
                status = streamChannels(engine->aggregate, OUTPUT, rate, &outputs);
                if (status == noErr && outputs >= 2) break;
            }
            if (attempt == 9) return LDMixFormat;
            usleep(20000);
        }
        UInt32 stereo[2] = {0, 0};
        if (property(output, kAudioDevicePropertyPreferredChannelsForStereo, OUTPUT, stereo, sizeof(stereo)) == noErr &&
            stereo[0] != stereo[1] && stereo[0] && stereo[1] && stereo[0] <= outputs && stereo[1] <= outputs) {
            engine->left = stereo[0] - 1;
            engine->right = stereo[1] - 1;
        }
        status = AudioDeviceCreateIOProcID(engine->aggregate, mixIO, engine, &engine->proc);
        if (status != noErr) return status;
        status = LDAudioCheck(engine);
        if (status != noErr) return status;
        status = AudioDeviceStart(engine->aggregate, engine->proc);
        if (status != noErr) return status;
        engine->started = true;
        return LDAudioCheck(engine);
    }
    return LDMixUnavailable;
}

OSStatus LDAudioDestroy(LDAudioEngine *engine) {
    OSStatus result = noErr;
    bool detached = !engine->proc;
    if (engine->started) {
        result = AudioDeviceStop(engine->aggregate, engine->proc);
    }
    if (engine->proc) {
        OSStatus status = AudioDeviceDestroyIOProcID(engine->aggregate, engine->proc);
        detached = status == noErr;
        if (result == noErr) result = status;
    }
    if (engine->aggregate) {
        OSStatus status = AudioHardwareDestroyAggregateDevice(engine->aggregate);
        if (status == noErr) detached = true;
        if (result == noErr) result = status;
    }
    if (@available(macOS 14.2, *)) {
        if (engine->tap) {
            OSStatus status = AudioHardwareDestroyProcessTap(engine->tap);
            if (result == noErr) result = status;
        }
    }
    // Never reclaim an IOProc context if HAL rejected both detach paths.
    if (detached) free(engine);
    return result;
}
