#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN
@interface PanoramaBridge : NSObject
+ (nullable CGImageRef)stitchCGImages:(NSArray *)cgImages
                       projectionMode:(NSInteger)mode
                        levelExposure:(BOOL)levelExposure
                             autoCrop:(BOOL)autoCrop
                             progress:(nullable void (^)(double progress, NSString *stage))progressHandler CF_RETURNS_RETAINED;
@end
NS_ASSUME_NONNULL_END
