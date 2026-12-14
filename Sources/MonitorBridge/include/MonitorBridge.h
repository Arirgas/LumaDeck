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

// Requests include the host address 0x51. A reply is optional for Set VCP.
bool LDMTransfer(LDMChannel *_Nonnull channel,
                 const uint8_t *_Nonnull request, uint32_t length,
                 uint8_t *_Nullable reply, uint32_t capacity);
#endif
