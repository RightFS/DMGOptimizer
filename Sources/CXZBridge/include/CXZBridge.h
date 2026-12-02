#ifndef CXZ_BRIDGE_H
#define CXZ_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    CXZ_FILTER_NONE = 0,
    CXZ_FILTER_ARM64 = 1,
    CXZ_FILTER_X86 = 2,
    CXZ_FILTER_DELTA = 3,
};

/* Filter parameter: byte start offset for BCJ, distance [1, 256] for Delta.
 * Check IDs mirror XZ (none=0, CRC32=1, CRC64=4, SHA256=10).
 * preset accepts liblzma's level [0,9] and optional extreme bit (1u << 31).
 * Initialize before customizing; a dictionary_size of zero keeps the preset's. */
typedef struct {
    uint32_t preset, dictionary_size, lc, lp, pb, nice_len, depth;
    uint32_t filter, filter_parameter, check;
} cxz_options;

/* The functions return zero on success, otherwise a liblzma status or bridge
 * error. On success output is owned by the caller; release with cxz_free. On
 * failure the output pointer is NULL. A NULL input is valid with size zero. */
int32_t cxz_options_init(cxz_options *config, uint32_t preset, uint32_t dictionary_size);
int32_t cxz_encode(const uint8_t *input, size_t input_size, const cxz_options *config,
                   uint8_t **output, size_t *output_size);
/* Decode complete XZ streams (including legal padding/concatenation) into
 * exactly expected_size bytes, or fail. Decoder memory is bounded. */
int32_t cxz_decode(const uint8_t *input, size_t input_size,
                   uint8_t **output, size_t expected_size);
void cxz_free(void *buffer);
const char *cxz_error(int32_t status);

#ifdef __cplusplus
}
#endif
#endif
