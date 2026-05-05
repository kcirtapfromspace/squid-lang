#include <stdint.h>
#include <stdio.h>

int main(void) {
    const int64_t values[8] = { 1, 2, 2, 3, 1, 4, 4, 5 };
    int64_t seen[8] = { 0 };
    int64_t seen_len = 0;
    for (int64_t i = 0; i < 8; i += 1) {
        int found = 0;
        for (int64_t j = 0; j < seen_len; j += 1) {
            if (seen[j] == values[i]) {
                found = 1;
                break;
            }
        }
        if (!found) {
            seen[seen_len] = values[i];
            seen_len += 1;
        }
    }
    printf("%lld\n", (long long)seen_len);
    return 0;
}
