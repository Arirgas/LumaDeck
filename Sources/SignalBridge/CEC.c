#include "SignalBridge.h"
#include <CoreGraphics/CoreGraphics.h>
#include <IOKit/IOKitLib.h>
#include <unistd.h>
#include <string.h>
#include <pthread.h>

#if defined(__arm64__)
extern CFTypeRef IODPDeviceCreateWithService(CFAllocatorRef,io_service_t) __attribute__((weak_import));
extern IOReturn IODPDeviceReadDPCD(CFTypeRef,uint32_t,void*,uint32_t) __attribute__((weak_import));
extern IOReturn IODPDeviceWriteDPCD(CFTypeRef,uint32_t,const void*,uint32_t) __attribute__((weak_import));
extern CFTypeRef IOAVServiceCreateWithService(CFAllocatorRef,io_service_t) __attribute__((weak_import));
extern IOReturn IOAVServiceCopyEDID(CFTypeRef,CFDataRef *) __attribute__((weak_import));

static pthread_mutex_t accessLock = PTHREAD_MUTEX_INITIALIZER;
static bool external(io_service_t item, io_name_t port) {
    CFTypeRef location=IORegistryEntryCreateCFProperty(item,CFSTR("Location"),NULL,0);
    bool ok = location && CFEqual(location,CFSTR("External"));
    if (location) CFRelease(location);
    io_registry_entry_t parent;
    if (!ok || IORegistryEntryGetParentEntry(item,kIOServicePlane,&parent)) return false;
    ok = !IORegistryEntryGetName(parent,port);
    IOObjectRelease(parent);
    if (!ok) return false;
    char *end=strchr(port,':');
    if (!end || end==port) return false;
    *end=0;
    return true;
}
static bool matches(CFDataRef edid, CGDirectDisplayID screen) {
    if (!edid || CFGetTypeID(edid)!=CFDataGetTypeID() || CFDataGetLength(edid)<128) return false;
    const uint8_t *b=CFDataGetBytePtr(edid);
    uint8_t sum=0;
    for(int i=0;i<128;i++) sum+=b[i];
    uint32_t serial = (uint32_t)b[12] | (uint32_t)b[13]<<8 | (uint32_t)b[14]<<16 | (uint32_t)b[15]<<24;
    return !sum && (b[8]*256u+b[9])==CGDisplayVendorNumber(screen) &&
        (b[10]+b[11]*256u)==CGDisplayModelNumber(screen) &&
        (!serial || !CGDisplaySerialNumber(screen) || serial==CGDisplaySerialNumber(screen));
}
// Only use a unique AV interface whose EDID matches the selected screen.
// Require the AUX proxy on the same display processor.
static CFTypeRef copyPath(uint32_t screen) {
    io_iterator_t iter;
    io_service_t s;
    io_name_t wanted={0},port={0};
    int found=0;
    if(IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching("DCPAVServiceProxy"),&iter)) return NULL;
    while((s=IOIteratorNext(iter))) {
        if(external(s,port)){
            CFTypeRef av=IOAVServiceCreateWithService(NULL,s);
            CFDataRef edid=NULL;
            if(av && !IOAVServiceCopyEDID(av,&edid) && matches(edid,screen)) {
                found++;
                strlcpy(wanted,port,sizeof(wanted));
            }
            if(edid) CFRelease(edid);
            if(av) CFRelease(av);
        }
        IOObjectRelease(s);
    }
    IOObjectRelease(iter);
    if(found!=1 || IOServiceGetMatchingServices(kIOMainPortDefault,IOServiceMatching("DCPDPDeviceProxy"),&iter)) return NULL;
    found=0;
    CFTypeRef result=NULL;
    while((s=IOIteratorNext(iter))) {
        if(external(s,port) && strcmp(wanted,port)==0) {
            found++;
            if(!result) result=IODPDeviceCreateWithService(NULL,s);
        }
        IOObjectRelease(s);
    }
    IOObjectRelease(iter);
    if (found==1) return result;
    if (result) CFRelease(result);
    return NULL;
}

