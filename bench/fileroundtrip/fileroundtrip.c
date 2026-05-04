#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static unsigned char* read_all(const char* path, size_t* len_out) {
    FILE* f = fopen(path, "rb");
    if (!f) return NULL;
    if (fseek(f, 0, SEEK_END) != 0) {
        fclose(f);
        return NULL;
    }
    long n = ftell(f);
    if (n < 0) {
        fclose(f);
        return NULL;
    }
    if (fseek(f, 0, SEEK_SET) != 0) {
        fclose(f);
        return NULL;
    }
    unsigned char* buf = NULL;
    if (n > 0) {
        buf = (unsigned char*)malloc((size_t)n);
        if (!buf) {
            fclose(f);
            return NULL;
        }
        if (fread(buf, 1, (size_t)n, f) != (size_t)n) {
            free(buf);
            fclose(f);
            return NULL;
        }
    }
    fclose(f);
    *len_out = (size_t)n;
    return buf;
}

static int write_all(const char* path, const unsigned char* bytes, size_t len) {
    FILE* f = fopen(path, "wb");
    if (!f) return 0;
    if (len > 0 && fwrite(bytes, 1, len, f) != len) {
        fclose(f);
        return 0;
    }
    if (ferror(f)) {
        fclose(f);
        return 0;
    }
    return fclose(f) == 0;
}

static uint32_t fnv1a32(const unsigned char* bytes, size_t len) {
    uint32_t h = 2166136261u;
    for (size_t i = 0; i < len; i++) {
        h ^= bytes[i];
        h *= 16777619u;
    }
    return h;
}

int main(void) {
    size_t source_len = 0;
    unsigned char* source = read_all("bench/fileroundtrip/input.txt", &source_len);
    if (source == NULL) return 1;
    if (!write_all(".zig-cache/bench/fileroundtrip.tmp", source, source_len)) {
        free(source);
        return 1;
    }

    size_t roundtrip_len = 0;
    unsigned char* roundtrip = read_all(".zig-cache/bench/fileroundtrip.tmp", &roundtrip_len);
    if (roundtrip == NULL) {
        free(source);
        return 1;
    }
    uint32_t h = fnv1a32(roundtrip, roundtrip_len);
    free(roundtrip);
    free(source);
    printf("%u\n", h);
    return 0;
}
