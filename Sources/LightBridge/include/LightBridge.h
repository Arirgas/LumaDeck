#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN
// Missing keys mean the service did not confirm support for that feature.
NSDictionary<NSString *, NSNumber *> *LLPresetChoices(CGDirectDisplayID display);
NSDictionary<NSString *, NSNumber *> *LLPanelValues(CGDirectDisplayID display);
NSDictionary<NSString *, NSNumber *> *LLSystemValues(CGDirectDisplayID display);
BOOL LLSetLinear(CGDirectDisplayID display, float value);
BOOL LLSetAmbient(CGDirectDisplayID display, BOOL enabled);
BOOL LLSetTrueTone(BOOL enabled);
BOOL LLSetNightShift(BOOL enabled);
BOOL LLSetNightStrength(float strength);
NSString * _Nullable LLProfileSlot(CGDirectDisplayID display);
NSString * _Nullable LLCurrentICC(CGDirectDisplayID display, NSString *slot);
BOOL LLSetICCProfile(CGDirectDisplayID display, NSString *slot, NSURL * _Nullable profile);
NSNumber * _Nullable LLAmbientLux(void);
NSNumber * _Nullable LLExternalHDR(CGDirectDisplayID display);
NS_ASSUME_NONNULL_END
