#import "DustDetectorBridge.h"
#import <opencv2/core.hpp>
#import <opencv2/imgproc.hpp>
#import <opencv2/photo.hpp>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <cmath>
#include <vector>
#include <algorithm>

@implementation DetectedDustSpot
@end

@implementation DustDetectorBridge

+ (NSArray<DetectedDustSpot *> *)detectSensorDustInImage:(NSImage *)image sensitivity:(double)sensitivity {
    NSMutableArray<DetectedDustSpot *> *results = [NSMutableArray array];
    if (!image) return results;

    CGImageRef cgImg = [image CGImageForProposedRect:NULL context:nil hints:nil];
    if (!cgImg) return results;
    int origW = (int)CGImageGetWidth(cgImg);
    int origH = (int)CGImageGetHeight(cgImg);
    if (origW < 64 || origH < 64) return results;

    // 1024px max dimension is 2.5x faster than 1600px while preserving sub-pixel normalized centroids
    double maxDim = 1024.0;
    double scale = std::min(1.0, maxDim / std::max(origW, origH));
    int w = std::max(64, (int)std::round(origW * scale));
    int h = std::max(64, (int)std::round(origH * scale));

    cv::Mat rgba(h, w, CV_8UC4);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(rgba.data, w, h, 8, rgba.step, cs, kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationMedium);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), cgImg);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);

    // Fast 8-bit grayscale & SIMD morphology
    cv::Mat gray;
    cv::cvtColor(rgba, gray, cv::COLOR_RGBA2GRAY);

    cv::Mat kSmall = cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(5, 5));
    cv::Mat kMed   = cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(13, 13));
    cv::Mat bhSmall, bhMed, combined;
    cv::morphologyEx(gray, bhSmall, cv::MORPH_BLACKHAT, kSmall);
    cv::morphologyEx(gray, bhMed,   cv::MORPH_BLACKHAT, kMed);
    cv::addWeighted(bhMed, 0.85, bhSmall, 0.0, 0.0, bhMed);
    cv::max(bhSmall, bhMed, combined);

    // Fast 8-bit Sobel edge exclusion
    cv::Mat gx, gy, absGx, absGy, gradApprox, sharpEdges, edgeMask;
    cv::Sobel(gray, gx, CV_16S, 1, 0, 3);
    cv::Sobel(gray, gy, CV_16S, 0, 1, 3);
    cv::convertScaleAbs(gx, absGx);
    cv::convertScaleAbs(gy, absGy);
    cv::addWeighted(absGx, 0.5, absGy, 0.5, 0.0, gradApprox);
    cv::threshold(gradApprox, sharpEdges, 22, 255, cv::THRESH_BINARY);
    cv::dilate(sharpEdges, edgeMask, cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(11, 11)));

    // Local background mean & std in float only where needed
    cv::Mat grayF, mean21, sqMean21, var21, std21;
    gray.convertTo(grayF, CV_32F, 1.0 / 255.0);
    cv::blur(grayF, mean21, cv::Size(21, 21));
    cv::blur(grayF.mul(grayF), sqMean21, cv::Size(21, 21));
    cv::max(sqMean21 - mean21.mul(mean21), 0.0f, var21);
    cv::sqrt(var21, std21);

    double sens = std::max(0.05, std::min(1.0, sensitivity));
    int thresh8 = std::max(1, (int)std::round((0.018 - (sens * 0.013)) * 255.0));

    cv::Mat spotMask, notEdge;
    cv::threshold(combined, spotMask, thresh8, 255, cv::THRESH_BINARY);
    cv::bitwise_not(edgeMask, notEdge);
    cv::bitwise_and(spotMask, notEdge, spotMask);

    cv::Mat labels, stats, centroids;
    int nLabels = cv::connectedComponentsWithStats(spotMask, labels, stats, centroids, 8, CV_32S);

    double minArea = 2.0;
    double maxArea = (w * h) * 0.00045;

    struct Candidate { double score, tx, ty, sx, sy, rad; };
    std::vector<Candidate> cands;

    for (int i = 1; i < nLabels; i++) {
        int area = stats.at<int>(i, cv::CC_STAT_AREA);
        if (area < minArea || area > maxArea) continue;

        int bw = stats.at<int>(i, cv::CC_STAT_WIDTH);
        int bh = stats.at<int>(i, cv::CC_STAT_HEIGHT);
        double aspect = (double)std::max(bw, bh) / std::max(1, std::min(bw, bh));
        if (aspect > 2.1) continue;

        double fillRatio = (double)area / std::max(1.0, (double)(bw * bh));
        if (fillRatio < 0.28) continue;

        double cxPx = centroids.at<double>(i, 0);
        double cyPx = centroids.at<double>(i, 1);
        int ix = std::min(w - 1, std::max(0, (int)std::round(cxPx)));
        int iy = std::min(h - 1, std::max(0, (int)std::round(cyPx)));

        if (std21.at<float>(iy, ix) > 0.09f) continue;

        double radPx = std::max(3.5, std::sqrt((double)area / M_PI) * 1.65);
        float peak = combined.at<uint8_t>(iy, ix) / 255.0f;

        float targetBg = mean21.at<float>(iy, ix);
        double bestSx = cxPx, bestSy = cyPx, bestDiff = 1e9;
        double offset = std::max(8.0, radPx * 2.8);
        for (int a = 0; a < 12; a++) {
            double ang = (2.0 * M_PI * a) / 12.0;
            int candX = (int)std::round(cxPx + std::cos(ang) * offset);
            int candY = (int)std::round(cyPx + std::sin(ang) * offset);
            if (candX < 6 || candX >= w - 6 || candY < 6 || candY >= h - 6) continue;
            if (edgeMask.at<uint8_t>(candY, candX) > 0) continue;
            if (spotMask.at<uint8_t>(candY, candX) > 0) continue;
            float diff = std::fabs(mean21.at<float>(candY, candX) - targetBg) + std21.at<float>(candY, candX) * 0.5f;
            if (diff < bestDiff) {
                bestDiff = diff;
                bestSx = candX;
                bestSy = candY;
            }
        }

        cands.push_back({(double)peak * std::sqrt((double)area),
                         cxPx / (double)w,
                         cyPx / (double)h,
                         bestSx / (double)w,
                         bestSy / (double)h,
                         std::max(0.005, std::min(0.022, radPx / (double)std::max(w, h)))});
    }

    std::sort(cands.begin(), cands.end(), [](const Candidate &a, const Candidate &b) { return a.score > b.score; });

    for (const auto &c : cands) {
        DetectedDustSpot *spot = [[DetectedDustSpot alloc] init];
        spot.targetX = c.tx; spot.targetY = c.ty;
        spot.sourceX = c.sx; spot.sourceY = c.sy;
        spot.radius = c.rad;
        [results addObject:spot];
        if (results.count >= 60) break;
    }
    return results;
}
@end

