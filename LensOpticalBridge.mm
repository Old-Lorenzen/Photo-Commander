#import "LensOpticalBridge.h"
#import <opencv2/opencv.hpp>
#import <cmath>
#import <algorithm>

@implementation LensOpticalBridge

static inline double evalDistortR(double ru, NSString *model, double a, double b, double c, double k1, double k2, double manual) {
    double r2 = ru * ru;
    double rd = ru;
    if ([model isEqualToString:@"ptlens"]) {
        rd = ru * (a * ru * r2 + b * r2 + c * ru + (1.0 - a - b - c));
    } else if ([model isEqualToString:@"poly3"]) {
        rd = ru * (1.0 - k1 + k1 * r2);
    } else if ([model isEqualToString:@"poly5"]) {
        rd = ru * (1.0 + k1 * r2 + k2 * r2 * r2);
    }
    if (std::abs(manual) > 1e-5) {
        double mk1 = -manual * 0.45;
        rd *= (1.0 - mk1 + mk1 * r2);
    }
    return rd;
}

+ (CIImage *)applyCorrectionTo:(CIImage *)input
                     distModel:(NSString *)distModel
                             a:(double)a b:(double)b c:(double)c
                            k1:(double)k1 k2:(double)k2
                  manualDistort:(double)manualDistort
                            kr:(double)kr kb:(double)kb
                         caRed:(double)caRed caBlue:(double)caBlue
                         vigK1:(double)vigK1 vigK2:(double)vigK2 vigK3:(double)vigK3
                     autoScale:(BOOL)autoScale scale:(double)scale {
    CGRect ext = input.extent;
    int w = (int)std::round(ext.size.width);
    int h = (int)std::round(ext.size.height);
    if (w < 8 || h < 8) return input;

    static CIContext *ctx = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ ctx = [CIContext contextWithOptions:nil]; });

    CGColorSpaceRef cs = input.colorSpace ?: CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    cv::Mat rgba(h, w, CV_8UC4);
    [ctx render:input toBitmap:rgba.data rowBytes:rgba.step bounds:ext format:kCIFormatRGBA8 colorSpace:cs];

    double halfShort = 0.5 * std::min(w, h);
    double halfDiag = 0.5 * std::hypot((double)w, (double)h);
    double cx = 0.5 * (w - 1), cy = 0.5 * (h - 1);

    double userScale = (scale > 0.1) ? scale : 1.0;
    if (autoScale) {
        double edgeX = cx / halfShort, edgeY = cy / halfShort;
        double cornerR = std::hypot(edgeX, edgeY);
        double rdCorner = evalDistortR(cornerR, distModel, a, b, c, k1, k2, manualDistort);
        double rdEdgeX = evalDistortR(edgeX, distModel, a, b, c, k1, k2, manualDistort);
        double s1 = (rdCorner > 1e-4) ? (cornerR / rdCorner) : 1.0;
        double s2 = (rdEdgeX > 1e-4) ? (edgeX / rdEdgeX) : 1.0;
        double fit = std::max(1.0, std::max(s1, s2));
        userScale *= std::min(1.45, fit);
    }

    double effKr = kr * (1.0 + caRed);
    double effKb = kb * (1.0 + caBlue);
    bool hasVig = (std::abs(vigK1) + std::abs(vigK2) + std::abs(vigK3)) > 1e-6;

    cv::Mat mapRx(h, w, CV_32FC1), mapRy(h, w, CV_32FC1);
    cv::Mat mapGx(h, w, CV_32FC1), mapGy(h, w, CV_32FC1);
    cv::Mat mapBx(h, w, CV_32FC1), mapBy(h, w, CV_32FC1);

    for (int y = 0; y < h; y++) {
        float *rx = mapRx.ptr<float>(y), *ry = mapRy.ptr<float>(y);
        float *gx = mapGx.ptr<float>(y), *gy = mapGy.ptr<float>(y);
        float *bx = mapBx.ptr<float>(y), *by = mapBy.ptr<float>(y);
        uint8_t *row = rgba.ptr<uint8_t>(y);
        for (int x = 0; x < w; x++) {
            double nx = (x - cx) / (halfShort * userScale);
            double ny = (y - cy) / (halfShort * userScale);
            double ru = std::hypot(nx, ny);
            double rd = evalDistortR(ru, distModel, a, b, c, k1, k2, manualDistort);
            double ratio = (ru > 1e-6) ? (rd / ru) : 1.0;

            double sxG = cx + nx * ratio * halfShort;
            double syG = cy + ny * ratio * halfShort;
            gx[x] = (float)sxG; gy[x] = (float)syG;
            rx[x] = (float)(cx + (sxG - cx) * effKr); ry[x] = (float)(cy + (syG - cy) * effKr);
            bx[x] = (float)(cx + (sxG - cx) * effKb); by[x] = (float)(cy + (syG - cy) * effKb);

            if (hasVig) {
                double rv = std::hypot(x - cx, y - cy) / halfDiag;
                double rv2 = rv * rv;
                double g = 1.0 + vigK1 * rv2 + vigK2 * rv2 * rv2 + vigK3 * rv2 * rv2 * rv2;
                double invG = (g > 0.15) ? (1.0 / g) : 1.0;
                row[x*4+0] = cv::saturate_cast<uint8_t>(row[x*4+0] * invG);
                row[x*4+1] = cv::saturate_cast<uint8_t>(row[x*4+1] * invG);
                row[x*4+2] = cv::saturate_cast<uint8_t>(row[x*4+2] * invG);
            }
        }
    }

    std::vector<cv::Mat> ch(4);
    cv::split(rgba, ch);
    cv::Mat outR, outG, outB;
    cv::remap(ch[0], outR, mapRx, mapRy, cv::INTER_CUBIC, cv::BORDER_REPLICATE);
    cv::remap(ch[1], outG, mapGx, mapGy, cv::INTER_CUBIC, cv::BORDER_REPLICATE);
    cv::remap(ch[2], outB, mapBx, mapBy, cv::INTER_CUBIC, cv::BORDER_REPLICATE);
    ch[0] = outR; ch[1] = outG; ch[2] = outB;
    cv::Mat outRGBA;
    cv::merge(ch, outRGBA);

    NSData *data = [NSData dataWithBytes:outRGBA.data length:outRGBA.total() * outRGBA.elemSize()];
    CIImage *res = [CIImage imageWithBitmapData:data bytesPerRow:outRGBA.step size:CGSizeMake(w, h) format:kCIFormatRGBA8 colorSpace:cs];
    return [res imageByApplyingTransform:CGAffineTransformMakeTranslation(ext.origin.x, ext.origin.y)];
}

@end
