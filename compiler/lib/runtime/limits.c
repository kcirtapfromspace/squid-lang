#include "squid.h"

static SqStr limits_said(const char *why) { return why ? sq_str_lossy(why, strlen(why)) : sq_str_new("", 0); }

/// The lines that runtime/confine.c reads. NULL if one of them would be two.
static char *limits_lines(const SqVec *first, char a, const SqVec *second, char b, const char **why) {
    size_t n = 0;
    char *out = sq_alloc(1);
    for (int k = 0; k < 2; k++) {
        const SqVec *v = k ? second : first;
        const SqStr *s = v ? (const SqStr *)v->data : NULL;
        for (int64_t i = 0; i < sq_vec_len(v); i++) {
            const size_t len = (size_t)s[i].len;
            if (!len || memchr(s[i].ptr, 0, len) || memchr(s[i].ptr, '\n', len) || n + len > 8000) {
                *why = !len ? "a name is empty" : n + len > 8000 ? "the names are too long" : "a name has a line break in it";
                free(out);
                return NULL;
            }
            out = sq_realloc(out, n + len + 3);
            out[n++] = k ? b : a;
            memcpy(out + n, s[i].ptr, len);
            n += len;
            out[n++] = '\n';
        }
    }
    out[n] = 0;
    return out;
}

static SqStr sqx_limits__files(const SqVec *read, const SqVec *write) {
    const char *why = NULL;
    char *lines = limits_lines(read, 'r', write, 'w', &why);
    if (lines) why = sq_narrow_files(lines);
    free(lines);
    return limits_said(why);
}
static SqStr sqx_limits__network(const SqVec *listen, const SqVec *connect) {
    const char *why = NULL;
    char *lines = limits_lines(listen, 'l', connect, 'c', &why);
    if (lines) why = sq_narrow_net(lines);
    free(lines);
    return limits_said(why);
}
