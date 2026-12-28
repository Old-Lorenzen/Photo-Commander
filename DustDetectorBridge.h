#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface DetectedDustSpot : NSObject
@property (nonatomic, assign) double targetX;
@property (nonatomic, assign) double targetY;
@property (nonatomic, assign) double sourceX;
@property (nonatomic, assign) double sourceY;
@property (nonatomic, assign) double radius;
@end

@interface DustDetectorBridge : NSObject
+ (NSArray<DetectedDustSpot *> *)detectSensorDustInImage:(NSImage * _Nonnull)image sensitivity:(double)sensitivity;
@end

NS_ASSUME_NONNULL_END

@interface DustDetectorBridge (CleanUpInpaint)
+ (nullable CGImageRef)inpaintCGImage:(CGImageRef _Nonnull)cgImg maskCGImage:(CGImageRef _Nonnull)maskCG radius:(double)radius CF_RETURNS_RETAINED;
@end
