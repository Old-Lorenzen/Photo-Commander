import os, sys, cv2, torch, numpy as np
from PIL import Image, ImageFilter

os.environ["PYTORCH_ENABLE_MPS_FALLBACK"] = "1"
from simple_lama_inpainting import SimpleLama

device = torch.device("mps") if torch.backends.mps.is_available() else torch.device("cpu")
lama = SimpleLama(device=device)

def process_one(src_path: str, mask_path: str, out_path: str):
    img_bgr = cv2.imread(src_path, cv2.IMREAD_COLOR)
    m_raw = cv2.imread(mask_path, cv2.IMREAD_GRAYSCALE)
    if img_bgr is None or m_raw is None:
        return
    h, w = img_bgr.shape[:2]
    if m_raw.shape[:2] != (h, w):
        m_raw = cv2.resize(m_raw, (w, h), interpolation=cv2.INTER_LINEAR)

    # Close loops + dilate so object shadows disappear cleanly
    _, bin_m = cv2.threshold(m_raw, 20, 255, cv2.THRESH_BINARY)
    contours, _ = cv2.findContours(bin_m, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    cv2.drawContours(bin_m, contours, -1, 255, cv2.FILLED)
    kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (23, 23))
    bin_m = cv2.dilate(bin_m, kernel)

    ys, xs = np.where(bin_m > 0)
    if len(xs) == 0:
        cv2.imwrite(out_path, img_bgr)
        return

    # Crop padded ROI around the mask for 5x-15x faster inference
    x0, x1 = int(xs.min()), int(xs.max())
    y0, y1 = int(ys.min()), int(ys.max())
    bw, bh = x1 - x0 + 1, y1 - y0 + 1
    pad = max(160, int(max(bw, bh) * 0.75))

    cx0 = max(0, x0 - pad)
    cy0 = max(0, y0 - pad)
    cx1 = min(w, x1 + pad + 1)
    cy1 = min(h, y1 + pad + 1)

    crop_bgr = img_bgr[cy0:cy1, cx0:cx1]
    crop_mask = bin_m[cy0:cy1, cx0:cx1]

    # Cap inference patch size at 1024px on longest side for ultra-fast MPS execution
    ch, cw = crop_bgr.shape[:2]
    max_dim = max(cw, ch)
    scale = 1.0
    if max_dim > 1024:
        scale = 1024.0 / max_dim
        nw, nh = max(8, int(round(cw * scale))), max(8, int(round(ch * scale)))
        inf_bgr = cv2.resize(crop_bgr, (nw, nh), interpolation=cv2.INTER_AREA)
        inf_mask = cv2.resize(crop_mask, (nw, nh), interpolation=cv2.INTER_LINEAR)
    else:
        inf_bgr = crop_bgr
        inf_mask = crop_mask

    pil_img = Image.fromarray(cv2.cvtColor(inf_bgr, cv2.COLOR_BGR2RGB))
    pil_mask = Image.fromarray(inf_mask).filter(ImageFilter.GaussianBlur(radius=3))

    with torch.inference_mode():
        res_pil = lama(pil_img, pil_mask)

    res_bgr = cv2.cvtColor(np.array(res_pil), cv2.COLOR_RGB2BGR)
    if res_bgr.shape[:2] != (ch, cw):
        res_bgr = cv2.resize(res_bgr, (cw, ch), interpolation=cv2.INTER_LANCZOS4)

    # Smooth feathered blend strictly over the dilated mask region
    alpha = cv2.GaussianBlur(crop_mask.astype(np.float32) / 255.0, (15, 15), 0)[..., None]
    blended = (res_bgr.astype(np.float32) * alpha + crop_bgr.astype(np.float32) * (1.0 - alpha)).astype(np.uint8)
    img_bgr[cy0:cy1, cx0:cx1] = blended

    cv2.imwrite(out_path, img_bgr)

if "--worker" in sys.argv:
    sys.stdout.write("READY\n")
    sys.stdout.flush()
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        if line == "QUIT":
            break
        parts = line.split("\t")
        if len(parts) == 3:
            try:
                process_one(parts[0], parts[1], parts[2])
                sys.stdout.write("DONE\n")
            except Exception as e:
                sys.stdout.write(f"ERR:{e}\n")
            sys.stdout.flush()
else:
    process_one(sys.argv[1], sys.argv[2], sys.argv[3])
