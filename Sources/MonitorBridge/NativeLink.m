#import "MonitorBridge.h"
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <dlfcn.h>
#import <math.h>

// QuartzCore provides no public headers for these objects. Restrict calls
// to the signatures we know, and never instantiate a mode ourselves.
@protocol LDLinkMode <NSObject>
- (NSUInteger)width;
- (NSUInteger)height;
- (NSUInteger)bitDepth;
- (double)refreshRate;
- (NSString *)colorMode;
- (NSString *)hdrMode;
- (BOOL)isVirtual;
- (BOOL)isVRR;
- (BOOL)isExternalSync;
- (NSUInteger)internalRepresentation;
@end

@protocol LDLinkDisplay <NSObject>
+ (NSArray *)displays;
+ (void)updateDisplays;
- (uint32_t)displayId;
- (uint32_t)connectionSeed;
- (NSUUID *)UUID;
- (NSString *)productName;
- (BOOL)isExternal;
- (BOOL)isSupported;
- (NSArray *)availableModes;
- (id<LDLinkMode>)currentMode;
- (void)setCurrentMode:(id<LDLinkMode>)mode;
@end

static BOOL getter(id object, SEL name, const char *type) {
    if (![object respondsToSelector:name]) return NO;
    NSMethodSignature *sig = [object methodSignatureForSelector:name];
    return sig.numberOfArguments == 2 && !strcmp(sig.methodReturnType, type);
}

static BOOL writable(id object) {
    SEL name = @selector(setCurrentMode:);
    if (![object respondsToSelector:name]) return NO;
    NSMethodSignature *sig = [object methodSignatureForSelector:name];
    return sig.numberOfArguments == 3 && !strcmp(sig.methodReturnType, @encode(void))
        && !strcmp([sig getArgumentTypeAtIndex:2], @encode(id));
}

#define GETS(obj, name, type) getter(obj, @selector(name), @encode(type))

static id<LDLinkDisplay> target(uint32_t screen) {
    if (![NSThread isMainThread] || !CGDisplayIsOnline(screen) || !CGDisplayIsActive(screen) ||
        CGDisplayIsBuiltin(screen)) return nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        (void)dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_LAZY | RTLD_LOCAL);
    });
    Class<LDLinkDisplay> type = NSClassFromString(@"CADisplay");
    if (!GETS(type, displays, id)) return nil;
    // QuartzCore caches the display list per process. A mode or HDR change
    // performed by Core Graphics need not refresh this process's CA objects.
    static BOOL refreshing = NO;
    if (refreshing) return nil;
    if (GETS(type, updateDisplays, void)) {
        refreshing = YES;
        @try { [type updateDisplays]; }
        @finally { refreshing = NO; }
    }
    NSArray *all = [type displays];
    if (![all isKindOfClass:NSArray.class]) return nil;
    id<LDLinkDisplay> result = nil;
    for (id<LDLinkDisplay> item in all) {
        if (!GETS(item, displayId, uint32_t) || item.displayId != screen) continue;
        if (result || !GETS(item, isExternal, BOOL) || !item.isExternal ||
            !GETS(item, isSupported, BOOL) || !item.isSupported ||
            !GETS(item, connectionSeed, uint32_t) || !GETS(item, UUID, id) ||
            ![item.UUID isKindOfClass:NSUUID.class] || !GETS(item, productName, id) ||
            ![item.productName isKindOfClass:NSString.class] || !GETS(item, currentMode, id) ||
            !GETS(item, availableModes, id)) return nil;
        result = item;
    }
    return result;
}

int32_t LDMSystemHDR(uint32_t display) {
    static bool (*supported)(uint32_t);
    static bool (*enabled)(uint32_t);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL);
        if (sky) {
            supported = dlsym(sky, "SLSDisplaySupportsHDRMode");
            enabled = dlsym(sky, "SLSDisplayIsHDRModeEnabled");
        }
    });
    return supported && enabled && supported(display) ? (enabled(display) ? 1 : 0) : -1;
}

