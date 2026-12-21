#include <stddef.h>
int lens_archive(const char *path, void *context,
                 int (*consume)(void *, const unsigned char *, size_t));
