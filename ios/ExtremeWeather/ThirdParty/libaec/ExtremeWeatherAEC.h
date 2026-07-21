#ifndef EXTREME_WEATHER_AEC_H
#define EXTREME_WEATHER_AEC_H

#include <stddef.h>
#include <stdint.h>

int extremeweather_aec_decode(
    const uint8_t *input,
    size_t input_size,
    uint8_t *output,
    size_t output_size,
    unsigned int bits_per_sample,
    unsigned int block_size,
    unsigned int reference_sample_interval,
    unsigned int flags);

#endif
