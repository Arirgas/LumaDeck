#include "MonitorBridge.h"
#include <IOKit/IOKitLib.h>
#include <stdlib.h>
#include <unistd.h>

#if defined(__arm64__)
// IOKit exports these symbols but does not publish the declarations. If the
// SPI disappears the bridge has no Apple Silicon channels.
extern CFTypeRef IOAVServiceCreateWithService(CFAllocatorRef, io_service_t) __attribute__((weak_import));
extern IOReturn IOAVServiceCopyEDID(CFTypeRef, CFDataRef *) __attribute__((weak_import));
extern IOReturn IOAVServiceSetVirtualEDIDMode(CFTypeRef, uint32_t, CFDataRef) __attribute__((weak_import));
extern IOReturn IOAVServiceReadI2C(CFTypeRef, uint32_t, uint32_t, void *, uint32_t) __attribute__((weak_import));
extern IOReturn IOAVServiceWriteI2C(CFTypeRef, uint32_t, uint32_t, const void *, uint32_t) __attribute__((weak_import));
#else
#include <IOKit/graphics/IOGraphicsLib.h>
#include <IOKit/i2c/IOI2CInterface.h>
#include <mach/mach_time.h>
#endif

struct LDMChannel {
    CFDataRef edid;
    LDMChannel *next;
#if defined(__arm64__)
    CFTypeRef service;
#else
    io_service_t framebuffer;
    IOItemCount count;
    IOItemCount selected;
#endif
};

LDMChannel *LDMNext(LDMChannel *channel) { return channel->next; }
CFDataRef LDMEDID(LDMChannel *channel) { return channel->edid; }

bool LDMHasVirtualEDID(void) {
#if defined(__arm64__)
    return IOAVServiceSetVirtualEDIDMode != NULL;
#else
    return false;
#endif
}

int32_t LDMVirtualEDID(LDMChannel *channel, CFDataRef data) {
#if defined(__arm64__)
    if (LDMHasVirtualEDID() && channel->service) {
        if (data && (CFDataGetLength(data) < 128 || CFDataGetLength(data) > 1024 ||
                     CFDataGetLength(data) % 128 != 0)) return kIOReturnBadArgument;
        return IOAVServiceSetVirtualEDIDMode(channel->service, data ? 1 : 0, data);
    }
#else
    (void)channel;
    (void)data;
#endif
    return kIOReturnUnsupported;
}

void LDMCloseChannels(LDMChannel *head) {
    while (head) {
        LDMChannel *next = head->next;
#if defined(__arm64__)
        if (head->service) CFRelease(head->service);
#else
        if (head->framebuffer) IOObjectRelease(head->framebuffer);
#endif
        if (head->edid) CFRelease(head->edid);
        free(head);
        head = next;
    }
}

#if defined(__arm64__)
static bool openChannel(io_service_t node, LDMChannel *channel) {
    CFTypeRef location = IORegistryEntryCreateCFProperty(node, CFSTR("Location"), NULL, 0);
    if (!location) return false;
    bool external = CFEqual(location, CFSTR("External"));
    CFRelease(location);
    if (!external || !IOAVServiceCreateWithService) return false;

    channel->service = IOAVServiceCreateWithService(NULL, node);
    if (!channel->service) return false;
    if (IOAVServiceCopyEDID && IOAVServiceCopyEDID(channel->service, &channel->edid) == kIOReturnSuccess
        && channel->edid && CFGetTypeID(channel->edid) == CFDataGetTypeID()
        && CFDataGetLength(channel->edid) >= 128) return true;

    if (channel->edid) CFRelease(channel->edid);
    channel->edid = NULL;
    // Some bridges omit the cached EDID. Read only the first E-DDC segment
    // and never touch the segment pointer or program an EEPROM.
    uint8_t data[256] = {0};
    if (!IOAVServiceReadI2C ||
        IOAVServiceReadI2C(channel->service, 0x50, 0, data, 128) != kIOReturnSuccess) return false;
    bool extended = data[126] && IOAVServiceReadI2C(channel->service, 0x50, 128, data + 128, 128) == kIOReturnSuccess;
    channel->edid = CFDataCreate(NULL, data, extended ? 256 : 128);
    return channel->edid != NULL;
}

