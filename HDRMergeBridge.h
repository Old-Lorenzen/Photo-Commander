#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN
@interface HDRMergeBridge : NSObject
+ (nullable NSImage *)mergeHDRFromPaths:(NSArray<NSString *> *)paths
                             alignShots:(BOOL)alignShots
                        contrastWeight:(float)contrastWeight
                      saturationWeight:(float)saturationWeight
                        exposureWeight:(float)exposureWeight;
@end
NS_ASSUME_NONNULL_END
