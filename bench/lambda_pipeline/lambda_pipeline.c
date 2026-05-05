#include <stdint.h>
#include <stdio.h>

int main(void) {
    const int64_t values[] = { 1, 2, 3, 4, 5, 6, 7, 8 };
    int64_t total = 0;
    for (int i = 0; i < 8; i += 1) {
        const int64_t x = values[i];
        if (x > 4) {
            total += x * 2;
        }
    }
    printf("%lld\n", (long long)total);
    return 0;
}
