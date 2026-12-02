#include "CXZBridge.h"

#include <lzma.h>
#include <stdlib.h>

#if !defined(LZMA_FILTER_ARM64)
#error "CXZBridge requires XZ Utils 5.4 or newer with the ARM64 BCJ filter"
#endif

#define CXZ_SIZE_MISMATCH (-1)
#define CXZ_DECODE_LIMIT (UINT64_C(128) << 20)

int32_t cxz_options_init(cxz_options *config, uint32_t preset, uint32_t dictionary_size)
{
    lzma_options_lzma opts;
    if (!config || lzma_lzma_preset(&opts, preset))
        return LZMA_OPTIONS_ERROR;
    *config = (cxz_options){
        .preset = preset,
        .dictionary_size = dictionary_size ? dictionary_size : opts.dict_size,
        .lc = opts.lc,
        .lp = opts.lp,
        .pb = opts.pb,
        .nice_len = opts.nice_len,
        .depth = opts.depth,
    };
    return LZMA_OK;
}

int32_t cxz_encode(const uint8_t *input, size_t input_size, const cxz_options *config,
                   uint8_t **output, size_t *output_size)
{
    if (output) *output = NULL;
    if (output_size) *output_size = 0;
    if (!output || !output_size || (!input && input_size) || !config)
        return LZMA_PROG_ERROR;

    lzma_options_lzma options;
    if (lzma_lzma_preset(&options, config->preset))
        return LZMA_OPTIONS_ERROR;
    if (config->dictionary_size) options.dict_size = config->dictionary_size;
    options.lc = config->lc;
    options.lp = config->lp;
    options.pb = config->pb;
    options.nice_len = config->nice_len;
    options.depth = config->depth;

    lzma_options_bcj bcj = { .start_offset = config->filter_parameter };
    lzma_options_delta delta = { .type = LZMA_DELTA_TYPE_BYTE, .dist = config->filter_parameter };
    lzma_filter filters[3];
    size_t count = 0;
    switch (config->filter) {
    case CXZ_FILTER_NONE:
        break;
    case CXZ_FILTER_ARM64:
        filters[count++] = (lzma_filter){ LZMA_FILTER_ARM64, &bcj };
        break;
    case CXZ_FILTER_X86:
        filters[count++] = (lzma_filter){ LZMA_FILTER_X86, &bcj };
        break;
    case CXZ_FILTER_DELTA:
        filters[count++] = (lzma_filter){ LZMA_FILTER_DELTA, &delta };
        break;
    default:
        return LZMA_OPTIONS_ERROR;
    }
    filters[count++] = (lzma_filter){ LZMA_FILTER_LZMA2, &options };
    filters[count] = (lzma_filter){ LZMA_VLI_UNKNOWN, NULL };

    size_t bound = lzma_stream_buffer_bound(input_size);
    if (!bound) return LZMA_MEM_ERROR;
    uint8_t *buffer = malloc(bound);
    if (!buffer) return LZMA_MEM_ERROR;

    /* Streaming container encoder matches xz -T1 stdin block headers. The
     * one-shot lzma_stream_buffer_encode can rewrite incompressible streams
     * with a different chain and embeds sizes that xz -T1 does not write. */
    lzma_stream stream = LZMA_STREAM_INIT;
    lzma_ret ret = lzma_stream_encoder(&stream, filters, (lzma_check)config->check);
    if (ret == LZMA_OK) {
        stream.next_in = input;
        stream.avail_in = input_size;
        stream.next_out = buffer;
        stream.avail_out = bound;
        while ((ret = lzma_code(&stream, LZMA_FINISH)) == LZMA_OK) {
            if (stream.avail_out) continue;
            if (bound > SIZE_MAX / 2) {
                ret = LZMA_MEM_ERROR;
                break;
            }
            uint8_t *larger = realloc(buffer, bound * 2);
            if (!larger) {
                ret = LZMA_MEM_ERROR;
                break;
            }
            buffer = larger;
            stream.next_out = buffer + bound;
            stream.avail_out = bound;
            bound *= 2;
        }
        if (ret == LZMA_STREAM_END) {
            *output_size = bound - stream.avail_out;
            *output = buffer;
            ret = LZMA_OK;
        }
    }
    lzma_end(&stream);
    if (ret != LZMA_OK) free(buffer);
    return (int32_t)ret;
}

int32_t cxz_decode(const uint8_t *input, size_t input_size,
                   uint8_t **output, size_t expected_size)
{
    if (output) *output = NULL;
    if (!output || (!input && input_size) || expected_size == SIZE_MAX)
        return LZMA_PROG_ERROR;
    const size_t capacity = expected_size + 1;
    uint8_t *buffer = malloc(capacity);
    if (!buffer) return LZMA_MEM_ERROR;

    lzma_stream stream = LZMA_STREAM_INIT;
    int32_t status = (int32_t)lzma_stream_decoder(&stream, CXZ_DECODE_LIMIT,
                                         LZMA_CONCATENATED | LZMA_TELL_UNSUPPORTED_CHECK);
    if (status == LZMA_OK) {
        stream.next_in = input;
        stream.avail_in = input_size;
        stream.next_out = buffer;
        stream.avail_out = capacity;
        do {
            status = (int32_t)lzma_code(&stream, LZMA_FINISH);
        } while (status == LZMA_OK && stream.avail_out);
        if (status == LZMA_STREAM_END || !stream.avail_out) {
            status = capacity - stream.avail_out == expected_size && status == LZMA_STREAM_END
                ? LZMA_OK : CXZ_SIZE_MISMATCH;
        }
    }
    lzma_end(&stream);
    if (status == LZMA_OK) *output = buffer;
    else free(buffer);
    return status;
}

void cxz_free(void *buffer)
{
    free(buffer);
}

const char *cxz_error(int32_t status)
{
    switch (status) {
    case LZMA_OK: return "success";
    case LZMA_UNSUPPORTED_CHECK: return "unsupported XZ integrity check";
    case LZMA_MEM_ERROR: return "XZ allocation failed";
    case LZMA_MEMLIMIT_ERROR: return "XZ decoder memory limit exceeded";
    case LZMA_FORMAT_ERROR: return "input is not an XZ stream";
    case LZMA_OPTIONS_ERROR: return "unsupported XZ options";
    case LZMA_DATA_ERROR: return "corrupt XZ stream";
    case LZMA_BUF_ERROR: return "incomplete XZ stream or insufficient buffer";
    case LZMA_PROG_ERROR: return "invalid XZ bridge arguments";
    case CXZ_SIZE_MISMATCH: return "decoded XZ size mismatch";
    default: return "unknown XZ error";
    }
}
