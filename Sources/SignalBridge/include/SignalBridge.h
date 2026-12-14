#pragma once
#include <stdint.h>
#include <stddef.h>
// A zero-length request only checks transport availability.
int LDCECOperation(uint32_t display, const uint8_t *bytes, size_t count);
#include "AudioMixer.h"
// Fixed set of link configuration fields, no access to message payloads.
int LDLinkStatus(uint32_t display, uint8_t bytes[9]);
