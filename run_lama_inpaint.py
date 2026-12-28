import os, sys, torch, numpy as np
os.environ["PYTORCH_ENABLE_MPS_FALLBACK"] = "1"
from PIL import Image
from simple_lama_inpainting import SimpleLama

def run_one(lama, img_path, mask_path, out_path):
    img = Image.open(img_path).convert("RGB")
    mask = Image.open(mask_path).convert("L")
    m_arr = np.array(mask)
    ys, xs = np.where(m_arr > 20)
    if len(xs) == 0:
        img.save(out_path); return
    pad = 160
    x1, y1 = max(0, int(xs.min()) - pad), max(0, int(ys.min()) - pad)
    x2, y2 = min(img.width, int(xs.max()) + pad), min(img.height, int(ys.max()) + pad)
    crop_img = img.crop((x1, y1, x2, y2))
    crop_mask = mask.crop((x1, y1, x2, y2))
    with torch.inference_mode():
        res = lama(crop_img, crop_mask).resize(crop_img.size, Image.Resampling.LANCZOS)
    img.paste(res, (x1, y1))
    img.save(out_path)

def main():
    dev = torch.device("mps") if torch.backends.mps.is_available() else torch.device("cpu")
    lama = SimpleLama(device=dev)
    if "--worker" in sys.argv:
        print("READY", flush=True)
        for line in sys.stdin:
            parts = line.rstrip("\n").split("\t")
            if len(parts) >= 3:
                try:
                    run_one(lama, parts[0], parts[1], parts[2])
                    print("OK", flush=True)
                except Exception as e:
                    print(f"ERR:{e}", flush=True)
        return
    run_one(lama, sys.argv[1], sys.argv[2], sys.argv[3])

if __name__ == "__main__":
    main()
