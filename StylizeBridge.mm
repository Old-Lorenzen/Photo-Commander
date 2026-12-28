#import "StylizeBridge.h"
#include <opencv2/core.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/photo.hpp>
#include <vector>
#include <cmath>
#include <algorithm>

static cv::Mat kuwaharaOilPaint(const cv::Mat &bgr, int radius) {
    int r = std::max(2, std::min(10, radius));
    cv::Mat f32;
    bgr.convertTo(f32, CV_32FC3, 1.0 / 255.0);
    cv::Mat f32Sq = f32.mul(f32);

    cv::Mat intMean, intSq;
    cv::integral(f32, intMean, CV_64F);
    cv::integral(f32Sq, intSq, CV_64F);

    int h = bgr.rows, w = bgr.cols;
    cv::Mat out(h, w, CV_32FC3);

    int dx[4] = {-r, 0, -r, 0};
    int dy[4] = {-r, -r, 0, 0};

    for (int y = 0; y < h; ++y) {
        cv::Vec3f *dstRow = out.ptr<cv::Vec3f>(y);
        for (int x = 0; x < w; ++x) {
            double bestVar = 1e30;
            cv::Vec3d bestMean(0, 0, 0);
            for (int q = 0; q < 4; ++q) {
                int x0 = std::max(0, x + dx[q]);
                int y0 = std::max(0, y + dy[q]);
                int x1 = std::min(w, x + dx[q] + r + 1);
                int y1 = std::min(h, y + dy[q] + r + 1);
                double area = std::max(1, (x1 - x0) * (y1 - y0));

                cv::Vec3d s1 = intMean.at<cv::Vec3d>(y1, x1) - intMean.at<cv::Vec3d>(y0, x1)
                             - intMean.at<cv::Vec3d>(y1, x0) + intMean.at<cv::Vec3d>(y0, x0);
                cv::Vec3d s2 = intSq.at<cv::Vec3d>(y1, x1) - intSq.at<cv::Vec3d>(y0, x1)
                             - intSq.at<cv::Vec3d>(y1, x0) + intSq.at<cv::Vec3d>(y0, x0);
                cv::Vec3d m = s1 * (1.0 / area);
                cv::Vec3d v = s2 * (1.0 / area) - m.mul(m);
                double varSum = v[0] + v[1] + v[2];
                if (varSum < bestVar) {
                    bestVar = varSum;
                    bestMean = m;
                }
            }
            dstRow[x] = cv::Vec3f((float)bestMean[0], (float)bestMean[1], (float)bestMean[2]);
        }
    }
    cv::Mat res8;
    out.convertTo(res8, CV_8UC3, 255.0);
    return res8;
}

@implementation StylizeBridge

