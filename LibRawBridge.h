#pragma once
#include <stdint.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct {
    uint16_t* pixels;
    int width;
    int height;
    uint32_t black;
    uint32_t white;
    double wb[3];
    double cm[9];
    double iso;
} PCNEFData;
bool pc_unpack_nef(const char* path, PCNEFData* out);
void pc_free_nef(PCNEFData* out);
#ifdef __cplusplus
}
#endif
