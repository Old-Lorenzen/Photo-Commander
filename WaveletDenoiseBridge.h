#import <Foundation/Foundation.h>
#import <CoreImage/CoreImage.h>

NS_ASSUME_NONNULL_BEGIN
@interface WaveletDenoiseBridge : NSObject
+ (CIImage *)denoiseImage:(CIImage *)image lumaStrength:(double)luma chromaStrength:(double)chroma detailPreservation:(double)detail;
@end
NS_ASSUME_NONNULL_END
