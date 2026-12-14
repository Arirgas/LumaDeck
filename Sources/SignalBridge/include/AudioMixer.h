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
OSStatus LDAudioStart(LDAudioEngine * _Nonnull engine, AudioDeviceID output, bool english);
void LDAudioCancelStart(LDAudioEngine * _Nonnull engine);
OSStatus LDAudioCheck(LDAudioEngine * _Nonnull engine);
float LDAudioPeak(LDAudioEngine * _Nonnull engine);

// A single control-thread producer and a single real-time consumer.
typedef struct {
    float gainDB, leftDB, rightDB, width, bass, loudness;
    float highPass, lowPass, thresholdDB, ratio, attackMS, releaseMS, gateDB;
    bool swap, invertLeft, invertRight, softClip;
} LDProcessing;
void LDAudioTune(LDAudioEngine * _Nonnull engine, LDProcessing processing, const float * _Nonnull bands, uint32_t count);
