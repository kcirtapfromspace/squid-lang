#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>

static int is_digit(unsigned char b) {
    return b >= '0' && b <= '9';
}

int main(void) {
    FILE* f = fopen("bench/scan/fixture.txt", "rb");
    if (!f) return 1;
    fseek(f, 0, SEEK_END);
    long len = ftell(f);
    fseek(f, 0, SEEK_SET);
    unsigned char* bytes = malloc((size_t)len);
    fread(bytes, 1, (size_t)len, f);
    fclose(f);

    int64_t sum = 0;
    int64_t current = 0;
    int in_number = 0;
    for (long i = 0; i < len; i += 1) {
        unsigned char b = bytes[i];
        if (is_digit(b)) {
            current = current * 10 + (int64_t)(b - '0');
            in_number = 1;
        } else if (in_number) {
            sum += current;
            current = 0;
            in_number = 0;
        }
    }
    if (in_number) sum += current;
    free(bytes);
    printf("%lld\n", (long long)sum);
    return 0;
}
