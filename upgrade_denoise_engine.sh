set -euo pipefail

STAMP="$(date +%Y%m%d_%H%M%S)"
BACKUP=".pc_denoise_v2_backup_${STAMP}"
mkdir -p "$BACKUP"

find_file() {
  find . -name "$1" -not -path './.pc_*' -not -path './_legacy_*' -not -path './DerivedData/*' | head -n 1
}

backup_file() {
  local f="$1"
  mkdir -p "$BACKUP/$(dirname "$f")"
  cp "$f" "$BACKUP/$f"
}

MM_PATH="$(find_file WaveletDenoiseBridge.mm)"
PY_PATH="$(find_file run_denoise.py)"
SWIFT_AI_PATH="$(find_file PhotoCommanderAIDenoise.swift)"

if [ -n "$MM_PATH" ]; then
  backup_file "$MM_PATH"
  cat <<'MM_EOF' > "$MM_PATH"
#import "WaveletDenoiseBridge.h"
#import <Metal/Metal.h>
#include <dispatch/dispatch.h>
#include <vector>
#include <cmath>
#include <algorithm>
#include <cstring>

@implementation WaveletDenoiseBridge

// Non-negative garrote: kills noise below t while preserving strong edge amplitude
static inline float garroteThresh(float d, float t) {
    float ad = fabsf(d);
    if (ad <= t || ad < 1e-6f) return 0.0f;
    return d - (t * t) / d;
}

static inline float fastExpNeg(float x) {
    float d = 1.0f + x + 0.48f * x * x + 0.235f * x * x * x;
    return 1.0f / d;
}