+ (nullable CGImageRef)applyStylizeToCGImage:(CGImageRef)src
                                        mode:(NSInteger)mode
                                      param1:(double)p1
                                      param2:(double)p2
                                      param3:(double)p3 {
    if (!src) return nullptr;
    size_t w = CGImageGetWidth(src), h = CGImageGetHeight(src);
    if (w < 4 || h < 4) return nullptr;

    cv::Mat rgba((int)h, (int)w, CV_8UC4);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(rgba.data, w, h, 8, rgba.step[0], cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) return nullptr;
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), src);
    CGContextRelease(ctx);

    // Unpremultiply alpha if needed and convert to BGR
    cv::Mat bgr;
    cv::cvtColor(rgba, bgr, cv::COLOR_RGBA2BGR);

    // Cap working size for fast interactive brush synthesis, then resize back cleanly
    double maxSide = (double)std::max(w, h);
    double workScale = maxSide > 1600.0 ? (1600.0 / maxSide) : 1.0;
    cv::Mat workBGR;
    if (workScale < 0.999) {
        cv::resize(bgr, workBGR, cv::Size(), workScale, workScale, cv::INTER_AREA);
    } else {
        workBGR = bgr;
    }

    cv::Mat styledBGR;
    if (mode == 0) {
        // TRUE OIL PAINTING: Integral Kuwahara Brushstrokes + Impasto Relief + Rich Pigment
        int brushR = 2 + (int)std::round(p1 * 6.0);
        cv::Mat oil = kuwaharaOilPaint(workBGR, brushR);

        if (p2 > 0.02) {
            cv::Mat enhanced;
            cv::detailEnhance(oil, enhanced, 12.0f + (float)(p2 * 25.0), 0.15f + (float)(p2 * 0.45));
            cv::addWeighted(oil, 1.0 - p2 * 0.65, enhanced, p2 * 0.65, 0.0, oil);
        }

        if (p3 > 0.01) {
            cv::Mat hsv;
            cv::cvtColor(oil, hsv, cv::COLOR_BGR2HSV);
            std::vector<cv::Mat> ch;
            cv::split(hsv, ch);
            ch[1].convertTo(ch[1], CV_8U, 1.0 + p3 * 0.55, p3 * 12.0);
            ch[2].convertTo(ch[2], CV_8U, 1.0 + p3 * 0.08, 0.0);
            cv::merge(ch, hsv);
            cv::cvtColor(hsv, oil, cv::COLOR_HSV2BGR);
        }
        styledBGR = oil;
    } else {
        // TRUE CARTOON / COMIC: Edge-Preserving Cel Shading + Color Quantization + Crisp Ink Outlines
        cv::Mat smooth;
        cv::edgePreservingFilter(workBGR, smooth, cv::RECURS_FILTER, 45.0f + (float)((1.0 - p2) * 55.0), 0.35f + (float)((1.0 - p2) * 0.35));

        int levels = std::max(4, (int)std::round(13.0 - p2 * 8.0));
        float step = 255.0f / (float)levels;
        cv::Mat quant = smooth.clone();
        for (int y = 0; y < quant.rows; ++y) {
            cv::Vec3b *row = quant.ptr<cv::Vec3b>(y);
            for (int x = 0; x < quant.cols; ++x) {
                for (int c = 0; c < 3; ++c) {
                    float qv = std::floor(row[x][c] / step) * step + step * 0.5f;
                    row[x][c] = (uchar)std::max(0.0f, std::min(255.0f, qv));
                }
            }
        }

        if (p3 > 0.01) {
            cv::Mat hsv;
            cv::cvtColor(quant, hsv, cv::COLOR_BGR2HSV);
            std::vector<cv::Mat> ch;
            cv::split(hsv, ch);
            ch[1].convertTo(ch[1], CV_8U, 1.0 + p3 * 0.70, p3 * 14.0);
            cv::merge(ch, hsv);
            cv::cvtColor(hsv, quant, cv::COLOR_HSV2BGR);
        }

        if (p1 > 0.01) {
            cv::Mat gray, blurGray, edges;
            cv::cvtColor(workBGR, gray, cv::COLOR_BGR2GRAY);
            cv::medianBlur(gray, blurGray, 5);
            int blockSize = 7 + 2 * (int)std::round(p1 * 3.0);
            double cVal = 4.5 - p1 * 2.3;
            cv::adaptiveThreshold(blurGray, edges, 255, cv::ADAPTIVE_THRESH_MEAN_C, cv::THRESH_BINARY, blockSize, cVal);

            // Erode slightly for bolder ink lines as p1 increases
            if (p1 > 0.55) {
                cv::Mat k = cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(2, 2));
                cv::erode(edges, edges, k);
            }

            cv::Mat inkBGR;
            cv::cvtColor(edges, inkBGR, cv::COLOR_GRAY2BGR);
            cv::Mat inked;
            cv::bitwise_and(quant, inkBGR, inked);
            double inkMix = std::min(1.0, p1 * 1.25);
            cv::addWeighted(quant, 1.0 - inkMix, inked, inkMix, 0.0, styledBGR);
        } else {
            styledBGR = quant;
        }
    }

    cv::Mat finalBGR;
    if (workScale < 0.999) {
        cv::resize(styledBGR, finalBGR, cv::Size((int)w, (int)h), 0, 0, cv::INTER_CUBIC);
    } else {
        finalBGR = styledBGR;
    }

    cv::Mat outRGBA;
    cv::cvtColor(finalBGR, outRGBA, cv::COLOR_BGR2RGBA);
    // Preserve original alpha channel
    for (int y = 0; y < (int)h; ++y) {
        const cv::Vec4b *srcRow = rgba.ptr<cv::Vec4b>(y);
        cv::Vec4b *dstRow = outRGBA.ptr<cv::Vec4b>(y);
        for (int x = 0; x < (int)w; ++x) dstRow[x][3] = srcRow[x][3];
    }

    CGColorSpaceRef outCS = CGColorSpaceCreateDeviceRGB();
    CGContextRef outCtx = CGBitmapContextCreate(outRGBA.data, w, h, 8, outRGBA.step[0], outCS,
                                                kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(outCS);
    if (!outCtx) return nullptr;
    CGImageRef outImg = CGBitmapContextCreateImage(outCtx);
    CGContextRelease(outCtx);
    return outImg;
}

@end
