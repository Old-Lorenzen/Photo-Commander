#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN
@interface OpenCVWrapper : NSObject
+ (nullable NSImage *)stitchNSImages:(NSArray<NSImage *> *)images
                            progress:(void (^)(double progress, NSString *stage))progressHandler;
@end
NS_ASSUME_NONNULL_END