static bool transfer(LDMChannel *channel, const uint8_t *request, uint32_t length,
                     uint8_t *reply, uint32_t capacity) {
    if (!IOAVServiceWriteI2C || !IOAVServiceReadI2C) return false;
    if (IOAVServiceWriteI2C(channel->service, 0x37, request[0], request + 1, length - 1) != kIOReturnSuccess)
        return false;
    if (!capacity) return true;
    usleep(50000);
    return IOAVServiceReadI2C(channel->service, 0x37, 0, reply, capacity) == kIOReturnSuccess;
}
#else
static bool openChannel(io_service_t node, LDMChannel *channel) {
    CFDictionaryRef display = IODisplayCreateInfoDictionary(node, kIODisplayOnlyPreferredName);
    if (!display) return false;
    CFTypeRef data = CFDictionaryGetValue(display, CFSTR(kIODisplayEDIDKey));
    if (data && CFGetTypeID(data) == CFDataGetTypeID() && CFDataGetLength(data) >= 128)
        channel->edid = (CFDataRef)CFRetain(data);
    CFRelease(display);
    if (!channel->edid || IOObjectRetain(node) != kIOReturnSuccess) return false;
    channel->framebuffer = node;
    IOFBGetI2CInterfaceCount(node, &channel->count);
    channel->selected = channel->count;
    return true;
}

static bool transfer(LDMChannel *channel, const uint8_t *request, uint32_t length,
                     uint8_t *reply, uint32_t capacity) {
    // Set VCP is allowed only on a bus previously used to read a reply.
    bool known = channel->selected < channel->count;
    if (!known && !capacity) return false;
    for (IOItemCount i = known ? channel->selected : 0; i < (known ? channel->selected + 1 : channel->count); i++) {
        io_service_t bus;
        if (IOFBCopyI2CInterfaceForBus(channel->framebuffer, i, &bus) != kIOReturnSuccess) continue;
        IOI2CConnectRef connection = NULL;
        IOReturn opened = IOI2CInterfaceOpen(bus, 0, &connection);
        IOObjectRelease(bus);
        if (opened != kIOReturnSuccess) {
            if (known) break;
            continue;
        }
        IOI2CRequest packet = {0};
        packet.sendTransactionType = kIOI2CSimpleTransactionType;
        packet.sendAddress = 0x6E;
        packet.sendBuffer = (vm_address_t)request;
        packet.sendBytes = length;
        if (capacity) {
            mach_timebase_info_data_t tb;
            mach_timebase_info(&tb);
            packet.minReplyDelay = 50000000ULL * tb.denom / tb.numer;
            packet.replyTransactionType = kIOI2CDDCciReplyTransactionType;
            packet.replyAddress = 0x6F;
            packet.replyBuffer = (vm_address_t)reply;
            packet.replyBytes = capacity;
        }
        IOReturn submitted = IOI2CSendRequest(connection, 0, &packet);
        IOI2CInterfaceClose(connection, 0);
        if (submitted == kIOReturnSuccess && packet.result == kIOReturnSuccess &&
            (!capacity || (packet.replyBytes >= 3 && reply[0] == 0x6E))) {
            channel->selected = i;
            return true;
        }
        if (known) break;
    }
    return false;
}
#endif

LDMChannel *LDMOpenChannels(void) {
#if defined(__arm64__)
    const char *name = "DCPAVServiceProxy";
#else
    const char *name = "IOFramebuffer";
#endif
    io_iterator_t iter;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iter) != kIOReturnSuccess)
        return NULL;
    LDMChannel *head = NULL;
    io_service_t node;
    while ((node = IOIteratorNext(iter))) {
        LDMChannel *channel = calloc(1, sizeof(*channel));
        if (channel && openChannel(node, channel)) {
            channel->next = head;
            head = channel;
        } else {
            LDMCloseChannels(channel);
        }
        IOObjectRelease(node);
    }
    IOObjectRelease(iter);
    return head;
}

bool LDMTransfer(LDMChannel *channel, const uint8_t *request, uint32_t length,
                 uint8_t *reply, uint32_t capacity) {
    if (length < 5 || request[0] != 0x51 || (capacity && !reply)) return false;
    bool success = transfer(channel, request, length, reply, capacity);
    usleep(capacity ? 40000 : 55000);
    return success;
}
