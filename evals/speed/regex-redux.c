#define PCRE2_CODE_UNIT_WIDTH 8
#include <pcre2.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static size_t process(unsigned char *data, size_t len, const char *pattern, const char *replacement) {
    int err;
    unsigned char *out = replacement ? malloc(len*2+1) : NULL;
    if (replacement && !out) exit(1);
    size_t pos = 0, count = 0, end = 0, offset;
    pcre2_code *code = pcre2_compile((PCRE2_SPTR)pattern, PCRE2_ZERO_TERMINATED, 0, &err, &offset, NULL);
    if (!code) exit(1);
    pcre2_match_data *match = pcre2_match_data_create_from_pattern(code, NULL);
    if (!match) exit(1);
    while ((err = pcre2_match(code, data, len, pos, 0, match, NULL)) >= 0) {
        size_t *span = pcre2_get_ovector_pointer(match);
        ++count;
        if (replacement) {
            size_t size = strlen(replacement);
            if (size > 2*(span[1] - span[0])) exit(1);
            memcpy(out+end, data+pos, span[0]-pos);
            end += span[0]-pos;
            memcpy(out+end, replacement, size);
            end += size;
        }
        pos = span[1];
    }
    if (err != PCRE2_ERROR_NOMATCH) exit(1);
    pcre2_match_data_free(match);
    pcre2_code_free(code);
    if (!replacement) return count;
    memcpy(out+end, data+pos, len-pos);
    end += len-pos;
    memcpy(data, out, end);
    free(out);
    return end;
}

int main(void) {
    const char *patterns[] = {
        "agggtaaa|tttaccct", "[cgt]gggtaaa|tttaccc[acg]", "a[act]ggtaaa|tttacc[agt]t",
        "ag[act]gtaaa|tttac[agt]ct", "agg[act]taaa|ttta[agt]cct", "aggg[acg]aaa|ttt[cgt]ccct",
        "agggt[cgt]aa|tt[acg]accct", "agggta[cgt]a|t[acg]taccct", "agggtaa[cgt]|[acg]ttaccct"
    };
    size_t cap = 4096, len = 0;
    unsigned char *data = malloc(cap);
    if (!data) return 1;
    while (!feof(stdin)) {
        len += fread(data+len, 1, cap-len, stdin);
        if (ferror(stdin)) return 1;
        if (len == cap) {
            cap *= 2;
            data = realloc(data, cap);
            if (!data) return 1;
        }
    }
    data = realloc(data, 2*len+1);
    if (!data) return 1;
    size_t clean = process(data, len, ">.*\n|\n", "");
    for (int i = 0; i < 9; ++i)
        printf("%s %zu\n", patterns[i], process(data, clean, patterns[i], NULL));
    size_t n = process(data, clean, "tHa[Nt]", "<4>");
    n = process(data, n, "aND|caN|Ha[DS]|WaS", "<3>");
    n = process(data, n, "a[NSt]|BY", "<2>");
    n = process(data, n, "<[^>]*>", "|");
    n = process(data, n, "[|][^|]+[|]", "-");
    printf("\n%zu\n%zu\n%zu\n", len, clean, n);
    free(data);
    return ferror(stdout);
}