// DP AUX CEC, DPCD 0x3000...0x302f. Never change the receiver's
// address mask, snooping state or RX flags. Transmission is serialized.
static int transmit(CFTypeRef channel,const uint8_t *bytes,size_t n) {
    uint8_t cap=0,control=0,mask[2]={0};
    if(IODPDeviceReadDPCD(channel,0x3000,&cap,1) || !(cap&1)) return -3;
    if(IODPDeviceReadDPCD(channel,0x3001,&control,1) || !(control&1)) return -9;
    if(IODPDeviceReadDPCD(channel,0x300e,mask,2)) return -5;
    // Use only an address actually allocated by the operating system.
    uint16_t playback=(mask[0] | ((uint16_t)mask[1]<<8)) & 0x910;
    if(!playback) return -10;
    if(!n) return 0;
    if(!bytes || n>16 || !IODPDeviceWriteDPCD) return -1;
    uint8_t payload[16];
    memcpy(payload,bytes,n);
    payload[0]=(payload[0]&15) | ((__builtin_ffs(playback)-1)<<4);
    uint8_t tx=0;
    if(IODPDeviceReadDPCD(channel,0x3003,&tx,1) || (tx&0x80)) return -4;
    uint8_t flags=0xf0;
    uint8_t meta=(uint8_t)(0x90 | (n-1));
    if(IODPDeviceWriteDPCD(channel,0x3004,&flags,1) ||
       IODPDeviceWriteDPCD(channel,0x3020,payload,(uint32_t)n) ||
       IODPDeviceWriteDPCD(channel,0x3003,&meta,1)) return -5;
    for(int poll=0;poll<60;poll++){
        usleep(10000);
        if(IODPDeviceReadDPCD(channel,0x3004,&flags,1)) return -5;
        flags &= 0xf0;
        if(!flags) continue;
        IODPDeviceWriteDPCD(channel,0x3004,&flags,1);
        if(flags & 0x20) return -6;
        if(flags & 0xc0) return -7;
        return flags&0x10 ? 0 : -8;
    }
    return -8;
}
#endif
int LDCECOperation(uint32_t display,const uint8_t *bytes,size_t count) {
#if defined(__arm64__)
    if(!IODPDeviceCreateWithService || !IODPDeviceReadDPCD || !IOAVServiceCreateWithService ||
       !IOAVServiceCopyEDID || !CGDisplayIsOnline(display) || CGDisplayIsBuiltin(display)) return -1;
    pthread_mutex_lock(&accessLock);
    CFTypeRef path=copyPath(display);
    int status=path && CGDisplayIsOnline(display) ? transmit(path,bytes,count) : -2;
    if(path) CFRelease(path);
    pthread_mutex_unlock(&accessLock);
    return status;
#else
    return -1;
#endif
}

int LDLinkStatus(uint32_t display,uint8_t bytes[9]) {
#if defined(__arm64__)
    if (!IODPDeviceCreateWithService || !IODPDeviceReadDPCD || !IOAVServiceCreateWithService ||
        !IOAVServiceCopyEDID || !bytes || !CGDisplayIsOnline(display) || CGDisplayIsBuiltin(display)) return -1;
    pthread_mutex_lock(&accessLock);
    CFTypeRef channel=copyPath(display);
    int status=-2;
    if (channel && CGDisplayIsOnline(display)) {
        uint32_t registers[]={0,0x100,0x101,0x60,0x160,0x3000,0x3001,0x300e,0x300f};
        for (size_t i=0;i<9;i++){
            // 0xff is the sentinel for a field not exposed by the driver.
            uint8_t value=0;
            bytes[i]=IODPDeviceReadDPCD(channel,registers[i],&value,1) ? 0xff:value;
        }
        status=0;
    }
    if (channel) CFRelease(channel);
    pthread_mutex_unlock(&accessLock);
    return status;
#else
    return -1;
#endif
}
