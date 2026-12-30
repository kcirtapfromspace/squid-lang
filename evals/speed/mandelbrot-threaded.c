#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct { int first, last, size; unsigned char *pixels; } Band;

static void *render(void *arg) {
    const Band *band = arg;
    const int n = band->size;
    for (int y = band->first; y < band->last; ++y) {
        double ci = 2.0 * y / n - 1;
        for (int x = 0; x < n; ++x) {
            double cr = 2.0 * x / n - 1.5, a = 0, b = 0;
            int iter = 0;
            for (; iter < 50; ++iter) {
                double next = a*a - b*b + cr;
                b = 2*a*b + ci;
                a = next;
                if (a*a + b*b > 4) break;
            }
            if (iter == 50) band->pixels[(y*n+x)/8] |= 128 >> (x%8);
        }
    }
    return NULL;
}

int main(int argc, char **argv) {
    if (argc < 2) return 1;
    int n = atoi(argv[1]);
    if (n <= 0 || n > 32768 || n % 8) return 1;
    unsigned char *pixels = calloc(n*n/8, 1);
    if (!pixels) return 1;
    pthread_t threads[4];
    Band bands[4];
    for (int i = 0; i < 4; ++i) {
        bands[i] = (Band){i*n/4, (i+1)*n/4, n, pixels};
        if (pthread_create(&threads[i], NULL, render, &bands[i])) return 1;
    }
    for (int i = 0; i < 4; ++i) pthread_join(threads[i], NULL);
    printf("P4\n%d %d\n", n, n);
    fwrite(pixels, 1, n*n/8, stdout);
    free(pixels);
    return ferror(stdout);
}
