#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

int main(void) {
    FILE* f = fopen("bench/fnv1a/input.txt", "rb");
    if (!f) return 1;
    uint32_t h = 2166136261u;
    int ch;
    while ((ch = fgetc(f)) != EOF) {
        h ^= (uint8_t)ch;
        h *= 16777619u;
    }
    fclose(f);
    printf("%u\n", h);
    return 0;
}
