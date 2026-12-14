#pragma once
#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>

typedef struct LDAudioEngine LDAudioEngine;
typedef struct {
    float volume;
    float balance;
    float bass;
    float mid;
    float treble;
} LDAudioControls;

enum {
    LDMixNoOutput = -210000,
    LDMixUnsupported,
    LDMixHasInput,
    LDMixOutputChanged,
    LDMixFormat,
    LDMixProcessUnavailable,
    LDMixBadBuffer,
    LDMixCancelled,
    LDMixUnavailable
};

// Initialisation, control changes, and offline rendering do not call HAL.
LDAudioEngine * _Nullable LDAudioCreate(double sampleRate, LDAudioControls controls);
void LDAudioAdjust(LDAudioEngine * _Nonnull engine, LDAudioControls controls);
bool LDAudioRender(LDAudioEngine * _Nonnull engine, const AudioBufferList * _Nullable input,
                   AudioBufferList * _Nullable output);
OSStatus LDAudioDestroy(LDAudioEngine * _Nonnull engine);

// AudioDeviceStart is reachable only through this explicit, opt-in operation.
OSStatus LDAudioInspect(AudioDeviceID * _Nonnull output, double * _Nonnull sampleRate);
OSStatus LDAudioStart(LDAudioEngine * _Nonnull engine, AudioDeviceID output);
void LDAudioCancelStart(LDAudioEngine * _Nonnull engine);
OSStatus LDAudioCheck(LDAudioEngine * _Nonnull engine);
float LDAudioPeak(LDAudioEngine * _Nonnull engine);
