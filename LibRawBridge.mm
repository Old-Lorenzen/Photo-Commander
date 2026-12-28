#include "LibRawBridge.h"
#include <libraw/libraw.h>
#include <cstdlib>
#include <cstring>

bool pc_unpack_nef(const char* path, PCNEFData* out) {
    if (!path || !out) return false;
    LibRaw* rp = new LibRaw();
    if (rp->open_file(path) != LIBRAW_SUCCESS) { delete rp; return false; }
    if (rp->unpack() != LIBRAW_SUCCESS) { delete rp; return false; }
    rp->raw2image_ex(0);

    int rw = rp->imgdata.sizes.raw_width;
    int top = rp->imgdata.sizes.top_margin & ~1;
    int left = rp->imgdata.sizes.left_margin & ~1;
    int w = rp->imgdata.sizes.width & ~1;
    int h = rp->imgdata.sizes.height & ~1;
    if (w <= 0 || h <= 0 || !rp->imgdata.rawdata.raw_image) { delete rp; return false; }

    out->width = w;
    out->height = h;
    out->pixels = (uint16_t*)malloc((size_t)w * (size_t)h * sizeof(uint16_t));
    if (!out->pixels) { delete rp; return false; }

    for (int r = 0; r < h; ++r) {
        memcpy(out->pixels + (size_t)r * (size_t)w,
               rp->imgdata.rawdata.raw_image + (size_t)(r + top) * (size_t)rw + (size_t)left,
               (size_t)w * sizeof(uint16_t));
    }

    out->black = rp->imgdata.color.black;
    uint16_t peak = 0;
    for (size_t i = 0; i < (size_t)w * (size_t)h; i += 8) {
        if (out->pixels[i] > peak) peak = out->pixels[i];
    }
    uint32_t maxVal = rp->imgdata.color.maximum;
    if (maxVal == 0 || maxVal > 16383 || (peak <= 4095 && maxVal > 4095)) {
        maxVal = (peak > 4095) ? 16383 : 4095;
    }
    out->white = maxVal;

    float rMul = rp->imgdata.color.cam_mul[0];
    float gMul = rp->imgdata.color.cam_mul[1];
    float bMul = rp->imgdata.color.cam_mul[2];
    if (rMul > 0 && gMul > 0 && bMul > 0) {
        out->wb[0] = (double)gMul / (double)rMul;
        out->wb[1] = 1.0;
        out->wb[2] = (double)gMul / (double)bMul;
    } else {
        out->wb[0] = 0.52;
        out->wb[1] = 1.0;
        out->wb[2] = 0.68;
    }
    out->iso = (rp->imgdata.other.iso_speed > 0) ? rp->imgdata.other.iso_speed : 800.0;

    for (int i = 0; i < 3; ++i)
        for (int j = 0; j < 3; ++j)
            out->cm[i * 3 + j] = rp->imgdata.color.cam_xyz[i][j];

    delete rp;
    return true;
}

void pc_free_nef(PCNEFData* out) {
    if (out && out->pixels) {
        free(out->pixels);
        out->pixels = nullptr;
    }
}
