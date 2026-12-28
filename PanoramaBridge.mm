#import "PanoramaBridge.h"
#import <Vision/Vision.h>
#import <CoreImage/CoreImage.h>
#import <CoreImage/CIFilterBuiltins.h>
#import <AppKit/AppKit.h>
#include <vector>
#include <cmath>

@implementation PanoramaBridge

+ (nullable CGImageRef)stitchCGImages:(NSArray *)cgImages
                       projectionMode:(NSInteger)mode
                        levelExposure:(BOOL)levelExposure
                             autoCrop:(BOOL)autoCrop
                             progress:(nullable void (^)(double progress, NSString *stage))progressHandler {
    void (^report)(double, NSString *) = ^(double pct, NSString *msg) { if (progressHandler) progressHandler(pct, msg); };
    NSUInteger count = cgImages.count;
    if (count < 2) return nil;

    report(0.48, @"Aligning frames with Apple Vision...");
    CIContext *ctx = [CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer: @NO}];
    NSMutableArray<CIImage *> *frames = [NSMutableArray arrayWithCapacity:count];
    for (id obj in cgImages) {
        CGImageRef cg = (__bridge CGImageRef)obj;
        if (cg && CGImageGetWidth(cg) >= 32 && CGImageGetHeight(cg) >= 32) {
            [frames addObject:[CIImage imageWithCGImage:cg]];
        }
    }
    if (frames.count < 2) return nil;

    if (levelExposure) {
        report(0.56, @"Equalizing exposure across frames...");
        std::vector<double> lumas(frames.count, 0.5);
        CGColorSpaceRef rgbCS = CGColorSpaceCreateDeviceRGB();
        for (NSUInteger i = 0; i < frames.count; i++) {
            CIImage *im = frames[i];
            CIFilter *avg = [CIFilter filterWithName:@"CIAreaAverage"];
            [avg setValue:im forKey:kCIInputImageKey];
            [avg setValue:[CIVector vectorWithCGRect:im.extent] forKey:kCIInputExtentKey];
            CIImage *out = avg.outputImage;
            if (out) {
                uint8_t px[4] = {128, 128, 128, 255};
                [ctx render:out toBitmap:px rowBytes:4 bounds:CGRectMake(0, 0, 1, 1) format:kCIFormatRGBA8 colorSpace:rgbCS];
                lumas[i] = (0.2126 * px[0] + 0.7152 * px[1] + 0.0722 * px[2]) / 255.0;
            }
        }
        if (rgbCS) CGColorSpaceRelease(rgbCS);
        double targetLuma = lumas[frames.count / 2];
        for (NSUInteger i = 0; i < frames.count; i++) {
            double ratio = std::max(0.65, std::min(1.55, targetLuma / std::max(0.05, lumas[i])));
            double ev = std::log2(ratio);
            if (std::fabs(ev) > 0.02) {
                CIFilter *exp = [CIFilter filterWithName:@"CIExposureAdjust"];
                [exp setValue:frames[i] forKey:kCIInputImageKey];
                [exp setValue:@(ev) forKey:kCIInputEVKey];
                if (exp.outputImage) frames[i] = exp.outputImage;
            }
        }
    }

    std::vector<CGAffineTransform> transforms(frames.count, CGAffineTransformIdentity);
    for (NSUInteger i = 1; i < frames.count; i++) {
        report(0.60 + 0.18 * ((double)i / (double)frames.count), [NSString stringWithFormat:@"Registering frame %lu of %lu...", (unsigned long)(i + 1), (unsigned long)frames.count]);
        CIImage *prev = frames[i - 1];
        CIImage *curr = frames[i];
        VNTranslationalImageRegistrationRequest *req = [[VNTranslationalImageRegistrationRequest alloc] initWithTargetedCIImage:curr options:@{}];
        VNImageRequestHandler *handler = [[VNImageRequestHandler alloc] initWithCIImage:prev options:@{}];
        NSError *err = nil;
        if ([handler performRequests:@[req] error:&err] && req.results.firstObject) {
            VNImageTranslationAlignmentObservation *obs = (VNImageTranslationAlignmentObservation *)req.results.firstObject;
            transforms[i] = CGAffineTransformConcat(obs.alignmentTransform, transforms[i - 1]);
        } else {
            transforms[i] = CGAffineTransformTranslate(transforms[i - 1], prev.extent.size.width * 0.65, 0);
        }
    }

    report(0.82, @"Feather-blending seams...");
    CIImage *composite = nil;
    CGRect totalRect = CGRectNull;
    for (NSUInteger i = 0; i < frames.count; i++) {
        CIImage *warped = [frames[i] imageByApplyingTransform:transforms[i]];
        CGRect ext = warped.extent;
        totalRect = CGRectIsNull(totalRect) ? ext : CGRectUnion(totalRect, ext);
        if (!composite) {
            composite = warped;
        } else {
            CGFloat featherW = std::max<CGFloat>(24.0, ext.size.width * 0.14);
            CIFilter *gradL = [CIFilter filterWithName:@"CILinearGradient"];
            [gradL setValue:[CIVector vectorWithX:ext.origin.x Y:0] forKey:@"inputPoint0"];
            [gradL setValue:[CIColor colorWithRed:0 green:0 blue:0 alpha:1] forKey:@"inputColor0"];
            [gradL setValue:[CIVector vectorWithX:ext.origin.x + featherW Y:0] forKey:@"inputPoint1"];
            [gradL setValue:[CIColor colorWithRed:1 green:1 blue:1 alpha:1] forKey:@"inputColor1"];
            CIImage *mask = [gradL.outputImage imageByCroppingToRect:ext];

            CIFilter *blend = [CIFilter filterWithName:@"CIBlendWithMask"];
            [blend setValue:warped forKey:kCIInputImageKey];
            [blend setValue:composite forKey:kCIInputBackgroundImageKey];
            [blend setValue:mask forKey:kCIInputMaskImageKey];
            if (blend.outputImage) composite = blend.outputImage;
        }
    }

    if (!composite || CGRectIsNull(totalRect)) return nil;
    CGRect finalRect = CGRectIntegral(totalRect);
    if (autoCrop && frames.count >= 2) {
        report(0.90, @"Auto-cropping borders...");
        CGFloat trimY = finalRect.size.height * 0.04;
        if (finalRect.size.height > trimY * 3.0) {
            finalRect = CGRectInset(finalRect, 0, trimY);
        }
    }

    report(0.96, @"Encoding panorama...");
    CGColorSpaceRef p3 = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    CGImageRef outCG = [ctx createCGImage:composite fromRect:finalRect format:kCIFormatRGBA8 colorSpace:p3];
    if (p3) CGColorSpaceRelease(p3);
    return outCG;
}

@end
