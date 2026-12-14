#import "DisplayBridge.h"
#import <ColorSync/ColorSync.h>
#import <dlfcn.h>

// Keep optional system interfaces behind a single boundary. The app can still
// use public Quartz services when one of the frameworks is absent.
static void *Sky(const char *name) {
    static void *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL);
    });
    return handle ? dlsym(handle, name) : NULL;
}

@protocol PanelInfo
- (BOOL)canChangeOrientation;
- (void)setOrientation:(int)value;
- (int)displayID;
@end
@protocol PanelLookup
+ (id<PanelLookup>)sharedMgr;
- (id<PanelInfo>)displayWithID:(int)value;
@end

static id<PanelInfo> Panel(CGDirectDisplayID screen) {
    static void *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/MonitorPanel.framework/MonitorPanel", RTLD_LAZY | RTLD_LOCAL);
    });
    if (!handle || CGDisplayIsBuiltin(screen)) return nil;
    Class cls = NSClassFromString(@"MPDisplayMgr");
    if (![cls respondsToSelector:@selector(sharedMgr)]) return nil;
    id manager = [(Class<PanelLookup>)cls sharedMgr];
    if (![manager respondsToSelector:@selector(displayWithID:)]) return nil;
    id panel = [(id<PanelLookup>)manager displayWithID:(int)screen];
    if (![panel respondsToSelector:@selector(displayID)] ||
        ![panel respondsToSelector:@selector(canChangeOrientation)] ||
        ![panel respondsToSelector:@selector(setOrientation:)] ||
        [(id<PanelInfo>)panel displayID] != (int)screen) return nil;
    return panel;
}
BOOL LDCanRotate(CGDirectDisplayID screen) {
    @try { return [Panel(screen) canChangeOrientation]; }
    @catch (NSException *exception) { return NO; }
}
BOOL LDRotate(CGDirectDisplayID screen, int degrees) {
    if (degrees < 0 || degrees > 270 || degrees % 90) return NO;
    @try {
        id<PanelInfo> panel = Panel(screen);
        if (![panel canChangeOrientation]) return NO;
        [panel setOrientation:degrees];
        return YES;
    } @catch (NSException *exception) { return NO; }
}

BOOL LDCanEnable(void) { return Sky("CGSConfigureDisplayEnabled") != NULL; }
CGError LDEnable(CGDisplayConfigRef config, CGDirectDisplayID screen, BOOL enabled) {
    CGError (*fn)(CGDisplayConfigRef, CGDirectDisplayID, bool) = Sky("CGSConfigureDisplayEnabled");
    return fn ? fn(config, screen, enabled) : kCGErrorNotImplemented;
}

typedef CFDictionaryRef (*CopyActive)(uint32_t);
typedef CFDictionaryRef (*CopySlot)(uint32_t, int);
static NSDictionary *Active(CGDirectDisplayID screen) {
    CopyActive fn = Sky("SLSDisplayCopyActivePreset");
    return fn ? CFBridgingRelease(fn(screen)) : nil;
}
NSString *LDActivePreset(CGDirectDisplayID screen) {
    return Active(screen)[@"PresetName"];
}
NSDictionary<NSNumber *,NSString *> *LDPresets(CGDirectDisplayID screen) {
    CopySlot read = Sky("SLSDisplayCopyPresetData");
    bool (*valid)(uint32_t,int) = Sky("SLSDisplayIsPresetValid");
    if (!read || !valid || !Sky("SLSDisplaySetActivePresetIndex") || !LDActivePreset(screen)) return @{};
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (int i=0; i<16; i++) {
        if (!valid(screen, i)) continue;
        NSDictionary *data = CFBridgingRelease(read(screen, i));
        NSString *name = data[@"PresetName"];
        if (name.length) result[@(i)] = name;
    }
    return result;
}
BOOL LDSetPreset(CGDirectDisplayID screen, int index) {
    void (*fn)(uint32_t,int) = Sky("SLSDisplaySetActivePresetIndex");
    if (!fn || !LDPresets(screen)[@(index)]) return NO;
    fn(screen, index);
    return YES;
}
int LDHDRState(CGDirectDisplayID screen) {
    bool (*supports)(uint32_t) = Sky("SLSDisplaySupportsHDRMode");
    bool (*read)(uint32_t) = Sky("SLSDisplayIsHDRModeEnabled");
    if (!supports || !read || !Sky("SLSDisplaySetHDRModeEnabled") || !supports(screen)) return -1;
    return read(screen) ? 1 : 0;
}
BOOL LDSetHDR(CGDirectDisplayID screen, BOOL active) {
    void (*fn)(uint32_t,bool) = Sky("SLSDisplaySetHDRModeEnabled");
    if (!fn || LDHDRState(screen) < 0) return NO;
    fn(screen, active);
    return YES;
}

// Use the same explicit ColorSync slot for reading and writing. A custom
// profile with an unrelated ID (for example "1" on an HDMI HD/SD display)
// can be a leftover from a different mode. It is not necessarily active.
static NSString *LDDefaultSlot(NSDictionary *device) {
    NSDictionary *factory = device[(__bridge NSString *)kColorSyncFactoryProfiles];
    NSString *key = factory[(__bridge NSString *)kColorSyncDeviceDefaultProfileID];
    if (!key && factory.count == 1) key = factory.allKeys.firstObject;
    if (![key isKindOfClass:NSString.class] || !key.length || !factory[key]) return nil;
    return key;
}
NSString *LDCustomICC(CGDirectDisplayID screen) {
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(screen);
    if (!uuid) return nil;
    NSDictionary *info = CFBridgingRelease(ColorSyncDeviceCopyDeviceInfo(kColorSyncDisplayDeviceClass, uuid));
    CFRelease(uuid);
    NSString *key = LDDefaultSlot(info);
    if (!key) return nil;
    NSDictionary *custom = info[(__bridge NSString *)kColorSyncCustomProfiles];
    id url = custom[key];
    return [url isKindOfClass:NSURL.class] && [url isFileURL] ? [url path] : nil;
}
NSString *LDICCName(NSURL *url) {
    ColorSyncProfileRef profile = ColorSyncProfileCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!profile) return nil;
    NSData *header = CFBridgingRelease(ColorSyncProfileCopyHeader(profile));
    NSString *name = nil;
    if (header.length >= 128 && !memcmp(header.bytes + 12, "mntrRGB ", 8)) {
        name = CFBridgingRelease(ColorSyncProfileCopyDescriptionString(profile));
    }
    CFRelease(profile);
    return name;
}
BOOL LDSetICC(CGDirectDisplayID screen, NSURL *url) {
    if (url && !LDICCName(url)) return NO;
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(screen);
    if (!uuid) return NO;
    NSDictionary *device = CFBridgingRelease(ColorSyncDeviceCopyDeviceInfo(kColorSyncDisplayDeviceClass, uuid));
    NSString *key = LDDefaultSlot(device);
    if (!key) { CFRelease(uuid); return NO; }
    NSDictionary *info = @{key: url ?: NSNull.null};
    BOOL success = ColorSyncDeviceSetCustomProfiles(kColorSyncDisplayDeviceClass, uuid, (__bridge CFDictionaryRef)info);
    CFRelease(uuid);
    return success;
}
