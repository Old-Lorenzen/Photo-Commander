#import "WaveletDenoiseBridge.h"
#import <Metal/Metal.h>
#include <dispatch/dispatch.h>
#include <vector>
#include <cmath>
#include <algorithm>

@implementation WaveletDenoiseBridge

static inline float softThresh(float d, float t) {
    if (d > t) return d - t;
    if (d < -t) return d + t;
    return 0.0f;
}

static inline float fastExpNeg(float x) {
    // Fast rational approximation for exp(-x) where x >= 0
    float d = 1.0f + x + 0.48f * x * x + 0.235f * x * x * x;
    return 1.0f / d;
}

+ (CIImage *)denoiseImage:(CIImage *)image lumaStrength:(double)luma chromaStrength:(double)chroma detailPreservation:(double)detail {
    if (luma <= 0.005 && chroma <= 0.005) return image;

    const int w = (int)image.extent.size.width;
    const int h = (int)image.extent.size.height;
    if (w < 16 || h < 16) return image;

    static CIContext *ctx = nil;
    if (!ctx) {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (dev) {
            ctx = [CIContext contextWithMTLDevice:dev options:@{
                kCIContextUseSoftwareRenderer: @NO,
                kCIContextCacheIntermediates: @NO,
                kCIContextAllowLowPower: @NO
            }];
        } else {
            ctx = [CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer: @NO, kCIContextCacheIntermediates: @NO}];
        }
    }

    const size_t rowBytes = (size_t)w * 4;
    const size_t totalBytes = (size_t)h * rowBytes;
    NSMutableData *rgbaData = [NSMutableData dataWithLength:totalBytes];
    uint8_t *rgba = (uint8_t *)rgbaData.mutableBytes;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    [ctx render:image toBitmap:rgba rowBytes:rowBytes bounds:image.extent format:kCIFormatRGBA8 colorSpace:cs];

    const int n = w * h;
    std::vector<float> Y(n), Cb(n), Cr(n);
    float *yPtr = Y.data();
    float *cbPtr = Cb.data();
    float *crPtr = Cr.data();

    dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0);

    // Parallel RGB -> YCbCr conversion across rows
    dispatch_apply((size_t)h, q, ^(size_t row) {
        const int y = (int)row;
        const int base = y * w;
        const uint8_t *src = rgba + base * 4;
        const float inv255 = 1.0f / 255.0f;
        for (int x = 0; x < w; x++) {
            const float r = src[x * 4] * inv255;
            const float g = src[x * 4 + 1] * inv255;
            const float b = src[x * 4 + 2] * inv255;
            const int idx = base + x;
            yPtr[idx]  =  0.299f * r + 0.587f * g + 0.114f * b;
            cbPtr[idx] = -0.168736f * r - 0.331264f * g + 0.5f * b;
            crPtr[idx] =  0.5f * r - 0.418688f * g - 0.081312f * b;
        }
    });

    std::vector<float> scratchA(n), scratchB(n), accumBuf(n);
    float *curPtr = scratchA.data();
    float *nextPtr = scratchB.data();
    float *accPtr = accumBuf.data();

    std::vector<float> origY(Y.begin(), Y.end());

    auto waveletPass = [&](float *chan, float strength, float edgeSigma, int numScales, float baseThresh, float detailRetention) {
        if (strength <= 0.001f) return;
        memcpy(curPtr, chan, (size_t)n * sizeof(float));
        memset(accPtr, 0, (size_t)n * sizeof(float));
        const float invSigma = 1.0f / edgeSigma;

        for (int scale = 0; scale < numScales; scale++) {
            const int step = 1 << scale;
            const float thresh = strength * baseThresh * std::pow(0.55f, (float)scale);
            const float *cIn = curPtr;
            float *cOut = nextPtr;

            dispatch_apply((size_t)h, q, ^(size_t row) {
                const float kw[3] = {0.25f, 0.5f, 0.25f};
                const int y = (int)row;
                const int y0 = std::max(0, y - step) * w;
                const int y1 = y * w;
                const int y2 = std::min(h - 1, y + step) * w;
                const int yRows[3] = {y0, y1, y2};

                for (int x = 0; x < w; x++) {
                    const int idx = y1 + x;
                    const float cVal = cIn[idx];
                    const int xCoords[3] = {std::max(0, x - step), x, std::min(w - 1, x + step)};

                    float sum = 0.0f, wsum = 0.0f;
                    for (int dy = 0; dy < 3; dy++) {
                        const float *rPtr = cIn + yRows[dy];
                        const float ky = kw[dy];
                        for (int dx = 0; dx < 3; dx++) {
                            const float v = rPtr[xCoords[dx]];
                            const float diff = v - cVal;
                            const float ew = fastExpNeg((diff * diff) * invSigma);
                            const float wt = ky * kw[dx] * ew;
                            sum += v * wt;
                            wsum += wt;
                        }
                    }
                    const float smooth = sum / std::max(wsum, 1e-6f);
                    accPtr[idx] += softThresh(cVal - smooth, thresh);
                    cOut[idx] = smooth;
                }
            });
            std::swap(curPtr, nextPtr);
        }

        dispatch_apply((size_t)h, q, ^(size_t row) {
            const int base = (int)row * w;
            for (int x = 0; x < w; x++) {
                const int idx = base + x;
                float denoised = curPtr[idx] + accPtr[idx];
                if (detailRetention > 0.001f) {
                    float orig = origY[idx];
                    float hf = orig - denoised;
                    denoised += hf * detailRetention;
                }
                chan[idx] = denoised;
            }
        });
    };

    const float clampedDetail = (float)std::clamp(detail, 0.0, 1.0);
    const float edgeSens = 0.00055f + (1.0f - clampedDetail) * 0.0042f;
    const float microDetailKeep = 0.22f + clampedDetail * 0.24f;
    waveletPass(yPtr, (float)luma, edgeSens, 3, 0.042f, microDetailKeep);
    waveletPass(cbPtr, (float)chroma * 1.75f, 0.022f, 5, 0.085f, 0.0f);
    waveletPass(crPtr, (float)chroma * 1.75f, 0.022f, 5, 0.085f, 0.0f);

    // Parallel YCbCr -> RGBA reconstruction
    dispatch_apply((size_t)h, q, ^(size_t row) {
        const int base = (int)row * w;
        uint8_t *dst = rgba + base * 4;
        for (int x = 0; x < w; x++) {
            const int idx = base + x;
            const float yv = yPtr[idx], cb = cbPtr[idx], cr = crPtr[idx];
            const float r = std::clamp(yv + 1.402f * cr, 0.0f, 1.0f);
            const float g = std::clamp(yv - 0.344136f * cb - 0.714136f * cr, 0.0f, 1.0f);
            const float b = std::clamp(yv + 1.772f * cb, 0.0f, 1.0f);
            dst[x * 4]     = (uint8_t)(r * 255.0f + 0.5f);
            dst[x * 4 + 1] = (uint8_t)(g * 255.0f + 0.5f);
            dst[x * 4 + 2] = (uint8_t)(b * 255.0f + 0.5f);
            dst[x * 4 + 3] = 255;
        }
    });

    CIImage *res = [CIImage imageWithBitmapData:rgbaData bytesPerRow:rowBytes size:CGSizeMake(w, h) format:kCIFormatRGBA8 colorSpace:cs];
    CGColorSpaceRelease(cs);
    if (image.extent.origin.x != 0 || image.extent.origin.y != 0) {
        res = [res imageByApplyingTransform:CGAffineTransformMakeTranslation(image.extent.origin.x, image.extent.origin.y)];
    }
    return res;
}
@end
