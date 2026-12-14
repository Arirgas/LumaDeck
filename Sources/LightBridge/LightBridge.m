#import "LightBridge.h"
#import <ColorSync/ColorSync.h>
#import <dlfcn.h>
#import <objc/runtime.h>

// Read these optional interfaces dynamically. A missing symbol or an unexpected
// status layout disables that control without preventing the app from opening.
static void *DS(const char *name) {
    static void *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LOCAL | RTLD_LAZY);
    });
    return handle ? dlsym(handle, name) : NULL;
}

static NSDictionary *ActivePreset(CGDirectDisplayID display) {
    static void *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LOCAL | RTLD_LAZY);
    });
    CFDictionaryRef (*copy)(uint32_t) = handle ? dlsym(handle, "SLSDisplayCopyActivePreset") : NULL;
    return copy ? CFBridgingRelease(copy(display)) : nil;
}

// Only choose existing, adjustable presets. Fixed reference modes remain in the
// application’s full preset picker; their peak values are not desktop targets.
NSDictionary<NSString *, NSNumber *> *LLPresetChoices(CGDirectDisplayID display) {
    NSMutableDictionary *choices = [NSMutableDictionary dictionary];
    if (!ActivePreset(display)) return choices;
    static void *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LOCAL | RTLD_LAZY);
    });
    if (!handle) return choices;
    CFDictionaryRef (*copy)(uint32_t, int) = dlsym(handle, "SLSDisplayCopyPresetData");
    bool (*valid)(uint32_t, int) = dlsym(handle, "SLSDisplayIsPresetValid");
    if (!copy || !valid || !dlsym(handle,"SLSDisplaySetActivePresetIndex")) return choices;
    @try {
        for (int i = 0; i < 16; ++i) {
            if (!valid(display, i)) continue;
            NSDictionary *p = CFBridgingRelease(copy(display, i));
            int sdr = [p[@"PresetMaxSDRLuminance"] intValue];
            int hdr = [p[@"PresetMaxHDRLuminance"] intValue];
            int min = [p[@"PresetHostMinSliderBrightness"] intValue];
            int max = [p[@"PresetHostMaxSliderBrightness"] intValue];
            if (!p[@"PresetName"] || [p[@"PresetHostDisableUserAdjustments"] boolValue] ||
                max <= min || max < 200 || sdr < 200 || hdr < sdr || hdr > 10000) continue;
            if (hdr > sdr && hdr > [choices[@"xdrMax"] intValue]) {
                choices[@"xdr"] = @(i);
                choices[@"xdrMax"] = @(hdr);
            } else if (hdr == sdr && sdr > [choices[@"sdrMax"] intValue]) {
                choices[@"sdr"] = @(i);
                choices[@"sdrMax"] = @(sdr);
            }
        }
    } @catch (NSException *exception) { return @{}; }
    return choices;
}

NSDictionary<NSString *, NSNumber *> *LLPanelValues(CGDirectDisplayID display) {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    @try {
        NSDictionary *preset = ActivePreset(display);
        for (NSString *key in @[@"PresetHostMinSliderBrightness", @"PresetHostMaxSliderBrightness",
                @"PresetHostMaxAutoBrightness", @"PresetMaxSDRLuminance", @"PresetMaxHDRLuminance",
                @"PresetHostDisableUserAdjustments", @"PresetHostDisableAutoBrightness"]) {
            NSNumber *value = preset[key];
            if ([value isKindOfClass:NSNumber.class]) result[key] = value;
        }
        int (*get)(uint32_t, float *) = DS("DisplayServicesGetLinearBrightness");
        bool (*can)(uint32_t) = DS("DisplayServicesCanChangeBrightness");
        float value = NAN;
        if (get && can && can(display) && DS("DisplayServicesSetLinearBrightness") &&
            get(display, &value) == 0 && isfinite(value) && value >= 0) result[@"linear"] = @(value);
    } @catch (NSException *exception) {}
    return result;
}

BOOL LLSetLinear(CGDirectDisplayID display, float value) {
    int (*set)(uint32_t, float) = DS("DisplayServicesSetLinearBrightness");
    bool (*can)(uint32_t) = DS("DisplayServicesCanChangeBrightness");
    if (!set || !can || !isfinite(value) || value <= 0 || value > 1 || !can(display)) return NO;
    return set(display, value) == 0;
}

