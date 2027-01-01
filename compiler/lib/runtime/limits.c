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
            if (!len || memchr(s[i].ptr, 0, len) || memchr(s[i].ptr, '\n', len) || n + len + 2 > 8000) {
                *why = !len ? "a name is empty" : n + len + 2 > 8000 ? "the names are too long" : "a name has a line break in it";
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

/// One after the other: only when the first is done, the second can be told how it went.
static SqStr limits_set(const char *(*narrow)(const char *), const SqVec *first, char a, const SqVec *second, char b) {
    static pthread_mutex_t one = PTHREAD_MUTEX_INITIALIZER;
    const char *why = NULL;
    char *lines = limits_lines(first, a, second, b, &why);
    sq_lock_settled(&one); // Its holder may be waiting for the gate.
    if (lines) why = narrow(lines);
    SqStr said = limits_said(why);
    pthread_mutex_unlock(&one);
    free(lines);
    return said;
}
static SqStr sqx_limits__files(const SqVec *read, const SqVec *write) { return limits_set(sq_narrow_files, read, 'r', write, 'w'); }
static SqStr sqx_limits__network(const SqVec *listen, const SqVec *connect) { return limits_set(sq_narrow_net, listen, 'l', connect, 'c'); }
