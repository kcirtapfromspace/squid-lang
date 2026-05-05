#include <stdint.h>
#include <stdio.h>
#include <string.h>

static const char corpus[] = "Hello, 世界! 🌍 Café naïve résumé. Greek: Καλημέρα. Arabic: مرحبا. Hindi: नमस्ते. Emoji: 🦑🚀✨.";

static int continuation(unsigned char byte) {
    return (byte & 0xC0u) == 0x80u;
}

static int decode_width(const char* s, int64_t len, int64_t i, int64_t* width) {
    unsigned char b0 = (unsigned char)s[i];
    if (b0 <= 0x7Fu) {
        *width = 1;
        return 1;
    }
    if ((b0 & 0xE0u) == 0xC0u) {
        if (len - i < 2) return 0;
        unsigned char b1 = (unsigned char)s[i + 1];
        if (!continuation(b1)) return 0;
        int64_t cp = (int64_t)(((uint32_t)(b0 & 0x1Fu) << 6) | (uint32_t)(b1 & 0x3Fu));
        if (cp < 0x80) return 0;
        *width = 2;
        return 1;
    }
    if ((b0 & 0xF0u) == 0xE0u) {
        if (len - i < 3) return 0;
        unsigned char b1 = (unsigned char)s[i + 1];
        unsigned char b2 = (unsigned char)s[i + 2];
        if (!continuation(b1) || !continuation(b2)) return 0;
        int64_t cp = (int64_t)(((uint32_t)(b0 & 0x0Fu) << 12) | ((uint32_t)(b1 & 0x3Fu) << 6) | (uint32_t)(b2 & 0x3Fu));
        if (cp < 0x800 || (cp >= 0xD800 && cp <= 0xDFFF)) return 0;
        *width = 3;
        return 1;
    }
    if ((b0 & 0xF8u) == 0xF0u) {
        if (len - i < 4) return 0;
        unsigned char b1 = (unsigned char)s[i + 1];
        unsigned char b2 = (unsigned char)s[i + 2];
        unsigned char b3 = (unsigned char)s[i + 3];
        if (!continuation(b1) || !continuation(b2) || !continuation(b3)) return 0;
        int64_t cp = (int64_t)(((uint32_t)(b0 & 0x07u) << 18) | ((uint32_t)(b1 & 0x3Fu) << 12) | ((uint32_t)(b2 & 0x3Fu) << 6) | (uint32_t)(b3 & 0x3Fu));
        if (cp < 0x10000 || cp > 0x10FFFF) return 0;
        *width = 4;
        return 1;
    }
    return 0;
}

static int64_t count_codepoints(const char* s, int64_t len) {
    int64_t i = 0;
    int64_t count = 0;
    while (i < len) {
        int64_t width = 0;
        if (!decode_width(s, len, i, &width)) return 0;
        count += 1;
        i += width;
    }
    return count;
}

int main(void) {
    int64_t total = 0;
    for (int64_t i = 0; i < 20000; i++) {
        total += count_codepoints(corpus, (int64_t)strlen(corpus));
    }
    printf("%lld\n", (long long)total);
    return 0;
}