static inline float smoothstep01(float edge0, float edge1, float x) {
    float t = std::clamp((x - edge0) / std::max(edge1 - edge0, 1e-5f), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

+ (CIImage *)denoiseImage:(CIImage *)image lumaStrength:(double)luma chromaStrength:(double)chroma detailPreservation:(double)detail {
    if (luma <= 0.005 && chroma <= 0.005) return image;
    if (CGRectIsInfinite(image.extent) || CGRectIsEmpty(image.extent)) return image;

    const int w = (int)llround(image.extent.size.width);
    const int h = (int)llround(image.extent.size.height);
    if (w < 16 || h < 16) return image;

    static CIContext *ctx = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (dev) {
            ctx = [CIContext contextWithMTLDevice:dev options:@{
                kCIContextUseSoftwareRenderer: @NO,
                kCIContextCacheIntermediates: @NO,
                kCIContextAllowLowPower: @NO
            }];
        } else {
            ctx = [CIContext contextWithOptions:@{
                kCIContextUseSoftwareRenderer: @NO,
                kCIContextCacheIntermediates: @NO
            }];
        }
    });

    // Preserve 16-bit precision and the image's own color space (no 8-bit shadow banding)
    CGColorSpaceRef cs = image.colorSpace;
    BOOL ownsCS = NO;
    if (!cs) {
        cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        ownsCS = YES;
    }

    const size_t rowBytes = (size_t)w * 4 * sizeof(uint16_t);
    const size_t totalBytes = (size_t)h * rowBytes;
    NSMutableData *rgbaData = [NSMutableData dataWithLength:totalBytes];
    uint16_t *rgba = (uint16_t *)rgbaData.mutableBytes;

    [ctx render:image
       toBitmap:rgba
       rowBytes:rowBytes
         bounds:image.extent
         format:kCIFormatRGBA16
     colorSpace:cs];

    const int n = w * h;
    std::vector<float> Y(n), Cb(n), Cr(n);
    float *yPtr = Y.data();
    float *cbPtr = Cb.data();
    float *crPtr = Cr.data();

    dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0);

    // Parallel RGB16 -> Rec.709 YCbCr conversion
    dispatch_apply((size_t)h, q, ^(size_t row) {
        const int y = (int)row;
        const int base = y * w;
        const uint16_t *src = rgba + base * 4;
        const float inv65535 = 1.0f / 65535.0f;
        for (int x = 0; x < w; x++) {
            const float r = src[x * 4] * inv65535;
            const float g = src[x * 4 + 1] * inv65535;
            const float b = src[x * 4 + 2] * inv65535;
            const int idx = base + x;
            yPtr[idx]  =  0.2126f * r + 0.7152f * g + 0.0722f * b;
            cbPtr[idx] = -0.114572f * r - 0.385428f * g + 0.5f * b;
            crPtr[idx] =  0.5f * r - 0.454153f * g - 0.045847f * b;
        }
    });

    // Fast strided Donoho MAD noise-floor estimate from high-frequency luma Laplacian
    std::vector<float> samples;
    samples.reserve(4096);
    const int stepY = std::max(1, (h - 4) / 64);
    const int stepX = std::max(1, (w - 4) / 64);
    for (int y = 2; y < h - 2; y += stepY) {
        for (int x = 2; x < w - 2; x += stepX) {
            const int idx = y * w + x;
            // Normalized 2D Laplacian (noise gain sqrt(20) / 4 ~ 1.118)
            float lap = fabsf(yPtr[idx] - 0.25f * (yPtr[idx - 1] + yPtr[idx + 1] + yPtr[idx - w] + yPtr[idx + w]));
            samples.push_back(lap);
        }
    }
    float estSigma = 0.012f;
    if (samples.size() > 64) {
        size_t mid = samples.size() / 2;
        std::nth_element(samples.begin(), samples.begin() + mid, samples.end());
        estSigma = std::clamp(samples[mid] / (0.6745f * 1.118f), 0.002f, 0.085f);
    }

    // Only 3 scratch buffers (dropped redundant origY copy)
    std::vector<float> scratchA(n), scratchB(n), accumBuf(n);
    float *curPtr = scratchA.data();
    float *nextPtr = scratchB.data();
    float *accPtr = accumBuf.data();

    auto waveletPass = [&](float *chan, float strength, float edgeSigma, int numScales, float baseThresh, BOOL shadowWeighted) {
        if (strength <= 0.001f) return;
        memcpy(curPtr, chan, (size_t)n * sizeof(float));
        memset(accPtr, 0, (size_t)n * sizeof(float));
        const float invSigmaBase = 1.0f / std::max(edgeSigma, 1e-6f);

        for (int scale = 0; scale < numScales; scale++) {
            const int step = 1 << scale;
            const float threshBase = strength * baseThresh * std::pow(0.62f, (float)scale);
            const float *cIn = curPtr;
            float *cOut = nextPtr;
            const float *lumaRef = yPtr;
            float *accOut = accPtr;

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
                    const float lumaVal = lumaRef[idx];
                    // Boost smoothing gently in deep shadows where sensor SNR is lowest
                    const float shadowBoost = shadowWeighted ? (1.0f + 0.85f * (1.0f - smoothstep01(0.02f, 0.45f, lumaVal))) : 1.0f;
                    const float localInvSigma = invSigmaBase / (shadowBoost * shadowBoost);
                    const float localThresh = threshBase * shadowBoost;

                    const int xCoords[3] = {std::max(0, x - step), x, std::min(w - 1, x + step)};
                    float sum = 0.0f, wsum = 0.0f;
                    for (int dy = 0; dy < 3; dy++) {
                        const float *rPtr = cIn + yRows[dy];
                        const float ky = kw[dy];
                        for (int dx = 0; dx < 3; dx++) {
                            const float v = rPtr[xCoords[dx]];
                            const float diff = v - cVal;
                            const float ew = fastExpNeg((diff * diff) * localInvSigma);
                            const float wt = ky * kw[dx] * ew;
                            sum += v * wt;
                            wsum += wt;
                        }
                    }
                    const float smooth = sum / std::max(wsum, 1e-6f);
                    accOut[idx] += garroteThresh(cVal - smooth, localThresh);
                    cOut[idx] = smooth;
                }
            });
            std::swap(curPtr, nextPtr);
        }

        const float *finalSmooth = curPtr;
        const float *finalDetail = accPtr;
        dispatch_apply((size_t)h, q, ^(size_t row) {
            const int base = (int)row * w;
            for (int x = 0; x < w; x++) {
                const int idx = base + x;
                chan[idx] = finalSmooth[idx] + finalDetail[idx];
            }
        });
    };

    const float clampedDetail = (float)std::clamp(detail, 0.0, 1.0);
    // Detail now tightens edge-preservation instead of re-injecting raw noise into flat areas
    const float lumaEdgeVar = (0.00045f + estSigma * estSigma * 3.8f) * (1.25f - 0.85f * clampedDetail);
    const float lumaBaseThresh = std::max(0.018f, estSigma * 2.15f);
    const float chromaEdgeVar = 0.018f + estSigma * estSigma * 6.0f;
    const float chromaBaseThresh = std::max(0.055f, estSigma * 4.2f);

    // 4 scales on luma clears mid-frequency blotches; 5 scales on chroma kills color confetti
    waveletPass(yPtr,  (float)luma,          lumaEdgeVar,   4, lumaBaseThresh,   YES);
    waveletPass(cbPtr, (float)chroma * 1.6f, chromaEdgeVar, 5, chromaBaseThresh, YES);
    waveletPass(crPtr, (float)chroma * 1.6f, chromaEdgeVar, 5, chromaBaseThresh, YES);

    // Parallel Rec.709 YCbCr -> RGB16 reconstruction
    dispatch_apply((size_t)h, q, ^(size_t row) {
        const int base = (int)row * w;
        uint16_t *dst = rgba + base * 4;
        for (int x = 0; x < w; x++) {
            const int idx = base + x;
            const float yv = yPtr[idx], cb = cbPtr[idx], cr = crPtr[idx];
            const float r = std::clamp(yv + 1.5748f * cr, 0.0f, 1.0f);
            const float g = std::clamp(yv - 0.187324f * cb - 0.468124f * cr, 0.0f, 1.0f);
            const float b = std::clamp(yv + 1.8556f * cb, 0.0f, 1.0f);
            dst[x * 4]     = (uint16_t)(r * 65535.0f + 0.5f);
            dst[x * 4 + 1] = (uint16_t)(g * 65535.0f + 0.5f);
            dst[x * 4 + 2] = (uint16_t)(b * 65535.0f + 0.5f);
            dst[x * 4 + 3] = 65535;
        }
    });

    CIImage *res = [CIImage imageWithBitmapData:rgbaData
                                    bytesPerRow:rowBytes
                                           size:CGSizeMake(w, h)
                                         format:kCIFormatRGBA16
                                     colorSpace:cs];
    if (ownsCS && cs) CGColorSpaceRelease(cs);
    if (image.extent.origin.x != 0 || image.extent.origin.y != 0) {
        res = [res imageByApplyingTransform:CGAffineTransformMakeTranslation(image.extent.origin.x, image.extent.origin.y)];
    }
    return res;
}
@end
MM_EOF
  echo "[ok]   Updated $MM_PATH"
