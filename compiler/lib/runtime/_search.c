static void sqx__search_reserve(SqStr *out, int64_t n) { sq_str_grow(out, n); }

// Search for simultaneous membership in byte sets. Each bit stands for one
// word. The caller checks survivors since two bytes may share a bucket.
#ifdef __aarch64__
#include <arm_neon.h>
static bool sqx__search_parallel(void) { return true; }
#else
static bool sqx__search_parallel(void) { return false; }
#endif

static int64_t sqx__search_filter(SqStr s, int64_t i, SqVec *sets, const SqSite *site) {
    if (SQ_UNLIKELY(i < 0 || i > s.len)) sq_trap_slice(site, i, s.len, s.len);
    int64_t n = sq_vec_len(sets);
    if (SQ_UNLIKELY(n != 32 && n != 48 && n != 64 && n != 96)) sq_trap(site, "invalid byte sets");
    const uint8_t *p = (const uint8_t *)s.ptr, *t = (const uint8_t *)sets->data;
    int64_t last = s.len - n/16;
#ifdef __aarch64__
    for (; last-i >= 15; i += 16) {
        uint8x16_t mask = vdupq_n_u8(255);
        for (int j = 0; j < n/16; j++) {
            uint8x16_t x = vld1q_u8(p+i+j);
            uint8x16_t k = vandq_u8(veorq_u8(x, vshrq_n_u8(x, 3)), vdupq_n_u8(15));
            mask = vandq_u8(mask, vqtbl1q_u8(vld1q_u8(t+16*j), k));
        }
        if (vmaxvq_u8(mask)) {
            uint64x2_t bits = vreinterpretq_u64_u8(mask);
            uint64_t lo = vgetq_lane_u64(bits, 0);
            return i + (lo ? __builtin_ctzll(lo)/8 : 8 + __builtin_ctzll(vgetq_lane_u64(bits, 1))/8);
        }
    }
#endif
    for (; i <= last; i++) {
        unsigned mask = 255;
        for (int j = 0; j < n/16; j++) {
            unsigned x = p[i+j];
            mask &= t[16*j + ((x ^ (x >> 3)) & 15)];
        }
        if (mask) return i;
    }
    return s.len;
}
// First of up to three bytes, or the length if none.
static int64_t sqx__search_scan(SqStr s, int64_t i, SqVec *first, const SqSite *site) {
    if (SQ_UNLIKELY(i < 0 || i > s.len)) sq_trap_slice(site, i, s.len, s.len);
    int64_t n = sq_vec_len(first);
    if (SQ_UNLIKELY(n < 1 || n > 3)) sq_trap(site, "expected one to three bytes");
    const unsigned char *p = (const unsigned char *)s.ptr;
    unsigned char a = first->data[0], b = first->data[n-1], c = first->data[n/2];
    if (i == s.len) return i;
    if (n == 1) {
        const unsigned char *hit = memchr(p+i, a, (size_t)(s.len-i));
        return hit ? hit-p : s.len;
    }
    typedef unsigned char Bytes __attribute__((vector_size(16)));
    for (; s.len-i >= 16; i += 16) {
        Bytes x;
        memcpy(&x, p+i, 16);
        Bytes hits = (x == a) | (x == b) | (x == c);
        uint64_t halves[2];
        memcpy(halves, &hits, 16);
        if (halves[0] | halves[1]) break;
    }
    while (i < s.len && p[i] != a && p[i] != b && p[i] != c) i++;
    return i;
}
