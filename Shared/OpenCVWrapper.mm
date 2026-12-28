#import <opencv2/opencv.hpp>
#import <opencv2/stitching.hpp>
#import <opencv2/features2d.hpp>
#import <opencv2/stitching/detail/seam_finders.hpp>
#import <opencv2/stitching/detail/exposure_compensate.hpp>
#import <opencv2/stitching/detail/blenders.hpp>
#import <opencv2/stitching/detail/motion_estimators.hpp>
#import "OpenCVWrapper.h"

@implementation OpenCVWrapper

+ (NSImage *)stitchNSImages:(NSArray<NSImage *> *)images
                            progress:(void (^)(double progress, NSString *stage))progressHandler {
    void (^report)(double, NSString *) = ^(double pct, NSString *text) {
        if (progressHandler) {
            dispatch_async(dispatch_get_main_queue(), ^{
                progressHandler(pct, text);
            });
        }
    };

    report(0.05, @"Preparing full-resolution buffers...");
    std::vector<cv::Mat> matImages;
    NSUInteger count = images.count;

    for (NSUInteger i = 0; i < count; i++) {
        NSImage *nsImg = images[i];
        CGImageRef cgRef = [nsImg CGImageForProposedRect:NULL context:nil hints:nil];
        if (!cgRef) continue;
        
        int width = (int)CGImageGetWidth(cgRef);
        int height = (int)CGImageGetHeight(cgRef);
        cv::Mat mat(height, width, CV_8UC4);
        CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
        // Use NoneSkipLast to avoid premultiplied alpha darkening along image borders
        CGContextRef context = CGBitmapContextCreate(
            mat.data, width, height, 8, mat.step[0], colorSpace,
            kCGImageAlphaNoneSkipLast | kCGBitmapByteOrderDefault
        );
        CGContextDrawImage(context, CGRectMake(0, 0, width, height), cgRef);
        CGContextRelease(context);
        CGColorSpaceRelease(colorSpace);
        cv::cvtColor(mat, mat, cv::COLOR_RGBA2BGR);
        matImages.push_back(mat);

        double loadPct = 0.05 + (0.20 * ((double)(i + 1) / (double)count));
        report(loadPct, [NSString stringWithFormat:@"Decoded image %lu of %lu (%dx%d)...", (unsigned long)(i + 1), (unsigned long)count, width, height]);
    }
    if (matImages.size() < 2) return nil;

    report(0.30, @"Detecting SIFT features & matching geometry...");
    cv::Ptr<cv::Stitcher> stitcher = cv::Stitcher::create(cv::Stitcher::PANORAMA);
    stitcher->setFeaturesFinder(cv::SIFT::create(3000));
    stitcher->setBundleAdjuster(cv::makePtr<cv::detail::BundleAdjusterRay>());
    stitcher->setWaveCorrection(true);
    stitcher->setWaveCorrectKind(cv::detail::WAVE_CORRECT_HORIZ);
    stitcher->setCompositingResol(cv::Stitcher::ORIG_RESOL);
    stitcher->setSeamEstimationResol(0.8);
    stitcher->setRegistrationResol(1.2);
    
    // GraphCut seam finder + NoExposureCompensator prevents dark vertical seam bands
    stitcher->setSeamFinder(cv::makePtr<cv::detail::GraphCutSeamFinder>(
        cv::detail::GraphCutSeamFinderBase::COST_COLOR_GRAD
    ));
    stitcher->setExposureCompensator(cv::makePtr<cv::detail::NoExposureCompensator>());
    
    // Wide 6-band multi-band blend creates an invisible transition across the join
    stitcher->setBlender(cv::makePtr<cv::detail::MultiBandBlender>(false, 6));

    if (stitcher->estimateTransform(matImages) != cv::Stitcher::OK) {
        return nil;
    }

    report(0.65, @"Warping & blending panorama at full resolution...");
    cv::Mat pano;
    if (stitcher->composePanorama(pano) != cv::Stitcher::OK) {
        return nil;
    }

    report(0.92, @"Encoding full-resolution panorama...");
    cv::cvtColor(pano, pano, cv::COLOR_BGR2RGBA);
    NSData *data = [NSData dataWithBytes:pano.data length:pano.total() * pano.elemSize()];
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGImageRef finalCGImage = CGImageCreate(
        pano.cols, pano.rows, 8, 32, pano.step[0], colorSpace,
        kCGImageAlphaNoneSkipLast | kCGBitmapByteOrderDefault, provider, NULL, false, kCGRenderingIntentDefault
    );
    NSImage *result = [[NSImage alloc] initWithCGImage:finalCGImage size:NSMakeSize(pano.cols, pano.rows)];
    CGImageRelease(finalCGImage);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(colorSpace);

    report(1.0, @"Complete!");
    return result;
}
@end
