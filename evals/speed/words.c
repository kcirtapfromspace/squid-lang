#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

typedef struct { char *word; size_t count; } Entry;
enum { capacity = 65536 };

static int compare(const void *x, const void *y) {
    const Entry *a = x, *b = y;
    if (!a->word || !b->word) return !!b->word - !!a->word;
    return strcmp(a->word, b->word);
}

int main(void) {
    Entry *table = calloc(capacity, sizeof *table);
    if (!table) return 1;
    char *line = NULL;
    size_t size = 0, used = 0;
    while (getline(&line, &size, stdin) >= 0) {
        for (char *w = strtok(line, " \n"); w; w = strtok(NULL, " \n")) {
            uint32_t h = 2166136261u;
            for (const char *p = w; *p; ++p) h = (h ^ *p) * 16777619u;
            size_t i = h % capacity;
            while (table[i].word && strcmp(table[i].word, w)) i = (i + 1) % capacity;
            if (!table[i].word) {
                if (++used == capacity || !(table[i].word = strdup(w))) return 1;
            }
            table[i].count++;
        }
    }
    free(line);
    qsort(table, capacity, sizeof *table, compare);
    for (size_t i = 0; i < used; ++i) {
        printf("%s %zu\n", table[i].word, table[i].count);
        free(table[i].word);
    }
    free(table);
    return ferror(stdin) || ferror(stdout);
}
