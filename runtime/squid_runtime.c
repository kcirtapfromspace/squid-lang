#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

extern int64_t sq_main(void);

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

int main(int argc, char** argv) {
    (void)argc;
    (void)argv;
    squid_print_i64(sq_main());
    return 0;
}
