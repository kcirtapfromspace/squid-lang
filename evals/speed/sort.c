#include <stdio.h>
#include <stdlib.h>

typedef struct { unsigned a, b; } Row;

static int compare(const void *x, const void *y) {
    const Row *p = x, *q = y;
    if (p->a != q->a) return p->a < q->a ? -1 : 1;
    return (p->b > q->b) - (p->b < q->b);
}

int main(void) {
    size_t n = 0, cap = 1024;
    Row r, *rows = malloc(cap * sizeof *rows);
    if (!rows) return 1;
    while (scanf("%u%u", &r.a, &r.b) == 2) {
        if (n == cap) {
            cap *= 2;
            rows = realloc(rows, cap * sizeof *rows);
            if (!rows) return 1;
        }
        rows[n++] = r;
    }
    qsort(rows, n, sizeof *rows, compare);
    for (size_t i = 0; i < n; ++i) printf("%u %u\n", rows[i].a, rows[i].b);
    free(rows);
    return ferror(stdin) || ferror(stdout);
}
