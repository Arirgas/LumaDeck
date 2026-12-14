#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Holds the display registration for exactly the lifetime of the instance.
@interface LDVirtualPanel : NSObject
@property(class, nonatomic, readonly) BOOL isSupported;
@property(class, nonatomic, readonly) BOOL canRequestHDR;
@property(nonatomic, readonly) CGDirectDisplayID displayID;
- (instancetype)init NS_UNAVAILABLE;
- (nullable instancetype)initWithName:(NSString *)name
                                width:(uint32_t)width
                               height:(uint32_t)height
                              refresh:(double)refresh
                               retina:(BOOL)retina
                                  hdr:(BOOL)hdr
                               serial:(uint32_t)serial
                      additionalModes:(NSArray<NSArray<NSNumber *> *> *)additionalModes
                             diagonal:(double)diagonal
                              english:(BOOL)english
                                error:(NSError **)error;
@end
NS_ASSUME_NONNULL_END
