#include <stdint.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

extern int64_t sq_main(void);

typedef struct {
    char* ptr;
    int64_t len;
} SquidStr;

typedef struct SquidAllocator {
    void* (*alloc)(int64_t size);
    void (*free)(void* ptr);
} SquidAllocator;

static void* squid_libc_alloc(int64_t size) {
    if (size <= 0) {
        return NULL;
    }
    return malloc((size_t)size);
}

static void squid_libc_free(void* ptr) {
    free(ptr);
}

static SquidAllocator squid_c_allocator_singleton = {
    squid_libc_alloc,
    squid_libc_free,
};

SquidAllocator* squid_c_allocator(void) {
    return &squid_c_allocator_singleton;
}

void squid_str_oob_at(uint32_t span_start, uint32_t span_end, int64_t i, int64_t n) {
    (void)span_start;
    (void)span_end;
    fprintf(stderr, "runtime error: str_at oob: index %lld len %lld\n", (long long)i, (long long)n);
    exit(1);
}

void squid_str_oob_slice(uint32_t span_start, uint32_t span_end, int64_t s, int64_t e, int64_t n) {
    (void)span_start;
    (void)span_end;
    fprintf(stderr, "runtime error: str_slice oob: start %lld end %lld len %lld\n", (long long)s, (long long)e, (long long)n);
    exit(1);
}

void squid_alloc_failed(uint32_t span_start, uint32_t span_end) {
    (void)span_start;
    (void)span_end;
    fprintf(stderr, "runtime error: alloc_failed\n");
    exit(1);
}

void squid_fs_error(uint32_t span_start, uint32_t span_end, const char* path, int64_t pathlen, int err) {
    (void)span_start;
    (void)span_end;
    fprintf(stderr, "runtime error: fs_error: %.*s: %s\n", (int)pathlen, path, strerror(err));
    exit(1);
}

void squid_print(const char* ptr, int64_t len) {
    if (len > 0) {
        fwrite(ptr, 1, (size_t)len, stdout);
    }
    fputc('\n', stdout);
}

void squid_print_i64(int64_t n) {
    printf("%lld\n", (long long)n);
}

int64_t squid_now(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        return 0;
    }
    return (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
}

void squid_contract_violation(int32_t kind, uint32_t start, uint32_t end) {
    const char* clause = kind == 0 ? "requires" : "ensures";
    fprintf(stderr, "runtime error: contract_violation %s at %u..%u\n", clause, start, end);
    exit(1);
}

void squid_integer_overflow(uint32_t start, uint32_t end) {
    fprintf(stderr, "runtime error: integer_overflow at %u..%u\n", start, end);
    exit(1);
}

int32_t squid_str_eq(const char* a, int64_t alen, const char* b, int64_t blen) {
    if (alen != blen) {
        return 0;
    }
    if (alen == 0) {
        return 1;
    }
    return memcmp(a, b, (size_t)alen) == 0 ? 1 : 0;
}

int64_t squid_str_len(const char* ptr, int64_t len) {
    (void)ptr;
    return len;
}

int64_t squid_str_at(const char* ptr, int64_t len, int64_t i, uint32_t span_start, uint32_t span_end) {
    if (i < 0 || i >= len) {
        squid_str_oob_at(span_start, span_end, i, len);
    }
    return (unsigned char)ptr[i];
}

SquidStr squid_int_to_str(SquidAllocator* a, int64_t n, uint32_t span_start, uint32_t span_end) {
    int len = snprintf(NULL, 0, "%lld", (long long)n);
    if (len < 0) {
        squid_alloc_failed(span_start, span_end);
    }
    char* buf = (char*)a->alloc((int64_t)len + 1);
    if (buf == NULL) {
        squid_alloc_failed(span_start, span_end);
    }
    snprintf(buf, (size_t)len + 1, "%lld", (long long)n);
    return (SquidStr){ buf, (int64_t)len };
}

