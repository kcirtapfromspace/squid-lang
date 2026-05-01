#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>

static int is_sep(unsigned char b) {
    return b == ' ' || b == '\n';
}

int main(void) {
    FILE* f = fopen("bench/wordcount/fixture.txt", "rb");
    if (!f) return 1;
    fseek(f, 0, SEEK_END);
    long len = ftell(f);
    fseek(f, 0, SEEK_SET);
    unsigned char* bytes = malloc((size_t)len);
    fread(bytes, 1, (size_t)len, f);
    fclose(f);

    int64_t count = 0;
    int in_word = 0;
    for (long i = 0; i < len; i += 1) {
        if (is_sep(bytes[i])) {
            if (in_word) {
                count += 1;
                in_word = 0;
            }
        } else if (!in_word) {
            in_word = 1;
        }
    }
    if (in_word) count += 1;
    free(bytes);
    printf("%lld\n", (long long)count);
    return 0;
}