else
  echo "[skip] WaveletDenoiseBridge.mm not found"
fi

if [ -n "$PY_PATH" ]; then
  backup_file "$PY_PATH"
  cat <<'PY_EOF' > "$PY_PATH"
import sys, argparse
import numpy as np
import torch
import tifffile
from spandrel import ModelLoader

def load_image_float32(path: str):
    icc_bytes = None
    with tifffile.TiffFile(path) as tif:
        arr = tif.asarray()
        icc_tag = tif.pages[0].tags.get("ICCProfile")
        if icc_tag is not None:
            icc_bytes = icc_tag.value
    if arr.ndim == 2:
        arr = np.stack([arr] * 3, axis=-1)
    elif arr.shape[-1] == 4:
        arr = arr[..., :3]
    if arr.dtype == np.uint16:
        img = arr.astype(np.float32) / 65535.0
    elif arr.dtype == np.uint8:
        img = arr.astype(np.float32) / 255.0
    else:
        # Already float16/float32 normalized 0..1
        img = arr.astype(np.float32)
    return np.nan_to_num(img, nan=0.0, posinf=1.0, neginf=0.0).clip(0.0, 1.0), icc_bytes

def make_tukey_window(tile_size: int, overlap: int) -> np.ndarray:
    """Flat 1.0 interior with raised-cosine taper only inside overlap margins."""
    ov = max(8, min(overlap, tile_size // 2))
    w1d = np.ones(tile_size, dtype=np.float32)
    ramp = 0.5 * (1.0 - np.cos(np.pi * np.arange(1, ov + 1, dtype=np.float32) / (ov + 1)))
    w1d[:ov] = ramp
    w1d[-ov:] = ramp[::-1]
    return np.outer(w1d, w1d)[..., None] + 1e-4

def pad_tile(patch: np.ndarray, pad_h: int, pad_w: int) -> np.ndarray:
    if pad_h <= 0 and pad_w <= 0:
        return patch
    ph, pw = patch.shape[:2]
    mode = "reflect" if (pad_h < ph and pad_w < pw) else "edge"
    return np.pad(patch, ((0, pad_h), (0, pad_w), (0, 0)), mode=mode)

def tiled_denoise(model, img_hwc: np.ndarray, device: torch.device, use_fp16: bool, tile_size: int = 1024, overlap: int = 96, label_prefix: str = "") -> np.ndarray:
    h, w, c = img_hwc.shape
    stride = tile_size - overlap
    ys = list(range(0, max(1, h - overlap), stride))
    xs = list(range(0, max(1, w - overlap), stride))
    if ys[-1] + tile_size < h:
        ys.append(max(0, h - tile_size))
    if xs[-1] + tile_size < w:
        xs.append(max(0, w - tile_size))

    out_acc = np.zeros((h, w, c), dtype=np.float32)
    weight_acc = np.zeros((h, w, 1), dtype=np.float32)
    win2d = make_tukey_window(tile_size, overlap)

    inner_m = getattr(model, "model", model)
    model_is_half = (next(inner_m.parameters()).dtype == torch.float16)

    total_tiles = len(ys) * len(xs)
    done = 0

    with torch.inference_mode():
        for y0 in ys:
            for x0 in xs:
                y1 = min(h, y0 + tile_size)
                x1 = min(w, x0 + tile_size)
                patch = img_hwc[y0:y1, x0:x1, :]
                ph, pw, _ = patch.shape

                patch_in = pad_tile(patch, tile_size - ph, tile_size - pw)
                tensor = torch.from_numpy(np.ascontiguousarray(patch_in)).permute(2, 0, 1).unsqueeze(0).contiguous().to(device)
                if model_is_half:
                    tensor = tensor.half()
                pred = model(tensor)
                pred_np = pred.float().squeeze(0).permute(1, 2, 0).clamp(0.0, 1.0).cpu().numpy()[:ph, :pw, :]

                w_patch = win2d[:ph, :pw, :]
                out_acc[y0:y1, x0:x1, :] += pred_np * w_patch
                weight_acc[y0:y1, x0:x1, :] += w_patch

                done += 1
                pct = 0.15 + 0.80 * (done / max(1, total_tiles))
                print(f"PROGRESS:{pct:.3f}:{label_prefix}Tile {done}/{total_tiles} (MPS FP16)...", flush=True)

    if device.type == "mps":
        torch.mps.empty_cache()

    return np.clip(out_acc / weight_acc, 0.0, 1.0)

def blend_luma_chroma(orig: np.ndarray, denoised: np.ndarray, luma_amt: float, chroma_amt: float) -> np.ndarray:
    luma_amt = float(np.clip(luma_amt, 0.0, 1.0))
    chroma_amt = float(np.clip(chroma_amt, 0.0, 1.0))
    if abs(luma_amt - chroma_amt) < 1e-3:
        return np.clip(orig * (1.0 - luma_amt) + denoised * luma_amt, 0.0, 1.0)
    w = np.array([0.2126, 0.7152, 0.0722], dtype=np.float32)
    y_orig = np.sum(orig * w, axis=-1, keepdims=True)
    y_den = np.sum(denoised * w, axis=-1, keepdims=True)
    y_out = y_orig * (1.0 - luma_amt) + y_den * luma_amt
    c_out = (orig - y_orig) * (1.0 - chroma_amt) + (denoised - y_den) * chroma_amt
    return np.clip(y_out + c_out, 0.0, 1.0)

def tiled_denoise_bayer_onnx(ort_sess, img_hwc: np.ndarray, label_prefix: str = "") -> np.ndarray:
    h, w, _ = img_hwc.shape
    h2 = (h // 2) * 2
    w2 = (w // 2) * 2
    cropped = img_hwc[:h2, :w2, :]
    r  = cropped[0::2, 0::2, 0]
    g1 = cropped[0::2, 1::2, 1]
    g2 = cropped[1::2, 0::2, 1]
    b  = cropped[1::2, 1::2, 2]
    bayer4 = np.stack([r, g1, g2, b], axis=-1).astype(np.float32)

    bh, bw, _ = bayer4.shape
    tile_b = 512
    overlap_b = 64
    stride_b = tile_b - overlap_b
    ys = list(range(0, max(1, bh - overlap_b), stride_b))
    xs = list(range(0, max(1, bw - overlap_b), stride_b))
    if ys[-1] + tile_b < bh:
        ys.append(max(0, bh - tile_b))
    if xs[-1] + tile_b < bw:
        xs.append(max(0, bw - tile_b))

    out_acc = np.zeros((h2, w2, 3), dtype=np.float32)
    weight_acc = np.zeros((h2, w2, 1), dtype=np.float32)
    win2d = make_tukey_window(tile_b * 2, overlap_b * 2)

    in_name = ort_sess.get_inputs()[0].name
    total_tiles = len(ys) * len(xs)
    done = 0

    for y0 in ys:
        for x0 in xs:
            y1 = min(bh, y0 + tile_b)
            x1 = min(bw, x0 + tile_b)
            patch = bayer4[y0:y1, x0:x1, :]
            ph, pw, _ = patch.shape
            patch_in = pad_tile(patch, tile_b - ph, tile_b - pw)
            inp_tensor = np.ascontiguousarray(patch_in.transpose(2, 0, 1)[None, ...], dtype=np.float32)
            pred = ort_sess.run(None, {in_name: inp_tensor})[0]
            pred_hwc = np.clip(pred[0].transpose(1, 2, 0), 0.0, 1.0)[:ph * 2, :pw * 2, :]

            oy0, oy1 = y0 * 2, y0 * 2 + ph * 2
            ox0, ox1 = x0 * 2, x0 * 2 + pw * 2
            w_patch = win2d[:ph * 2, :pw * 2, :]
            out_acc[oy0:oy1, ox0:ox1, :] += pred_hwc * w_patch
            weight_acc[oy0:oy1, ox0:ox1, :] += w_patch

            done += 1
            pct = 0.15 + 0.80 * (done / max(1, total_tiles))
            print(f"PROGRESS:{pct:.3f}:{label_prefix}Tile {done}/{total_tiles} (CoreML)...", flush=True)

    res = np.clip(out_acc / weight_acc, 0.0, 1.0)
    if h2 != h or w2 != w:
        full = img_hwc.copy()
        full[:h2, :w2, :] = res
        return full
    return res

def load_onnx_session(weights_path: str):
    import onnxruntime as ort
    opts = ort.SessionOptions()
    opts.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
    avail = ort.get_available_providers()
    providers = [p for p in ["CoreMLExecutionProvider", "CPUExecutionProvider"] if p in avail]
    return ort.InferenceSession(weights_path, sess_options=opts, providers=providers)

def tiled_denoise_rgb_onnx(ort_sess, img_hwc: np.ndarray, label_prefix: str = "") -> np.ndarray:
    in_meta = ort_sess.get_inputs()[0]
    in_name = in_meta.name
    shape = in_meta.shape
    tile = int(shape[2]) if len(shape) >= 4 and isinstance(shape[2], int) else 504
    overlap = min(64, max(32, tile // 8))
    stride = tile - overlap
    h, w, c = img_hwc.shape
    ys = list(range(0, max(1, h - overlap), stride))
    xs = list(range(0, max(1, w - overlap), stride))
    if ys[-1] + tile < h:
        ys.append(max(0, h - tile))
    if xs[-1] + tile < w:
        xs.append(max(0, w - tile))
    out_acc = np.zeros((h, w, c), dtype=np.float32)
    weight_acc = np.zeros((h, w, 1), dtype=np.float32)
    win2d = make_tukey_window(tile, overlap)
    total_tiles = len(ys) * len(xs)
    done = 0
    for y0 in ys:
        for x0 in xs:
            y1 = min(h, y0 + tile)
            x1 = min(w, x0 + tile)
            patch = img_hwc[y0:y1, x0:x1, :]
            ph, pw, _ = patch.shape
            patch_in = pad_tile(patch, tile - ph, tile - pw)
            inp_tensor = np.ascontiguousarray(patch_in.transpose(2, 0, 1)[None, ...], dtype=np.float32)
            pred = ort_sess.run(None, {in_name: inp_tensor})[0]
            pred_hwc = np.clip(pred[0].transpose(1, 2, 0), 0.0, 1.0)[:ph, :pw, :]
            w_patch = win2d[:ph, :pw, :]
            out_acc[y0:y1, x0:x1, :] += pred_hwc * w_patch
            weight_acc[y0:y1, x0:x1, :] += w_patch
            done += 1
            pct = 0.15 + 0.80 * (done / max(1, total_tiles))
            print(f"PROGRESS:{pct:.3f}:{label_prefix}Tile {done}/{total_tiles} (NIND Neural Engine)...", flush=True)
    return np.clip(out_acc / weight_acc, 0.0, 1.0)

def process_one(model, device, use_fp16, inp, outp, luma, chroma, prefix):
    print(f"PROGRESS:0.050:{prefix}Reading 16-bit sRGB master...", flush=True)
    img, icc_bytes = load_image_float32(inp)
    if not hasattr(model, "supports_half"):
        in_ch = model.get_inputs()[0].shape[1]
        if in_ch == 3:
            denoised = tiled_denoise_rgb_onnx(model, img, label_prefix=prefix)
        else:
            denoised = tiled_denoise_bayer_onnx(model, img, label_prefix=prefix)
    else:
        denoised = tiled_denoise(model, img, device=device, use_fp16=use_fp16, tile_size=1024, overlap=96, label_prefix=prefix)
    final_img = blend_luma_chroma(img, denoised, luma, chroma)
    print(f"PROGRESS:0.960:{prefix}Saving 16-bit lossless TIFF...", flush=True)
    extra_tags = [(34675, "B", len(icc_bytes), icc_bytes, False)] if icc_bytes else []
    tifffile.imwrite(outp, np.round(final_img * 65535.0).astype(np.uint16), photometric="rgb", extratags=extra_tags)
    print("PROGRESS:1.000:Done", flush=True)

def main():
    if "--worker" in sys.argv:
        device = torch.device("mps" if torch.backends.mps.is_available() else "cpu")
        use_fp16 = (device.type == "mps")
        cached_weights = None
        model = None
        print("READY", flush=True)
        for line in sys.stdin:
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 6:
                continue
            inp, outp, weights, luma_s, chroma_s, prefix = parts[:6]
            try:
                if weights != cached_weights or model is None:
                    print(f"PROGRESS:0.100:{prefix}Loading AI weights on Apple Silicon GPU...", flush=True)
                    if weights.lower().endswith(".onnx"):
                        m = load_onnx_session(weights)
                    else:
                        m = ModelLoader().load_from_file(weights).eval().to(device)
                        if use_fp16 and getattr(m, "supports_half", True):
                            getattr(m, "model", m).half()
                    model = m
                    cached_weights = weights
                process_one(model, device, use_fp16, inp, outp, float(luma_s), float(chroma_s), prefix)
                print("OK", flush=True)
            except Exception as e:
                print(f"ERR:{e}", flush=True)
        return

    parser = argparse.ArgumentParser()
    parser.add_argument("--input", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--weights", required=True)
    parser.add_argument("--luma", type=float, default=0.85)
    parser.add_argument("--chroma", type=float, default=1.0)
    parser.add_argument("--prefix", type=str, default="")
    args = parser.parse_args()

    device = torch.device("mps" if torch.backends.mps.is_available() else "cpu")
    use_fp16 = (device.type == "mps")
    print(f"PROGRESS:0.100:{args.prefix}Loading AI weights on Apple Silicon GPU...", flush=True)
    if args.weights.lower().endswith(".onnx"):
        model = load_onnx_session(args.weights)
    else:
        model = ModelLoader().load_from_file(args.weights).eval().to(device)
        if use_fp16 and getattr(model, "supports_half", True):
            getattr(model, "model", model).half()
    process_one(model, device, use_fp16, args.input, args.output, args.luma, args.chroma, args.prefix)

if __name__ == "__main__":
    main()
PY_EOF
  echo "[ok]   Updated $PY_PATH"
else
  echo "[skip] run_denoise.py not found"
fi

# Restore 16-bit sRGB export for AI Denoise so colors match NIND/NAFNet/SCUNet training space
if [ -n "$SWIFT_AI_PATH" ]; then
  backup_file "$SWIFT_AI_PATH"
  python3 - "$SWIFT_AI_PATH" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8", errors="replace").read()
old = "let srgb = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpace(name: CGColorSpace.sRGB)!"
new = "let srgb = CGColorSpace(name: CGColorSpace.sRGB)!"
if old in s:
    open(p, "w", encoding="utf-8").write(s.replace(old, new, 1))
    print(f"[ok]   Restored sRGB export in {p} to match trained AI models")
else:
    print(f"[done] {p} already uses sRGB")
PY
fi

echo "Done. Backups saved in $BACKUP"
