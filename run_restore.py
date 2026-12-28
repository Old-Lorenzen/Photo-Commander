import sys, os, argparse, types
os.environ.setdefault("PYTORCH_ENABLE_MPS_FALLBACK", "1")
# torchvision >= 0.17 dropped transforms.functional_tensor, which basicsr (GFPGAN) imports.
# This shim used to be unconditional: if torchvision itself failed, the whole restore died.
try:
    import torchvision.transforms.functional as _tv_f
    if "torchvision.transforms.functional_tensor" not in sys.modules:
        _ft = types.ModuleType("torchvision.transforms.functional_tensor")
        for _k in dir(_tv_f):
            setattr(_ft, _k, getattr(_tv_f, _k))
        sys.modules["torchvision.transforms.functional_tensor"] = _ft
except Exception as _exc:
    print(f"torchvision shim skipped: {_exc}", file=sys.stderr, flush=True)

import cv2
import numpy as np
import torch

def remove_grain(img, strength):
    """Edge-preserving grain removal: bilateral luma pass + median chroma pass."""
    if strength <= 0.01:
        return img
    ycrcb = cv2.cvtColor(img, cv2.COLOR_BGR2YCrCb)
    y, cr, cb = cv2.split(ycrcb)
    d = 5 if strength < 0.5 else 7
    y = cv2.bilateralFilter(y, d, 18 + strength * 45, 4 + strength * 6)
    y = cv2.bilateralFilter(y, d, (18 + strength * 45) * 0.6, (4 + strength * 6) * 0.8)
    k = 3 if strength < 0.6 else 5
    cr = cv2.medianBlur(cr, k)
    cb = cv2.medianBlur(cb, k)
    out = cv2.cvtColor(cv2.merge([y, cr, cb]), cv2.COLOR_YCrCb2BGR)
    return cv2.addWeighted(out, strength, img, 1.0 - strength, 0)


