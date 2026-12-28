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

    double maxDim = 2048.0;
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

    cv::Mat rgbaF;
    rgba.convertTo(rgbaF, CV_32FC4, 1.0 / 255.0);
    std::vector<cv::Mat> ch(4);
    cv::split(rgbaF, ch);

    cv::Mat kSmall  = cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(9, 9));
    cv::Mat kMed    = cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(19, 19));
    cv::Mat kLarge  = cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(33, 33));
    cv::Mat kXLarge = cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(49, 49));

    cv::Mat combined = cv::Mat::zeros(h, w, CV_32F);
    for (int c = 0; c < 3; c++) {
        cv::Mat bhS, bhM, bhL, bhXL, chMax;
        cv::morphologyEx(ch[c], bhS, cv::MORPH_BLACKHAT, kSmall);
        cv::morphologyEx(ch[c], bhM, cv::MORPH_BLACKHAT, kMed);
        cv::morphologyEx(ch[c], bhL, cv::MORPH_BLACKHAT, kLarge);
        cv::morphologyEx(ch[c], bhXL, cv::MORPH_BLACKHAT, kXLarge);
        cv::max(bhS, bhM * 0.96f, chMax);
        cv::max(chMax, bhL * 0.92f, chMax);
        cv::max(chMax, bhXL * 0.88f, chMax);
        cv::max(combined, chMax, combined);
    }

    cv::Mat grayF = 0.299f * ch[0] + 0.587f * ch[1] + 0.114f * ch[2];

    cv::Mat dogSmall, dogLarge, dogResp;
    cv::GaussianBlur(grayF, dogSmall, cv::Size(0, 0), 2.5);
    cv::GaussianBlur(grayF, dogLarge, cv::Size(0, 0), 20.0);
    cv::max(dogLarge - dogSmall, 0.0f, dogResp);
    cv::max(combined, dogResp * 1.15f, combined);
    cv::Mat gx, gy, gradMag, sharpEdges, edgeMask;
    cv::Sobel(grayF, gx, CV_32F, 1, 0, 3);
    cv::Sobel(grayF, gy, CV_32F, 0, 1, 3);
    cv::magnitude(gx, gy, gradMag);
    cv::threshold(gradMag, sharpEdges, 0.095, 255.0, cv::THRESH_BINARY);
    sharpEdges.convertTo(sharpEdges, CV_8U);
    cv::dilate(sharpEdges, edgeMask, cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(7, 7)));

    cv::Mat mean41, sqMean41, var41, std41;
    cv::blur(grayF, mean41, cv::Size(41, 41));
    cv::blur(grayF.mul(grayF), sqMean41, cv::Size(41, 41));
    cv::max(sqMean41 - mean41.mul(mean41), 0.0f, var41);
    cv::sqrt(var41, std41);

    cv::Mat zScore = combined / (std41 + 0.0032f);

    double sens = std::max(0.05, std::min(1.0, sensitivity));
    double zThresh = 2.65 - (sens * 1.55);

    cv::Mat spotMaskF, spotMask, notEdge;
    cv::threshold(zScore, spotMaskF, zThresh, 255.0, cv::THRESH_BINARY);
    spotMaskF.convertTo(spotMask, CV_8U);
    cv::bitwise_not(edgeMask, notEdge);
    cv::bitwise_and(spotMask, notEdge, spotMask);

    cv::Mat labels, stats, centroids;
    int nLabels = cv::connectedComponentsWithStats(spotMask, labels, stats, centroids, 8, CV_32S);

    double minArea = 6.0;
    double maxArea = (w * h) * 0.0015;

    struct Candidate { double score, tx, ty, sx, sy, rad; };
    std::vector<Candidate> cands;

    for (int i = 1; i < nLabels; i++) {
        int area = stats.at<int>(i, cv::CC_STAT_AREA);
        if (area < minArea || area > maxArea) continue;

        int bw = stats.at<int>(i, cv::CC_STAT_WIDTH);
        int bh = stats.at<int>(i, cv::CC_STAT_HEIGHT);
        double aspect = (double)std::max(bw, bh) / std::max(1, std::min(bw, bh));
        if (aspect > 1.85) continue;

        double fillRatio = (double)area / std::max(1.0, (double)(bw * bh));
        if (fillRatio < 0.44) continue;

        double cxPx = centroids.at<double>(i, 0);
        double cyPx = centroids.at<double>(i, 1);
        int ix = std::min(w - 1, std::max(0, (int)std::round(cxPx)));
        int iy = std::min(h - 1, std::max(0, (int)std::round(cyPx)));

        if (std41.at<float>(iy, ix) > 0.065f) continue;

        double radPx = std::max(5.5, std::sqrt((double)area / M_PI) * 1.95);
        float peak = zScore.at<float>(iy, ix);

        float targetBg = mean41.at<float>(iy, ix);
        double bestSx = cxPx, bestSy = cyPx, bestDiff = 1e9;
        double offset = std::max(14.0, radPx * 2.8);
        for (int a = 0; a < 12; a++) {
            double ang = (2.0 * M_PI * a) / 12.0;
            int candX = (int)std::round(cxPx + std::cos(ang) * offset);
            int candY = (int)std::round(cyPx + std::sin(ang) * offset);
            if (candX < 8 || candX >= w - 8 || candY < 8 || candY >= h - 8) continue;
            if (edgeMask.at<uint8_t>(candY, candX) > 0) continue;
            if (spotMask.at<uint8_t>(candY, candX) > 0) continue;
            float diff = std::fabs(mean41.at<float>(candY, candX) - targetBg) + std41.at<float>(candY, candX) * 0.5f;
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
                         std::max(0.005, std::min(0.032, radPx / (double)std::max(w, h)))});
    }

    std::sort(cands.begin(), cands.end(), [](const Candidate &a, const Candidate &b) { return a.score > b.score; });

    for (const auto &c : cands) {
        DetectedDustSpot *spot = [[DetectedDustSpot alloc] init];
        spot.targetX = c.tx; spot.targetY = c.ty;
        spot.sourceX = c.sx; spot.sourceY = c.sy;
        spot.radius = c.rad;
        [results addObject:spot];
        if (results.count >= 80) break;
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

    cv::Mat rgba(h, w, CV_8UC4);
    CGColorSpaceRef rgbCS = CGColorSpaceCreateDeviceRGB();
    CGContextRef iCtx = CGBitmapContextCreate(rgba.data, w, h, 8, rgba.step, rgbCS, kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGContextDrawImage(iCtx, CGRectMake(0, 0, w, h), cgImg);
    CGContextRelease(iCtx);

    int pad = std::max(28, (int)std::round(radius * 3.0));
    int x0 = std::max(0, nzRect.x - pad);
    int y0 = std::max(0, nzRect.y - pad);
    int x1 = std::min(w, nzRect.x + nzRect.width + pad);
    int y1 = std::min(h, nzRect.y + nzRect.height + pad);
    cv::Rect roi(x0, y0, x1 - x0, y1 - y0);

    cv::Mat bgrROI, healedROI;
    cv::cvtColor(rgba(roi), bgrROI, cv::COLOR_RGBA2BGR);
    double inpaintRad = std::max(4.0, std::min(28.0, radius * 0.75));
    cv::inpaint(bgrROI, mask(roi), healedROI, inpaintRad, cv::INPAINT_TELEA);
    cv::cvtColor(healedROI, rgba(roi), cv::COLOR_BGR2RGBA);

    CGContextRef outCtx = CGBitmapContextCreate(rgba.data, w, h, 8, rgba.step, rgbCS, kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGImageRef outCG = CGBitmapContextCreateImage(outCtx);
    CGContextRelease(outCtx);
    CGColorSpaceRelease(rgbCS);
    return outCG;
}
@end
