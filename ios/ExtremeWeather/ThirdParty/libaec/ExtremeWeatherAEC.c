#include "ExtremeWeatherAEC.h"
#include "libaec.h"

#include <string.h>

int extremeweather_aec_decode(
    const uint8_t *input,
    size_t input_size,
    uint8_t *output,
    size_t output_size,
    unsigned int bits_per_sample,
    unsigned int block_size,
    unsigned int reference_sample_interval,
    unsigned int flags)
{
    struct aec_stream stream;
    memset(&stream, 0, sizeof(stream));
    stream.next_in = input;
    stream.avail_in = input_size;
    stream.next_out = output;
    stream.avail_out = output_size;
    stream.bits_per_sample = bits_per_sample;
    stream.block_size = block_size;
    stream.rsi = reference_sample_interval;
    stream.flags = flags;
    return aec_buffer_decode(&stream);
}