static NSNumber *Ambient(CGDirectDisplayID display) {
    bool (*has)(uint32_t) = DS("DisplayServicesHasAmbientLightCompensation");
    int (*get)(uint32_t, bool *) = DS("DisplayServicesAmbientLightCompensationEnabled");
    bool enabled = false;
    if (!has || !has(display) || !get || !DS("DisplayServicesEnableAmbientLightCompensation") ||
        get(display, &enabled) != 0) return nil;
    return @(enabled);
}

BOOL LLSetAmbient(CGDirectDisplayID display, BOOL enabled) {
    int (*set)(uint32_t, bool) = DS("DisplayServicesEnableAmbientLightCompensation");
    return set && Ambient(display) && set(display, enabled) == 0;
}

typedef struct {
    bool active, enabled, allowSolar;
    int32_t mode;
    int32_t startHour, startMinute, endHour, endMinute;
    uint64_t disabled;
    bool available;
} NightStatus;

@protocol LLColorClient <NSObject>
- (BOOL)available;
- (BOOL)enabled;
- (BOOL)setEnabled:(BOOL)value;
- (BOOL)getBlueLightStatus:(NightStatus *)status;
- (BOOL)getStrength:(float *)strength;
- (BOOL)setStrength:(float)strength commit:(BOOL)commit;
@end

static id<LLColorClient> Client(NSString *name) {
    static void *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LOCAL | RTLD_LAZY);
    });
    if (!handle) return nil;
    return [NSClassFromString(name) new];
}

static BOOL CanReadNight(id<LLColorClient> night) {
    if (!night || ![night respondsToSelector:@selector(getBlueLightStatus:)]) return NO;
    Method method = class_getInstanceMethod([(NSObject *)night class], @selector(getBlueLightStatus:));
    if (!method) return NO;
    char argument[128] = {0};
    method_getArgumentType(method, 2, argument, sizeof(argument));
    // The final availability byte was absent from some older layouts.
    return !strcmp(argument, "^{?=BBBi{?={?=ii}{?=ii}}QB}") ||
           !strcmp(argument, "^{?=BBBi{?={?=ii}{?=ii}}Q}");
}

NSDictionary<NSString *, NSNumber *> *LLSystemValues(CGDirectDisplayID display) {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    @try {
        NSNumber *ambient = Ambient(display);
        if (ambient && ![ActivePreset(display)[@"PresetHostDisableAutoBrightness"] boolValue])
            result[@"ambient"] = ambient;
        id<LLColorClient> tone = Client(@"CBTrueToneClient");
        if ([tone respondsToSelector:@selector(available)] && [tone available] &&
            [tone respondsToSelector:@selector(enabled)] && [tone respondsToSelector:@selector(setEnabled:)])
            result[@"tone"] = @([tone enabled]);
        id<LLColorClient> night = Client(@"CBBlueLightClient");
        NightStatus status = {.available = true};
        if (CanReadNight(night) && [night getBlueLightStatus:&status] && status.available &&
            [night respondsToSelector:@selector(setEnabled:)]) {
            result[@"night"] = @(status.enabled);
            result[@"nightMode"] = @(status.mode);
            float strength = NAN;
            if ([night respondsToSelector:@selector(getStrength:)] &&
                    [night respondsToSelector:@selector(setStrength:commit:)] &&
                    [night getStrength:&strength] && isfinite(strength) && strength >= 0 && strength <= 1)
                result[@"strength"] = @(strength);
        }
    } @catch (NSException *exception) {}
    return result;
}

BOOL LLSetTrueTone(BOOL enabled) {
    @try {
        id<LLColorClient> client = Client(@"CBTrueToneClient");
        return [client respondsToSelector:@selector(available)] && [client available] &&
               [client respondsToSelector:@selector(setEnabled:)] && [client setEnabled:enabled];
    } @catch (NSException *exception) { return NO; }
}

BOOL LLSetNightShift(BOOL enabled) {
    @try {
        id<LLColorClient> client = Client(@"CBBlueLightClient");
        return [client respondsToSelector:@selector(setEnabled:)] && [client setEnabled:enabled];
    } @catch (NSException *exception) { return NO; }
}

BOOL LLSetNightStrength(float strength) {
    @try {
        id<LLColorClient> client = Client(@"CBBlueLightClient");
        return isfinite(strength) && strength >= 0 && strength <= 1 &&
               [client respondsToSelector:@selector(setStrength:commit:)] &&
               [client setStrength:strength commit:YES];
    } @catch (NSException *exception) { return NO; }
}