def restore_image(inp, outp, weights_path, scratch_strength, defade_strength, face_strength, upscale, grain_strength=0.0):
    img = cv2.imread(inp, cv2.IMREAD_COLOR)
    if img is None:
        sys.exit(1)

    orig = img.copy()

    # 0. Fjern korn/støj foerst, saa ridserne kan detekteres uden at kornet maskerer dem
    img = remove_grain(img, grain_strength)

    # 1. Automatisk fjernelse af ridser og støv (morphological top-hat/black-hat + Telea inpaint)
    if scratch_strength > 0.01:
        gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
        ksize = 7 if scratch_strength < 0.6 else 11
        kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (ksize, ksize))
        white_spots = cv2.morphologyEx(gray, cv2.MORPH_TOPHAT, kernel)
        dark_scratches = cv2.morphologyEx(gray, cv2.MORPH_BLACKHAT, kernel)
        thresh = int(max(18, 65 - scratch_strength * 45))
        _, m1 = cv2.threshold(white_spots, thresh, 255, cv2.THRESH_BINARY)
        _, m2 = cv2.threshold(dark_scratches, thresh, 255, cv2.THRESH_BINARY)
        mask = cv2.bitwise_or(m1, m2)
        # Behold kun tynde/punktformede komponenter: oejne, ansigter og tekst blev ellers
        # inpaintedet vaek, hvilket gav udtværede ansigter.
        n, labels, stats, _ = cv2.connectedComponentsWithStats(mask, connectivity=8)
        keep = np.zeros_like(mask)
        hh, ww = gray.shape
        max_area = max(12, int(hh * ww * 0.0004))
        for i in range(1, n):
            _x, _y, bw, bh, area = stats[i]
            if area > max_area:
                continue
            elongation = max(bw, bh) / max(1, min(bw, bh))
            if area >= 3 or elongation >= 3.0:
                keep[labels == i] = 255
        mask = cv2.dilate(keep, np.ones((3, 3), np.uint8), iterations=1)
        if np.count_nonzero(mask) > 0:
            repaired = cv2.inpaint(img, mask, 3, cv2.INPAINT_TELEA)
            img = cv2.addWeighted(repaired, scratch_strength, img, 1.0 - scratch_strength, 0)

    # 2. De-fade & Farve-/Kontrastgendannelse (CLAHE i LAB + per-kanal auto-levels mod gulstik)
    if defade_strength > 0.01:
        balanced = img.copy().astype(np.float32)
        # Grey-world: et falmet print er sjaeldent neutralt i gennemsnit.
        ch_means = balanced.reshape(-1, 3).mean(axis=0)
        grey = float(ch_means.mean())
        if grey > 1.0:
            gains = np.clip(grey / np.maximum(ch_means, 1.0), 0.85, 1.18)
            balanced *= gains[None, None, :]
        # Levels are applied in LAB-L (luminance) only: per-channel RGB stretching on a low-contrast
        # scan squashed everything towards mid-grey and re-introduced a cast. "Fade" in a print is
        # mostly a loss of L range, so expanding L is what actually restores it.
        _lab = cv2.cvtColor(balanced.astype(np.uint8), cv2.COLOR_BGR2LAB)
        _l, _a, _b = cv2.split(_lab)
        _lo, _hi = np.percentile(_l, (1.0, 99.0))
        if _hi > _lo + 5:
            # Stretch AROUND the original mid-point so the print keeps its brightness instead of
            # collapsing to the lower half of the range (which made every restore look muddy).
            _mid = float(np.mean(_l))
            _scaled = ( _l.astype(np.float32) - _lo) * (255.0 / (_hi - _lo))
            _l = np.clip(_scaled + (_mid - float(np.mean(_scaled))), 0, 255).astype(np.uint8)
        balanced = cv2.cvtColor(cv2.merge([_l, _a, _b]), cv2.COLOR_LAB2BGR).astype(np.uint8)
        lab = cv2.cvtColor(balanced, cv2.COLOR_BGR2LAB)
        l, a, b = cv2.split(lab)
        # CLAHE was re-introducing grain on every flat area: measure the residual noise in the
        # L channel and damp the clip limit for noisy/grainy scans, then soften what it adds.
        lf = l.astype(np.float32)
        noise = float(np.abs(lf - cv2.GaussianBlur(lf, (5, 5), 0)).mean())
        noise_scale = float(np.clip(1.0 - noise / 8.0, 0.25, 1.0))
        clahe = cv2.createCLAHE(clipLimit=(1.4 + defade_strength * 0.9) * noise_scale, tileGridSize=(8, 8))
        l = clahe.apply(l)
        if noise > 2.0:
            l = cv2.bilateralFilter(l, 5, 12 + noise * 2.0, 4)
        # Neutraliser kraftigt gul/blå eller rød/grøn farvestik i gamle scanninger
        a = np.clip(a.astype(np.float32) - (np.mean(a) - 128.0) * 0.45 * defade_strength, 0, 255).astype(np.uint8)
        b = np.clip(b.astype(np.float32) - (np.mean(b) - 128.0) * 0.45 * defade_strength, 0, 255).astype(np.uint8)
        defaded = cv2.cvtColor(cv2.merge([l, a, b]), cv2.COLOR_LAB2BGR)
        img = cv2.addWeighted(defaded, defade_strength, img, 1.0 - defade_strength, 0)

    # 3. Ansigts- & detaljegendannelse (GFPGANv1.4 hvis tilgængelig + opskalering)
    if (face_strength > 0.01 or upscale > 1) and os.path.exists(weights_path):
        try:
            # PyTorch >= 2.6 defaults torch.load to weights_only=True, which rejects the GFPGAN
            # checkpoint ("Unsupported operand"). Restore the old behaviour for these trusted,
            # locally bundled weights.
            _orig_load = torch.load
            def _trusted_load(*a, **kw):
                kw.setdefault("weights_only", False)
                return _orig_load(*a, **kw)
            torch.load = _trusted_load
            # A truncated/failed download leaves an HTML page instead of weights; say so plainly.
            with open(weights_path, "rb") as _wf:
                if _wf.read(1) != b"\x80":
                    raise RuntimeError(f"{weights_path} is not a PyTorch checkpoint (re-download it)")
            from gfpgan import GFPGANer
            device = torch.device("mps" if torch.backends.mps.is_available() else "cpu")
            restorer = GFPGANer(
                model_path=weights_path,
                upscale=upscale,
                arch="clean",
                channel_multiplier=2,
                bg_upsampler=None,
                device=device
            )
            _, _, restored_img = restorer.enhance(
                img,
                has_aligned=False,
                only_center_face=False,
                paste_back=True,
                weight=max(0.0, min(1.0, face_strength))
            )
            if restored_img is not None:
                img = restored_img
        except Exception as e:
            print(f"GFPGAN fallback ({type(e).__name__}): {e}", file=sys.stderr, flush=True)
            if upscale > 1:
                h, w = img.shape[:2]
                img = cv2.resize(img, (w * upscale, h * upscale), interpolation=cv2.INTER_LANCZOS4)
    elif upscale > 1:
        h, w = img.shape[:2]
        img = cv2.resize(img, (w * upscale, h * upscale), interpolation=cv2.INTER_LANCZOS4)

    os.makedirs(os.path.dirname(outp), exist_ok=True)
    cv2.imwrite(outp, img)

if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--input", required=True)
    p.add_argument("--output", required=True)
    p.add_argument("--weights", required=True)
    p.add_argument("--grain", type=float, default=0.0)
    p.add_argument("--scratch", type=float, default=0.5)
    p.add_argument("--defade", type=float, default=0.7)
    p.add_argument("--face", type=float, default=0.8)
    p.add_argument("--upscale", type=int, default=1)
    args = p.parse_args()
    restore_image(args.input, args.output, args.weights, args.scratch, args.defade, args.face, args.upscale, args.grain)
