#ifndef LUMA_MONITOR_BRIDGE_H
#define LUMA_MONITOR_BRIDGE_H

#include <CoreFoundation/CoreFoundation.h>
#include <stdbool.h>

// Each list owns its service handles. Use on one serial queue, and close the
// head when done. Pointers returned by LDMNext and LDMEDID are borrowed.
typedef struct LDMChannel LDMChannel;
LDMChannel *_Nullable LDMOpenChannels(void);
LDMChannel *_Nullable LDMNext(LDMChannel *_Nonnull channel);
CFDataRef _Nonnull LDMEDID(LDMChannel *_Nonnull channel) CF_RETURNS_NOT_RETAINED;
void LDMCloseChannels(LDMChannel *_Nullable head);
bool LDMHasVirtualEDID(void);
// NULL selects the original EDID. This is a link override, never an EEPROM write.
int32_t LDMVirtualEDID(LDMChannel *_Nonnull channel, CFDataRef _Nullable data);

// QuartzCore native link modes. Mode identifiers are opaque and only valid
// for the currently connected display. These methods run on the main thread.
int32_t LDMSystemHDR(uint32_t display);
CFDictionaryRef _Nullable LDMCopyLinkModes(uint32_t display, bool list) CF_RETURNS_RETAINED;
bool LDMRequestLinkMode(uint32_t display, CFStringRef _Nonnull uuid, uint32_t seed,
                        uint64_t expected, uint64_t requested);

// Requests include the host address 0x51. A reply is optional for Set VCP.
bool LDMTransfer(LDMChannel *_Nonnull channel,
                 const uint8_t *_Nonnull request, uint32_t length,
                 uint8_t *_Nullable reply, uint32_t capacity);
#endif
