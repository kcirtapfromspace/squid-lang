#include <stdio.h>
#include <stdint.h>

typedef struct {
    int tag;
    int64_t value;
} Option;

static Option some(int64_t value) {
    return (Option){1, value};
}

static Option none(void) {
    return (Option){0, 0};
}

static int64_t add(Option opt, int64_t acc) {
    switch (opt.tag) {
        case 1: return acc + opt.value;
        default: return acc;
    }
}

int main(void) {
    int64_t acc = 0;
    int take = 1;
    for (int64_t i = 0; i <= 1000000; i += 1) {
        if (take) {
            acc = add(some(i), acc);
            take = 0;
        } else {
            acc = add(none(), acc);
            take = 1;
        }
    }
    printf("%lld\n", (long long)acc);
    return 0;
}
