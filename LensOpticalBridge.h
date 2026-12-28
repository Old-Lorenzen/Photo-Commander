#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <CoreImage/CoreImage.h>

NS_ASSUME_NONNULL_BEGIN
@interface LensOpticalBridge : NSObject
+ (CIImage *)applyCorrectionTo:(CIImage *)input
                     distModel:(NSString *)distModel
                             a:(double)a b:(double)b c:(double)c
                            k1:(double)k1 k2:(double)k2
                  manualDistort:(double)manualDistort
                            kr:(double)kr kb:(double)kb
                         caRed:(double)caRed caBlue:(double)caBlue
                         vigK1:(double)vigK1 vigK2:(double)vigK2 vigK3:(double)vigK3
                     autoScale:(BOOL)autoScale scale:(double)scale;
@end
NS_ASSUME_NONNULL_END
