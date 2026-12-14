#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN
BOOL LDCanRotate(CGDirectDisplayID screen);
BOOL LDRotate(CGDirectDisplayID screen, int degrees);
BOOL LDCanEnable(void);
CGError LDEnable(CGDisplayConfigRef transaction, CGDirectDisplayID screen, BOOL enabled);
NSDictionary<NSNumber *,NSString *> *LDPresets(CGDirectDisplayID screen);
NSString * _Nullable LDActivePreset(CGDirectDisplayID screen);
BOOL LDSetPreset(CGDirectDisplayID screen, int index);
int LDHDRState(CGDirectDisplayID screen);
BOOL LDSetHDR(CGDirectDisplayID screen, BOOL active);
NSString * _Nullable LDCustomICC(CGDirectDisplayID screen);
NSString * _Nullable LDICCName(NSURL *url);
BOOL LDSetICC(CGDirectDisplayID screen, NSURL * _Nullable url);
NS_ASSUME_NONNULL_END
