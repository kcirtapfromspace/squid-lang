#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

typedef struct { char key[3]; size_t count; } Row;

static int compare(const void *x, const void *y) {
    const Row *a = x, *b = y;
    if (a->count != b->count) return a->count < b->count ? 1 : -1;
    return strcmp(a->key, b->key);
}

int main(void) {
    char line[128];
    while (fgets(line, sizeof line, stdin) && strncmp(line, ">THREE", 6)) {}
    size_t len = 0, cap = 8192;
    char *seq = malloc(cap);
    if (!seq) return 1;
    int c;
    while ((c = getchar()) != EOF) {
        if (c == '\n') continue;
        if (len + 1 == cap) {
            cap *= 2;
            seq = realloc(seq, cap);
            if (!seq) return 1;
        }
        seq[len++] = toupper(c);
    }
    seq[len] = 0;
    for (size_t k = 1; k <= 2; ++k) {
        Row rows[16] = {0};
        for (size_t i = 0; i + k <= len; ++i) {
            unsigned code = 0;
            for (size_t j = 0; j < k; ++j)
                code = code * 4 + ((seq[i+j] >> 1) & 3);
            Row *r = rows + code;
            if (!r->count++) memcpy(r->key, seq+i, k);
        }
        qsort(rows, 16, sizeof *rows, compare);
        for (int i = 0; i < 16 && rows[i].count; ++i)
            printf("%s %.3f\n", rows[i].key, 100.0 * rows[i].count/(len-k+1));
        puts("");
    }
    const char *queries[] = {"GGT","GGTA","GGTATT","GGTATTTTAATT","GGTATTTTAATTTATAGT"};
    for (int i = 0; i < 5; ++i) {
        size_t count = 0;
        for (char *p = seq; (p = strstr(p, queries[i])); ++p) ++count;
        printf("%zu\t%s\n", count, queries[i]);
    }
    free(seq);
    return ferror(stdin) || ferror(stdout);
}
