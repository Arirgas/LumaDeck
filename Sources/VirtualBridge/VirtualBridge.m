#import "VirtualBridge.h"
#import <objc/runtime.h>
#import <IOKit/graphics/IOGraphicsTypes.h>

// Resolve these private CoreGraphics classes only at runtime. The protocols
// describe the ABI only. There is no link-time dependency on any SPI symbol.
@protocol LDDescriptor
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic, copy) NSString *name;
@property(nonatomic) uint32_t vendorID, productID, serialNum, serialNumber;
@property(nonatomic) uint32_t maxPixelsWide, maxPixelsHigh;
@property(nonatomic) CGSize sizeInMillimeters;
@property(nonatomic) CGPoint redPrimary, greenPrimary, bluePrimary, whitePoint;
@end

@protocol LDMode
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)rate
             transferFunction:(uint32_t)function;
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)rate;
@end

@protocol LDSettings
@property(nonatomic) uint32_t hiDPI;
@property(nonatomic, copy) NSArray *modes;
@end

@protocol LDPanel
- (instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@property(nonatomic, readonly) uint32_t displayID;
@end

static BOOL checkMethods(NSString *className, NSArray<NSString *> *methods) {
    Class cls = NSClassFromString(className);
    if (!cls) return NO;
    for (NSString *method in methods) {
        if (![cls instancesRespondToSelector:NSSelectorFromString(method)]) return NO;
    }
    return YES;
}

static void failure(NSError **error, NSString *message) {
    if (error) {
        *error = [NSError errorWithDomain:@"LumaDeck.VirtualDisplay" code:1
                                 userInfo:@{NSLocalizedDescriptionKey:message}];
    }
}

@implementation LDVirtualPanel {
    id<LDPanel> _registration;
}

+ (BOOL)isSupported {
    return checkMethods(@"CGVirtualDisplay", @[@"initWithDescriptor:", @"applySettings:", @"displayID"])
        && checkMethods(@"CGVirtualDisplaySettings", @[@"setHiDPI:", @"setModes:"])
        && checkMethods(@"CGVirtualDisplayMode", @[@"initWithWidth:height:refreshRate:"])
        && checkMethods(@"CGVirtualDisplayDescriptor",
                        @[@"setQueue:", @"setName:", @"setSerialNum:", @"setSerialNumber:",
                          @"setVendorID:", @"setProductID:", @"setMaxPixelsWide:", @"setMaxPixelsHigh:",
                          @"setSizeInMillimeters:", @"setRedPrimary:", @"setGreenPrimary:",
                          @"setBluePrimary:", @"setWhitePoint:"]);
}

+ (BOOL)canRequestHDR {
    // Older versions use an object instead of a 32-bit transfer-function
    // selector. Never send an integer to that variant of the SPI.
    Class mode = NSClassFromString(@"CGVirtualDisplayMode");
    Method method = class_getInstanceMethod(mode, @selector(initWithWidth:height:refreshRate:transferFunction:));
    if (!method || method_getNumberOfArguments(method) != 6) return NO;
    char type[16] = {0};
    method_getArgumentType(method, 5, type, sizeof(type));
    return strcmp(type, @encode(uint32_t)) == 0;
}

- (nullable instancetype)initWithName:(NSString *)name
                                width:(uint32_t)width
                               height:(uint32_t)height
                              refresh:(double)refresh
                               retina:(BOOL)retina
                                  hdr:(BOOL)hdr
                               serial:(uint32_t)serial
                                error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    if (![LDVirtualPanel isSupported]) {
        failure(error, @"Эта версия macOS не поддерживает виртуальные экраны LumaDeck.");
        return nil;
    }
    if (hdr && ![LDVirtualPanel canRequestHDR]) {
        failure(error, @"Эта версия macOS не поддерживает запрос режима HDR.");
        return nil;
    }
    uint32_t scale = retina ? 2 : 1;
    if (!serial || width < 320 || height < 320 || width > 8192 / scale || height > 8192 / scale ||
        !(refresh >= 24 && refresh <= 240)) {
        failure(error, @"Проверьте размер виртуального экрана и частоту.");
        return nil;
    }

    @try {
        id<LDDescriptor> desc = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
        desc.queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
        desc.name = name;
        desc.vendorID = 0x31a4; // LMD
        desc.productID = 1;
        desc.serialNum = serial;
        desc.serialNumber = serial;
        desc.maxPixelsWide = width * scale;
        desc.maxPixelsHigh = height * scale;
        desc.sizeInMillimeters = CGSizeMake(width * 25.4 / 110, height * 25.4 / 110);
        desc.redPrimary = hdr ? CGPointMake(0.68, 0.32) : CGPointMake(0.64, 0.33);
        desc.greenPrimary = hdr ? CGPointMake(0.265, 0.69) : CGPointMake(0.30, 0.60);
        desc.bluePrimary = CGPointMake(0.15, 0.06);
        desc.whitePoint = CGPointMake(0.3127, 0.3290);

        // This is a best-effort HDR10 request, not proof of HDR support.
        // Confirm EDR through NSScreen before accepting the new display.
        id<LDMode> candidate = (id<LDMode>)[NSClassFromString(@"CGVirtualDisplayMode") alloc];
        id<LDMode> mode = hdr ? [candidate initWithWidth:width height:height refreshRate:refresh
                                       transferFunction:kIODynamicRangeHDR10]
                              : [candidate initWithWidth:width height:height refreshRate:refresh];
        id<LDSettings> settings = [NSClassFromString(@"CGVirtualDisplaySettings") new];
        if (!mode || !settings || !desc) {
            failure(error, @"Не удалось подготовить режим виртуального экрана.");
            return nil;
        }
        settings.hiDPI = retina ? 1 : 0;
        settings.modes = @[mode];
        _registration = [(id<LDPanel>)[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:desc];
        if (!_registration || ![_registration applySettings:settings] || !_registration.displayID) {
            failure(error, @"macOS отклонила режим. Уменьшите разрешение или частоту.");
            return nil;
        }
        _displayID = _registration.displayID;
    } @catch (NSException *exception) {
        failure(error, [NSString stringWithFormat:@"Не удалось создать виртуальный экран (%@).", exception.name]);
        return nil;
    }
    return self;
}
@end
