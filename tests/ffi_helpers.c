#include <stdint.h>

static int64_t squid_test_tick_total = 0;

int64_t squid_test_strlen(const char* s, int64_t len) {
    for (int64_t i = 0; i < len; i += 1) {
        if (s[i] == 0) return i;
    }
    return len;
}

int64_t squid_test_tick(void) {
    squid_test_tick_total += 1;
    return squid_test_tick_total;
}

int64_t squid_test_tick_count(void) {
    return squid_test_tick_total;
}

int8_t squid_test_is_set(int8_t x) {
    return x ? 1 : 0;
}

int64_t squid_test_use_ptr(void* p) {
    return p == 0 ? 42 : 0;
}
