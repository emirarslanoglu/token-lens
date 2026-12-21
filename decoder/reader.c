
// Appended to the pinned Zstandard decoder. No decompressed file is created.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int lens_archive(const char *path, void *context,
                 int (*consume)(void *, const unsigned char *, size_t)) {
    const size_t chunk = 131072, limit = 16 * 1024 * 1024;
    FILE *file = fopen(path, "rb");
    if (!file) return 0;
    ZSTD_DStream *stream = ZSTD_createDStream();
    unsigned char *in = malloc(chunk), *out = malloc(chunk), *line = malloc(limit);
    size_t pending = 0, remaining = 1;
    int skipping = 0, ok = 0;
    if (!stream || !in || !out || !line || ZSTD_isError(ZSTD_initDStream(stream))) goto done;
    if (ZSTD_isError(ZSTD_DCtx_setParameter(stream, ZSTD_d_windowLogMax, 27))) goto done;
    for (;;) {
        size_t count = fread(in, 1, chunk, file);
        if (!count) break;
        ZSTD_inBuffer input = {in, count, 0};
        while (input.pos < input.size) {
            ZSTD_outBuffer output = {out, chunk, 0};
            remaining = ZSTD_decompressStream(stream, &output, &input);
            if (ZSTD_isError(remaining)) goto done;
            size_t pos = 0;
            while (pos < output.pos) {
                unsigned char *nl = memchr(out + pos, '\n', output.pos - pos);
                size_t len = nl ? (size_t)(nl - (out + pos)) : output.pos - pos;
                if (len > limit - pending) skipping = 1;
                if (!skipping) {
                    memcpy(line + pending, out + pos, len);
                    pending += len;
                }
                pos += len;
                if (nl) {
                    if (!skipping && pending && !consume(context, line, pending)) goto done;
                    pending = 0;
                    skipping = 0;
                    ++pos;
                }
            }
        }
    }
    ok = !ferror(file) && remaining == 0;
done:
    ZSTD_freeDStream(stream);
    fclose(file);
    free(in); free(out); free(line);
    return ok;
}
