#include <stdio.h>
#include <stdint.h>

int main(void) {
    int64_t sum = 0;
    for (int64_t i = 1; i <= 1000000; i += 1) {
        sum += i;
    }
    printf("%lld\n", (long long)sum);
    return 0;
}