static BOOL valid(id<LDLinkMode> m) {
    if (!GETS(m, width, NSUInteger) || !GETS(m, height, NSUInteger) ||
        !GETS(m, bitDepth, NSUInteger) || !GETS(m, refreshRate, double) ||
        !GETS(m, colorMode, id) || !GETS(m, hdrMode, id) ||
        !GETS(m, internalRepresentation, NSUInteger) ||
        !GETS(m, isVirtual, BOOL) || !GETS(m, isVRR, BOOL) || !GETS(m, isExternalSync, BOOL)) return NO;
    return !m.isVirtual && !m.isExternalSync && m.width && m.height && m.bitDepth && m.internalRepresentation &&
        isfinite(m.refreshRate) && m.refreshRate > 0 &&
        [m.colorMode isKindOfClass:NSString.class] && [m.hdrMode isKindOfClass:NSString.class];
}

static BOOL equivalentTiming(id<LDLinkMode> candidate, id<LDLinkMode> current) {
    // Check geometry before the other selectors. A display can have hundreds
    // of advertised modes, most of them for entirely different timings.
    if (!GETS(candidate, width, NSUInteger) || current.width != candidate.width ||
        !GETS(candidate, height, NSUInteger) || current.height != candidate.height ||
        !GETS(candidate, refreshRate, double) || fabs(candidate.refreshRate - current.refreshRate) > 0.001)
        return NO;
    return valid(candidate) && candidate.isVRR == current.isVRR;
}

static NSDictionary *record(id<LDLinkMode> m) {
    return @{ @"key": @(m.internalRepresentation), @"depth": @(m.bitDepth),
              @"format": m.colorMode, @"transfer": m.hdrMode };
}

CFDictionaryRef LDMCopyLinkModes(uint32_t screen, bool list) {
    @autoreleasepool {
        @try {
            id<LDLinkDisplay> d = target(screen);
            if (!d) return NULL;
            uint32_t seed = d.connectionSeed;
            id<LDLinkMode> current = d.currentMode;
            if (!valid(current)) return NULL;
            NSMutableArray *rows = [NSMutableArray array];
            if (list) {
                NSArray *modes = d.availableModes;
                if (![modes isKindOfClass:NSArray.class] || modes.count > 65536) return NULL;
                for (id<LDLinkMode> m in modes)
                    if (equivalentTiming(m, current)) [rows addObject:record(m)];
            }
            if (seed != d.connectionSeed || current.internalRepresentation != d.currentMode.internalRepresentation)
                return NULL;
            NSDictionary *result = @{ @"uuid": d.UUID.UUIDString, @"seed": @(seed), @"product": d.productName,
                @"skyHDR": @(LDMSystemHDR(screen)),
                @"current": record(current), @"choices": rows, @"setter": @(writable(d)),
                @"width": @(current.width), @"height": @(current.height), @"hz": @(current.refreshRate),
                @"vrr": @(current.isVRR) };
            return (CFDictionaryRef)CFBridgingRetain(result);
        } @catch (NSException *exception) {
            return NULL;
        }
    }
}

bool LDMRequestLinkMode(uint32_t screen, CFStringRef uuid, uint32_t seed, uint64_t expected, uint64_t requested) {
    @autoreleasepool {
        @try {
            id<LDLinkDisplay> d = target(screen);
            if (!d || !writable(d) || expected == requested || d.connectionSeed != seed ||
                ![d.UUID.UUIDString isEqualToString:(__bridge NSString *)uuid] || CGDisplayIsInMirrorSet(screen))
                return false;
            id<LDLinkMode> current = d.currentMode;
            if (!valid(current) || current.internalRepresentation != expected) return false;
            int hdr = LDMSystemHDR(screen);
            if (hdr >= 0 && ![current.hdrMode isEqualToString:(hdr ? @"HDR10" : @"SDR")]) return false;
            NSArray *modes = d.availableModes;
            if (![modes isKindOfClass:NSArray.class] || modes.count > 65536) return false;
            id<LDLinkMode> match = nil;
            NSUInteger originals = 0;
            for (id<LDLinkMode> m in modes) {
                if (!equivalentTiming(m, current)) continue;
                if (m.internalRepresentation == expected) originals++;
                if (m.internalRepresentation != requested) continue;
                if (match) return false;
                match = m;
            }
            if (!match || originals != 1 || d.connectionSeed != seed ||
                d.currentMode.internalRepresentation != expected) return false;
            [d setCurrentMode:match];
            return true; // Request submitted. The Swift caller must verify it by reading again.
        } @catch (NSException *exception) {
            return false;
        }
    }
}
