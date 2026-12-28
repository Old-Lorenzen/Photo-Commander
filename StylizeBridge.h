#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN
@interface StylizeBridge : NSObject
+ (nullable CGImageRef)applyStylizeToCGImage:(CGImageRef)src
                                        mode:(NSInteger)mode
                                      param1:(double)p1
                                      param2:(double)p2
                                      param3:(double)p3 CF_RETURNS_RETAINED;
@end
NS_ASSUME_NONNULL_END
