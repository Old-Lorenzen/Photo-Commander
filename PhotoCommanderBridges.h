#import "LibRawBridge.h"
#import "LensOpticalBridge.h"
#import "WaveletDenoiseBridge.h"

#import "PanoramaBridge.h"

#import "DustDetectorBridge.h"

#import "HDRMergeBridge.h"
#import "StylizeBridge.h"

// RenderCore Rust Engine FFI
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
typedef struct { uint32_t width; uint32_t height; uint32_t channels; bool is_16bit; uint8_t *ptr; size_t len; } GcImageOut;
void *gc_session_open(const char *path_ptr, bool use_gpu);
void gc_session_free(void *ptr);
bool gc_render(void *sess_ptr, const char *edit_json, uint32_t long_edge, bool sixteen_bit, bool display_p3, GcImageOut *out);
void gc_buffer_free(uint8_t *ptr, size_t len);
char *gc_default_edit_json(bool is_raw);
void gc_string_free(char *s);
bool gc_model_installed(const char *model_id);
bool gc_fetch_model(const char *model_id);
