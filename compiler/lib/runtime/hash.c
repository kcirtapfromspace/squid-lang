#include "squid.h"

static bool sqx_hash_constant_time_eq(SqVec *a, SqVec *b) {
    int64_t n = sq_vec_len(a);
    if (n != sq_vec_len(b)) return false;
    volatile unsigned diff = 0;
    for (int64_t i = 0; i < n; i++) diff |= (unsigned char)(a->data[i] ^ b->data[i]);
    return diff == 0;
}

/// Comes out as it went in, but the C compiler does not know that.
static inline uint64_t sqx_hash_hidden(uint64_t x) {
    __asm__("" : "+r"(x));
    return x;
}

#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>

// CommonCrypto selects the hardware implementation. Update takes a 32-bit count.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static SqVec *sqx_hash_sha256(SqVec *data) {
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    int64_t len = sq_vec_len(data);
    for (int64_t i = 0; i < len;) {
        CC_LONG n = len - i > INT32_MAX ? INT32_MAX : (CC_LONG)(len - i);
        CC_SHA256_Update(&ctx, data->data + i, n);
        i += n;
    }
    SqVec *out = sq_bytes_new(NULL, CC_SHA256_DIGEST_LENGTH);
    CC_SHA256_Final((unsigned char *)out->data, &ctx);
    return out;
}

static SqVec *sqx_hash_sha1(SqVec *data) {
    CC_SHA1_CTX ctx;
    CC_SHA1_Init(&ctx);
    int64_t len = sq_vec_len(data);
    for (int64_t i = 0; i < len;) {
        CC_LONG n = len - i > INT32_MAX ? INT32_MAX : (CC_LONG)(len - i);
        CC_SHA1_Update(&ctx, data->data + i, n);
        i += n;
    }
    SqVec *out = sq_bytes_new(NULL, CC_SHA1_DIGEST_LENGTH);
    CC_SHA1_Final((unsigned char *)out->data, &ctx);
    return out;
}
#pragma clang diagnostic pop
#else

static inline uint32_t sha_r(uint32_t x, int n) { return (x >> n) | (x << (32 - n)); }

static void sha_block(uint32_t *state, const unsigned char *p, bool legacy) {
    static const uint32_t k[] = {
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0xfc19dc6,  0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x6ca6351,  0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    };
    uint32_t w[80];
    for (int i = 0; i < 16; i++, p += 4)
        w[i] = (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
    uint32_t a = state[0], b = state[1], c = state[2], d = state[3];
    uint32_t e = state[4], f = state[5], g = state[6], h = state[7];
    if (legacy) {
        for (int i = 16; i < 80; i++) w[i] = sha_r(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 31);
        for (int i = 0; i < 80; i++) {
            uint32_t v = i < 20   ? ((b & c) | (~b & d)) + 0x5a827999u
                         : i < 40 ? (b ^ c ^ d) + 0x6ed9eba1u
                         : i < 60 ? ((b & c) | (b & d) | (c & d)) + 0x8f1bbcdcu
                                  : (b ^ c ^ d) + 0xca62c1d6u;
            uint32_t t = sha_r(a, 27) + v + e + w[i];
            e = d;
            d = c;
            c = sha_r(b, 2);
            b = a;
            a = t;
        }
    } else {
        for (int i = 16; i < 64; i++) {
            uint32_t x = w[i - 15], y = w[i - 2];
            w[i] = w[i - 16] + (sha_r(x, 7) ^ sha_r(x, 18) ^ (x >> 3)) + w[i - 7] +
                   (sha_r(y, 17) ^ sha_r(y, 19) ^ (y >> 10));
        }
        for (int i = 0; i < 64; i++) {
            uint32_t t = h + (sha_r(e, 6) ^ sha_r(e, 11) ^ sha_r(e, 25)) + ((e & f) ^ (~e & g)) + k[i] + w[i];
            uint32_t u = (sha_r(a, 2) ^ sha_r(a, 13) ^ sha_r(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
            h = g;
            g = f;
            f = e;
            e = d + t;
            d = c;
            c = b;
            b = a;
            a = t + u;
        }
        state[5] += f;
        state[6] += g;
        state[7] += h;
    }
    state[0] += a;
    state[1] += b;
    state[2] += c;
    state[3] += d;
    state[4] += e;
}

static SqVec *sha_digest(SqVec *data, bool legacy) {
    uint32_t state[8] = {0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
                         0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19};
    if (legacy) {
        uint32_t init[] = {0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0};
        memcpy(state, init, sizeof init);
    }
    size_t n = sq_vec_len(data);
    const unsigned char *p = data ? (const unsigned char *)data->data : NULL;
    uint64_t bits = (uint64_t)n * 8;
    for (; n >= 64; n -= 64, p += 64) sha_block(state, p, legacy);
    unsigned char tail[128] = {0};
    if (n) memcpy(tail, p, n);
    tail[n] = 128;
    int end = n < 56 ? 64 : 128;
    for (int i = 0; i < 8; i++) tail[end - 1 - i] = bits >> (8 * i);
    for (int i = 0; i < end; i += 64) sha_block(state, tail + i, legacy);
    SqVec *out = sq_bytes_new(NULL, legacy ? 20 : 32);
    for (int i = 0; i < out->len; i++) out->data[i] = (char)(state[i / 4] >> (24 - 8 * (i % 4)));
    return out;
}

static SqVec *sqx_hash_sha256(SqVec *data) { return sha_digest(data, false); }
static SqVec *sqx_hash_sha1(SqVec *data) { return sha_digest(data, true); }
#endif
