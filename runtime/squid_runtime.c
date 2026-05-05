#include "squid_runtime.h"

#include <errno.h>
#include <math.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char** environ;

static void* squid_libc_alloc(int64_t size) {
    if (size <= 0) {
        return NULL;
    }
    return malloc((size_t)size);
}

static void squid_libc_free(void* ptr) {
    free(ptr);
}

static void* squid_libc_realloc(void* ptr, int64_t old_size, int64_t new_size) {
    (void)old_size;
    if (new_size <= 0) {
        free(ptr);
        return NULL;
    }
    return realloc(ptr, (size_t)new_size);
}

static SquidAllocator squid_c_allocator_singleton = {
    squid_libc_alloc,
    squid_libc_free,
    squid_libc_realloc,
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

void squid_divide_by_zero(uint32_t span_start, uint32_t span_end) {
    fprintf(stderr, "runtime error: divide_by_zero at %u..%u\n", span_start, span_end);
    fflush(stderr);
    _exit(1);
}

void squid_division_overflow(uint32_t span_start, uint32_t span_end) {
    fprintf(stderr, "runtime error: division_overflow at %u..%u\n", span_start, span_end);
    fflush(stderr);
    _exit(1);
}

void squid_shift_out_of_range(uint32_t span_start, uint32_t span_end) {
    fprintf(stderr, "runtime error: shift_out_of_range at %u..%u\n", span_start, span_end);
    fflush(stderr);
    _exit(1);
}

void squid_spawn_process_empty_argv(uint32_t span_start, uint32_t span_end) {
    fprintf(stderr, "runtime error: spawn_process_empty_argv at %u..%u\n", span_start, span_end);
    fflush(stderr);
    _exit(1);
}

void squid_spawn_process_failed(uint32_t span_start, uint32_t span_end) {
    fprintf(stderr, "runtime error: spawn_process_failed at %u..%u\n", span_start, span_end);
    fflush(stderr);
    _exit(1);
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

int32_t squid_str_starts_with(const char* s_ptr, int64_t s_len, const char* p_ptr, int64_t p_len) {
    if (p_len > s_len) {
        return 0;
    }
    if (p_len == 0) {
        return 1;
    }
    return memcmp(s_ptr, p_ptr, (size_t)p_len) == 0 ? 1 : 0;
}

int32_t squid_str_ends_with(const char* s_ptr, int64_t s_len, const char* p_ptr, int64_t p_len) {
    if (p_len > s_len) {
        return 0;
    }
    if (p_len == 0) {
        return 1;
    }
    return memcmp(s_ptr + (s_len - p_len), p_ptr, (size_t)p_len) == 0 ? 1 : 0;
}

int64_t squid_str_index_of(const char* s_ptr, int64_t s_len, const char* n_ptr, int64_t n_len) {
    if (n_len == 0) {
        return 0;
    }
    if (n_len > s_len) {
        return -1;
    }
    for (int64_t i = 0; i + n_len <= s_len; i++) {
        if (memcmp(s_ptr + i, n_ptr, (size_t)n_len) == 0) {
            return i;
        }
    }
    return -1;
}

int64_t squid_str_to_int(const char* s_ptr, int64_t s_len, int32_t* out_tag) {
    if (s_len <= 0) {
        *out_tag = 0;
        return 0;
    }

    int64_t i = 0;
    int negative = 0;
    if (s_ptr[0] == '-' || s_ptr[0] == '+') {
        negative = s_ptr[0] == '-';
        i = 1;
        if (i == s_len) {
            *out_tag = 0;
            return 0;
        }
    }

    uint64_t acc = 0;
    const uint64_t positive_limit = (uint64_t)INT64_MAX;
    const uint64_t limit = negative ? positive_limit + 1ULL : positive_limit;
    for (; i < s_len; i++) {
        unsigned char c = (unsigned char)s_ptr[i];
        if (c < '0' || c > '9') {
            *out_tag = 0;
            return 0;
        }
        uint64_t digit = (uint64_t)(c - '0');
        if (acc > (limit - digit) / 10ULL) {
            *out_tag = negative ? 2 : 1;
            return 0;
        }
        acc = acc * 10ULL + digit;
    }

    *out_tag = -1;
    if (negative) {
        if (acc == limit) {
            return INT64_MIN;
        }
        return -(int64_t)acc;
    }
    return (int64_t)acc;
}

static int32_t squid_ascii_is_digit(unsigned char c) {
    return c >= '0' && c <= '9';
}

double squid_str_to_float(const char* s_ptr, int64_t s_len, int32_t* out_tag) {
    if (s_len <= 0 || (s_ptr == NULL && s_len > 0)) {
        *out_tag = 0;
        return 0.0;
    }

    int64_t i = 0;
    int negative = 0;
    if (s_ptr[0] == '-' || s_ptr[0] == '+') {
        negative = s_ptr[0] == '-';
        i = 1;
        if (i == s_len) {
            *out_tag = 0;
            return 0.0;
        }
    }

    int64_t int_digits = 0;
    int mantissa_nonzero = 0;
    while (i < s_len && squid_ascii_is_digit((unsigned char)s_ptr[i])) {
        int_digits++;
        mantissa_nonzero = mantissa_nonzero || s_ptr[i] != '0';
        i++;
    }
    if (int_digits == 0) {
        *out_tag = 0;
        return 0.0;
    }

    if (i < s_len && s_ptr[i] == '.') {
        i++;
        const int64_t frac_start = i;
        while (i < s_len && squid_ascii_is_digit((unsigned char)s_ptr[i])) {
            mantissa_nonzero = mantissa_nonzero || s_ptr[i] != '0';
            i++;
        }
        if (i == frac_start) {
            *out_tag = 0;
            return 0.0;
        }
    }

    int has_negative_exponent = 0;
    if (i < s_len && (s_ptr[i] == 'e' || s_ptr[i] == 'E')) {
        i++;
        if (i < s_len && (s_ptr[i] == '+' || s_ptr[i] == '-')) {
            has_negative_exponent = s_ptr[i] == '-';
            i++;
        }
        const int64_t exp_start = i;
        while (i < s_len && squid_ascii_is_digit((unsigned char)s_ptr[i])) {
            i++;
        }
        if (i == exp_start) {
            *out_tag = 0;
            return 0.0;
        }
    }

    if (i != s_len) {
        *out_tag = 0;
        return 0.0;
    }

    // Stack-allocated NUL-terminated copy. SQUID.md "no hidden allocations"
    // rule means we cannot malloc here — the builtin is declared effect-free
    // (no `!alloc`). 256 bytes is enough for any reasonable IEEE 754 decimal
    // representation (sign + ~17 mantissa digits + decimal point + 'e' + sign
    // + 4 exponent digits = ~25 chars). Reject longer inputs to keep the
    // path strictly stack-bounded.
    char buf[256];
    if (s_len >= (int64_t)sizeof(buf)) {
        *out_tag = 0;
        return 0.0;
    }
    memcpy(buf, s_ptr, (size_t)s_len);
    buf[s_len] = '\0';

    errno = 0;
    char* end = NULL;
    double value = strtod(buf, &end);
    const int parse_errno = errno;
    const int consumed_all = end != NULL && end == buf + s_len;

    if (!consumed_all) {
        *out_tag = 0;
        return 0.0;
    }
    if (isnan(value)) {
        *out_tag = 0;
        return 0.0;
    }
    if (!isfinite(value)) {
        *out_tag = signbit(value) || negative ? 2 : 1;
        return 0.0;
    }
    if (parse_errno == ERANGE && value == 0.0 && mantissa_nonzero && has_negative_exponent) {
        *out_tag = 2;
        return 0.0;
    }

    *out_tag = -1;
    return value;
}

double squid_float_inf(void) {
    return INFINITY;
}

double squid_float_neg_inf(void) {
    return -INFINITY;
}

double squid_float_nan(void) {
    return NAN;
}

static int32_t squid_utf8_is_continuation(unsigned char byte) {
    return (byte & 0xC0u) == 0x80u;
}

static int32_t squid_utf8_decode_at(const char* s_ptr, int64_t s_len, int64_t byte_idx, int64_t* out_codepoint, int64_t* out_width) {
    if (s_len < 0 || byte_idx < 0 || byte_idx >= s_len || (s_ptr == NULL && s_len > 0)) {
        return 0;
    }

    const unsigned char b0 = (unsigned char)s_ptr[byte_idx];
    if (b0 <= 0x7Fu) {
        *out_codepoint = (int64_t)b0;
        *out_width = 1;
        return 1;
    }

    if ((b0 & 0xE0u) == 0xC0u) {
        if (s_len - byte_idx < 2) {
            return 0;
        }
        const unsigned char b1 = (unsigned char)s_ptr[byte_idx + 1];
        if (!squid_utf8_is_continuation(b1)) {
            return 0;
        }
        const int64_t codepoint = (int64_t)(((uint32_t)(b0 & 0x1Fu) << 6) | (uint32_t)(b1 & 0x3Fu));
        if (codepoint < 0x80) {
            return 0;
        }
        *out_codepoint = codepoint;
        *out_width = 2;
        return 1;
    }

    if ((b0 & 0xF0u) == 0xE0u) {
        if (s_len - byte_idx < 3) {
            return 0;
        }
        const unsigned char b1 = (unsigned char)s_ptr[byte_idx + 1];
        const unsigned char b2 = (unsigned char)s_ptr[byte_idx + 2];
        if (!squid_utf8_is_continuation(b1) || !squid_utf8_is_continuation(b2)) {
            return 0;
        }
        const int64_t codepoint =
            (int64_t)(((uint32_t)(b0 & 0x0Fu) << 12) | ((uint32_t)(b1 & 0x3Fu) << 6) | (uint32_t)(b2 & 0x3Fu));
        if (codepoint < 0x800 || (codepoint >= 0xD800 && codepoint <= 0xDFFF)) {
            return 0;
        }
        *out_codepoint = codepoint;
        *out_width = 3;
        return 1;
    }

    if ((b0 & 0xF8u) == 0xF0u) {
        if (s_len - byte_idx < 4) {
            return 0;
        }
        const unsigned char b1 = (unsigned char)s_ptr[byte_idx + 1];
        const unsigned char b2 = (unsigned char)s_ptr[byte_idx + 2];
        const unsigned char b3 = (unsigned char)s_ptr[byte_idx + 3];
        if (!squid_utf8_is_continuation(b1) || !squid_utf8_is_continuation(b2) || !squid_utf8_is_continuation(b3)) {
            return 0;
        }
        const int64_t codepoint =
            (int64_t)(((uint32_t)(b0 & 0x07u) << 18) | ((uint32_t)(b1 & 0x3Fu) << 12) | ((uint32_t)(b2 & 0x3Fu) << 6) | (uint32_t)(b3 & 0x3Fu));
        if (codepoint < 0x10000 || codepoint > 0x10FFFF) {
            return 0;
        }
        *out_codepoint = codepoint;
        *out_width = 4;
        return 1;
    }

    return 0;
}

int64_t squid_str_codepoint_at(const char* s_ptr, int64_t s_len, int64_t byte_idx, int32_t* out_present) {
    int64_t codepoint = 0;
    int64_t width = 0;
    if (!squid_utf8_decode_at(s_ptr, s_len, byte_idx, &codepoint, &width)) {
        *out_present = 0;
        return 0;
    }
    (void)width;
    *out_present = 1;
    return codepoint;
}

int64_t squid_str_codepoint_byte_count(const char* s_ptr, int64_t s_len, int64_t byte_idx) {
    int64_t codepoint = 0;
    int64_t width = 0;
    if (!squid_utf8_decode_at(s_ptr, s_len, byte_idx, &codepoint, &width)) {
        return 0;
    }
    (void)codepoint;
    return width;
}

int32_t squid_str_is_valid_utf8(const char* s_ptr, int64_t s_len) {
    if (s_len < 0 || (s_ptr == NULL && s_len > 0)) {
        return 0;
    }
    int64_t i = 0;
    while (i < s_len) {
        int64_t codepoint = 0;
        int64_t width = 0;
        if (!squid_utf8_decode_at(s_ptr, s_len, i, &codepoint, &width)) {
            return 0;
        }
        (void)codepoint;
        i += width;
    }
    return 1;
}

int64_t squid_str_codepoint_count(const char* s_ptr, int64_t s_len) {
    if (s_len < 0 || (s_ptr == NULL && s_len > 0)) {
        return 0;
    }
    int64_t i = 0;
    int64_t count = 0;
    while (i < s_len) {
        int64_t codepoint = 0;
        int64_t width = 0;
        if (!squid_utf8_decode_at(s_ptr, s_len, i, &codepoint, &width)) {
            return 0;
        }
        (void)codepoint;
        i += width;
        count += 1;
    }
    return count;
}

void squid_str_split_empty_sep(uint32_t span_start, uint32_t span_end) {
    fprintf(stderr, "runtime error: str_split_empty_sep at %u..%u\n", span_start, span_end);
    fflush(stderr);
    _exit(1);
}

SquidVecHeader* squid_str_split(
    SquidAllocator* a,
    const char* src_ptr,
    int64_t src_len,
    const char* sep_ptr,
    int64_t sep_len,
    uint32_t span_start,
    uint32_t span_end
) {
    if (sep_len == 0) {
        squid_str_split_empty_sep(span_start, span_end);
    }

    SquidVecHeader* out = squid_vec_new(a, (int64_t)sizeof(SquidStr), span_start, span_end);
    int64_t start = 0;
    while (1) {
        const char* cursor = src_ptr == NULL ? NULL : src_ptr + start;
        int64_t rel = src_len == start ? -1 : squid_str_index_of(cursor, src_len - start, sep_ptr, sep_len);
        int64_t end = rel >= 0 ? start + rel : src_len;
        SquidStr piece = { (char*)cursor, end - start };
        squid_vec_push(out, &piece, span_start, span_end);
        if (end == src_len) {
            break;
        }
        start = end + sep_len;
    }
    return out;
}

static int32_t squid_fs_error_tag(int err) {
    switch (err) {
        case ENOENT: return 0;
        case EACCES:
#ifdef EPERM
        case EPERM:
#endif
            return 1;
        case EISDIR: return 2;
        case ENOTDIR: return 3;
        case ENAMETOOLONG: return 4;
        case ENOMEM: return 5;
        case EIO: return 6;
        case EMFILE: return 7;
        case ENFILE: return 8;
        case ELOOP: return 9;
        case ENOSPC: return 10;
        case EBUSY: return 11;
        case EFBIG: return 12;
        case ENODEV: return 13;
        case EEXIST: return 14;
        default: return 15;
    }
}

static SquidStr squid_read_file_error(SquidAllocator* a, char* pathz, int32_t* out_fs_tag, int err) {
    if (pathz != NULL) {
        a->free(pathz);
    }
    *out_fs_tag = squid_fs_error_tag(err);
    return (SquidStr){ NULL, 0 };
}

SquidStr squid_read_file(
    SquidAllocator* a,
    const char* path,
    int64_t pathlen,
    int32_t* out_fs_tag,
    uint32_t span_start,
    uint32_t span_end
) {
    *out_fs_tag = -1;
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
        return squid_read_file_error(a, pathz, out_fs_tag, err);
    }

    if (fseek(f, 0, SEEK_END) != 0) {
        int err = errno;
        fclose(f);
        return squid_read_file_error(a, pathz, out_fs_tag, err);
    }
    long file_len_long = ftell(f);
    if (file_len_long < 0) {
        int err = errno;
        fclose(f);
        return squid_read_file_error(a, pathz, out_fs_tag, err);
    }
    if (fseek(f, 0, SEEK_SET) != 0) {
        int err = errno;
        fclose(f);
        return squid_read_file_error(a, pathz, out_fs_tag, err);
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
        return squid_read_file_error(a, pathz, out_fs_tag, err);
    }

    fclose(f);
    a->free(pathz);
    return (SquidStr){ buf, file_len };
}

void squid_write_file(
    SquidAllocator* a,
    const char* path,
    int64_t pathlen,
    const char* contents,
    int64_t contents_len,
    int32_t* out_fs_tag,
    uint32_t span_start,
    uint32_t span_end
) {
    *out_fs_tag = -1;
    if (pathlen < 0 || pathlen == INT64_MAX || contents_len < 0) {
        squid_alloc_failed(span_start, span_end);
    }
    char* pathz = (char*)a->alloc(pathlen + 1);
    if (pathz == NULL) {
        squid_alloc_failed(span_start, span_end);
    }
    if (pathlen > 0) {
        memcpy(pathz, path, (size_t)pathlen);
    }
    pathz[pathlen] = '\0';

    FILE* f = fopen(pathz, "wb");
    if (f == NULL) {
        int err = errno;
        *out_fs_tag = squid_fs_error_tag(err);
        a->free(pathz);
        return;
    }

    size_t nwritten = 0;
    if (contents_len > 0) {
        nwritten = fwrite(contents, 1, (size_t)contents_len, f);
    }
    if (nwritten != (size_t)contents_len) {
        fclose(f);
        *out_fs_tag = 6;
        a->free(pathz);
        return;
    }
    if (ferror(f)) {
        fclose(f);
        *out_fs_tag = 6;
        a->free(pathz);
        return;
    }
    if (fclose(f) != 0) {
        *out_fs_tag = 6;
        a->free(pathz);
        return;
    }

    a->free(pathz);
    *out_fs_tag = -1;
}

static void squid_spawn_free_argv(SquidAllocator* a, char** argv, int64_t count) {
    if (argv == NULL) {
        return;
    }
    for (int64_t i = 0; i < count; i++) {
        if (argv[i] != NULL) {
            a->free(argv[i]);
        }
    }
    a->free(argv);
}

int64_t squid_spawn_process(
    SquidAllocator* a,
    SquidVecHeader* argv_vec,
    uint32_t span_start,
    uint32_t span_end
) {
    if (argv_vec == NULL || argv_vec->len == 0) {
        squid_spawn_process_empty_argv(span_start, span_end);
    }
    if (argv_vec->len < 0 || argv_vec->len > (INT64_MAX / (int64_t)sizeof(char*)) - 1) {
        squid_alloc_failed(span_start, span_end);
    }

    int64_t argc = argv_vec->len;
    char** argv = (char**)a->alloc((argc + 1) * (int64_t)sizeof(char*));
    if (argv == NULL) {
        squid_alloc_failed(span_start, span_end);
    }
    for (int64_t i = 0; i <= argc; i++) {
        argv[i] = NULL;
    }

    SquidStr* elems = (SquidStr*)argv_vec->data;
    int64_t allocated = 0;
    for (int64_t i = 0; i < argc; i++) {
        SquidStr s = elems[i];
        if (s.len < 0 || (s.len > 0 && s.ptr == NULL) || s.len == INT64_MAX) {
            squid_spawn_free_argv(a, argv, allocated);
            squid_spawn_process_failed(span_start, span_end);
        }
        if (s.len > 0 && memchr(s.ptr, '\0', (size_t)s.len) != NULL) {
            squid_spawn_free_argv(a, argv, allocated);
            squid_spawn_process_failed(span_start, span_end);
        }

        char* copy = (char*)a->alloc(s.len + 1);
        if (copy == NULL) {
            squid_spawn_free_argv(a, argv, allocated);
            squid_alloc_failed(span_start, span_end);
        }
        if (s.len > 0) {
            memcpy(copy, s.ptr, (size_t)s.len);
        }
        copy[s.len] = '\0';
        argv[i] = copy;
        allocated += 1;
    }
    argv[argc] = NULL;

    pid_t pid;
    int spawn_rc = posix_spawnp(&pid, argv[0], NULL, NULL, argv, environ);
    if (spawn_rc != 0) {
        squid_spawn_free_argv(a, argv, allocated);
        squid_spawn_process_failed(span_start, span_end);
    }

    int status = 0;
    pid_t waited;
    do {
        waited = waitpid(pid, &status, 0);
    } while (waited < 0 && errno == EINTR);
    if (waited < 0) {
        squid_spawn_free_argv(a, argv, allocated);
        squid_spawn_process_failed(span_start, span_end);
    }

    int64_t exit_code = -1;
    if (WIFEXITED(status)) {
        exit_code = WEXITSTATUS(status);
    } else if (WIFSIGNALED(status)) {
        exit_code = 128 + WTERMSIG(status);
    }

    squid_spawn_free_argv(a, argv, allocated);
    return exit_code;
}

SquidVecHeader* squid_vec_new(SquidAllocator* a, int64_t elem_size, uint32_t span_start, uint32_t span_end) {
    SquidVecHeader* h = (SquidVecHeader*)a->alloc((int64_t)sizeof(SquidVecHeader));
    if (h == NULL) {
        squid_alloc_failed(span_start, span_end);
    }
    h->data = NULL;
    h->len = 0;
    h->cap = 0;
    h->a = a;
    h->elem_size = elem_size;
    return h;
}

void squid_vec_push(SquidVecHeader* h, const void* elem_in, uint32_t span_start, uint32_t span_end) {
    if (h->elem_size == 0) {
        h->len += 1;
        return;
    }
    if (h->len == h->cap) {
        int64_t old_cap = h->cap;
        int64_t new_cap = old_cap == 0 ? 8 : old_cap * 2;
        // Trap on overflow: cap*2 wraparound or new_cap*elem_size overflow would
        // produce an undersized allocation that the memcpy below writes past.
        if (new_cap < old_cap || (h->elem_size > 0 && new_cap > INT64_MAX / h->elem_size)) {
            squid_alloc_failed(span_start, span_end);
        }
        int64_t old_size = old_cap * h->elem_size;
        int64_t new_size = new_cap * h->elem_size;
        void* next = h->a->realloc(h->data, old_size, new_size);
        if (next == NULL) {
            squid_alloc_failed(span_start, span_end);
        }
        h->data = next;
        h->cap = new_cap;
    }
    memcpy((char*)h->data + (h->len * h->elem_size), elem_in, (size_t)h->elem_size);
    h->len += 1;
}

int32_t squid_vec_get(SquidVecHeader* h, int64_t i, void* out_buf) {
    if (i < 0 || i >= h->len) {
        return 0;
    }
    if (h->elem_size != 0) {
        memcpy(out_buf, (char*)h->data + (i * h->elem_size), (size_t)h->elem_size);
    }
    return 1;
}

int64_t squid_vec_len(SquidVecHeader* h) {
    return h->len;
}

void squid_vec_free(SquidVecHeader* h) {
    if (h == NULL) {
        return;
    }
    if (h->data != NULL) {
        h->a->free(h->data);
    }
    h->a->free(h);
}

int64_t squid_str_hash(const char* s, int64_t len) {
    uint64_t h = 0xcbf29ce484222325ULL;
    for (int64_t i = 0; i < len; i++) {
        h ^= (uint64_t)(uint8_t)s[i];
        h *= 0x100000001b3ULL;
    }
    return (int64_t)h;
}

static uint64_t squid_hashmap_hash_key(int32_t key_kind, const void* key) {
    if (key_kind == 0 || key_kind == 2) {
        uint64_t value = 0;
        memcpy(&value, key, sizeof(value));
        return value;
    }
    const SquidStr* s = (const SquidStr*)key;
    return (uint64_t)squid_str_hash(s->ptr, s->len);
}

static int32_t squid_hashmap_key_eq(int32_t key_kind, const void* a, const void* b) {
    if (key_kind == 0 || key_kind == 2) {
        uint64_t x = 0;
        uint64_t y = 0;
        memcpy(&x, a, sizeof(x));
        memcpy(&y, b, sizeof(y));
        return x == y;
    }
    const SquidStr* x = (const SquidStr*)a;
    const SquidStr* y = (const SquidStr*)b;
    return squid_str_eq(x->ptr, x->len, y->ptr, y->len);
}

SquidHashMapHeader* squid_hashmap_new(
    SquidAllocator* a,
    int64_t key_size,
    int64_t value_size,
    int32_t key_kind,
    uint32_t span_start,
    uint32_t span_end
) {
    SquidHashMapHeader* h = (SquidHashMapHeader*)a->alloc((int64_t)sizeof(SquidHashMapHeader));
    if (h == NULL) {
        squid_alloc_failed(span_start, span_end);
    }
    h->keys = NULL;
    h->values = NULL;
    h->states = NULL;
    h->cap = 0;
    h->len = 0;
    h->a = a;
    h->key_size = key_size;
    h->value_size = value_size;
    h->key_kind = key_kind;
    return h;
}

static void squid_hashmap_place(
    SquidHashMapHeader* h,
    void* keys,
    void* values,
    int8_t* states,
    int64_t cap,
    const void* key,
    const void* value
) {
    uint64_t hash = squid_hashmap_hash_key(h->key_kind, key);
    int64_t idx = (int64_t)(hash & (uint64_t)(cap - 1));
    while (states[idx] == 1) {
        idx = (idx + 1) & (cap - 1);
    }
    states[idx] = 1;
    memcpy((char*)keys + idx * h->key_size, key, (size_t)h->key_size);
    if (h->value_size != 0) {
        memcpy((char*)values + idx * h->value_size, value, (size_t)h->value_size);
    }
}

static void squid_hashmap_grow(SquidHashMapHeader* h, uint32_t span_start, uint32_t span_end) {
    int64_t old_cap = h->cap;
    int64_t new_cap = old_cap == 0 ? 16 : old_cap * 2;
    // Trap on overflow: cap*2 wraparound, or new_cap*key_size / new_cap*value_size
    // overflow would produce undersized allocations that probe writes overrun.
    if (new_cap < old_cap
        || (h->key_size > 0 && new_cap > INT64_MAX / h->key_size)
        || (h->value_size > 0 && new_cap > INT64_MAX / h->value_size)) {
        squid_alloc_failed(span_start, span_end);
    }
    void* new_keys = h->a->alloc(new_cap * h->key_size);
    if (new_keys == NULL) {
        squid_alloc_failed(span_start, span_end);
    }
    void* new_values = NULL;
    if (h->value_size != 0) {
        new_values = h->a->alloc(new_cap * h->value_size);
        if (new_values == NULL) {
            h->a->free(new_keys);
            squid_alloc_failed(span_start, span_end);
        }
    }
    int8_t* new_states = (int8_t*)h->a->alloc(new_cap);
    if (new_states == NULL) {
        h->a->free(new_keys);
        if (new_values != NULL) {
            h->a->free(new_values);
        }
        squid_alloc_failed(span_start, span_end);
    }
    memset(new_states, 0, (size_t)new_cap);

    for (int64_t i = 0; i < h->cap; i++) {
        if (h->states[i] != 1) {
            continue;
        }
        const void* key = (const char*)h->keys + i * h->key_size;
        const void* value = h->value_size == 0 ? NULL : (const char*)h->values + i * h->value_size;
        squid_hashmap_place(h, new_keys, new_values, new_states, new_cap, key, value);
    }

    if (h->keys != NULL) {
        h->a->free(h->keys);
    }
    if (h->values != NULL) {
        h->a->free(h->values);
    }
    if (h->states != NULL) {
        h->a->free(h->states);
    }
    h->keys = new_keys;
    h->values = new_values;
    h->states = new_states;
    h->cap = new_cap;
}

void squid_hashmap_insert(
    SquidHashMapHeader* h,
    const void* key_in,
    const void* value_in,
    uint32_t span_start,
    uint32_t span_end
) {
    if (h->cap == 0 || (h->len + 1) * 4 > h->cap * 3) {
        squid_hashmap_grow(h, span_start, span_end);
    }

    uint64_t hash = squid_hashmap_hash_key(h->key_kind, key_in);
    int64_t idx = (int64_t)(hash & (uint64_t)(h->cap - 1));
    while (h->states[idx] == 1) {
        void* existing_key = (char*)h->keys + idx * h->key_size;
        if (squid_hashmap_key_eq(h->key_kind, existing_key, key_in)) {
            if (h->value_size != 0) {
                memcpy((char*)h->values + idx * h->value_size, value_in, (size_t)h->value_size);
            }
            return;
        }
        idx = (idx + 1) & (h->cap - 1);
    }

    h->states[idx] = 1;
    memcpy((char*)h->keys + idx * h->key_size, key_in, (size_t)h->key_size);
    if (h->value_size != 0) {
        memcpy((char*)h->values + idx * h->value_size, value_in, (size_t)h->value_size);
    }
    h->len += 1;
}

int32_t squid_hashmap_get(SquidHashMapHeader* h, const void* key_in, void* out_buf) {
    if (h->cap == 0) {
        return 0;
    }
    uint64_t hash = squid_hashmap_hash_key(h->key_kind, key_in);
    int64_t idx = (int64_t)(hash & (uint64_t)(h->cap - 1));
    while (h->states[idx] == 1) {
        void* existing_key = (char*)h->keys + idx * h->key_size;
        if (squid_hashmap_key_eq(h->key_kind, existing_key, key_in)) {
            if (h->value_size != 0) {
                memcpy(out_buf, (char*)h->values + idx * h->value_size, (size_t)h->value_size);
            }
            return 1;
        }
        idx = (idx + 1) & (h->cap - 1);
    }
    return 0;
}

int64_t squid_hashmap_len(SquidHashMapHeader* h) {
    return h->len;
}

void squid_hashmap_free(SquidHashMapHeader* h) {
    if (h == NULL) {
        return;
    }
    if (h->keys != NULL) {
        h->a->free(h->keys);
    }
    if (h->values != NULL) {
        h->a->free(h->values);
    }
    if (h->states != NULL) {
        h->a->free(h->states);
    }
    h->a->free(h);
}

int main(int argc, char** argv) {
    (void)argc;
    (void)argv;
    squid_print_i64(sq_main());
    return 0;
}