@implementation DustDetectorBridge (CleanUpInpaint)
+ (nullable CGImageRef)inpaintCGImage:(CGImageRef)cgImg maskCGImage:(CGImageRef)maskCGImage radius:(double)radius {
    if (!cgImg || !maskCGImage) return nil;
    int w = (int)CGImageGetWidth(cgImg);
    int h = (int)CGImageGetHeight(cgImg);
    if (w < 8 || h < 8) return nil;

    // 1. Read mask into 8-bit cv::Mat
    cv::Mat mask(h, w, CV_8UC1);
    CGColorSpaceRef grayCS = CGColorSpaceCreateDeviceGray();
    CGContextRef mCtx = CGBitmapContextCreate(mask.data, w, h, 8, mask.step, grayCS, kCGImageAlphaNone);
    CGContextDrawImage(mCtx, CGRectMake(0, 0, w, h), maskCGImage);
    CGContextRelease(mCtx);
    CGColorSpaceRelease(grayCS);

    int minX = w, minY = h, maxX = -1, maxY = -1;
    for (int y = 0; y < h; y++) {
        const uint8_t *row = mask.ptr<uint8_t>(y);
        for (int x = 0; x < w; x++) {
            if (row[x] > 0) {
                if (x < minX) minX = x;
                if (x > maxX) maxX = x;
                if (y < minY) minY = y;
                if (y > maxY) maxY = y;
            }
        }
    }
    if (maxX < minX || maxY < minY) {
        CGImageRetain(cgImg);
        return cgImg;
    }
    cv::Rect nzRect(minX, minY, maxX - minX + 1, maxY - minY + 1);

    // 2. Read RGBA image into cv::Mat
    cv::Mat rgba(h, w, CV_8UC4);
    CGColorSpaceRef rgbCS = CGColorSpaceCreateDeviceRGB();
    CGContextRef iCtx = CGBitmapContextCreate(rgba.data, w, h, 8, rgba.step, rgbCS, kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGContextDrawImage(iCtx, CGRectMake(0, 0, w, h), cgImg);
    CGContextRelease(iCtx);

    // 3. Fast native C++ OpenCV Telea inpaint strictly on padded bounding ROI (~2ms instead of spawning Python!)
    int pad = std::max(24, (int)std::round(radius * 2.5));
    int x0 = std::max(0, nzRect.x - pad);
    int y0 = std::max(0, nzRect.y - pad);
    int x1 = std::min(w, nzRect.x + nzRect.width + pad);
    int y1 = std::min(h, nzRect.y + nzRect.height + pad);
    cv::Rect roi(x0, y0, x1 - x0, y1 - y0);

    cv::Mat bgrROI, healedROI;
    cv::cvtColor(rgba(roi), bgrROI, cv::COLOR_RGBA2BGR);
    double inpaintRad = std::max(3.0, std::min(25.0, radius * 0.6));
    cv::inpaint(bgrROI, mask(roi), healedROI, inpaintRad, cv::INPAINT_TELEA);
    cv::cvtColor(healedROI, rgba(roi), cv::COLOR_BGR2RGBA);

    CGContextRef outCtx = CGBitmapContextCreate(rgba.data, w, h, 8, rgba.step, rgbCS, kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGImageRef outCG = CGBitmapContextCreateImage(outCtx);
    CGContextRelease(outCtx);
    CGColorSpaceRelease(rgbCS);
    return outCG;
}
@end
