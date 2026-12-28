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