// Use the factory slot to leave unrelated HDMI/SD and alternate mode entries intact.
static NSDictionary *ProfileInfo(CGDirectDisplayID display) {
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(display);
    if (!uuid) return nil;
    NSDictionary *device = CFBridgingRelease(ColorSyncDeviceCopyDeviceInfo(kColorSyncDisplayDeviceClass, uuid));
    CFRelease(uuid);
    return device;
}

NSString *LLProfileSlot(CGDirectDisplayID display) {
    NSDictionary *factory = ProfileInfo(display)[(__bridge NSString *)kColorSyncFactoryProfiles];
    NSString *key = factory[(__bridge NSString *)kColorSyncDeviceDefaultProfileID];
    if (!key && factory.count == 1) key = factory.allKeys.firstObject;
    if (![key isKindOfClass:NSString.class] || !factory[key]) return nil;
    return key;
}

// nil means unknown. An empty path denotes a confirmed factory profile.
NSString *LLCurrentICC(CGDirectDisplayID display, NSString *slot) {
    NSDictionary *device = ProfileInfo(display);
    NSDictionary *factory = device[(__bridge NSString *)kColorSyncFactoryProfiles];
    if (!slot.length || !factory[slot]) return nil;
    NSDictionary *custom = device[(__bridge NSString *)kColorSyncCustomProfiles];
    id url = custom[slot];
    if (!url || url == NSNull.null) return @"";
    if (![url isKindOfClass:NSURL.class] || ![url isFileURL]) return nil;
    return [url path];
}

BOOL LLSetICCProfile(CGDirectDisplayID display, NSString *slot, NSURL *profile) {
    if (!LLCurrentICC(display, slot)) return NO;
    if (profile) {
        ColorSyncProfileRef check = ColorSyncProfileCreateWithURL((__bridge CFURLRef)profile, NULL);
        if (!check) return NO;
        CFRelease(check);
    }
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(display);
    if (!uuid) return NO;
    NSDictionary *values = @{slot: profile ?: NSNull.null};
    BOOL success = ColorSyncDeviceSetCustomProfiles(kColorSyncDisplayDeviceClass, uuid, (__bridge CFDictionaryRef)values);
    CFRelease(uuid);
    return success;
}

// Optional, read-only sensor path. Zero is a valid observation, nil denotes
// missing data. AggregatedLux is a machine-wide value, not per-display nits.
@protocol LLDisplaySensor <NSObject>
- (id)copyPropertyForKey:(NSString *)key;
@end
NSNumber *LLAmbientLux(void) {
    @try {
        if (!DS("DisplayServicesGetBrightness")) return nil;
        Class sensorClass = NSClassFromString(@"DisplayServicesClient");
        SEL selector = @selector(copyPropertyForKey:);
        NSMethodSignature *signature = [sensorClass instanceMethodSignatureForSelector:selector];
        if (!signature || signature.numberOfArguments != 3 ||
            signature.methodReturnType[0] != '@' || [signature getArgumentTypeAtIndex:2][0] != '@') return nil;
        id<LLDisplaySensor> client = [sensorClass new];
        id result = [client copyPropertyForKey:@"AggregatedLux"];
        if (![result isKindOfClass:NSNumber.class] ||
            CFGetTypeID((__bridge CFTypeRef)result) == CFBooleanGetTypeID()) return nil;
        double value = [result doubleValue];
        return (isfinite(value) && value >= 0 && value <= 250000) ? @(value) : nil;
    } @catch (NSException *exception) { return nil; }
}

// The external HDR switch is independent of EDR headroom, which can vary
// while an application is playing HDR media on an internal XDR panel.
NSNumber *LLExternalHDR(CGDirectDisplayID display) {
    if (CGDisplayIsBuiltin(display) || !CGDisplayIsActive(display)) return nil;
    static void *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LOCAL|RTLD_LAZY);
    });
    if (!handle) return nil;
    bool (*supported)(uint32_t) = dlsym(handle,"SLSDisplaySupportsHDRMode");
    bool (*enabled)(uint32_t) = dlsym(handle,"SLSDisplayIsHDRModeEnabled");
    if (!supported || !enabled || !supported(display)) return nil;
    return @(enabled(display));
}
