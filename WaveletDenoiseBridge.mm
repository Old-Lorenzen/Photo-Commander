#import "WaveletDenoiseBridge.h"
#import <Metal/Metal.h>
#include <arm_neon.h>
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
    float d = 1.0f + x + 0.48f * x * x + 0.235f * x * x * x;
    return 1.0f / d;
}

static inline float hashNoise(int x, int y) {
    uint32_t h = (uint32_t)(x * 374761393u + y * 668265263u);
    h = (h ^ (h >> 13)) * 1274126177u;
    return ((float)((h ^ (h >> 16)) & 0xFFFFu) / 32767.5f) - 1.0f;
}

+ (CIImage *)denoiseImage:(CIImage *)image lumaStrength:(double)luma chromaStrength:(double)chroma detailPreservation:(double)detail {
    if (luma <= 0.005 && chroma <= 0.005) return image;

    const int w = (int)image.extent.size.width;
    const int h = (int)image.extent.size.height;
    if (w < 16 || h < 16) return image;

    static CIContext *ctx = nil;
    if (!ctx) {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        ctx = dev
            ? [CIContext contextWithMTLDevice:dev options:@{kCIContextUseSoftwareRenderer: @NO, kCIContextCacheIntermediates: @NO, kCIContextAllowLowPower: @NO}]
            : [CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer: @NO, kCIContextCacheIntermediates: @NO}];
    }

    const size_t rowBytes = (size_t)w * 4 * sizeof(__fp16);
    NSMutableData *rgbaData = [NSMutableData dataWithLength:(size_t)h * rowBytes];
    __fp16 *rgba = (__fp16 *)rgbaData.mutableBytes;

    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
    [ctx render:image toBitmap:rgba rowBytes:rowBytes bounds:image.extent format:kCIFormatRGBAh colorSpace:cs];

    const int n = w * h;
    std::vector<float> Y(n), Cb(n), Cr(n), edgeMap(n, 0.0f);
    float *yPtr = Y.data(), *cbPtr = Cb.data(), *crPtr = Cr.data(), *edgePtr = edgeMap.data();
    dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0);

    dispatch_apply((size_t)h, q, ^(size_t row) {
        const int base = (int)row * w;
        const __fp16 *src = rgba + base * 4;
        for (int x = 0; x < w; x++) {
            const float r = (float)src[x * 4];
            const float g = (float)src[x * 4 + 1];
            const float b = (float)src[x * 4 + 2];
            const int idx = base + x;
            yPtr[idx]  =  0.2126f * r + 0.7152f * g + 0.0722f * b;
            cbPtr[idx] = -0.114572f * r - 0.385428f * g + 0.5f * b;
            crPtr[idx] =  0.5f * r - 0.454153f * g - 0.045847f * b;
        }
    });

    // Compute local structure/edge confidence (0 = flat skin/sky, 1 = crisp texture/edge)
    dispatch_apply((size_t)h, q, ^(size_t row) {
        const int y = (int)row;
        const int ym = std::max(0, y - 1) * w, y0 = y * w, yp = std::min(h - 1, y + 1) * w;
        for (int x = 0; x < w; x++) {
            const int xm = std::max(0, x - 1), xp = std::min(w - 1, x + 1);
            const float gx = (yPtr[ym + xp] + 2.0f * yPtr[y0 + xp] + yPtr[yp + xp]) - (yPtr[ym + xm] + 2.0f * yPtr[y0 + xm] + yPtr[yp + xm]);
            const float gy = (yPtr[yp + xm] + 2.0f * yPtr[yp + x] + yPtr[yp + xp]) - (yPtr[ym + xm] + 2.0f * yPtr[ym + x] + yPtr[ym + xp]);
            const float grad = std::sqrt(gx * gx + gy * gy);
            edgePtr[y0 + x] = std::clamp((grad - 0.012f) / 0.065f, 0.0f, 1.0f);
        }
    });

    std::vector<float> scratchA(n), scratchB(n), accumBuf(n), origY(Y.begin(), Y.end());
    float *curPtr = scratchA.data(), *nextPtr = scratchB.data(), *accPtr = accumBuf.data();

    auto waveletPass = [&](float *chan, float strength, float edgeSigma, int numScales, float baseThresh, float detailKeep, bool isLuma) {
        if (strength <= 0.001f) return;
        memcpy(curPtr, chan, (size_t)n * sizeof(float));
        memset(accPtr, 0, (size_t)n * sizeof(float));
        const float invSigma = 1.0f / edgeSigma;

        for (int scale = 0; scale < numScales; scale++) {
            const int step = 1 << scale;
            const float scaleThresh = strength * baseThresh * std::pow(0.55f, (float)scale);
            const float *cIn = curPtr;
            float *cOut = nextPtr;

            dispatch_apply((size_t)h, q, ^(size_t row) {
                const float kw[3] = {0.25f, 0.5f, 0.25f};
                const int y = (int)row;
                const int yRows[3] = {std::max(0, y - step) * w, y * w, std::min(h - 1, y + step) * w};
                for (int x = 0; x < w; x++) {
                    const int idx = yRows[1] + x;
                    const float cVal = cIn[idx];
                    const int xCoords[3] = {std::max(0, x - step), x, std::min(w - 1, x + step)};
                    float sum = 0.0f, wsum = 0.0f;
                    for (int dy = 0; dy < 3; dy++) {
                        const float *rPtr = cIn + yRows[dy];
                        const float ky = kw[dy];
                        for (int dx = 0; dx < 3; dx++) {
                            const float v = rPtr[xCoords[dx]];
                            const float diff = v - cVal;
                            const float wt = ky * kw[dx] * fastExpNeg((diff * diff) * invSigma);
                            sum += v * wt;
                            wsum += wt;
                        }
                    }
                    const float smooth = sum / std::max(wsum, 1e-6f);
                    // Shadow-adaptive + edge-aware threshold so shadows clean up without plastic edges
                    const float lumaBoost = isLuma ? (1.0f + 0.55f * (1.0f - std::clamp(origY[idx], 0.0f, 1.0f))) : 1.0f;
                    const float edgeScale = isLuma ? (1.0f - 0.55f * edgePtr[idx]) : 1.0f;
                    accPtr[idx] += softThresh(cVal - smooth, scaleThresh * lumaBoost * edgeScale);
                    cOut[idx] = smooth;
                }
            });
            std::swap(curPtr, nextPtr);
        }

        dispatch_apply((size_t)h, q, ^(size_t row) {
            const int y = (int)row;
            const int base = y * w;
            for (int x = 0; x < w; x++) {
                const int idx = base + x;
                float denoised = curPtr[idx] + accPtr[idx];
                if (isLuma) {
                    // Restore micro-detail strictly along textured edges, plus a subtle organic grain floor
                    const float hf = origY[idx] - denoised;
                    denoised += hf * (detailKeep * edgePtr[idx]);
                    denoised += hashNoise(x, y) * (0.0022f * std::min(1.0f, strength));
                }
                chan[idx] = denoised;
            }
        });
    };

    const float clampedDetail = (float)std::clamp(detail, 0.0, 1.0);
    const float edgeSens = 0.00045f + (1.0f - clampedDetail) * 0.0036f;
    const float microDetailKeep = 0.35f + clampedDetail * 0.50f;
    waveletPass(yPtr,  (float)luma * 0.85f, edgeSens, 3, 0.036f, microDetailKeep, true);
    waveletPass(cbPtr, (float)chroma * 1.75f, 0.022f, 5, 0.085f, 0.0f, false);
    waveletPass(crPtr, (float)chroma * 1.75f, 0.022f, 5, 0.085f, 0.0f, false);

    dispatch_apply((size_t)h, q, ^(size_t row) {
        const int base = (int)row * w;
        __fp16 *dst = rgba + base * 4;
        for (int x = 0; x < w; x++) {
            const int idx = base + x;
            const float yv = yPtr[idx], cb = cbPtr[idx], cr = crPtr[idx];
            dst[x * 4]     = (__fp16)std::max(0.0f, yv + 1.5748f * cr);
            dst[x * 4 + 1] = (__fp16)std::max(0.0f, yv - 0.187324f * cb - 0.468124f * cr);
            dst[x * 4 + 2] = (__fp16)std::max(0.0f, yv + 1.8556f * cb);
        }
    });

    CIImage *res = [CIImage imageWithBitmapData:rgbaData bytesPerRow:rowBytes size:CGSizeMake(w, h) format:kCIFormatRGBAh colorSpace:cs];
    CGColorSpaceRelease(cs);
    if (image.extent.origin.x != 0 || image.extent.origin.y != 0) {
        res = [res imageByApplyingTransform:CGAffineTransformMakeTranslation(image.extent.origin.x, image.extent.origin.y)];
    }
    return res;
}
@end
