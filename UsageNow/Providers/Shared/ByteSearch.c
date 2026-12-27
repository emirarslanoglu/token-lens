// In C because a Swift loop over vectors is only fast with the optimizer on:
// in a Debug build it takes many times longer than memmem.
#include <stdint.h>
#include <string.h>
#include "ByteSearch.h"

typedef uint8_t bytes16 __attribute__((vector_size(16)));

int lens_contains(const unsigned char *data, size_t size, const unsigned char *marker, size_t length) {
    if (length == 0) return 1;
    if (size < length) return 0;
    const unsigned char first = marker[0], last = marker[length - 1];
    // Every place the marker could start at.
    const size_t places = size - length + 1;
    size_t at = 0;
    for (; at + 16 <= places; at += 16) {
        bytes16 starts, ends;
        memcpy(&starts, data + at, 16);
        memcpy(&ends, data + at + length - 1, 16);
        const bytes16 match = (bytes16)(starts == first) & (bytes16)(ends == last);
        uint64_t half[2];
        memcpy(half, &match, 16);
        if ((half[0] | half[1]) == 0) continue;
        for (size_t i = 0; i < 16; ++i)
            if (match[i] && memcmp(data + at + i, marker, length) == 0) return 1;
    }
    for (; at < places; ++at)
        if (data[at] == first && memcmp(data + at, marker, length) == 0) return 1;
    return 0;
}