SquidStr squid_str_concat(
    SquidAllocator* a,
    const char* x,
    int64_t xlen,
    const char* y,
    int64_t ylen,
    uint32_t span_start,
    uint32_t span_end
) {
    if (xlen < 0 || ylen < 0 || xlen > INT64_MAX - ylen) {
        squid_alloc_failed(span_start, span_end);
    }
    const int64_t len = xlen + ylen;
    if (len == 0) {
        return (SquidStr){ NULL, 0 };
    }
    char* buf = (char*)a->alloc(len);
    if (buf == NULL) {
        squid_alloc_failed(span_start, span_end);
    }
    if (xlen > 0) {
        memcpy(buf, x, (size_t)xlen);
    }
    if (ylen > 0) {
        memcpy(buf + xlen, y, (size_t)ylen);
    }
    return (SquidStr){ buf, len };
}

SquidStr squid_str_slice(
    SquidAllocator* a,
    const char* s,
    int64_t len,
    int64_t start,
    int64_t end,
    uint32_t span_start,
    uint32_t span_end
) {
    if (start < 0 || end > len || start > end) {
        squid_str_oob_slice(span_start, span_end, start, end, len);
    }
    const int64_t out_len = end - start;
    if (out_len == 0) {
        return (SquidStr){ NULL, 0 };
    }
    char* buf = (char*)a->alloc(out_len);
    if (buf == NULL) {
        squid_alloc_failed(span_start, span_end);
    }
    memcpy(buf, s + start, (size_t)out_len);
    return (SquidStr){ buf, out_len };
}

void squid_str_free(SquidAllocator* a, const char* s, int64_t len) {
    if (s == NULL || len == 0) {
        return;
    }
    a->free((void*)s);
}

SquidStr squid_read_file(SquidAllocator* a, const char* path, int64_t pathlen, uint32_t span_start, uint32_t span_end) {
    char* pathz = (char*)a->alloc(pathlen + 1);
    if (pathz == NULL) {
        squid_alloc_failed(span_start, span_end);
    }
    if (pathlen > 0) {
        memcpy(pathz, path, (size_t)pathlen);
    }
    pathz[pathlen] = '\0';

    FILE* f = fopen(pathz, "rb");
    if (f == NULL) {
        int err = errno;
        a->free(pathz);
        squid_fs_error(span_start, span_end, path, pathlen, err);
    }

    if (fseek(f, 0, SEEK_END) != 0) {
        int err = errno;
        fclose(f);
        a->free(pathz);
        squid_fs_error(span_start, span_end, path, pathlen, err);
    }
    long file_len_long = ftell(f);
    if (file_len_long < 0) {
        int err = errno;
        fclose(f);
        a->free(pathz);
        squid_fs_error(span_start, span_end, path, pathlen, err);
    }
    if (fseek(f, 0, SEEK_SET) != 0) {
        int err = errno;
        fclose(f);
        a->free(pathz);
        squid_fs_error(span_start, span_end, path, pathlen, err);
    }

    int64_t file_len = (int64_t)file_len_long;
    if (file_len == 0) {
        fclose(f);
        a->free(pathz);
        return (SquidStr){ NULL, 0 };
    }

    char* buf = (char*)a->alloc(file_len);
    if (buf == NULL) {
        fclose(f);
        a->free(pathz);
        squid_alloc_failed(span_start, span_end);
    }

    size_t nread = fread(buf, 1, (size_t)file_len, f);
    if (nread != (size_t)file_len) {
        int err = ferror(f) ? errno : EIO;
        a->free(buf);
        fclose(f);
        a->free(pathz);
        squid_fs_error(span_start, span_end, path, pathlen, err);
    }

    fclose(f);
    a->free(pathz);
    return (SquidStr){ buf, file_len };
}

int main(int argc, char** argv) {
    (void)argc;
    (void)argv;
    squid_print_i64(sq_main());
    return 0;
}
