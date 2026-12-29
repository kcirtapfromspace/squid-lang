#if !defined(__APPLE__) && !defined(__wasi__)
#include <sys/random.h>
#endif

static bool sq_random_fill(void *dst, size_t n) {
#if defined(__APPLE__) || defined(__wasi__)
    arc4random_buf(dst, n);
#else
    char *p = dst;
    while (n) {
        ssize_t r = getrandom(p, n > 262144 ? 262144 : n, 0);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) return false;
        p += r;
        n -= r;
    }
#endif
    return true;
}

static bool sqx_rand__word(uint64_t *seed) { return sq_random_fill(seed, sizeof *seed); }

static SqVec *sqx_rand_bytes(int64_t n) {
    if (n <= 0 || n > INT_MAX) return NULL;
    SqVec *v = malloc(sizeof *v + (size_t)n);
    if (!v || !sq_random_fill(v->data, n)) { free(v); return NULL; }
    v->h.rc = 1;
    v->cap = v->len = n;
    return v;
}
