#import "HDRMergeBridge.h"
#include <opencv2/opencv.hpp>
#include <opencv2/photo.hpp>

@implementation HDRMergeBridge
+ (nullable NSImage *)mergeHDRFromPaths:(NSArray<NSString *> *)paths
                             alignShots:(BOOL)alignShots
                        contrastWeight:(float)contrastWeight
                      saturationWeight:(float)saturationWeight
                        exposureWeight:(float)exposureWeight {
    if (paths.count < 2) return nil;
    std::vector<cv::Mat> images;
    cv::Size targetSize(0, 0);
    for (NSString *p in paths) {
        cv::Mat img = cv::imread([p UTF8String], cv::IMREAD_COLOR);
        if (img.empty()) continue;
        if (targetSize.width == 0) targetSize = img.size();
        else if (img.size() != targetSize) cv::resize(img, img, targetSize, 0, 0, cv::INTER_LINEAR);
        images.push_back(img);
    }
    if (images.size() < 2) return nil;
    if (alignShots) {
        cv::Ptr<cv::AlignMTB> aligner = cv::createAlignMTB(6, 4, false);
        aligner->process(images, images);
    }
    cv::Mat fusion;
    cv::Ptr<cv::MergeMertens> merge = cv::createMergeMertens(contrastWeight, saturationWeight, exposureWeight);
    merge->process(images, fusion);

    cv::Mat ldr8, rgba;
    fusion.convertTo(ldr8, CV_8UC3, 255.0);
    cv::cvtColor(ldr8, rgba, cv::COLOR_BGR2RGBA);

    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:rgba.cols pixelsHigh:rgba.rows bitsPerSample:8 samplesPerPixel:4
        hasAlpha:YES isPlanar:false colorSpaceName:NSDeviceRGBColorSpace
        bytesPerRow:rgba.cols * 4 bitsPerPixel:32];
    memcpy([rep bitmapData], rgba.data, rgba.cols * rgba.rows * 4);
    NSImage *out = [[NSImage alloc] initWithSize:NSMakeSize(rgba.cols, rgba.rows)];
    [out addRepresentation:rep];
    return out;
}
@end
