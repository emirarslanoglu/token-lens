#include <stddef.h>

/// Whether `marker` appears anywhere in `data`. Compares its first and last
/// byte with 16 places at a time and looks closer only where both match.
int lens_contains(const unsigned char *data, size_t size, const unsigned char *marker, size_t length);
