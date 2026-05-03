#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    char* key;
    int64_t len;
    int64_t value;
} Entry;

typedef struct {
    Entry* entries;
    size_t len;
    size_t cap;
} Map;

static void bump(Map* map, const char* key, int64_t len) {
    for (size_t i = 0; i < map->len; i++) {
        if (map->entries[i].len == len && memcmp(map->entries[i].key, key, (size_t)len) == 0) {
            map->entries[i].value += 1;
            return;
        }
    }
    if (map->len == map->cap) {
        size_t next = map->cap == 0 ? 64 : map->cap * 2;
        Entry* entries = (Entry*)realloc(map->entries, next * sizeof(Entry));
        if (!entries) exit(1);
        map->entries = entries;
        map->cap = next;
    }
    char* copy = (char*)malloc((size_t)len + 1);
    if (!copy) exit(1);
    if (len > 0) memcpy(copy, key, (size_t)len);
    copy[len] = '\0';
    map->entries[map->len++] = (Entry){ copy, len, 1 };
}

static int64_t get_count(Map* map, const char* key, int64_t len) {
    for (size_t i = 0; i < map->len; i++) {
        if (map->entries[i].len == len && memcmp(map->entries[i].key, key, (size_t)len) == 0) {
            return map->entries[i].value;
        }
    }
    return 0;
}

static int parse_i64(const char* s, int64_t len) {
    if (len == 0) return 0;
    int64_t i = 0;
    if (s[0] == '-' || s[0] == '+') {
        i = 1;
        if (i == len) return 0;
    }
    for (; i < len; i++) {
        if (s[i] < '0' || s[i] > '9') return 0;
    }
    return 1;
}

static void count_token(Map* map, const char* token, int64_t len) {
    if (len == 0) return;
    if (len > 0 && token[len - 1] == ':') len -= 1;
    if (parse_i64(token, len)) {
        bump(map, "INTEGER", 7);
    } else {
        bump(map, token, len);
    }
}

static void count_line(Map* map, const char* line, int64_t len) {
    if (len >= 2 && line[0] == '/' && line[1] == '/') return;
    int64_t start = 0;
    for (int64_t i = 0; i <= len; i++) {
        if (i == len || line[i] == ' ') {
            count_token(map, line + start, i - start);
            start = i + 1;
        }
    }
}

int main(void) {
    FILE* f = fopen("bench/wordfreq/input.txt", "rb");
    if (!f) return 1;
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    char* bytes = (char*)malloc((size_t)n);
    if (!bytes) return 1;
    fread(bytes, 1, (size_t)n, f);
    fclose(f);

    Map map = {0};
    int64_t start = 0;
    for (int64_t i = 0; i <= (int64_t)n; i++) {
        if (i == (int64_t)n || bytes[i] == '\n') {
            count_line(&map, bytes + start, i - start);
            start = i + 1;
        }
    }
    printf("%lld\n", (long long)get_count(&map, "INTEGER", 7));
    for (size_t i = 0; i < map.len; i++) free(map.entries[i].key);
    free(map.entries);
    free(bytes);
    return 0;
}

