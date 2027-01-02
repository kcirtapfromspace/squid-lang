// The part of the runtime every program needs.
#include "squid.h"
#include <fcntl.h>
#ifdef __linux__
#include <sys/random.h>
#endif
#ifdef __wasi__
#include <sys/stat.h>
#else
#include <sys/wait.h>
#include <sys/resource.h>
#endif

#define SQ_STRINGIZE(x) #x
#define SQ_STRINGIZE2(x) SQ_STRINGIZE(x)
#define SQ_SYMBOL(name) SQ_STRINGIZE2(__USER_LABEL_PREFIX__) #name

bool sq_threads = false;
_Atomic(void (*)(void)) sq_terminal_cleanup = NULL;
/// Threads that have not ended.
_Atomic int sq_tasks = 0;
_Atomic bool sq_stop_flag = false;
int sq_argc;
char **sq_argv;
_Thread_local const SqSite *sq_site;

static bool sq_sampling;
static int sq_continue(int result, SqStr message);
static int sq_samples(const SqTest *tests, int n);
// ---- traps

#ifdef SQ_WEB
static SqStr sq_web_trap_msg;
__attribute__((export_name("sq_web_trap_ptr"))) uint32_t sq_web_trap_ptr(void) { return (uint32_t)(uintptr_t)sq_web_trap_msg.ptr; }
__attribute__((export_name("sq_web_trap_len"))) uint32_t sq_web_trap_len(void) { return (uint32_t)sq_web_trap_msg.len; }
#endif
#ifdef __wasi__
static const SqTest *sq_cur_test;
static int sq_tests_failed;
static int sq_tests_go_on(void);
#endif

#ifdef SQ_DEBUG
static void sq_debug_trap(const SqSite *site, const char *kind, SqStr what);
static void sq_debug_fault(const char *what);
#endif

static _Noreturn void sq_die(const SqSite *site, const char *kind, SqStr what) {
#ifdef SQ_DEBUG
    sq_debug_trap(site, kind, what);
#endif
    sq_restore_terminal();
#ifndef __wasi__
    // Another thread may be stuck in a `print` that nobody reads. It cannot hold up the end for long.
    for (int i = 0; i < 100; i++) {
        if (!ftrylockfile(stdout)) {
            fflush(stdout);
            break;
        }
        usleep(10000);
    }
    char trace[SQ_TRACE_BYTES];
    size_t n = sq_trace(trace, site ? site->fn : NULL, NULL);
    struct iovec parts[] = {
        {(void *)(site ? site->at : ""), site ? strlen(site->at) : 0},
        {": ", site ? 2 : 0}, {(void *)kind, strlen(kind)}, {(void *)what.ptr, what.len},
        {"\n  in ", site ? 6 : 0}, {(void *)(site ? site->fn : ""), site ? strlen(site->fn) : 0},
        {"\n", 1}, {trace, n}
    };
    if (writev(2, parts, 8) < 0) {}
    sq_profile_end();
    _exit(134);
#else
    fflush(stdout);
    // One write, so that threads do not mix their last words.
    SqStr b = {0, "", 0};
    if (site) {
        sq_str_append(&b, sq_str_z(site->at));
        sq_str_append(&b, SQ_LIT(": "));
    }
    sq_str_append(&b, sq_str_z(kind));
    sq_str_append(&b, what);
    if (site) {
        sq_str_append(&b, SQ_LIT("\n  in "));
        sq_str_append(&b, sq_str_z(site->fn));
    }
#ifdef SQ_WEB
    sq_str_drop(sq_web_trap_msg);
    sq_web_trap_msg = b;
    __builtin_trap();
#else
    sq_str_append(&b, SQ_LIT("\n"));
    if (sq_sampling) _exit(sq_continue(1, b));
    if (sq_cur_test) {
        printf("FAIL %s\n     %s\n", sq_cur_test->name, sq_cur_test->at);
        for (const char *l = b.ptr, *end = b.ptr + b.len, *nl; l < end && (nl = memchr(l, '\n', (size_t)(end - l))); l = nl + 1)
            printf("     | %.*s\n", (int)(nl - l), l);
        fflush(stdout);
        // Nothing can unwind the stack here, so the other tests run on top of it.
        sq_tests_failed++;
        _exit(sq_tests_go_on());
    }
    if (write(2, b.ptr, (size_t)b.len) < 0) {}
    __builtin_trap();
#endif
#endif
}

void sq_trap(const SqSite *site, const char *what) { sq_die(site, "trap: ", sq_str_z(what)); }
void sq_trap_index(const SqSite *site, int64_t i, int64_t len) {
    char s[96];
    snprintf(s, sizeof s, "index %" PRId64 " is out of range; the length is %" PRId64, i, len);
    sq_trap(site, s);
}
void sq_trap_key(const SqSite *site, const void *key, const SqType *t) {
    SqStr b = {0, "", 0};
    sq_str_append(&b, SQ_LIT("the key is not in the map: "));
    sq_show(&b, key, t, true);
    sq_die(site, "trap: ", b);
}
void sq_trap_convert(const SqSite *site, const char *to) {
    char s[64];
    snprintf(s, sizeof s, "the number does not fit in `%s`", to);
    sq_trap(site, s);
}

// ---- memory

void *sq_alloc(size_t n) {
    sq_profile_note(SQ_ALLOC, (int64_t)n, 1 << 18);
    void *p = malloc(n);
    if (SQ_UNLIKELY(!p)) sq_trap(0, "out of memory");
    return p;
}
void *sq_alloc_n(int64_t n, size_t size) {
    if (SQ_UNLIKELY(n < 0 || (uint64_t)n > PTRDIFF_MAX / (size ? size : 1))) sq_trap(0, "out of memory");
    return sq_alloc((size_t)n * size);
}
#if defined(__wasm__) || defined(__APPLE__)
#ifdef __wasm__
// `realloc` of the C library there copies one byte at a time.
#define SQ_MOVED (SQ_SMALL + 1)
#else
// What `realloc` of macOS leaves behind when it moves a large block, it never gives back: as much as the block was.
#define SQ_MOVED (1 << 20)
size_t malloc_size(const void *);
#endif
/// A larger block with what was `used` of the old one. Nothing where there is no room for both: the old one may still grow where it is.
static SQ_UNUSED void *sq_moved(void *p, size_t used, size_t n) {
    void *q = malloc(n);
    if (!q) return 0;
    memcpy(q, p, used);
    free(p);
    return q;
}
#endif
void *sq_realloc(void *p, size_t n) {
    sq_profile_note(SQ_ALLOC, (int64_t)n, 1 << 18);
    void *q = 0;
#ifdef __APPLE__
    size_t had = p ? malloc_size(p) : 0;
    if (had >= SQ_MOVED && n > had) q = sq_moved(p, had, n);
#endif
    if (!q) q = realloc(p, n);
    if (SQ_UNLIKELY(!q)) sq_trap(0, "out of memory");
    return q;
}
void *sq_realloc_n(void *p, int64_t n, size_t size) {
    if (SQ_UNLIKELY(n < 0 || (uint64_t)n > PTRDIFF_MAX / (size ? size : 1))) sq_trap(0, "out of memory");
    return sq_realloc(p, (size_t)n * size);
}

// 4 MB of each size for the first thread. For the others, of which there can be many, a sixteenth of that, and up to 4 MB if they
// use it.
#define SQ_ROOM(kb) {(kb) * 64, (kb) * 32, (kb) * 21, (kb) * 16, (kb) * 12, (kb) * 10, (kb) * 9, (kb) * 8}
SqPool sq_main_pool = {.room = SQ_ROOM(4096)};
_Thread_local SqPool *sq_thread_pool;
#ifdef __wasi__
SqPool *sq_pool_new(void) { return &sq_main_pool; }
#else
static pthread_key_t sq_pool_key;
static void sq_pool_end(void *q) {
    SqPool *p = q;
    // What is freed after this gets a new pool, and that comes here once more.
    sq_thread_pool = 0;
    for (int k = 0; k < SQ_SMALL / 16; k++)
        for (SqFree *b = p->free[k], *next; b; b = next) {
            next = b->next;
            free(b);
        }
    free(p->later);
    free(p);
}
static void sq_pool_once(void) {
    if (pthread_key_create(&sq_pool_key, sq_pool_end)) sq_trap(0, "out of memory");
}
SqPool *sq_pool_new(void) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, sq_pool_once);
    SqPool *p = calloc(1, sizeof *p);
    if (!p) sq_trap(0, "out of memory");
    *p = (SqPool){.room = SQ_ROOM(256), .spare = SQ_ROOM(3840)};
    sq_thread_pool = p;
    if (pthread_setspecific(sq_pool_key, p)) sq_trap(0, "out of memory");
    return p;
}
#endif
#if !defined(SQ_LEAKS) && !defined(SQ_TSAN)
/// None is waiting. A thread that gave blocks back and now needs new ones keeps more of them from here on.
void *sq_block_new(SqPool *p, size_t k) {
    uint32_t more = p->spilled[k] < p->spare[k] ? p->spilled[k] : p->spare[k];
    p->room[k] += more;
    p->spare[k] -= more;
    p->spilled[k] = 0;
    return sq_alloc((k + 1) * 16);
}
/// A small one goes back to where it came from, and the larger one comes from where it will go. With `realloc`, texts that grow
/// would take from one size and give to another, until as many wait there as there is room for, in every thread.
void *sq_block_grow(void *p, size_t had, size_t used SQ_UNUSED, size_t n) {
#ifdef __wasm__
    // `realloc` of the C library there copies one byte at a time.
    if (had > SQ_SMALL && n > had) {
        void *q = malloc(n);
        // Where there is no room for both, it may still grow where it is.
        if (!q) return sq_realloc(p, n);
        memcpy(q, p, had);
        free(p);
        return q;
    }
#endif
#ifdef SQ_MOVED
    void *moved = had >= SQ_MOVED && n > had ? sq_moved(p, used, n) : 0;
    if (moved) {
        sq_profile_note(SQ_ALLOC, (int64_t)n, 1 << 18);
        return moved;
    }
#endif
    if (had > SQ_SMALL) return sq_realloc(p, n <= SQ_SMALL ? (n + 15) / 16 * 16 : n);
    if (n <= (had + 15) / 16 * 16) return p;
    void *q = sq_block(n);
    memcpy(q, p, had);
    sq_block_free(p, had);
    return q;
}
#else
#if defined(SQ_LEAKS) && !defined(__wasm__) && !defined(SQ_RUNNER)
size_t __sanitizer_get_allocated_size(const volatile void *);
#endif
void sq_block_free(void *p, size_t n SQ_UNUSED) {
#if defined(SQ_LEAKS) && !defined(__wasm__) && !defined(SQ_RUNNER)
    if (__sanitizer_get_allocated_size(p) != n) sq_trap(0, "a block is freed with another size than it was made with; this is a fault in Squid");
#endif
    free(p);
}
void *sq_block_grow(void *p, size_t had SQ_UNUSED, size_t used SQ_UNUSED, size_t n) {
#if defined(SQ_LEAKS) && !defined(__wasm__) && !defined(SQ_RUNNER)
    if (__sanitizer_get_allocated_size(p) != had) sq_trap(0, "a block grows from another size than it was made with; this is a fault in Squid");
#endif
    return sq_realloc(p, n);
}
#endif

struct SqLater {
    void *block;
    void (*free_block)(void *, const SqType *);
    const SqType *t;
};
void sq_free_later(SqPool *p, void *block, void (*free_block)(void *, const SqType *), const SqType *t) {
    if (p->later_n == p->later_cap) {
        p->later_cap = p->later_cap ? p->later_cap * 2 : 64;
        p->later = sq_realloc(p->later, p->later_cap * sizeof(SqLater));
    }
    p->later[p->later_n++] = (SqLater){block, free_block, t};
}
void sq_free_rest(SqPool *p) {
    while (p->later_n) {
        SqLater x = p->later[--p->later_n];
        p->depth++;
        x.free_block(x.block, x.t);
        p->depth--;
    }
    free(p->later);
    p->later = 0;
    p->later_cap = 0;
}

void *sq_handle_new(size_t size, void (*drop)(SqHandle *)) {
    sq_profile_note(SQ_ALLOC, (int64_t)size, 1 << 18);
    SqHandle *h = calloc(1, size);
    if (!h) sq_trap(0, "out of memory");
    h->h.rc = 1;
    h->drop = drop;
    return h;
}
void sq_handle_free(void *p, const SqType *t SQ_UNUSED) { ((SqHandle *)p)->drop(p); }
void sq_handle_gone(SqHandle *p) { sq_free_deep(p, sq_handle_free, 0); }
void sq_fn_gone(SqEnv *e) { sq_free_deep(e, e->drop, 0); }
void sq_str_gone(SqHdr *b) { sq_block_free(b, sizeof(SqStrBuf) + (size_t)((SqStrBuf *)b)->cap); }

// ---- hashing: wyhash's mixing, seeded anew for each run

// Two secrets. A key that can equal the other factor of a product makes it 0, whatever the seed is, so no factor is a known constant.
static uint64_t sq_seed;
uint64_t sq_salt;
/// Bytes that nobody can guess.
bool sq_random(void *dst, size_t n) {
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
static void sq_choose_seed(void) {
    if (sq_random(&sq_seed, sizeof sq_seed) && sq_random(&sq_salt, sizeof sq_salt)) return;
    sq_seed = (uint64_t)time(0) * 0x9E3779B97F4A7C15ULL ^ (uint64_t)getpid();
    sq_salt = sq_seed * 0xe7037ed1a0b428dbULL ^ (uint64_t)(uintptr_t)&sq_seed;
}
static inline uint64_t sq_mix(uint64_t a, uint64_t b) {
#ifdef __SIZEOF_INT128__
    __uint128_t r = (__uint128_t)a * b;
    return (uint64_t)r ^ (uint64_t)(r >> 64);
#else
    uint64_t al = (uint32_t)a, ah = a >> 32, bl = (uint32_t)b, bh = b >> 32;
    uint64_t p0 = al * bl, p1 = al * bh, p2 = ah * bl, p3 = ah * bh;
    uint64_t mid = (p0 >> 32) + (uint32_t)p1 + (uint32_t)p2;
    uint64_t lo = (p0 & 0xffffffffu) | (mid << 32);
    uint64_t hi = p3 + (p1 >> 32) + (p2 >> 32) + (mid >> 32);
    return lo ^ hi;
#endif
}
static inline uint64_t sq_read64(const uint8_t *p) {
    uint64_t v;
    memcpy(&v, p, 8);
    return v;
}
static inline uint64_t sq_hash_u64(uint64_t x, uint64_t h) { return sq_mix(x ^ sq_salt, h ^ 0xe7037ed1a0b428dbULL); }
static inline uint64_t sq_read32(const void *p) {
    uint32_t v;
    memcpy(&v, p, 4);
    return v;
}
static inline uint64_t sq_hash_text(const void *data, size_t n, uint64_t h) {
    const uint8_t *p = data;
    size_t left = n;
    while (left > 16) {
        h = sq_mix(sq_read64(p) ^ sq_salt, sq_read64(p + 8) ^ h);
        p += 16;
        left -= 16;
    }
    uint64_t a = 0, b = 0;
    if (left >= 8) {
        a = sq_read64(p);
        b = sq_read64(p + left - 8);
    } else if (left >= 4) {
        a = sq_read32(p);
        b = sq_read32(p + left - 4);
    } else if (left) a = (uint64_t)p[0] << 16 | (uint64_t)p[left / 2] << 8 | p[left - 1];
    return sq_mix(0xe7037ed1a0b428dbULL ^ n, sq_mix(a ^ sq_salt, b ^ h));
}
uint64_t sq_hash_bytes(const void *data, size_t n, uint64_t h) { return sq_hash_text(data, n, h); }
static inline bool sq_text_eq(const char *a, const char *b, size_t n) {
    if (n > 64) return memcmp(a, b, n) == 0;
    if (n >= 8) {
        for (size_t i = 0; i + 8 < n; i += 8)
            if (sq_read64((const uint8_t *)a + i) != sq_read64((const uint8_t *)b + i)) return false;
        return sq_read64((const uint8_t *)a + n - 8) == sq_read64((const uint8_t *)b + n - 8);
    }
    if (n >= 4) return sq_read32(a) == sq_read32(b) && sq_read32(a + n - 4) == sq_read32(b + n - 4);
    return !n || (a[0] == b[0] && a[n / 2] == b[n / 2] && a[n - 1] == b[n - 1]);
}
bool sq_bytes_eq(const char *a, const char *b, size_t n) { return sq_text_eq(a, b, n); }

// ---- str

SqStr sq_str_new(const char *p, int64_t n) {
    if (n == 0) return (SqStr){0, "", 0};
    if (SQ_UNLIKELY(n < 0 || (uint64_t)n > SIZE_MAX - sizeof(SqStrBuf) - 1)) sq_trap(sq_site, "out of memory");
    SqStrBuf *b = sq_block(sizeof(SqStrBuf) + (size_t)n);
    b->h.rc = 1;
    b->cap = n;
    if (p) memcpy(sq_str_data(b), p, (size_t)n);
    return (SqStr){&b->h, sq_str_data(b), n};
}
/// An empty text that can grow by `n` bytes in place.
SqStr sq_str_room(int64_t n) {
    SqStr s = sq_str_new(0, n);
    s.len = 0;
    return s;
}
SqStr sq_str_z(const char *p) { return (SqStr){0, p, (int64_t)strlen(p)}; }
int sq_str_cmp(SqStr a, SqStr b) {
    int64_t n = a.len < b.len ? a.len : b.len;
    int c = n ? memcmp(a.ptr, b.ptr, (size_t)n) : 0;
    return c ? c : (a.len > b.len) - (a.len < b.len);
}
char *sq_str_grow(SqStr *s, int64_t n) {
    SqStrBuf *b = (SqStrBuf *)s->buf;
    if (SQ_UNLIKELY(n < 0 || s->len > INT64_MAX - n)) sq_trap(sq_site, "out of memory");
    int64_t want = s->len + n;
    uint64_t max = SIZE_MAX - sizeof(SqStrBuf) - 1;
    if (SQ_UNLIKELY((uint64_t)want > max)) sq_trap(sq_site, "out of memory");
    if (b && sq_unique(&b->h) && (s->ptr - sq_str_data(b)) + want <= b->cap) return (char *)s->ptr + s->len;
    int64_t cap = want < 32 ? 32 : want;
    if (cap < s->len * 2) cap = s->len * 2;
    if ((uint64_t)cap > max) cap = (int64_t)max;
    if (b && sq_unique(&b->h) && s->ptr == sq_str_data(b)) {
        b = sq_block_grow(b, sizeof(SqStrBuf) + (size_t)b->cap, sizeof(SqStrBuf) + (size_t)s->len, sizeof(SqStrBuf) + (size_t)cap);
        b->cap = cap;
        s->buf = &b->h;
        s->ptr = sq_str_data(b);
        return sq_str_data(b) + s->len;
    }
    // A part of a text that nobody else holds is copied too, but no one could avoid that.
    if (b && !sq_unique(&b->h)) sq_profile_note(SQ_COPY, s->len, 1 << 16);
    SqStr r = sq_str_new(0, cap);
    if (s->len) memcpy((char *)r.ptr, s->ptr, (size_t)s->len);
    r.len = s->len;
    sq_str_drop(*s);
    *s = r;
    return (char *)r.ptr + r.len;
}
void sq_str_append(SqStr *s, SqStr t) {
    if (t.len == 0) return;
    memcpy(sq_str_grow(s, t.len), t.ptr, (size_t)t.len);
    s->len += t.len;
}
SqStr sq_str_concat(SqStr a, SqStr b) {
    SqStr r = sq_str_new(0, a.len + b.len);
    if (a.len) memcpy((char *)r.ptr, a.ptr, (size_t)a.len);
    if (b.len) memcpy((char *)r.ptr + a.len, b.ptr, (size_t)b.len);
    return r;
}
SqStr sq_str_concat_all(int n, const SqStr *parts) {
    int64_t len = 0;
    for (int i = 0; i < n; i++) {
        if (SQ_UNLIKELY(parts[i].len > INT64_MAX - len)) sq_trap(sq_site, "out of memory");
        len += parts[i].len;
    }
    SqStr r = sq_str_new(0, len);
    char *to = (char *)r.ptr;
    for (int i = 0; i < n; i++) {
        if (parts[i].len) memcpy(to, parts[i].ptr, (size_t)parts[i].len);
        to += parts[i].len;
    }
    return r;
}
char *sq_cstr(SqStr s) {
    if (s.len && memchr(s.ptr, 0, (size_t)s.len)) return 0;
    char *p = sq_alloc((size_t)s.len + 1);
    if (s.len) memcpy(p, s.ptr, (size_t)s.len);
    p[s.len] = 0;
    return p;
}

/// What the system calls this error. `strerror` keeps its text where all threads write.
static inline const char *sq_errno_text(int e, char *buf, size_t n) {
    snprintf(buf, n, "unknown error");
#if defined(__GLIBC__) && defined(_GNU_SOURCE)
    return strerror_r(e, buf, n);
#else
    strerror_r(e, buf, n);
    return buf;
#endif
}

/// Bytes in the character at `p`, or 0 when it is not valid UTF-8.
static int sq_utf8_len(const uint8_t *p, int64_t left) {
    uint8_t c = p[0];
    if (c < 0x80) return 1;
    if (c < 0xC2 || c > 0xF4) return 0;
    int n = c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4;
    if (left < n) return 0;
    for (int i = 1; i < n; i++)
        if ((p[i] & 0xC0) != 0x80) return 0;
    if (c == 0xE0 && p[1] < 0xA0) return 0;
    if (c == 0xED && p[1] > 0x9F) return 0;
    if (c == 0xF0 && p[1] < 0x90) return 0;
    if (c == 0xF4 && p[1] > 0x8F) return 0;
    return n;
}
static bool sq_utf8_ok(const uint8_t *p, int64_t n) {
    for (int64_t i = 0; i < n;) {
        while (n - i >= 8) {
            uint64_t word;
            memcpy(&word, p + i, sizeof word);
            if (word & UINT64_C(0x8080808080808080)) break;
            i += 8;
        }
        if (i == n) break;
        int k = sq_utf8_len(p + i, n - i);
        if (!k) return false;
        i += k;
    }
    return true;
}
/// Text from outside: what is not UTF-8 becomes U+FFFD.
static SqStr sq_str_lossy(const void *data, int64_t n) {
    const uint8_t *p = data;
    if (sq_utf8_ok(p, n)) return sq_str_new(data, n);
    SqStr b = {0, "", 0};
    for (int64_t i = 0; i < n;) {
        int k = sq_utf8_len(p + i, n - i);
        if (k) sq_str_append(&b, (SqStr){0, (const char *)p + i, k});
        else sq_str_append(&b, SQ_LIT("\xEF\xBF\xBD"));
        i += k ? k : 1;
    }
    return b;
}

static inline int64_t sqx_str_len(SqStr s) { return s.len; }
static inline uint8_t sqx_str_byte(SqStr s, int64_t i, const SqSite *site) {
    if (SQ_UNLIKELY((uint64_t)i >= (uint64_t)s.len)) sq_trap_index(site, i, s.len);
    return (uint8_t)s.ptr[i];
}
static inline bool sq_boundary(SqStr s, int64_t i) { return i == 0 || i == s.len || ((uint8_t)s.ptr[i] & 0xC0) != 0x80; }
/// A slice for as long as `s` is there: it is not counted.
static inline SqStr sqx_str_part(SqStr s, int64_t from, int64_t to, const SqSite *site) {
    if (SQ_UNLIKELY(from < 0 || to > s.len || from > to)) {
        char m[112];
        snprintf(m, sizeof m, "the slice %" PRId64 "..%" PRId64 " is out of range; the length is %" PRId64, from, to, s.len);
        sq_trap(site, m);
    }
    if (SQ_UNLIKELY(!sq_boundary(s, from) || !sq_boundary(s, to))) sq_trap(site, "the slice cuts a character in two");
    if (from == to) return (SqStr){0, "", 0};
    return (SqStr){s.buf, s.ptr + from, to - from};
}
static inline SqStr sqx_str_slice(SqStr s, int64_t from, int64_t to, const SqSite *site) {
    SqStr r = sqx_str_part(s, from, to, site);
    sq_retain(r.buf);
    return r;
}
static inline SqStr sq_sub(SqStr s, int64_t from, int64_t to) { return sqx_str_slice(s, from, to, 0); }
static inline bool sqx_str_starts_with(SqStr s, SqStr p) { return s.len >= p.len && (p.len == 0 || memcmp(s.ptr, p.ptr, (size_t)p.len) == 0); }
static inline bool sqx_str_ends_with(SqStr s, SqStr p) { return s.len >= p.len && (p.len == 0 || memcmp(s.ptr + s.len - p.len, p.ptr, (size_t)p.len) == 0); }
static int64_t sqx_str__find(SqStr s, SqStr p, int64_t from) {
    if (from < 0) from = 0;
    if (from > s.len || p.len > s.len - from) return -1;
    if (p.len == 0) return from;
    const char *r = p.len == 1 ? memchr(s.ptr + from, p.ptr[0], (size_t)(s.len - from)) : memmem(s.ptr + from, (size_t)(s.len - from), p.ptr, (size_t)p.len);
    return r ? r - s.ptr : -1;
}
static int64_t sqx_str__find_last(SqStr s, SqStr p) {
    for (int64_t i = s.len - p.len; i >= 0; i--)
        if (p.len == 0 || (s.ptr[i] == p.ptr[0] && memcmp(s.ptr + i, p.ptr, (size_t)p.len) == 0)) return i;
    return -1;
}
static inline bool sq_space(char c) { return c == ' ' || (c >= 9 && c <= 13); }
static SqStr sqx_str_trim_start(SqStr s) {
    int64_t i = 0;
    while (i < s.len && sq_space(s.ptr[i])) i++;
    return sq_sub(s, i, s.len);
}
static SqStr sqx_str_trim_end(SqStr s) {
    int64_t n = s.len;
    while (n > 0 && sq_space(s.ptr[n - 1])) n--;
    return sq_sub(s, 0, n);
}
static SqStr sqx_str_trim(SqStr s) {
    int64_t i = 0, n = s.len;
    while (i < n && sq_space(s.ptr[i])) i++;
    while (n > i && sq_space(s.ptr[n - 1])) n--;
    return sq_sub(s, i, n);
}
static int64_t sqx_str__char_len(SqStr s, int64_t i) {
    int k = sq_utf8_len((const uint8_t *)s.ptr + i, s.len - i);
    return k ? k : 1;
}

static inline bool sq_piece(SqStr s, int64_t from, int64_t to, SqStr *out) {
    *out = from == to ? (SqStr){0, "", 0} : (SqStr){s.buf, s.ptr + from, to - from};
    return true;
}
static inline bool sq_is_space(char c) { return c == 32 || (c >= 9 && c <= 13); }
bool sq_next_word(SqStr s, int64_t *at, SqStr *out) {
    int64_t i = *at;
    while (i < s.len && sq_is_space(s.ptr[i])) i++;
    if (i == s.len) return false;
    int64_t from = i;
    while (i < s.len) {
        unsigned char c = s.ptr[i];
        if (c <= 32 && sq_is_space(c)) break;
        i++;
    }
    // Skip the delimiter already tested, if there was one.
    *at = i + (i < s.len);
    return sq_piece(s, from, i, out);
}
bool sq_next_line(SqStr s, int64_t *at, SqStr *out) {
    int64_t from = *at;
    if (from >= s.len) return false;
    const char *end = memchr(s.ptr + from, '\n', (size_t)(s.len - from));
    int64_t to = end ? end - s.ptr : s.len;
    *at = to + 1;
    return sq_piece(s, from, to > from && s.ptr[to - 1] == '\r' ? to - 1 : to, out);
}
bool sq_next_char(SqStr s, int64_t *at, SqStr *out) {
    int64_t from = *at;
    if (from >= s.len) return false;
    *at = from + sqx_str__char_len(s, from);
    return sq_piece(s, from, *at, out);
}
bool sq_next_part(SqStr s, SqStr separator, int64_t *at, SqStr *out) {
    if (!separator.len) return sq_next_char(s, at, out);
    int64_t from = *at;
    if (from < 0) return false;
    int64_t to = sqx_str__find(s, separator, from);
    *at = to < 0 ? -1 : to + separator.len;
    return sq_piece(s, from, to < 0 ? s.len : to, out);
}
static uint32_t sqx_str_code_at(SqStr s, int64_t i, const SqSite *site) {
    if (SQ_UNLIKELY((uint64_t)i >= (uint64_t)s.len)) sq_trap_index(site, i, s.len);
    const uint8_t *p = (const uint8_t *)s.ptr + i;
    switch (sq_utf8_len(p, s.len - i)) {
    case 1: return p[0];
    case 2: return (uint32_t)(p[0] & 0x1F) << 6 | (p[1] & 0x3F);
    case 3: return (uint32_t)(p[0] & 0x0F) << 12 | (uint32_t)(p[1] & 0x3F) << 6 | (p[2] & 0x3F);
    case 4: return (uint32_t)(p[0] & 0x07) << 18 | (uint32_t)(p[1] & 0x3F) << 12 | (uint32_t)(p[2] & 0x3F) << 6 | (p[3] & 0x3F);
    }
    return 0xFFFD;
}
static int64_t sqx_str_count_chars(SqStr s) {
    int64_t n = 0;
    for (int64_t i = 0; i < s.len; i++) n += ((uint8_t)s.ptr[i] & 0xC0) != 0x80;
    return n;
}
static SqStr sqx_str_replace(SqStr s, SqStr p, SqStr with) {
    if (p.len == 0 || sqx_str__find(s, p, 0) < 0) {
        sq_str_retain(s);
        return s;
    }
    SqStr b = {0, "", 0};
    int64_t from = 0, i;
    while ((i = sqx_str__find(s, p, from)) >= 0) {
        sq_str_append(&b, (SqStr){0, s.ptr + from, i - from});
        sq_str_append(&b, with);
        from = i + p.len;
    }
    sq_str_append(&b, (SqStr){0, s.ptr + from, s.len - from});
    return b;
}
static SqStr sqx_str_repeat(SqStr s, int64_t times, const SqSite *site) {
    int64_t n;
    if (times <= 0 || s.len == 0) return (SqStr){0, "", 0};
    if (__builtin_mul_overflow(times, s.len, &n)) sq_trap(site, "out of memory");
    SqStr b = sq_str_new(0, n);
    for (int64_t i = 0; i < times; i++) memcpy((char *)b.ptr + i * s.len, s.ptr, (size_t)s.len);
    return b;
}
static SqStr sqx_str_upper(SqStr s) {
    SqStr b = sq_str_new(s.ptr, s.len);
    for (int64_t i = 0; i < b.len; i++)
        if (b.ptr[i] >= 'a' && b.ptr[i] <= 'z') ((char *)b.ptr)[i] -= 32;
    return b;
}
static SqStr sqx_str_lower(SqStr s) {
    SqStr b = sq_str_new(s.ptr, s.len);
    for (int64_t i = 0; i < b.len; i++)
        if (b.ptr[i] >= 'A' && b.ptr[i] <= 'Z') ((char *)b.ptr)[i] += 32;
    return b;
}
static bool sq_parse_u(SqStr s, uint64_t *out) {
    if (s.len == 0) return false;
    uint64_t n = 0;
    // Even nineteen nines fit in u64.
    if (s.len <= 19) {
        for (int64_t i = 0; i < s.len; i++) {
            unsigned d = (unsigned char)s.ptr[i] - '0';
            if (d > 9) return false;
            n = n * 10 + d;
        }
        *out = n;
        return true;
    }
    for (int64_t i = 0; i < s.len; i++) {
        unsigned d = (unsigned char)s.ptr[i] - '0';
        if (d > 9 || __builtin_mul_overflow(n, 10, &n) || __builtin_add_overflow(n, d, &n)) return false;
    }
    *out = n;
    return true;
}
static bool sq_parse_i(SqStr s, int64_t *out) {
    bool neg = s.len > 0 && s.ptr[0] == '-';
    uint64_t n;
    if (!sq_parse_u((SqStr){0, s.ptr + neg, s.len - neg}, &n)) return false;
    if (n > (uint64_t)INT64_MAX + neg) return false;
    *out = neg ? (int64_t)(0 - n) : (int64_t)n;
    return true;
}
static bool sq_parse_f(SqStr s, double *out) {
    // Most numbers are short. Below 2^53 and 10^22, both are exact, so one division rounds as it should.
    static const double power[] = {1e0,  1e1,  1e2,  1e3,  1e4,  1e5,  1e6,  1e7,  1e8,  1e9,  1e10, 1e11,
                                   1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22};
    bool neg = s.len > 0 && s.ptr[0] == '-', point = false;
    uint64_t m = 0;
    int digits = 0, after = 0;
    int64_t i = neg || (s.len > 0 && s.ptr[0] == '+');
    for (; i < s.len && m < (UINT64_C(1) << 53) / 10; i++) {
        char c = s.ptr[i];
        if (c >= '0' && c <= '9') {
            m = m * 10 + (uint64_t)(c - '0');
            digits++;
            after += point;
        } else if (c == '.' && !point) point = true;
        else break;
    }
    if (i == s.len && digits > 0 && after <= 22) {
        double x = (double)m / power[after];
        *out = neg ? -x : x;
        return true;
    }
    char buf[512];
    if (s.len == 0 || s.len >= (int64_t)sizeof buf) return false;
    for (i = 0; i < s.len; i++) {
        char c = s.ptr[i];
        if (!(c >= '0' && c <= '9') && c != '+' && c != '-' && c != '.' && c != 'e' && c != 'E') return false;
    }
    memcpy(buf, s.ptr, (size_t)s.len);
    buf[s.len] = 0;
    char *end;
    double x = strtod(buf, &end);
    if (*end || !isfinite(x)) return false;
    *out = x;
    return true;
}
static bool sqx_str__parse_int(SqStr s, int64_t *out) { return sq_parse_i(s, out); }
static bool sqx_str__is_uint(SqStr s) { uint64_t n; return sq_parse_u(s, &n); }
static uint64_t sqx_str__uint(SqStr s) { uint64_t n = 0; sq_parse_u(s, &n); return n; }
static bool sqx_str__is_float(SqStr s) { double n; return sq_parse_f(s, &n); }
static double sqx_str__float(SqStr s) { double n = 0; sq_parse_f(s, &n); return n; }
static SqStr sqx_str_from_code(uint32_t c) {
    char b[4];
    if (c > 0x10FFFF || (c >= 0xD800 && c < 0xE000)) c = 0xFFFD;
    if (c < 0x80) { b[0] = (char)c; return sq_str_new(b, 1); }
    if (c < 0x800) { b[0] = (char)(0xC0 | c >> 6); b[1] = (char)(0x80 | (c & 63)); return sq_str_new(b, 2); }
    if (c < 0x10000) { b[0] = (char)(0xE0 | c >> 12); b[1] = (char)(0x80 | (c >> 6 & 63)); b[2] = (char)(0x80 | (c & 63)); return sq_str_new(b, 3); }
    b[0] = (char)(0xF0 | c >> 18); b[1] = (char)(0x80 | (c >> 12 & 63)); b[2] = (char)(0x80 | (c >> 6 & 63)); b[3] = (char)(0x80 | (c & 63));
    return sq_str_new(b, 4);
}

// ---- numbers

static inline int64_t sqx_i64_wrapping_add(int64_t a, int64_t b) { return (int64_t)((uint64_t)a + (uint64_t)b); }
static inline int64_t sqx_i64_wrapping_sub(int64_t a, int64_t b) { return (int64_t)((uint64_t)a - (uint64_t)b); }
static inline int64_t sqx_i64_wrapping_mul(int64_t a, int64_t b) { return (int64_t)((uint64_t)a * (uint64_t)b); }
static inline uint64_t sqx_u64_wrapping_add(uint64_t a, uint64_t b) { return a + b; }
static inline uint64_t sqx_u64_wrapping_sub(uint64_t a, uint64_t b) { return a - b; }
static inline uint64_t sqx_u64_wrapping_mul(uint64_t a, uint64_t b) { return a * b; }
static inline uint32_t sqx_u32_wrapping_add(uint32_t a, uint32_t b) { return a + b; }
static inline uint32_t sqx_u32_wrapping_sub(uint32_t a, uint32_t b) { return a - b; }
static inline uint32_t sqx_u32_wrapping_mul(uint32_t a, uint32_t b) { return a * b; }
static inline int64_t sqx_u64_count_ones(uint64_t a) { return __builtin_popcountll(a); }
static inline int64_t sqx_u64_leading_zeros(uint64_t a) { return a ? __builtin_clzll(a) : 64; }
static inline int64_t sqx_u64_trailing_zeros(uint64_t a) { return a ? __builtin_ctzll(a) : 64; }
static SqStr sqx_u64_to_hex(uint64_t n) {
    char b[20];
    return sq_str_new(b, snprintf(b, sizeof b, "%" PRIx64, n));
}
#define SQ_F1(name, fn) static inline double sqx_f64_##name(double x) { return fn(x); }
SQ_F1(abs, fabs) SQ_F1(floor, floor) SQ_F1(ceil, ceil) SQ_F1(round, round) SQ_F1(trunc, trunc) SQ_F1(sqrt, sqrt) SQ_F1(exp, exp) SQ_F1(ln, log) SQ_F1(log2, log2)
SQ_F1(sinh, sinh) SQ_F1(cosh, cosh) SQ_F1(tanh, tanh) SQ_F1(asinh, asinh) SQ_F1(acosh, acosh) SQ_F1(atanh, atanh) SQ_F1(exp_m1, expm1) SQ_F1(ln_1p, log1p) SQ_F1(cbrt, cbrt)
SQ_F1(log10, log10) SQ_F1(sin, sin) SQ_F1(cos, cos) SQ_F1(tan, tan) SQ_F1(asin, asin) SQ_F1(acos, acos) SQ_F1(atan, atan)
static inline double sqx_f64_pow(double x, double y) { return pow(x, y); }
static inline double sqx_f64_atan2(double y, double x) { return atan2(y, x); }
static inline double sqx_f64_rem(double x, double y) { return fmod(x, y); }
static inline bool sqx_f64_is_finite(double x) { return isfinite(x); }
static inline uint64_t sqx_f64_to_bits(double x) { uint64_t n; memcpy(&n, &x, 8); return n; }
static inline double sqx_f64_from_bits(uint64_t n) { double x; memcpy(&x, &n, 8); return x; }
static inline uint32_t sqx_f64_to_f32_bits(double x) { float f = (float)x; uint32_t n; memcpy(&n, &f, 4); return n; }
static inline double sqx_f64_from_f32_bits(uint32_t n) { float f; memcpy(&f, &n, 4); return f; }
static SqStr sqx_f64_to_fixed(double x, int64_t digits) {
    char b[400];
    if (digits < 0) digits = 0;
    if (digits > 60) digits = 60;
    if (isnan(x)) return SQ_LIT("nan");
    if (digits <= 9 && fabs(x) < 1e6) {
        // The product is `n + fraction + low` exactly, so this rounds just as the slow way does: a tie goes
        // to the even digit.
        static const double tens[] = {1, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9};
        double y = fabs(x), high = y * tens[digits], low = fma(y, tens[digits], -high), whole = floor(high);
        double over = high - whole - 0.5;
        uint64_t n = (uint64_t)whole;
        if (over > -low || (over == -low && (n & 1))) n++;
        int i = sizeof b;
        for (int64_t d = 0; d < digits; d++, n /= 10) b[--i] = (char)('0' + n % 10);
        if (digits) b[--i] = '.';
        do b[--i] = (char)('0' + n % 10);
        while (n /= 10);
        if (signbit(x)) b[--i] = '-';
        return sq_str_new(b + i, (int64_t)sizeof b - i);
    }
    return sq_str_new(b, snprintf(b, sizeof b, "%.*f", (int)digits, x));
}

// ---- showing

static SqStr sq_decimal(char *start, uint64_t n, bool neg) {
    // floor(log10(2) * bits) is at most one away from the digit count.
    static const uint64_t powers[] = {
        1ULL, 10ULL, 100ULL, 1000ULL,
        10000ULL, 100000ULL, 1000000ULL, 10000000ULL,
        100000000ULL, 1000000000ULL, 10000000000ULL, 100000000000ULL,
        1000000000000ULL, 10000000000000ULL, 100000000000000ULL, 1000000000000000ULL,
        10000000000000000ULL, 100000000000000000ULL, 1000000000000000000ULL, 10000000000000000000ULL
    };
    int d = ((64 - __builtin_clzll(n | 1)) * 1233) >> 12;
    char *end = start + neg + d + (n >= powers[d] || !n);
    static const char pairs[] =
        "0001020304050607080910111213141516171819202122232425262728293031323334353637383940414243444546474849"
        "5051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899";
    char *p = end;
    while (n >= 100) {
        p -= 2;
        memcpy(p, pairs + 2 * (n % 100), 2);
        n /= 100;
    }
    if (n < 10) *--p = (char)('0' + n);
    else {
        p -= 2;
        memcpy(p, pairs + 2 * n, 2);
    }
    if (neg) *--p = '-';
    return (SqStr){0, p, end - p};
}
void sq_show_u64(SqStr *b, uint64_t n) {
    char s[20];
    sq_str_append(b, sq_decimal(s, n, false));
}
void sq_show_i64(SqStr *b, int64_t n) {
    char s[20];
    sq_str_append(b, sq_decimal(s, n < 0 ? 0 - (uint64_t)n : (uint64_t)n, n < 0));
}
// The shortest digits that read back as the same number, and among those the nearest. After Raffaello Giulietti, "The
// Schubfach way to render doubles": three products with a power of ten, exact enough to decide everything.

typedef struct { uint64_t high, low; } SqWide;
static inline SqWide sq_product(uint64_t a, uint64_t b) {
#ifdef __SIZEOF_INT128__
    __uint128_t r = (__uint128_t)a * b;
    return (SqWide){(uint64_t)(r >> 64), (uint64_t)r};
#else
    uint64_t al = (uint32_t)a, ah = a >> 32, bl = (uint32_t)b, bh = b >> 32;
    uint64_t p0 = al * bl, p1 = al * bh, p2 = ah * bl, p3 = ah * bh;
    uint64_t mid = (p0 >> 32) + (uint32_t)p1 + (uint32_t)p2;
    return (SqWide){p3 + (p1 >> 32) + (p2 >> 32) + (mid >> 32), (p0 & 0xffffffffu) | (mid << 32)};
#endif
}
enum { SQ_TEN_LOW = -292, SQ_TEN_HIGH = 324 };
/// 10^i for i from -292 to 324: the first 128 bits, rounded up.
static SqWide sq_ten[SQ_TEN_HIGH - SQ_TEN_LOW + 1];
static void sq_ten_note(int i, const uint32_t *x, int n, bool exact) {
    while (!x[n - 1]) n--;
    int shift = __builtin_clz(x[n - 1]);
    uint32_t w[5] = {0};
    for (int j = 0; j < 5 && n - 1 - j >= 0; j++) w[j] = x[n - 1 - j];
    SqWide r = {(uint64_t)w[0] << 32 | w[1], (uint64_t)w[2] << 32 | w[3]};
    if (shift) {
        r.high = r.high << shift | r.low >> (64 - shift);
        r.low = r.low << shift | w[4] >> (32 - shift);
    }
    if (n > 4 && (uint32_t)(w[4] << shift)) exact = false;
    for (int j = 0; exact && j < n - 5; j++) exact = !x[j];
    if (!exact && !++r.low) r.high++;
    sq_ten[i - SQ_TEN_LOW] = r;
}
static void sq_ten_fill(void) {
    uint32_t x[40] = {1};
    for (int i = 0; i <= SQ_TEN_HIGH; i++) {
        sq_ten_note(i, x, 40, true);
        uint64_t carry = 0;
        for (int j = 0; j < 40; j++) {
            carry += (uint64_t)x[j] * 10;
            x[j] = (uint32_t)carry;
            carry >>= 32;
        }
    }
    // 2^1248 divided by ten again and again. Cutting off each time leaves what cutting off once would.
    memset(x, 0, sizeof x);
    x[39] = 1;
    for (int i = -1; i >= SQ_TEN_LOW; i--) {
        uint64_t rest = 0;
        for (int j = 40; j-- > 0;) {
            rest = rest << 32 | x[j];
            x[j] = (uint32_t)(rest / 10);
            rest %= 10;
        }
        sq_ten_note(i, x, 40, false);
    }
}
#ifdef __wasm__
static bool sq_ten_ready;
static inline void sq_ten_once(void) {
    if (!sq_ten_ready) sq_ten_fill();
    sq_ten_ready = true;
}
#else
static pthread_once_t sq_ten_ready = PTHREAD_ONCE_INIT;
static inline void sq_ten_once(void) { pthread_once(&sq_ten_ready, sq_ten_fill); }
#endif
/// `g * c / 2^128`; the last bit is set when something was cut off.
static inline uint64_t sq_ten_times(SqWide g, uint64_t c) {
    SqWide x = sq_product(g.low, c), y = sq_product(g.high, c);
    uint64_t middle = y.low + x.high;
    return (y.high + (middle < y.low)) | (middle > 1);
}
// High half of the product with the normalized reciprocal of 10^scale.
uint64_t sq_decimal_product(uint64_t m, int scale) {
    sq_ten_once();
    return sq_product(m, sq_ten[-scale - SQ_TEN_LOW].high).high;
}
/// The digits of a finite number above 0, and the power of ten to multiply them with.
static uint64_t sq_shortest(double value, int *power) {
    uint64_t bits;
    memcpy(&bits, &value, 8);
    uint64_t c = bits & ((UINT64_C(1) << 52) - 1);
    int e = (int)(bits >> 52 & 2047), q = e ? e - 1075 : -1074;
    // Below a power of two the numbers stand twice as close.
    bool closer = !c && e > 1, even = !(c & 1);
    if (e) c |= UINT64_C(1) << 52;
    int k = (q * 1262611 - (closer ? 524031 : 0)) >> 22, h = q + ((-k * 1741647) >> 19) + 1;
    sq_ten_once();
    SqWide g = sq_ten[-k - SQ_TEN_LOW];
    uint64_t low = sq_ten_times(g, (4 * c - 2 + closer) << h) + !even, at = sq_ten_times(g, 4 * c << h), high = sq_ten_times(g, (4 * c + 2) << h) - !even;
    uint64_t s = at / 4;
    *power = k;
    // The second subnormal rounds from 9 to 10 units of 1e-324.
    if (s >= 9) {
        uint64_t t = s / 10;
        bool under = low <= 40 * t, over = 40 * t + 40 <= high;
        if (under != over) {
            t += over;
            for (++*power; t % 10 == 0; t /= 10) ++*power;
            return t;
        }
    }
    bool under = low <= 4 * s, over = 4 * s + 4 <= high;
    if (under != over) return s + over;
    return s + (at > 4 * s + 2 || (at == 4 * s + 2 && (s & 1)));
}
/// The shortest text that reads back as the same number. Up to 15 digits are written out, more only if they are needed.
static SqStr sq_float_text(char *s, double x) {
    if (isnan(x)) return SQ_LIT("nan");
    if (isinf(x)) return x < 0 ? SQ_LIT("-inf") : SQ_LIT("inf");
    char digits[20];
    int n = 0, power = 0, i = 20;
    if (signbit(x)) s[n++] = '-';
    uint64_t m = x == 0 ? 0 : sq_shortest(fabs(x), &power);
    do digits[--i] = (char)('0' + m % 10);
    while (m /= 10);
    const char *d = digits + i;
    int count = 20 - i, before = count + power;
    if (before < -3 || before > (count > 15 ? count : 15)) {
        s[n++] = d[0];
        if (count > 1) {
            s[n++] = '.';
            memcpy(s + n, d + 1, (size_t)count - 1);
            n += count - 1;
        }
        n += snprintf(s + n, 8, "e%+03d", before - 1);
    } else if (before <= 0) {
        memcpy(s + n, "0.000", (size_t)(2 - before));
        n += 2 - before;
        memcpy(s + n, d, (size_t)count);
        n += count;
    } else {
        int whole = count < before ? count : before;
        memcpy(s + n, d, (size_t)whole);
        n += whole;
        for (int j = whole; j < before; j++) s[n++] = '0';
        s[n++] = '.';
        if (count > before) {
            memcpy(s + n, d + before, (size_t)(count - before));
            n += count - before;
        } else s[n++] = '0';
    }
    return (SqStr){0, s, n};
}
void sq_show_f64(SqStr *b, double x) {
    char s[40];
    sq_str_append(b, sq_float_text(s, x));
}
static void sq_show_quoted(SqStr *b, SqStr s) {
    sq_str_append(b, SQ_LIT("\""));
    int64_t from = 0;
    for (int64_t i = 0; i < s.len; i++) {
        const char *e = s.ptr[i] == '"' ? "\\\"" : s.ptr[i] == '\\' ? "\\\\" : s.ptr[i] == '\n' ? "\\n" : s.ptr[i] == '\t' ? "\\t" : s.ptr[i] == '\r' ? "\\r" : 0;
        if (!e) continue;
        sq_str_append(b, (SqStr){0, s.ptr + from, i - from});
        sq_str_append(b, sq_str_z(e));
        from = i + 1;
    }
    sq_str_append(b, (SqStr){0, s.ptr + from, s.len - from});
    sq_str_append(b, SQ_LIT("\""));
}
static inline const void *sq_field(const void *p, const SqField *f) {
    const char *at = (const char *)p + f->offset;
    // A box starts with a header, then the value at its alignment, which is 8 at most here.
    if (!f->boxed) return at;
    const char *box = *(const char *const *)at;
    return box ? box + sizeof(SqHdr) : f->hollow;
}
void sq_show(SqStr *b, const void *p, const SqType *t, bool inner) {
    if (t->show) {
        SqStr s = t->show(p);
        sq_str_append(b, s);
        return sq_str_drop(s);
    }
    switch (t->kind) {
    case SQ_UNIT: return sq_str_append(b, SQ_LIT("()"));
    case SQ_BOOL: return sq_str_append(b, *(const bool *)p ? SQ_LIT("true") : SQ_LIT("false"));
    case SQ_I8: return sq_show_i64(b, *(const int8_t *)p);
    case SQ_I16: return sq_show_i64(b, *(const int16_t *)p);
    case SQ_I32: return sq_show_i64(b, *(const int32_t *)p);
    case SQ_I64: return sq_show_i64(b, *(const int64_t *)p);
    case SQ_U8: return sq_show_u64(b, *(const uint8_t *)p);
    case SQ_U16: return sq_show_u64(b, *(const uint16_t *)p);
    case SQ_U32: return sq_show_u64(b, *(const uint32_t *)p);
    case SQ_U64: return sq_show_u64(b, *(const uint64_t *)p);
    case SQ_F64: return sq_show_f64(b, *(const double *)p);
    case SQ_STR: return inner ? sq_show_quoted(b, *(const SqStr *)p) : sq_str_append(b, *(const SqStr *)p);
    case SQ_VEC: case SQ_ARRAY: {
        const SqVec *v = t->kind == SQ_VEC ? *(SqVec *const *)p : NULL;
        const char *data = v ? v->data : p;
        int64_t n = v ? v->len : t->n;
        sq_str_append(b, SQ_LIT("["));
        for (int64_t i = 0; i < n; i++) {
            if (i) sq_str_append(b, SQ_LIT(", "));
            sq_show(b, data + i * t->elem->size, t->elem, true);
        }
        return sq_str_append(b, SQ_LIT("]"));
    }
    case SQ_MAP: {
        const SqMap *m = *(SqMap *const *)p;
        sq_str_append(b, SQ_LIT("{"));
        for (int64_t i = 0; i < sq_map_len(m); i++) {
            if (i) sq_str_append(b, SQ_LIT(", "));
            sq_show(b, sq_map_key(m, i), t->elem, true);
            sq_str_append(b, SQ_LIT(": "));
            sq_show(b, sq_map_value(m, i), t->value, true);
        }
        return sq_str_append(b, SQ_LIT("}"));
    }
    case SQ_STRUCT: {
        const char *end = strchr(t->name, '(');
        sq_str_append(b, (SqStr){0, t->name, end ? end - t->name : (int64_t)strlen(t->name)});
        sq_str_append(b, SQ_LIT(" {"));
        for (int i = 0; i < t->n; i++) {
            sq_str_append(b, i ? SQ_LIT(", ") : SQ_LIT(" "));
            sq_str_append(b, sq_str_z(t->fields[i].name));
            sq_str_append(b, SQ_LIT(": "));
            sq_show(b, sq_field(p, &t->fields[i]), t->fields[i].type, true);
        }
        return sq_str_append(b, SQ_LIT(" }"));
    }
    case SQ_ENUM: {
        const SqVariant *v = &t->variants[*(const int32_t *)p];
        sq_str_append(b, SQ_LIT("."));
        sq_str_append(b, sq_str_z(v->name));
        if (!v->n || (v->n == 1 && v->fields[0].type->kind == SQ_UNIT)) return;
        sq_str_append(b, SQ_LIT("("));
        for (int i = 0; i < v->n; i++) {
            if (i) sq_str_append(b, SQ_LIT(", "));
            sq_show(b, sq_field(p, &v->fields[i]), v->fields[i].type, true);
        }
        return sq_str_append(b, SQ_LIT(")"));
    }
    case SQ_FN: return sq_str_append(b, SQ_LIT("<fn>"));
    default: return sq_str_append(b, SQ_LIT("<handle>"));
    }
}

// ---- the simple types' descriptions

#define SQ_PRIM(id, text, T, K)                                                                                                \
    static _Bool sq_t_##id##_eq(const void *a, const void *b) { return *(const T *)a == *(const T *)b; }                         \
    static uint64_t sq_t_##id##_hash(const void *a, uint64_t h) { return sq_hash_u64((uint64_t)*(const T *)a, h); }             \
    static const SqType sq_t_##id = {.kind = K, .size = sizeof(T), .name = text, .eq = sq_t_##id##_eq, .hash = sq_t_##id##_hash};
#undef bool
SQ_PRIM(bool, "bool", _Bool, SQ_BOOL)
#define bool _Bool
SQ_PRIM(i8, "i8", int8_t, SQ_I8) SQ_PRIM(i16, "i16", int16_t, SQ_I16) SQ_PRIM(i32, "i32", int32_t, SQ_I32) SQ_PRIM(i64, "i64", int64_t, SQ_I64)
SQ_PRIM(u8, "u8", uint8_t, SQ_U8) SQ_PRIM(u16, "u16", uint16_t, SQ_U16) SQ_PRIM(u32, "u32", uint32_t, SQ_U32) SQ_PRIM(u64, "u64", uint64_t, SQ_U64)
typedef uint8_t SqUnit;
static bool sq_eq_f64(const void *a, const void *b) { return *(const double *)a == *(const double *)b; }
static const SqType sq_t_f64 = {.kind = SQ_F64, .size = 8, .name = "f64", .eq = sq_eq_f64};
static bool sq_eq_unit(const void *a SQ_UNUSED, const void *b SQ_UNUSED) { return true; }
static uint64_t sq_hash_unit(const void *a SQ_UNUSED, uint64_t h) { return h; }
static const SqType sq_t_unit = {.kind = SQ_UNIT, .size = 1, .name = "unit", .eq = sq_eq_unit, .hash = sq_hash_unit};
static void sq_t_str_retain(const void *p) { sq_str_retain(*(const SqStr *)p); }
static void sq_t_str_drop(void *p) { sq_str_drop(*(SqStr *)p); }
static bool sq_t_str_eq(const void *a, const void *b) { return sq_str_eq(*(const SqStr *)a, *(const SqStr *)b); }
static uint64_t sq_t_str_hash(const void *a, uint64_t h) { return sq_hash_bytes(((const SqStr *)a)->ptr, (size_t)((const SqStr *)a)->len, h); }
static const SqType sq_t_str = {.kind = SQ_STR, .size = sizeof(SqStr), .name = "str", .retain = sq_t_str_retain, .drop = sq_t_str_drop, .eq = sq_t_str_eq, .hash = sq_t_str_hash};
static const SqType sq_t_ptr SQ_UNUSED = {.kind = SQ_PTR, .size = sizeof(void *), .name = "ptr"};
static void sq_t_handle_retain(const void *p) { sq_retain(*(SqHdr *const *)p); }
static void sq_t_handle_drop(void *p) { sq_handle_drop(*(SqHandle **)p); }
// Two are equal when they are the same one.
static bool sq_t_handle_eq(const void *a, const void *b) { return *(void *const *)a == *(void *const *)b; }
static uint64_t sq_t_handle_hash(const void *a, uint64_t h) { return sq_hash_u64((uint64_t)*(const uintptr_t *)a, h); }
static const SqType sq_t_handle SQ_UNUSED = {.kind = SQ_HANDLE, .size = sizeof(void *), .name = "handle", .retain = sq_t_handle_retain, .drop = sq_t_handle_drop, .eq = sq_t_handle_eq, .hash = sq_t_handle_hash};
static void sq_t_fn_retain(const void *p) { sq_retain((SqHdr *)((const SqFn *)p)->env); }
static void sq_t_fn_drop(void *p) { sq_fn_drop(*(SqFn *)p); }
static const SqType sq_t_fn SQ_UNUSED = {.kind = SQ_FN, .size = sizeof(SqFn), .name = "fn", .retain = sq_t_fn_retain, .drop = sq_t_fn_drop};

// ---- Vec

void sq_vec_free(void *p, const SqType *t) {
    SqVec *v = p;
    if (t->kind == SQ_STR) {
        for (int64_t i = 0; i < v->len; i++) sq_str_drop(((SqStr *)v->data)[i]);
    } else if (t->drop)
        for (int64_t i = 0; i < v->len; i++) t->drop(v->data + i * t->size);
    sq_block_free(v, sizeof(SqVec) + (size_t)v->cap * t->size);
}
void sq_vec_gone(SqVec *v, const SqType *t) { sq_free_deep(v, sq_vec_free, t); }
__attribute__((noinline)) void sq_vec_make(SqVec **v, int64_t extra, const SqType *t) {
    SqVec *x = *v;
    if (!x) {
        *v = sq_vec_with(extra < 4 ? 4 : extra, t);
        return;
    }
    uint64_t max = (SIZE_MAX - sizeof(SqVec)) / (t->size ? t->size : 1);
    if (SQ_UNLIKELY(extra > INT64_MAX - x->len || (uint64_t)(x->len + extra) > max)) sq_trap(sq_site, "out of memory");
    int64_t need = x->len + extra;
    if (!sq_unique(&x->h)) {
        *v = sq_vec_copy(x, extra && need < x->len * 2 ? x->len * 2 : need, t);
        sq_vec_drop(x, t);
        return;
    }
    int64_t cap = x->cap * 2 < need ? need : x->cap * 2;
    if ((uint64_t)cap > max) cap = (int64_t)max;
    x = sq_block_grow(x, sizeof(SqVec) + (size_t)x->cap * t->size, sizeof(SqVec) + (size_t)x->len * t->size, sizeof(SqVec) + (size_t)cap * t->size);
    sq_vec_capacity(x, cap);
    *v = x;
}
SqVec *sq_vec_copy(const SqVec *v, int64_t cap, const SqType *t) {
    sq_profile_note(SQ_COPY, v->len * t->size, 1 << 16);
    SqVec *r = sq_vec_with(cap < 1 ? 1 : cap, t);
    memcpy(r->data, v->data, (size_t)v->len * t->size);
    r->len = v->len;
    if (t->retain)
        for (int64_t i = 0; i < r->len; i++) t->retain(r->data + i * t->size);
    return r;
}
static bool sq_vec_eq(const SqVec *a, const SqVec *b, const SqType *t) {
    // What has a hash holds no NaN, which differs from itself.
    if (a == b && (t->hash || !a)) return true;
    int64_t n = sq_vec_len(a);
    if (n != sq_vec_len(b)) return false;
    for (int64_t i = 0; i < n; i++)
        if (!t->eq(a->data + i * t->size, b->data + i * t->size)) return false;
    return true;
}
static uint64_t sq_vec_hash(const SqVec *v, const SqType *t, uint64_t h) {
    int64_t n = sq_vec_len(v);
    h = sq_hash_u64((uint64_t)n, h);
    if (t->kind == SQ_U8 && n) return sq_hash_bytes(v->data, (size_t)n, h);
    for (int64_t i = 0; i < n; i++) h = t->hash(v->data + i * t->size, h);
    return h;
}
/// `n` bytes of a new `Vec(u8)`.
static SqVec *sq_bytes_new(const void *p, int64_t n) {
    SqVec *v = sq_vec_with(n, &sq_t_u8);
    if (v) {
        if (p) memcpy(v->data, p, (size_t)n);
        v->len = n;
    }
    return v;
}
// Use the same borrowed pieces as a direct loop. No boundary rechecks:
// ASCII space, CR and LF cannot occur within a multibyte sequence.
static SqVec *sq_collect_text(SqStr s, bool lines) {
    int64_t at = 0, refs = 0;
    SqStr part;
    if (!(lines ? sq_next_line(s, &at, &part) : sq_next_word(s, &at, &part))) return NULL;
    SqVec *v = sq_vec_with(4, &sq_t_str);
    do {
        if (v->len == v->cap) sq_vec_make(&v, 1, &sq_t_str);
        ((SqStr *)v->data)[v->len++] = part;
        refs += part.buf != NULL;
    } while (lines ? sq_next_line(s, &at, &part) : sq_next_word(s, &at, &part));
    // The caller holds the source throughout. Only nonempty pieces share it.
    if (refs) {
        if (SQ_UNLIKELY(sq_threads)) __atomic_fetch_add(&s.buf->rc, refs, __ATOMIC_RELAXED);
        else s.buf->rc += refs;
    }
    return v;
}
static SqVec *sqx_str_words(SqStr s) { return sq_collect_text(s, false); }
static SqVec *sqx_str_lines(SqStr s) { return sq_collect_text(s, true); }

static SqVec *sqx_str_bytes(SqStr s) { return sq_bytes_new(s.ptr, s.len); }
static bool sqx__utf8_ok(SqVec *v) { return !v || sq_utf8_ok((const uint8_t *)v->data, v->len); }
static SqStr sqx__from_bytes(SqVec *v) {
    if (!sq_vec_len(v)) return (SqStr){0, "", 0};
    sq_retain(&v->h);
    return (SqStr){&v->str.h, v->data, v->len};
}
static SqStr sqx_str_from_utf8_lossy(SqVec *v) {
    return sqx__utf8_ok(v) ? sqx__from_bytes(v) : sq_str_lossy(v->data, v->len);
}

static inline int64_t sqx_Vec_len(SqVec *v, const SqType *t SQ_UNUSED) { return sq_vec_len(v); }
static SqVec *sqx_Vec_filled(int64_t n, const void *x, const SqType *t, const SqSite *site) {
    if (n < 0 || n > (INT64_C(1) << 40)) sq_trap(site, n < 0 ? "a `Vec` cannot have a negative length" : "out of memory");
    SqVec *v = sq_vec_with(n, t);
    if (!v) return v;
    v->len = n;
    size_t size = t->size, all = (size_t)n * size, done = size;
    if (!all) return v;
    // Zeros, and bytes, are all the same byte. Otherwise what is there already is copied behind itself, twice as much each time.
    const char *first = x;
    if (size == 1 || !memcmp(first, first + 1, size - 1)) memset(v->data, *first, all);
    else {
        memcpy(v->data, x, size);
        while (done < all) {
            size_t more = done < all - done ? done : all - done;
            memcpy(v->data + done, v->data, more);
            done += more;
        }
    }
    if (t->retain)
        for (int64_t i = 0; i < n; i++) t->retain(x);
    return v;
}
static SqVec *sqx_Vec__from_array(const void *a, const SqType *t, const SqType *whole) {
    SqVec *v = sq_vec_with(whole->n, t);
    if (!v) return v;
    memcpy(v->data, a, (size_t)whole->n * t->size);
    v->len = whole->n;
    sq_retain_as(whole, a);
    return v;
}
static void sqx_Vec_clear(SqVec **v, const SqType *t) {
    SqVec *old = *v;
    if (old && sq_unique(&old->h)) {
        // Keeps its room, for the next round.
        int64_t n = old->len;
        old->len = 0;
        if (t->drop)
            for (int64_t i = 0; i < n; i++) t->drop(old->data + i * t->size);
        return;
    }
    *v = 0;
    sq_vec_drop(old, t);
}
static void sqx_Vec_truncate(SqVec **v, int64_t n, const SqType *t) {
    if (n < 0) n = 0;
    if (n >= sq_vec_len(*v)) return;
    sq_vec_own(v, 0, t);
    int64_t old = (*v)->len;
    (*v)->len = n;
    if (t->drop)
        for (int64_t i = n; i < old; i++) t->drop((*v)->data + i * t->size);
}
static void sqx_Vec_reserve(SqVec **v, int64_t n, const SqType *t, const SqSite *site) {
    if (n > (INT64_C(1) << 40)) sq_trap(site, "out of memory");
    if (n > 0 && (!*v || (*v)->cap - (*v)->len < n || !sq_unique(&(*v)->h))) sq_vec_own(v, n, t);
}
static void sqx_Vec_insert(SqVec **v, int64_t i, void *x, const SqType *t, const SqSite *site) {
    int64_t n = sq_vec_len(*v);
    if (i < 0 || i > n) sq_trap_index(site, i, n);
    sq_vec_own(v, 1, t);
    char *at = (*v)->data + i * t->size;
    memmove(at + t->size, at, (size_t)(n - i) * t->size);
    memcpy(at, x, t->size);
    (*v)->len++;
}
static void sqx_Vec_remove(void *out, SqVec **v, int64_t i, const SqType *t, const SqSite *site) {
    int64_t n = sq_vec_len(*v);
    if (i < 0 || i >= n) sq_trap_index(site, i, n);
    sq_vec_own(v, 0, t);
    char *at = (*v)->data + i * t->size;
    memcpy(out, at, t->size);
    memmove(at, at + t->size, (size_t)(n - i - 1) * t->size);
    (*v)->len--;
}
void sq_bytes_own(SqVec **v) { sq_vec_own(v, 0, &sq_t_u8); }
static void sqx_Vec_swap(SqVec **v, int64_t i, int64_t j, const SqType *t, const SqSite *site) {
    char *a = sq_vec_mut(v, i, t, site), *b = sq_vec_mut(v, j, t, site);
    for (uint32_t k = 0; k < t->size; k++) {
        char c = a[k];
        a[k] = b[k];
        b[k] = c;
    }
}
static void sqx_Vec_extend(SqVec **v, SqVec *more, const SqType *t) {
    int64_t n = sq_vec_len(more);
    if (n == 0) return;
    sq_vec_own(v, n, t);
    char *at = (*v)->data + (*v)->len * t->size;
    memcpy(at, more->data, (size_t)n * t->size);
    if (t->retain)
        for (int64_t i = 0; i < n; i++) t->retain(at + i * t->size);
    (*v)->len += n;
}
void sq_trap_slice(const SqSite *site, int64_t from, int64_t to, int64_t len) {
    char m[112];
    snprintf(m, sizeof m, "the slice %" PRId64 "..%" PRId64 " is out of range; the length is %" PRId64, from, to, len);
    sq_trap(site, m);
}
/// `n` bytes from `at` on are not all there. The end is not told beyond the largest number.
void sq_trap_word(const SqSite *site, int64_t at, int64_t n, int64_t len) { sq_trap_slice(site, at, at > INT64_MAX - n ? INT64_MAX : at + n, len); }
static SqVec *sqx_Vec_slice(SqVec *v, int64_t from, int64_t to, const SqType *t, const SqSite *site) {
    if (from < 0 || to > sq_vec_len(v) || from > to) sq_trap_slice(site, from, to, sq_vec_len(v));
    SqVec *r = sq_vec_with(to - from, t);
    if (!r) return 0;
    memcpy(r->data, v->data + from * t->size, (size_t)(to - from) * t->size);
    r->len = to - from;
    if (t->retain)
        for (int64_t i = 0; i < r->len; i++) t->retain(r->data + i * t->size);
    return r;
}
/// Writes `n` elements over those from `at` on, which are there and belong to nobody else. What is new has one owner more before what was there has one less.
static void sq_vec_write(SqVec *v, int64_t at, const char *from, int64_t n, const SqType *t) {
    char *to = v->data + at * t->size;
    if (t->retain)
        for (int64_t i = 0; i < n; i++) t->retain(from + i * t->size);
    if (t->drop)
        for (int64_t i = 0; i < n; i++) t->drop(to + i * t->size);
    memmove(to, from, (size_t)n * t->size);
}
static void sqx_Vec_copy_within(SqVec **v, int64_t from, int64_t to, int64_t at, const SqType *t, const SqSite *site) {
    int64_t len = sq_vec_len(*v);
    if (from < 0 || to > len || from > to) sq_trap_slice(site, from, to, len);
    if (at < 0 || at > len - (to - from)) sq_trap_word(site, at, to - from, len);
    if (from == to || from == at) return;
    sq_vec_own(v, 0, t);
    sq_vec_write(*v, at, (*v)->data + from * t->size, to - from, t);
}
static void sqx_Vec_copy_from(SqVec **v, int64_t at, SqVec *other, int64_t from, int64_t to, const SqType *t, const SqSite *site) {
    int64_t len = sq_vec_len(*v);
    if (from < 0 || to > sq_vec_len(other) || from > to) sq_trap_slice(site, from, to, sq_vec_len(other));
    if (at < 0 || at > len - (to - from)) sq_trap_word(site, at, to - from, len);
    if (from == to) return;
    // `other` can be the same list. It has an owner of its own then, so that this makes a copy.
    sq_vec_own(v, 0, t);
    sq_vec_write(*v, at, other->data + from * t->size, to - from, t);
}
static void sqx_Vec_reverse(SqVec **v, const SqType *t) {
    for (int64_t i = 0, j = sq_vec_len(*v) - 1; i < j; i++, j--) sqx_Vec_swap(v, i, j, t, 0);
}
/// Element `i` becomes the one that `order[i]` names. Without an order, all stay where they are.
static void sqx_Vec__reorder(SqVec **v, SqVec *order, const SqType *t) {
    int64_t n = sq_vec_len(*v);
    if (n < 2 || !order) return;
    sq_vec_own(v, 0, t);
    SqVec *r = sq_vec_with(n, t);
    for (int64_t i = 0; i < n; i++) memcpy(r->data + i * t->size, (*v)->data + ((int64_t *)order->data)[i] * t->size, t->size);
    r->len = n;
    sq_block_free(*v, sizeof(SqVec) + (size_t)(*v)->cap * t->size);
    *v = r;
}
static bool sqx__plain(SqVec *all SQ_UNUSED, const SqType *t) { return !t->retain && t->size <= 64; }
static void sqx__exchange(SqVec **a, SqVec **b, const SqType *t SQ_UNUSED) {
    SqVec *x = *a;
    *a = *b;
    *b = x;
}

// ---- sorting: short lists by a stable merge sort, long ones by the bytes of their keys

/// Sorts `a` with `b` as room: runs of 12 by insertion, then merges, passing over those in order. LESS may use `with`.
#define SQ_SORT(name, E, LESS)                                                                                                \
    static void sq_sort_##name(E *a, E *b, int64_t n, const void *with SQ_UNUSED) {                                           \
        for (int64_t s = 0; s < n; s += 12)                                                                                   \
            for (int64_t i = s + 1; i < n && i < s + 12; i++) {                                                               \
                E x = a[i];                                                                                                   \
                int64_t j = i;                                                                                                \
                for (; j > s && LESS(x, a[j - 1]); j--) a[j] = a[j - 1];                                                      \
                a[j] = x;                                                                                                     \
            }                                                                                                                 \
        E *from = a, *to = b;                                                                                                 \
        for (int64_t w = 12; w < n; w *= 2) {                                                                                 \
            for (int64_t s = 0; s < n; s += 2 * w) {                                                                          \
                int64_t m = s + w < n ? s + w : n, e = s + 2 * w < n ? s + 2 * w : n, i = s, j = m, k = s;                    \
                if (m == e || !(LESS(from[m], from[m - 1]))) {                                                                \
                    memcpy(to + s, from + s, (size_t)(e - s) * sizeof(E));                                                    \
                    continue;                                                                                                 \
                }                                                                                                             \
                while (i < m && j < e) {                                                                                      \
                    bool right = LESS(from[j], from[i]);                                                                      \
                    to[k++] = right ? from[j] : from[i];                                                                      \
                    j += right;                                                                                               \
                    i += !right;                                                                                              \
                }                                                                                                             \
                memcpy(to + k, from + i, (size_t)(m - i) * sizeof(E));                                                        \
                memcpy(to + k + (m - i), from + j, (size_t)(e - j) * sizeof(E));                                              \
            }                                                                                                                 \
            E *x = from;                                                                                                      \
            from = to;                                                                                                        \
            to = x;                                                                                                           \
        }                                                                                                                     \
        if (from != a) memcpy(a, from, (size_t)n * sizeof(E));                                                                \
    }
/// Sorts `a`, which has an element at least, by KEY, a number without a sign, and says where the result is: in `a` or in
/// `b`, its room. There is a pass for each byte of the key, from the lowest. It knows how many keys have each value of that
/// byte, which says where those with that value begin, and puts every element there in the order it finds them. So elements
/// that are alike in this byte stay as the passes before left them, and after the highest byte all is in order, with equal
/// keys as they came. A byte that is the same in all keys needs no pass. A pass reads each element once: while it puts it
/// in its place, it counts it for the pass that follows.
#define SQ_RADIX(name, E, KEY) \
    static E *sq_radix_##name(E *a, E *b, int64_t n) { \
        uint64_t differ = 0; \
        for (int64_t i = 1; i < n; i++) differ |= KEY(a[i]) ^ KEY(a[0]); \
        int shift = 0, next; \
        while (shift < 64 && !(differ >> shift & 255)) shift += 8; \
        if (shift == 64) return a; \
        int64_t count[256] = {0}, after[256]; \
        for (int64_t i = 0; i < n; i++) count[KEY(a[i]) >> shift & 255]++; \
        for (; shift < 64; shift = next) { \
            for (next = shift + 8; next < 64 && !(differ >> next & 255);) next += 8; \
            int64_t at = 0; \
            for (int v = 0; v < 256; v++) { \
                int64_t here = count[v]; \
                count[v] = at; \
                at += here; \
            } \
            memset(after, 0, sizeof after); \
            /* After the last pass there is none to count for: what is counted then is not used. */ \
            for (int64_t i = 0; i < n; i++) { \
                uint64_t k = KEY(a[i]); \
                b[count[k >> shift & 255]++] = a[i]; \
                after[k >> (next & 63) & 255]++; \
            } \
            memcpy(count, after, sizeof count); \
            E *x = a; \
            a = b; \
            b = x; \
        } \
        return a; \
    }
/// What an element is sorted by, as a number without a sign, and the number of the element, or the element itself.
typedef struct { uint64_t k; int64_t i; } SqKey;
/// Below this many elements the merge sort is as fast or faster: each pass over a byte begins with 256 counts.
#define SQ_SORT_SHORT 128
#define SQ_LESS(a, b) ((a) < (b))
// NaN goes last. Compared as numbers it would leave everything around it unsorted.
#define SQ_LESS_F(x, y) ((x) < (y) || ((y) != (y) && (x) == (x)))
/// `with` is the texts that the keys were made of, or null: for numbers the key says all.
#define SQ_LESS_KEY(a, b) ((a).k != (b).k ? (a).k < (b).k : with && sq_str_cmp(((const SqStr *)with)[(a).i], ((const SqStr *)with)[(b).i]) < 0)
#define SQ_KEY_I64(x) ((uint64_t)(x) ^ 1ull << 63)
#define SQ_KEY_K(x) ((x).k)
SQ_SORT(i64, int64_t, SQ_LESS) SQ_SORT(f64, double, SQ_LESS_F) SQ_SORT(key, SqKey, SQ_LESS_KEY)
SQ_RADIX(i64, int64_t, SQ_KEY_I64) SQ_RADIX(key, SqKey, SQ_KEY_K)

static int64_t sq_int_at(const SqVec *v, int64_t i, const SqType *t) {
    const char *p = v->data + i * t->size;
    switch (t->kind) {
    case SQ_I8: return *(const int8_t *)p;
    case SQ_I16: return *(const int16_t *)p;
    case SQ_I32: return *(const int32_t *)p;
    case SQ_U8: return *(const uint8_t *)p;
    case SQ_U16: return *(const uint16_t *)p;
    case SQ_U32: return *(const uint32_t *)p;
    default: return *(const int64_t *)p;
    }
}
/// Greater for the greater number, the same for the two zeros, and the greatest there is for NaN, which goes last.
static uint64_t sq_key_f64(double x) {
    uint64_t bits;
    memcpy(&bits, &x, 8);
    if (x != x) return UINT64_MAX;
    if (x == 0) return 1ull << 63;
    return bits >> 63 ? ~bits : bits | 1ull << 63;
}
SQ_RADIX(f64, double, sq_key_f64)
/// Bytes `skip` to `skip + 8` of a text, the first one highest; zeros where the text has ended. Two texts that are alike
/// before `skip` and differ here are in the order of these numbers: the first byte that differs decides both, and a
/// text that ends there is the shorter one, which comes first. Where the numbers are equal the texts have to be compared.
static uint64_t sq_key_str(SqStr s, int64_t skip) {
    uint64_t k = 0;
    for (int64_t j = skip; j < skip + 8; j++) k = k << 8 | (j < s.len ? (uint8_t)s.ptr[j] : 0);
    return k;
}
/// The numbers of the keys, smallest key first. Nothing, if they are in order as they are.
static SqVec *sqx__order_by(SqVec *keys, const SqType *t) {
    int64_t n = sq_vec_len(keys);
    if (n < 2) return 0;
    SqKey *a = sq_alloc_n(n, 2 * sizeof(SqKey)), *b = a + n, *sorted = a;
    const SqStr *text = t->kind == SQ_STR ? (const SqStr *)keys->data : 0;
    const void *with = text;
    // Texts often begin alike, all of them: names of files, addresses. What they share decides nothing.
    int64_t skip = text ? text[0].len : 0;
    for (int64_t i = 1; i < n && skip; i++) {
        int64_t same = 0;
        while (same < skip && same < text[i].len && text[i].ptr[same] == text[0].ptr[same]) same++;
        skip = same;
    }
    bool ordered = true;
    for (int64_t i = 0; i < n; i++) {
        uint64_t k;
        if (text) k = sq_key_str(text[i], skip);
        else if (t->kind == SQ_F64) k = sq_key_f64(((const double *)keys->data)[i]);
        else if (t->kind == SQ_U64) k = ((const uint64_t *)keys->data)[i];
        else k = SQ_KEY_I64(sq_int_at(keys, i, t));
        a[i] = (SqKey){k, i};
        if (i && ordered) ordered = !SQ_LESS_KEY(a[i], a[i - 1]);
    }
    if (ordered) return free(a), (SqVec *)0;
    if (n < SQ_SORT_SHORT) sq_sort_key(a, b, n, text);
    else {
        sorted = sq_radix_key(a, b, n);
        // Texts with the same eight bytes lie together now, in the order they came in. The rest of them decides.
        for (int64_t from = 0, to; text && from < n; from = to) {
            for (to = from + 1; to < n && sorted[to].k == sorted[from].k;) to++;
            if (to - from > 1) sq_sort_key(sorted + from, (sorted == a ? b : a) + from, to - from, text);
        }
    }
    SqVec *r = sq_vec_with(n, &sq_t_i64);
    r->len = n;
    for (int64_t i = 0; i < n; i++) ((int64_t *)r->data)[i] = sorted[i].i;
    free(a);
    return r;
}
static void sqx_Vec_sort(SqVec **v, const SqType *t) {
    int64_t n = sq_vec_len(*v), i = 1;
    if (n < 2) return;
    if (t->kind == SQ_I64) {
        // In order already, as lists often are: then there is nothing to do, and nothing to copy if others hold it too.
        for (const int64_t *a = (const int64_t *)(*v)->data; i < n && a[i - 1] <= a[i];) i++;
        if (i == n) return;
        sq_vec_own(v, 0, t);
        int64_t *a = (int64_t *)(*v)->data, *room = sq_alloc_n(n, 8);
        if (n < SQ_SORT_SHORT) sq_sort_i64(a, room, n, 0);
        else if (sq_radix_i64(a, room, n) != a) memcpy(a, room, (size_t)n * 8);
        return free(room);
    }
    if (t->kind == SQ_F64) {
        sq_vec_own(v, 0, t);
        // The two zeros and the NaNs are equal and not the same: the numbers themselves move, by a key that is worked out
        // where it is needed, and the room is that of the merge.
        double *a = (double *)(*v)->data, *room = sq_alloc_n(n, 8);
        if (n < SQ_SORT_SHORT) sq_sort_f64(a, room, n, 0);
        else if (sq_radix_f64(a, room, n) != a) memcpy(a, room, (size_t)n * 8);
        return free(room);
    }
    SqVec *order = sqx__order_by(*v, t);
    sqx_Vec__reorder(v, order, t);
    sq_vec_drop(order, &sq_t_i64);
}

// ---- the heap of `std/heap` for elements with an order of their own

/// `Heap.push` and `Heap.down` of `std/heap`, for numbers and texts in their own order. They ask what the Squid there asks
/// of an order that the program gave, in the same turn, and move what it moves: the same elements come out in the same
/// turn.
#define SQ_HEAP(name, E, LESS) \
    static void sq_heap_up_##name(E *a, int64_t i, E x) { \
        while (i > 0) { \
            int64_t p = (i - 1) / 2; \
            if (!LESS(x, a[p])) break; \
            a[i] = a[p]; \
            i = p; \
        } \
        a[i] = x; \
    } \
    static void sq_heap_down_##name(E *a, int64_t n, int64_t start, E x) { \
        int64_t i = start, far = n >= SQ_HEAP_FAR / (int64_t)sizeof(E) ? (int64_t)(uintptr_t)a : 0; \
        while (i < n / 2) { \
            int64_t j = 2 * i + 1; \
            sq_heap_soon(far, i, n, sizeof(E)); \
            if (j + 1 < n && LESS(a[j + 1], a[j])) j++; \
            a[i] = a[j]; \
            i = j; \
        } \
        while (i > start) { \
            int64_t p = (i - 1) / 2; \
            if (LESS(a[p], x)) break; \
            a[i] = a[p]; \
            i = p; \
        } \
        a[i] = x; \
    }
#define SQ_HEAP_MAKE(KIND, name, E, LESS) \
    SQ_HEAP(name, E, LESS) \
    bool sq_heap_less_##name(SqEnv *env SQ_UNUSED, E a, E b) { return LESS(a, b); }
SQ_HEAP_KINDS(SQ_HEAP_MAKE)
#define SQ_HEAP_OWN(KIND, name, E, LESS) \
    case KIND: sq_fn_drop(*order), *order = (SqFn){(void (*)(void))sq_heap_less_##name, 0}; return;
/// The runtime's own `<` in the place of `order`, for a type that has one: see `sqx_heap__plain`.
static void sqx_heap__less(SqFn *order, const SqType *t) {
    switch (t->kind) { SQ_HEAP_KINDS(SQ_HEAP_OWN) }
}
#define SQ_HEAP_UP(KIND, name, E, LESS) \
    case KIND: sq_heap_up_##name((E *)a, n, *(const E *)x); return;
#define SQ_HEAP_DOWN(KIND, name, E, LESS) \
    case KIND: sq_heap_down_##name((E *)a, n, i, *(const E *)x); return;
_Noreturn SQ_COLD static void sq_heap_kind(void) { sq_trap(0, "a heap of elements without an order of their own; this is a fault in Squid"); }

/// One more element, which the list takes over.
static void sqx_heap__push_plain(SqVec **xs, void *x, const SqType *t) {
    int64_t n = sq_vec_len(*xs);
    sq_vec_own(xs, 1, t);
    char *a = (*xs)->data;
    (*xs)->len = n + 1;
    switch (t->kind) { SQ_HEAP_KINDS(SQ_HEAP_UP) }
    sq_heap_kind();
}
/// `x` goes to place `i` or below it; what was at `i` is written over.
static void sq_heap_down(SqVec *xs, int64_t i, const void *x, const SqType *t) {
    char *a = xs->data;
    int64_t n = xs->len;
    switch (t->kind) { SQ_HEAP_KINDS(SQ_HEAP_DOWN) }
    sq_heap_kind();
}
/// The first element comes out, and the last one goes down from its place.
static void sqx_heap__pop_plain(void *out, SqVec **xs, const SqType *t, const SqSite *site) {
    int64_t n = sq_vec_len(*xs);
    if (n < 1) sq_trap_index(site, 0, n);
    sq_vec_own(xs, 0, t);
    char *a = (*xs)->data;
    memcpy(out, a, t->size);
    (*xs)->len = n - 1;
    // The place after the end still holds the last element, and nothing writes there.
    if (n > 1) sq_heap_down(*xs, 0, a + (n - 1) * t->size, t);
}
/// The element at `i` goes down to where it belongs among those below it.
static void sqx_heap__settle_plain(SqVec **xs, int64_t i, const SqType *t, const SqSite *site) {
    int64_t n = sq_vec_len(*xs);
    if (i < 0 || i >= n) sq_trap_index(site, i, n);
    sq_vec_own(xs, 0, t);
    // `sq_heap_down` takes its copy of the element before it writes anything.
    sq_heap_down(*xs, i, (*xs)->data + i * t->size, t);
}

// ---- HashMap

static SqMap *sq_map_with(int64_t cap, const SqType *k, const SqType *v, const SqMap *old) {
    if (cap > INT32_MAX / 2) sq_trap(sq_site, "a `HashMap` holds a billion entries at most");
    uint32_t va = (k->size + 7) & ~7u, stride = (va + v->size + 7) & ~7u;
    if (SQ_UNLIKELY(cap < 0 || (uint64_t)cap > (SIZE_MAX - sizeof(SqMap)) / stride)) sq_trap(sq_site, "out of memory");
    SqMap *m = sq_alloc(sizeof(SqMap) + (size_t)cap * stride);
    m->h.rc = 1;
    m->len = 0;
    m->cap = cap;
    m->value_at = va;
    m->stride = stride;
    m->value = v;
    int64_t slots = 8;
    while (slots * 3 < cap * 4) slots *= 2;
    m->mask = slots - 1;
    m->index = sq_alloc_n(slots, 8);
    if (old && old->mask == m->mask) memcpy(m->index, old->index, (size_t)slots * 8);
    else memset(m->index, 0, (size_t)slots * 8);
    return m;
}
void sq_map_free(void *p, const SqType *k) {
    SqMap *m = p;
    if (k->drop || m->value->drop)
        for (int64_t i = 0; i < m->len; i++) {
            sq_drop_as(k, sq_map_key(m, i));
            sq_drop_as(m->value, sq_map_value(m, i));
        }
    free(m->index);
    free(m);
}
void sq_map_gone(SqMap *m, const SqType *k) { sq_free_deep(m, sq_map_free, k); }
static inline __attribute__((always_inline)) uint32_t sq_map_hash(const void *key, const SqType *k) {
    if (k->kind == SQ_STR) return (uint32_t)sq_hash_text(((const SqStr *)key)->ptr, (size_t)((const SqStr *)key)->len, sq_seed);
    if (k->kind == SQ_I64 || k->kind == SQ_U64) return (uint32_t)sq_hash_u64(*(const uint64_t *)key, sq_seed);
    return (uint32_t)k->hash(key, sq_seed);
}
static inline bool sq_map_same(const void *a, const void *b, const SqType *k) {
    if (k->kind == SQ_STR) {
        const SqStr *x = a, *y = b;
        return x->len == y->len && (x->ptr == y->ptr || sq_text_eq(x->ptr, y->ptr, (size_t)x->len));
    }
    if (k->kind == SQ_I64 || k->kind == SQ_U64) return *(const uint64_t *)a == *(const uint64_t *)b;
    return k->eq(a, b);
}
/// The slot of a key, or the free one where it belongs. Keys are only looked at when 32 bits of their hashes agree.
static inline __attribute__((always_inline)) int64_t sq_map_slot(const SqMap *m, const void *key, uint32_t h, const SqType *k) {
    int64_t s = h & m->mask;
    for (uint64_t x; (x = m->index[s]); s = (s + 1) & m->mask)
        if (x >> 32 == h && sq_map_same(sq_map_key(m, (int64_t)(uint32_t)x - 1), key, k)) break;
    return s;
}
int64_t sq_map_slot_str(const SqMap *m, const SqStr *key) { return sq_map_slot(m, key, sq_map_hash(key, &sq_t_str), &sq_t_str); }
int64_t sq_map_slot_64(const SqMap *m, const uint64_t *key) { return sq_map_slot(m, key, sq_map_hash(key, &sq_t_u64), &sq_t_u64); }
int64_t sq_map_slot_any(const SqMap *m, const void *key, const SqType *k) { return sq_map_slot(m, key, sq_map_hash(key, k), k); }
static inline __attribute__((always_inline)) int64_t sq_map_place(const SqMap *m, const void *key, uint32_t h, const SqType *k) {
    if (k->kind == SQ_STR) return sq_map_slot(m, key, h, &sq_t_str);
    if (k->kind == SQ_I64 || k->kind == SQ_U64) return sq_map_slot(m, key, h, &sq_t_u64);
    return sq_map_slot(m, key, h, k);
}
static void sq_map_room(SqMap **mp, int64_t cap, const SqType *k, const SqType *v) {
    SqMap *m = *mp, *r = sq_map_with(cap, k, v, m);
    r->len = m->len;
    if (r->mask != m->mask)
        for (int64_t i = 0; i <= m->mask; i++) {
            uint64_t x = m->index[i];
            if (!x) continue;
            int64_t s = (int64_t)(x >> 32) & r->mask;
            while (r->index[s]) s = (s + 1) & r->mask;
            r->index[s] = x;
        }
    memcpy(r->data, m->data, (size_t)m->len * m->stride);
    if (sq_unique(&m->h)) {
        free(m->index);
        free(m);
    } else {
        sq_profile_note(SQ_COPY, m->len * m->stride, 1 << 16);
        if (k->kind == SQ_STR && !v->retain) {
            for (int64_t i = 0; i < r->len; i++) sq_str_retain(*(SqStr *)sq_map_key(r, i));
        } else if (k->retain || v->retain) {
            for (int64_t i = 0; i < r->len; i++) {
                sq_retain_as(k, sq_map_key(r, i));
                sq_retain_as(v, sq_map_value(r, i));
            }
        }
        sq_map_drop(m, k, v);
    }
    *mp = r;
}
// Building a fresh, uniquely owned map. Keep the first key and reserve
// a zeroed value for later decoding. Bound the hint for repeated keys.
int64_t sq_map_get_or_zero(SqMap **mp, void *key, const SqType *k, const SqType *v, int64_t hint) {
    if (!*mp) *mp = sq_map_with(hint < 1024 ? hint : 1024, k, v, NULL);
    SqMap *m = *mp;
    uint32_t h = sq_map_hash(key, k);
    int64_t s = sq_map_place(m, key, h, k), i = sq_map_entry(m, s);
    if (i >= 0) return i;
    if (m->len == m->cap) {
        sq_map_room(mp, m->cap * 2, k, v);
        m = *mp;
        s = h & m->mask;
        while (m->index[s]) s = (s + 1) & m->mask;
    }
    i = m->len++;
    sq_retain_as(k, key);
    memcpy(sq_map_key(m, i), key, k->size);
    memset(sq_map_value(m, i), 0, v->size);
    m->index[s] = (uint64_t)h << 32 | (uint64_t)m->len;
    return i;
}
void sq_map_own(SqMap **m, const SqType *k, const SqType *v) {
    if (*m && !sq_unique(&(*m)->h)) sq_map_room(m, (*m)->cap, k, v);
}
/// What is copied is mostly a number or a text.
static inline void sq_move(void *to, const void *from, uint32_t n) {
    if (n == 8) memcpy(to, from, 8);
    else if (n == sizeof(SqStr)) memcpy(to, from, sizeof(SqStr));
    else memcpy(to, from, n);
}
/// The old value goes last: dropping it may run into this map again.
void sq_map_replace(void *at, void *value, const SqType *v) {
    char old[256], *o = v->size <= sizeof old ? old : sq_alloc(v->size);
    memcpy(o, at, v->size);
    memcpy(at, value, v->size);
    sq_drop_as(v, o);
    if (o != old) free(o);
}
void sq_map_insert(SqMap **mp, void *key, void *value, const SqType *k, const SqType *v) {
    if (!*mp) *mp = sq_map_with(8, k, v, NULL);
    else if (!sq_unique(&(*mp)->h)) sq_map_room(mp, (*mp)->len == (*mp)->cap ? (*mp)->cap * 2 : (*mp)->cap, k, v);
    SqMap *m = *mp;
    uint32_t h = sq_map_hash(key, k);
    int64_t s = sq_map_place(m, key, h, k), i = sq_map_entry(m, s);
    if (i >= 0) {
        char *at = sq_map_value(m, i);
        if (!v->drop) {
            sq_move(at, value, v->size);
            return sq_drop_as(k, key);
        }
        sq_drop_as(k, key);
        return sq_map_replace(at, value, v);
    }
    if (m->len == m->cap) {
        sq_map_room(mp, m->cap * 2, k, v);
        m = *mp;
        s = h & m->mask;
        while (m->index[s]) s = (s + 1) & m->mask;
    }
    sq_move(sq_map_key(m, m->len), key, k->size);
    sq_move(sq_map_value(m, m->len), value, v->size);
    m->index[s] = (uint64_t)h << 32 | (uint64_t)++m->len;
}
/// Where the value of `key` lies. A missing key is added with `start`; a key that is there drops it. The key is lent.
/// To `write`, the map gets one holder; a copy of the same size keeps the numbers of its entries.
static inline __attribute__((always_inline)) void *sq_map_find_or(SqMap **mp, const void *key, void *start, const SqType *k, const SqType *v, bool write) {
    if (!*mp) *mp = sq_map_with(8, k, v, NULL);
    SqMap *m = *mp;
    uint32_t h = sq_map_hash(key, k);
    int64_t s = sq_map_place(m, key, h, k), i = sq_map_entry(m, s);
    if (i >= 0) {
        // First, as `start` may hold the other copy of this map.
        sq_drop_as(v, start);
        if (write && SQ_UNLIKELY(!sq_unique(&m->h))) sq_map_room(mp, m->cap, k, v);
        return sq_map_value(*mp, i);
    }
    if (m->len == m->cap || !sq_unique(&m->h)) {
        sq_map_room(mp, m->len == m->cap ? m->cap * 2 : m->cap, k, v);
        m = *mp;
        s = h & m->mask;
        while (m->index[s]) s = (s + 1) & m->mask;
    }
    i = m->len++;
    sq_retain_as(k, key);
    sq_move(sq_map_key(m, i), key, k->size);
    sq_move(sq_map_value(m, i), start, v->size);
    m->index[s] = (uint64_t)h << 32 | (uint64_t)m->len;
    return sq_map_value(m, i);
}
/// `m.entry(key, start)` as a place: the address is good until the map changes again. One for each kind of key, as
/// with the slots above, so that a text or a number is hashed and compared without asking what it is.
void *sq_map_mut_or_str(SqMap **m, const SqStr *key, void *start, const SqType *v) { return sq_map_find_or(m, key, start, &sq_t_str, v, true); }
void *sq_map_mut_or_64(SqMap **m, const uint64_t *key, void *start, const SqType *v) { return sq_map_find_or(m, key, start, &sq_t_u64, v, true); }
void *sq_map_mut_or_any(SqMap **m, const void *key, void *start, const SqType *k, const SqType *v) { return sq_map_find_or(m, key, start, k, v, true); }
/// The same read as a value: a copy. Takes over the key too.
static void sqx_HashMap_entry(void *out, SqMap **m, void *key, void *start, const SqType *k, const SqType *v) {
    sq_move(out, sq_map_find_or(m, key, start, k, v, false), v->size);
    sq_retain_as(v, out);
    sq_drop_as(k, key);
}
// Only core uses slots, immediately after lookup. A same-capacity copy preserves the index.
static inline int64_t sqx_HashMap__slot(SqMap *m, const void *key, const SqType *k, const SqType *v SQ_UNUSED) {
    int64_t s = sq_map_lookup(m, key, k);
    return s >= 0 && m->index[s] ? s : -1;
}
static void sqx_HashMap__value(void *out, SqMap *m, int64_t s, const SqType *k SQ_UNUSED, const SqType *v) {
    sq_move(out, sq_map_value(m, sq_map_entry(m, s)), v->size);
    sq_retain_as(v, out);
}
static void sqx_HashMap__take(void *out, SqMap **mp, int64_t s, const SqType *k, const SqType *v) {
    sq_map_own(mp, k, v);
    SqMap *m = *mp;
    int64_t i = sq_map_entry(m, s), last = m->len - 1;
    sq_move(out, sq_map_value(m, i), v->size);
    // The last entry moves into the gap, so its slot has to name the new place.
    if (i != last) {
        int64_t q = sq_map_hash(sq_map_key(m, last), k) & m->mask;
        while (sq_map_entry(m, q) != last) q = (q + 1) & m->mask;
        m->index[q] = m->index[q] >> 32 << 32 | (uint64_t)(i + 1);
    }
    // Close the gap in the run of slots.
    int64_t hole = s;
    for (int64_t t = (s + 1) & m->mask; m->index[t]; t = (t + 1) & m->mask) {
        int64_t home = (int64_t)(m->index[t] >> 32) & m->mask;
        if (((t - home) & m->mask) >= ((t - hole) & m->mask)) {
            m->index[hole] = m->index[t];
            hole = t;
        }
    }
    m->index[hole] = 0;
    // Finish the move before dropping the key, which can reach this map again.
    // A large key stays in the vacated entry. Pin the map until the drop returns.
    _Alignas(16) char dead[256];
    if (k->drop && k->size > sizeof dead) {
        char *a = sq_map_key(m, i), *b = sq_map_key(m, last);
        if (i != last) {
            for (uint32_t j = 0; j < k->size; j++) {
                char x = a[j];
                a[j] = b[j];
                b[j] = x;
            }
            sq_move(sq_map_value(m, i), sq_map_value(m, last), v->size);
        }
        m->len--;
        sq_retain(&m->h);
        sq_drop_as(k, b);
        sq_map_drop(m, k, v);
        return;
    }
    if (k->drop) sq_move(dead, sq_map_key(m, i), k->size);
    if (i != last) memcpy(sq_map_key(m, i), sq_map_key(m, last), m->stride);
    m->len--;
    sq_drop_as(k, dead);
}
static bool sq_map_eq(const SqMap *a, const SqMap *b, const SqType *k, const SqType *v) {
    if (sq_map_len(a) != sq_map_len(b)) return false;
    for (int64_t i = 0; i < sq_map_len(a); i++) {
        int64_t j = sq_map_find(b, sq_map_key(a, i), k);
        if (j < 0 || !v->eq(sq_map_value(a, i), sq_map_value(b, j))) return false;
    }
    return true;
}
static inline SqMap *sqx_HashMap_new(const SqType *k SQ_UNUSED, const SqType *v SQ_UNUSED) { return 0; }
static inline int64_t sqx_HashMap_len(SqMap *m, const SqType *k SQ_UNUSED, const SqType *v SQ_UNUSED) { return sq_map_len(m); }
static inline void sqx_HashMap_insert(SqMap **m, void *key, void *value, const SqType *k, const SqType *v) { sq_map_insert(m, key, value, k, v); }
static inline bool sqx_HashMap_contains(SqMap *m, const void *key, const SqType *k, const SqType *v SQ_UNUSED) { return sq_map_find(m, key, k) >= 0; }
static void sqx_HashMap_clear(SqMap **m, const SqType *k, const SqType *v) {
    SqMap *old = *m;
    *m = 0;
    sq_map_drop(old, k, v);
}

// ---- output

// Standard output keeps stdio's buffer: a million lines are a few hundred writes. But a line must not lie in it
// while the program waits or works on, or a service under a supervisor shows its log when it ends. So a printed
// line is sent at once: SQ_OUT_MOST of them in a row, and one more for each hundredth of a second that has
// passed. Lines that come faster gather. They go out with the next one that may, or when a thread is about to
// wait (`sq_settle`), or when the program ends in any way.
//
// `sq_out.held` becomes 0 only with stdout's lock and just before all is sent: in `sq_out_send`, `sq_out_turn` and
// `io.flush`. So a line that found it set after it was written is not forgotten, whatever other threads do meanwhile.
enum { SQ_OUT_MOST = 100, SQ_OUT_LOOK = 256 };
SqOut sq_out = {.left = SQ_OUT_MOST};
/// While lines gather: how many more pass before the clock is asked again. Each thread counts for itself, or every
/// line of every thread would write to the same place. The main thread alone needs no thread's own variable.
static uint32_t sq_out_pass_main;
static _Thread_local uint32_t sq_out_pass_mine;
static double sq_seconds(void);
#define SQ_OUT_GET(x) atomic_load_explicit(&sq_out.x, memory_order_relaxed)
#define SQ_OUT_SET(x, v) atomic_store_explicit(&sq_out.x, v, memory_order_relaxed)

/// With stdout's lock. A signal that interrupts the write is no failure where the C library still has the bytes
/// afterwards, so that the next try sends them: Apple's has. glibc and musl have let them go by then. There the mark
/// of a failure stays, and the program ends with 1, as it always did when a `print` was interrupted.
static void sq_out_flush(void) {
#ifdef __APPLE__
    bool failed = ferror(stdout);
    while (fflush(stdout) && errno == EINTR && !failed) clearerr(stdout);
#else
    fflush(stdout);
#endif
}
void sq_out_send(void) {
    flockfile(stdout);
    SQ_OUT_SET(held, 0);
    sq_out_flush();
    funlockfile(stdout);
}
/// A line has been written, and it is not known to be one that waits. `pass` is this thread's count.
static SQ_APART void sq_out_turn(uint32_t *pass) {
    flockfile(stdout);
    uint32_t left = SQ_OUT_GET(left), look = SQ_OUT_GET(look);
    // Time counts from the line that finds all of them there, as the first of a program does wherever its clock began.
    if (!left || left == SQ_OUT_MOST) {
        int64_t now = (int64_t)(sq_seconds() * 100), more = now - SQ_OUT_GET(since);
        if (left || more >= 1) {
            if (!left) left = more < SQ_OUT_MOST ? (uint32_t)more : SQ_OUT_MOST;
            SQ_OUT_SET(since, now);
        }
    }
    if (left) {
        SQ_OUT_SET(left, left - 1);
        SQ_OUT_SET(look, 0);
        SQ_OUT_SET(held, 0);
        sq_out_flush();
    } else {
        // Twice as many each time the clock says "not yet": a fast program hardly asks, a slow one is late by a line or two.
        *pass = look;
        if (look < SQ_OUT_LOOK) SQ_OUT_SET(look, look + look + 1);
        if (!SQ_OUT_GET(held)) SQ_OUT_SET(held, 1);
    }
    funlockfile(stdout);
}
/// After each line.
static inline void sq_out_line(void) {
    uint32_t *pass = SQ_LIKELY(!sq_threads) ? &sq_out_pass_main : &sq_out_pass_mine;
    if (SQ_OUT_GET(held) && *pass) --*pass;
    else sq_out_turn(pass);
}

static void sq_out_put(SqStr s) {
#ifdef __wasi__
    if (sq_sampling) return;
#endif
    if (s.len) fwrite(s.ptr, 1, (size_t)s.len, stdout);
}
/// `write`: it is treated as a line, so that a question is there before its answer is waited for.
static void sqx_write(SqStr s) {
#ifdef __wasi__
    if (sq_sampling) return;
#endif
    if (!s.len) return;
    fwrite(s.ptr, 1, (size_t)s.len, stdout);
    sq_out_line();
}
// One stdout lock for the whole line, including long pieces. Keep stdio's
// normal line buffering and error flag. No user code runs under the lock.
static SQ_LINE_INLINE void sqx_line_str(SqLine *b, SqStr s) {
    if (!s.len) return;
    if ((uint64_t)s.len > sizeof b->data - b->len) {
        if (!b->locked) {
            flockfile(stdout);
            b->locked = true;
        }
        sq_out_put((SqStr){0, b->data, b->len});
        b->len = 0;
        return sq_out_put(s);
    }
    memcpy(b->data + b->len, s.ptr, s.len);
    b->len += s.len;
}
static SQ_LINE_INLINE void sq_line_number(SqLine *b, uint64_t n, bool neg) {
    if (sizeof b->data - b->len >= 20) {
        b->len += sq_decimal(b->data + b->len, n, neg).len;
    } else {
        char s[20];
        sqx_line_str(b, sq_decimal(s, n, neg));
    }
}
static SQ_LINE_INLINE void sqx_line_i64(SqLine *b, int64_t n) {
    sq_line_number(b, n < 0 ? 0 - (uint64_t)n : (uint64_t)n, n < 0);
}
static SQ_LINE_INLINE void sqx_line_u64(SqLine *b, uint64_t n) { sq_line_number(b, n, false); }
static SQ_LINE_INLINE void sqx_line_f64(SqLine *b, double x) {
    char s[40];
    sqx_line_str(b, sq_float_text(s, x));
}
static SQ_LINE_INLINE void sqx_line_bool(SqLine *b, bool x) { sqx_line_str(b, x ? SQ_LIT("true") : SQ_LIT("false")); }
/// The last piece of a line. Apart: every `print` with `${}` in it ends here, and needs no more than a call for it.
static SQ_APART void sq_out_end(const char *p, size_t n) {
#ifdef __wasi__
    if (sq_sampling) return;
#endif
    fwrite(p, 1, n, stdout);
    sq_out_line();
}
static SQ_LINE_INLINE void sqx_line_end(SqLine *b) {
    sqx_line_str(b, SQ_LIT("\n"));
    sq_out_end(b->data, b->len);
    if (b->locked) funlockfile(stdout);
}
static void sqx_print(const void *x, const SqType *t) {
#ifdef __wasi__
    if (sq_sampling) return;
#endif
    if (t->kind == SQ_STR) {
        flockfile(stdout);
        sq_out_put(*(const SqStr *)x);
        putc_unlocked('\n', stdout);
        funlockfile(stdout);
        return sq_out_line();
    }
    SqStr b = {0, "", 0};
    sq_show(&b, x, t, false);
    sq_str_append(&b, SQ_LIT("\n"));
    sq_out_put(b);
    sq_str_drop(b);
    sq_out_line();
}
/// One `write`, so that lines of several threads stay whole.
static void sqx_eprint(const void *x, const SqType *t) {
    fflush(stdout);
    SqStr b = {0, "", 0};
    sq_show(&b, x, t, false);
    sq_str_append(&b, SQ_LIT("\n"));
    for (int64_t i = 0; i < b.len;) {
        ssize_t n = write(2, b.ptr + i, (size_t)(b.len - i));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        i += n;
    }
    sq_str_drop(b);
}
static _Noreturn void sqx_panic(SqStr s, const SqSite *site) { sq_die(site, "panic: ", s); }
static _Noreturn void sqx_panic_above(SqStr s) { sq_die(sq_site, "panic: ", s); }

// ---- starting and stopping

/// By a clock that nobody sets.
static double sq_seconds(void) {
#ifdef __APPLE__
    return (double)clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1e9; // The plain one is ten times as slow.
#else
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
#endif
}


#ifndef __wasi__
_Thread_local SqGroup *sq_group;

bool sq_stopping(void) {
    for (SqGroup *g = sq_group; g; g = g->parent)
        if (g->stop || (g->until && sq_seconds() >= g->until)) return true;
    return false;
}
#endif

// ---- a lock

#ifdef __wasi__
void sq_lock_init(SqLock *l) { l->held = false; }
void sq_lock_end(SqLock *l SQ_UNUSED) {}
bool sq_lock(SqLock *l) { return l->held ? false : (l->held = true); }
void sq_unlock(SqLock *l) { l->held = false; }
#else
// Putting a thread to sleep and waking it takes longer than most locks are held. When each holder had to
// wake the next one, a server with one lock would mostly wait for that. So one or two threads stay awake
// and try again and again for a few microseconds, and only the others sleep.

struct SqWaiter {
    SqWaiter *next;
    pthread_cond_t wake;
    double since;
    /// Taken off the list; with `mine`, the lock has been given to it.
    bool up, mine;
};
enum { SQ_AWAKE = 2 };
/// How many seconds this thread has waited for locks so far.
static _Thread_local double sq_waited;

void sq_lock_init(SqLock *l) {
    *l = (SqLock){0};
    l->last = &l->first;
    pthread_mutex_init(&l->door, 0);
}
void sq_lock_end(SqLock *l) { pthread_mutex_destroy(&l->door); }
static inline bool sq_lock_try(SqLock *l) {
    bool no = false;
    return !l->held && atomic_compare_exchange_strong(&l->held, &no, true);
}
static bool sq_lock_spin(SqLock *l) {
    static _Atomic long cores;
    if (!cores) cores = sysconf(_SC_NPROCESSORS_ONLN);
    if (cores < 2) return false;
    double until = sq_seconds() + 40e-6;
    do
        for (int i = 0; i < 64; i++) {
            if (sq_lock_try(l)) return true;
#ifdef __aarch64__
            __asm__ volatile("isb");
#elif defined(__x86_64__)
            __builtin_ia32_pause();
#endif
        }
    while (sq_seconds() < until);
    return false;
}
static void sq_lock_wait(SqLock *l) {
    SqWaiter w = {.since = sq_seconds()};
    // Whoever wakes a thread has counted it as awake.
    for (bool woken = false;; woken = true) {
        if (woken || l->awake < SQ_AWAKE) {
            if (!woken) l->awake++;
            bool got = sq_lock_spin(l);
            l->awake--;
            if (got) break;
        }
        // About to sleep, for as long as the holder likes.
        if (!woken) sq_settle();
        pthread_mutex_lock(&l->door);
        l->asleep++;
        // From here on, `sq_unlock` sees that someone sleeps. It may have looked just before.
        if (sq_lock_try(l)) {
            l->asleep--;
            pthread_mutex_unlock(&l->door);
            break;
        }
        if (!woken) pthread_cond_init(&w.wake, 0);
        w.up = false;
        w.next = woken ? l->first : 0;
        if (woken) l->first = &w; // It has waited longest.
        else *l->last = &w;
        if (!w.next) l->last = &w.next;
        while (!w.up) pthread_cond_wait(&w.wake, &l->door);
        pthread_mutex_unlock(&l->door);
        if (w.mine) break;
    }
    if (w.up) pthread_cond_destroy(&w.wake);
}
bool sq_lock(SqLock *l) {
    static _Thread_local char me;
    if (!sq_lock_try(l)) {
        if (l->holder == &me) return false;
        double start = sq_seconds();
        sq_lock_wait(l);
        double took = sq_seconds() - start;
        sq_waited += took;
        sq_profile_note(SQ_WAIT, (int64_t)(took * 1e9), 100000);
    }
    atomic_store_explicit(&l->holder, &me, memory_order_relaxed);
    return true;
}
static void sq_lock_wake(SqLock *l, bool mine) {
    SqWaiter *w = l->first;
    l->first = w->next;
    if (!w->next) l->last = &l->first;
    l->asleep--;
    if (!mine) l->awake++;
    w->mine = mine;
    w->up = true;
    pthread_cond_signal(&w->wake);
}
void sq_unlock(SqLock *l) {
    atomic_store_explicit(&l->holder, 0, memory_order_relaxed);
    bool open = !l->asleep;
    if (open) {
        l->held = false;
        if (!l->asleep) return;
    }
    pthread_mutex_lock(&l->door);
    // Threads that come at the right moment could keep one that sleeps from ever getting the lock. So
    // once in a millisecond it is given to the one that has waited longest, if that is as long.
    double now = open || !l->first ? 0 : sq_seconds();
    if (now && now - l->first->since > 1e-3 && now - l->given > 1e-3) {
        l->given = now;
        sq_lock_wake(l, true);
    } else {
        if (!open) l->held = false;
        if (l->first && l->awake < SQ_AWAKE) sq_lock_wake(l, false);
    }
    pthread_mutex_unlock(&l->door);
}
#endif

// ---- how a program ends

#ifdef SQ_TSAN
// Threaded programs finish with _exit, bypassing the sanitizer's exit hook.
const char *__tsan_default_options(void) { return "halt_on_error=1"; }
#endif
// Constants are never freed. If nobody reads one, the C compiler leaves out the variable, and the sanitizer takes what it held for a leak.
#if defined(__SANITIZE_ADDRESS__)
#define SQ_ASAN 1
#elif defined(__has_feature)
#if __has_feature(address_sanitizer)
#define SQ_ASAN 1
#endif
#endif
#if defined(SQ_ASAN) && defined(__linux__)
void __lsan_disable(void);
void __lsan_enable(void);
static bool sq_no_leaks;
static void sq_leaks_ignored(bool on) {
    if (on != sq_no_leaks) (on ? __lsan_disable : __lsan_enable)();
    sq_no_leaks = on;
}
#else
#define sq_leaks_ignored(on) ((void)0)
#endif
#ifdef SQ_LEAKS
static int64_t sq_live_before;
static void sq_leaks_from_here(void) { sq_leaks_ignored(false); sq_live_before = sq_live; }
#else
static void sq_leaks_from_here(void) { sq_leaks_ignored(false); }
#endif
/// Text that did not get out is a failure, also when it was lost long ago.
static int sq_flush(int code) { return (fflush(stdout) || ferror(stdout)) && code == 0 ? 1 : code; }
int sq_finish(int code) {
#ifdef SQ_LEAKS
    // Threads that nobody waited for still hold what they work with.
    if (!sq_tasks && sq_live != sq_live_before) {
        fflush(stdout);
        fprintf(stderr, "leak: %" PRId64 " blocks\n", sq_live - sq_live_before);
        code = 99;
    }
#endif
    code = sq_flush(code);
    sq_profile_end();
    // Threads may still run. `exit` would clean up C libraries that they are using.
    if (sq_threads) _exit(code);
    return code;
}

const SqSite *sq_failed_at;

#ifdef __wasi__
char *sq_mkdtemp(char *tmpl) {
    size_t len = strlen(tmpl);
    if (len < 6 || strcmp(tmpl + len - 6, "XXXXXX")) { errno = EINVAL; return 0; }
    static const char alpha[] = "0123456789abcdefghijklmnopqrstuvwxyz";
    for (int tries = 0; tries < 100; tries++) {
        uint8_t r[6];
        if (!sq_random(r, sizeof r)) return 0;
        for (int i = 0; i < 6; i++) tmpl[len - 6 + i] = alpha[r[i] % 36];
        if (mkdir(tmpl, 0700) == 0) return tmpl;
        if (errno != EEXIST) return 0;
    }
    errno = EEXIST;
    return 0;
}
void sq_start(int argc, char **argv) {
    sq_argc = argc;
    sq_argv = argv;
    sq_choose_seed();
}
static bool sq_test_failed;
static SqStr sq_test_err;
void sq_test_fail(SqStr msg) {
    sq_test_failed = true;
    sq_str_drop(sq_test_err);
    sq_test_err = (SqStr){0};
    if (sq_failed_at) {
        sq_str_append(&sq_test_err, sq_str_z(sq_failed_at->at));
        sq_str_append(&sq_test_err, SQ_LIT(": error: "));
    }
    sq_str_append(&sq_test_err, msg);
}
static const SqTest *sq_tests;
static int sq_tests_n, sq_tests_next;
static double sq_tests_begin;
static int sq_tests_go_on(void) {
    const SqTest *tests = sq_tests;
    while (sq_tests_next < sq_tests_n) {
        int i = sq_tests_next++;
        sq_test_failed = false;
        sq_cur_test = &tests[i];
        sq_leaks_from_here();
        double start = sq_seconds();
        tests[i].run();
        double end = sq_seconds();
        sq_cur_test = 0;
        bool ok = !sq_test_failed;
#ifdef SQ_LEAKS
        int64_t leaked = sq_live - sq_live_before;
        if (ok && leaked != 0) ok = false;
#endif
        printf("%s %s (%.0f ms)\n", ok ? "ok  " : "FAIL", tests[i].name, (end - start) * 1000);
        if (!ok) {
            sq_tests_failed++;
            printf("     %s\n", tests[i].at);
            if (sq_test_failed) printf("     | %.*s\n", (int)sq_test_err.len, sq_test_err.ptr);
#ifdef SQ_LEAKS
            else printf("     | leak: %" PRId64 " blocks\n", leaked);
#endif
        }
        fflush(stdout);
    }
    sq_str_drop(sq_test_err);
    sq_test_err = (SqStr){0};
    printf("%d passed, %d failed (%.2f s)\n", sq_tests_n - sq_tests_failed, sq_tests_failed, sq_seconds() - sq_tests_begin);
    fflush(stdout);
    return sq_tests_failed ? 1 : 0;
}
int sq_run_tests(const SqTest *tests, int n) {
    for (int i = 0; i < n; i++) if (tests[i].source) return sq_samples(tests,n);
    if (sq_argc > 1) return sq_samples(tests,n);
    sq_tests = tests;
    sq_tests_n = n;
    sq_tests_begin = sq_seconds();
    return sq_tests_go_on();
}
#else
char *sq_mkdtemp(char *tmpl) {
    char *dir;
    do {
        size_t len = strlen(tmpl);
        if (len >= 6) memcpy(tmpl + len - 6, "XXXXXX", 7);
        dir = mkdtemp(tmpl);
    } while (!dir && errno == EINTR);
    return dir;
}
static void sq_on_fault(int sig, siginfo_t *info SQ_UNUSED, void *ctx SQ_UNUSED) {
    static const char m[] = "trap: stack overflow, most likely a function that calls itself without end\n";
#ifdef SQ_DEBUG
    sq_debug_fault("trap: stack overflow, most likely a function that calls itself without end");
#endif
    if (write(2, m, sizeof m - 1) < 0) {}
    char trace[SQ_TRACE_BYTES];
    size_t n = sq_trace(trace, NULL, ctx);
    if (n && write(2, trace, n) < 0) {}
    // What was printed and is still in stdio's buffer is lost, as it always was: stdio is not made to be called from
    // here, and this thread may be in the middle of it.
    signal(sig, SIG_DFL);
    raise(sig);
}
/// Each thread needs a stack of its own for reporting that its real one is full.
static void *sq_guard_stack(void) {
    sq_profile_thread();
#if defined(SQ_LEAKS) && !defined(SQ_RUNNER)
    return 0; // The address sanitizer has its own.
#endif
    stack_t st = {.ss_sp = sq_alloc(65536), .ss_size = 65536};
    sigaltstack(&st, 0);
    return st.ss_sp;
}
static void sq_unguard_stack(void *p) {
    sq_profile_thread_end();
    if (!p) return;
    stack_t st = {.ss_flags = SS_DISABLE, .ss_size = 65536};
    sigaltstack(&st, 0);
    free(p);
}
void sq_start(int argc, char **argv) {
    sq_argc = argc;
    sq_argv = argv;
    sq_thread_pool = &sq_main_pool;
    sq_choose_seed();
    // stdio's own buffer is 4 KB for a file, a pipe and /dev/null.
    if (!isatty(1)) setvbuf(stdout, 0, _IOFBF, 1 << 16);
    signal(SIGPIPE, SIG_IGN);
    sq_profile_start();
    // Ignored, as a parent may have left it, children would be gone before anyone can ask how they ended.
    signal(SIGCHLD, SIG_DFL);
    sq_guard_stack();
    struct sigaction sa = {.sa_sigaction = sq_on_fault, .sa_flags = SA_ONSTACK | SA_SIGINFO};
    sigaction(SIGSEGV, &sa, 0);
    sigaction(SIGBUS, &sa, 0);
    sq_leaks_ignored(true);
}
void sq_test_fail(SqStr msg) {
    fprintf(stderr, "%s: error: %.*s\n", sq_failed_at->at, (int)msg.len, msg.ptr);
    exit(1);
}

// ---- tests: each in a process of its own, several at a time

#ifdef SQ_RUNNER
static bool sq_ran_tests;
#endif
int sq_run_tests(const SqTest *tests, int n) {
#ifdef SQ_RUNNER
    sq_ran_tests = true;
#endif
    for (int i = 0; i < n; i++) if (tests[i].source) return sq_samples(tests,n);
    if (sq_argc > 1) return sq_samples(tests,n);
    typedef struct { pid_t pid; int out; double start, end; int status; bool timed_out; } Run;
    Run *r = calloc((size_t)n + 1, sizeof *r);
    long jobs = sysconf(_SC_NPROCESSORS_ONLN);
    if (jobs > 4) jobs = 4;
    if (jobs < 1) jobs = 1;
    // Preserve the ordinary harness's unlimited wait unless requested.
    const char *limit = getenv("SQ_TEST_TIMEOUT_MS");
    double seconds = limit ? strtod(limit, NULL) / 1000 : 0;
    int started = 0, running = 0, failed = 0;
    double begin = sq_seconds();
    while (started < n || running > 0) {
        while (started < n && running < jobs) {
            Run *x = &r[started];
            char name[] = "/tmp/squid-test-XXXXXX";
            const char *dir = getenv("TMPDIR");
            char path[1024];
            snprintf(path, sizeof path, "%s/squid-test-XXXXXX", dir && *dir ? dir : "/tmp");
            x->out = mkstemp(path);
            if (x->out < 0) x->out = mkstemp(name);
            else unlink(path);
            fflush(stdout);
            x->start = sq_seconds();
            x->pid = fork();
            if (x->pid < 0) dprintf(x->out, "cannot start a process: %s\n", strerror(errno));
            if (x->pid == 0) {
                dup2(x->out, 1);
                dup2(x->out, 2);
                sq_leaks_from_here();
                tests[started].run();
                _exit(sq_finish(0));
            }
            started++;
            running++;
        }
        int status = 1 << 8; // For those that did not start: once no child is left, `p` is -1 too.
        pid_t p = waitpid(-1, &status, seconds > 0 ? WNOHANG : 0);
        if (p < 0 && errno == EINTR) continue;
        if (!p) {
            double now = sq_seconds();
            for (int i = 0; i < started; i++) {
                if (r[i].pid > 0 && !r[i].timed_out && now - r[i].start >= seconds) {
                    r[i].timed_out = true;
                    kill(r[i].pid, SIGKILL);
                }
            }
            usleep(1000);
            continue;
        }
        for (int i = 0; i < started; i++)
            if (r[i].pid == p) {
                r[i].pid = 0;
                r[i].status = status;
                r[i].end = sq_seconds();
                running--;
            }
    }
    for (int i = 0; i < n; i++) {
        bool ok = WIFEXITED(r[i].status) && WEXITSTATUS(r[i].status) == 0;
        printf("%s %s (%.0f ms)\n", ok ? "ok  " : "FAIL", tests[i].name, (r[i].end - r[i].start) * 1000);
        if (ok) { close(r[i].out); continue; }
        failed++;
        printf("     %s\n", tests[i].at);
        fflush(stdout);
        lseek(r[i].out, 0, SEEK_SET);
        char buf[4096];
        ssize_t k;
        bool fresh = true;
        while ((k = read(r[i].out, buf, sizeof buf)) > 0)
            for (ssize_t j = 0; j < k; j++) {
                if (fresh) fputs("     | ", stdout);
                putchar(buf[j]);
                fresh = buf[j] == '\n';
            }
        if (!fresh) putchar('\n');
        close(r[i].out);
        if (r[i].timed_out) printf("     | timed out\n");
        else if (WIFSIGNALED(r[i].status)) printf("     | killed by signal %d\n", WTERMSIG(r[i].status));
    }
    printf("%d passed, %d failed (%.2f s)\n", n - failed, failed, sq_seconds() - begin);
    fflush(stdout);
    free(r);
    return failed ? 1 : 0;
}
#endif

// Draws consume one word per choice. Missing words read as zero. The
// shrinker can therefore delete arbitrary spans without decoding types.
enum { SQ_WORDS = 256 };
typedef struct { uint64_t words[SQ_WORDS]; int n; } SqTape;
static SqTape sq_tape;
static int sq_used, sq_length;
static bool sq_rejected;
static SqStr sq_inputs;
static uint64_t sq_choice(void) {
    return sq_used < sq_tape.n ? sq_tape.words[sq_used++] : 0;
}
static int sq_size(int depth) {
    if (depth > 6) return 0;
    unsigned x = sq_choice() % 16;
    return x < 10 ? (int)x : x < 13 ? 0 : 1;
}
static uint64_t sq_number(const SqType *t) {
    uint64_t x = sq_choice();
    bool sign = t->kind <= SQ_I64;
    uint64_t hi = UINT64_MAX >> (64 - 8 * t->size + sign);
    switch (x % 20) {
    case 0: case 1: case 2: return x % 20;
    case 3: return UINT64_MAX;
    case 4: return hi;
    case 5: return sign ? hi + 1 : 0;
    case 6: return sq_length;
    case 7: return sq_length - 1;
    case 8: return sq_length + 1;
    case 9: case 10: return 0;
    case 11: return 1;
    case 12: return -2;
    case 13: case 14: return x;
    default: return (x >> 8) % 21 - 10;
    }
}
// Choose a finite constructor even when the first alternative is recursive.
static bool sq_finite(const SqType *t, const SqType **path, int depth, int *tag) {
    if (t->kind == SQ_ARRAY && t->n) return sq_finite(t->elem, path, depth, NULL);
    if (t->kind != SQ_ENUM && t->kind != SQ_STRUCT) return true;
    for (int i = 0; i < depth; i++) if (path[i] == t) return false;
    if (depth == 128) return false;
    path[depth++] = t;
    for (int j = 0; j < (t->kind == SQ_ENUM ? t->n : 1); j++) {
        const SqVariant *v = t->kind == SQ_ENUM ? &t->variants[j] : NULL;
        const SqField *fields = v ? v->fields : t->fields;
        int n = v ? v->n : t->n, i = 0;
        while (i < n && sq_finite(fields[i].type, path, depth, NULL)) i++;
        if (i == n) {
            if (tag) *tag = j;
            return true;
        }
    }
    return false;
}
static void sq_draw_part(void *p, const SqType *t, int depth, const SqType **path, int ancestors) {
    memset(p, 0, t->size);
    switch (t->kind) {
    case SQ_UNIT: return;
    case SQ_BOOL: *(bool *)p = sq_choice() & 1; return;
    case SQ_F64: {
        uint64_t x = sq_choice();
        double edges[] = {0,1,-1,0.5,-0.5,0x1.fffffffffffffp1023,-0x1.fffffffffffffp1023,0x1p-1022};
        *(double *)p = x % 16 < 8 ? edges[x % 16] : (double)(int64_t)x / 0x1p52;
        return;
    }
    case SQ_STR: {
        *(SqStr *)p = (SqStr){0, "", 0};
        int n = sq_size(depth);
        for (int i = 0; i < n; i++) {
            uint64_t x = sq_choice();
            uint32_t c = x % 8 == 1 ? (x == 1 ? 233 : (x >> 8) % 0x110000) : x == 0 ? 'a' : 32 + (x >> 8) % 95;
            SqStr ch = sqx_str_from_code(c);
            sq_str_append(p, ch);
            sq_str_drop(ch);
        }
        sq_length = (int)((SqStr *)p)->len;
        return;
    }
    case SQ_VEC: case SQ_MAP: {
        int n = sq_size(depth);
        bool same = n > 1 && t->kind == SQ_VEC && sq_choice() % 4 == 0;
        const SqType *k = t->elem;
        void *a = sq_alloc(k->size), *b = t->value ? sq_alloc(t->value->size) : NULL;
        for (int i = 0; i < n; i++) {
            if (i && same) sq_retain_as(k, a);
            else sq_draw_part(a, k, depth + 1, path, 0);
            if (b) {
                sq_draw_part(b, t->value, depth + 1, path, 0);
                sq_map_insert(p, a, b, k, t->value);
            } else sq_vec_push(p, a, k);
        }
        sq_length = b ? (int)sq_map_len(*(SqMap **)p) : n;
        free(a);
        free(b);
        return;
    }
    case SQ_ARRAY:
        // The numbers for a test do not last for many: then it repeats.
        for (int i = 0; i < t->n; i++) {
            char *at = (char *)p + i * t->elem->size;
            if (i < 64) sq_draw_part(at, t->elem, depth + 1, path, ancestors);
            else {
                memcpy(at, at - 64 * t->elem->size, t->elem->size);
                sq_retain_as(t->elem, at);
            }
        }
        sq_length = t->n;
        return;
    case SQ_STRUCT: case SQ_ENUM: {
        // Keep the path used by sq_finite while materializing its choice.
        // Restarting the search at each field could alternate A -> B -> A.
        bool terminal = depth >= 7 || sq_used >= sq_tape.n;
        if (terminal && ancestors >= 128) sq_trap(NULL, "no finite sample");
        const SqField *fields = t->fields;
        int n = t->n;
        if (t->kind == SQ_ENUM) {
            if (!n) sq_trap(NULL, "no variant to sample");
            int tag = (int)(sq_choice() % n);
            if (!strncmp(t->name, "Option(", 7)) tag = 1 - tag;
            if (terminal) {
                if (!sq_finite(t, path, ancestors, &tag)) sq_trap(NULL, "no finite sample");
                if (!strncmp(t->name, "Option(", 7)) tag = 1;
            }
            *(int32_t *)p = tag;
            fields = t->variants[tag].fields;
            n = t->variants[tag].n;
        }
        if (terminal) path[ancestors++] = t;
        for (int i = 0; i < n; i++) {
            const SqField *f = &fields[i];
            void *at = (char *)p + f->offset;
            if (f->boxed) {
                SqHdr *box = sq_block(sq_box_size(f->type));
                box->rc = 1;
                memcpy(at, &box, sizeof box);
                at = box + 1;
            }
            sq_draw_part(at, f->type, depth + 1, path, ancestors);
        }
        return;
    }
    default: {
        uint64_t x = sq_number(t);
        switch (t->size) {
        case 1: *(uint8_t *)p = x; break;
        case 2: *(uint16_t *)p = x; break;
        case 4: *(uint32_t *)p = x; break;
        case 8: *(uint64_t *)p = x; break;
        }
    }
    }
}
static void sq_draw(void *p, const SqType *t, int depth) {
    const SqType *path[128];
    sq_draw_part(p, t, depth, path, 0);
}
static void sq_input(const char *name, const void *p, const SqType *t) {
    sq_str_append(&sq_inputs, SQ_LIT("       "));
    sq_str_append(&sq_inputs, sq_str_z(name));
    sq_str_append(&sq_inputs, SQ_LIT(" = "));
    sq_show(&sq_inputs, p, t, true);
    sq_str_append(&sq_inputs, SQ_LIT("\n"));
}
// A trial runs in a fresh process on native targets. WASI resumes the
// search from sq_die, so the search cursor lives outside the C stack.
typedef struct {
    const SqTest *tests;
    int sparse, n, i, failed, count, tries, accepted, runs, width, pos, small;
    uint64_t seed, random, specified;
    bool seeded, json, shrinking;
    double until;
    SqTape best;
    SqStr message, values;
} SqSearch;
static SqSearch sq_search;

#ifndef __wasi__
// What a test that failed says, in a file that parent and child share, with one position for both. No FILE: glibc
// may keep the old position when it goes back to a place that is still in its buffer.
static int sq_capture = -1;
static bool sq_capture_io(bool out, void *p, size_t n) {
    for (size_t done = 0; done < n;) {
        ssize_t k = out ? write(sq_capture, (char *)p + done, n - done) : read(sq_capture, (char *)p + done, n - done);
        if (k == 0 || (k < 0 && errno != EINTR)) return false;
        if (k > 0) done += (size_t)k;
    }
    return true;
}
static void sq_record(void) {
    int header[] = {sq_used, (int)sq_inputs.len};
    if (sq_capture_io(true, header, sizeof header) && sq_inputs.len) sq_capture_io(true, (void *)sq_inputs.ptr, (size_t)sq_inputs.len);
    sq_str_drop(sq_inputs);
    sq_inputs = (SqStr){0};
}
#else
static void sq_record(void) {}
#endif
static void sq_json_string(SqStr s) {
    putchar('"');
    for (int64_t i = 0; i < s.len; i++) {
        unsigned char c = s.ptr[i];
        if (c < 32) printf("\\u%04x", c);
        else {
            if (c == '"' || c == '\\') putchar('\\');
            putchar(c);
        }
    }
    putchar('"');
}
static void sq_report(const SqTest *t, bool ok) {
    SqSearch *s = &sq_search;
    if (!ok) s->failed++;
    if (s->json) {
        printf("{\"test\":");
        sq_json_string(sq_str_z(t->name));
        printf(",\"ok\":%s,\"at\":", ok ? "true" : "false");
        sq_json_string(sq_str_z(t->at));
        if (t->source) printf(",\"seed\":\"%" PRIx64 "\",\"input\":%d,\"samples\":%d", s->seed, s->accepted, s->count);
        printf(",\"message\":");
        sq_json_string(s->message);
        printf(",\"smallest\":");
        sq_json_string(s->values);
        puts("}");
    } else {
        printf("%s %s", ok ? "ok  " : "FAIL", t->name);
        if (s->shrinking) printf(" (input %d of %d)", s->accepted, s->count);
        putchar('\n');
        if (!ok) {
            printf("     %s\n", t->at);
            for (int64_t i = 0; i < s->message.len; i++) {
                if (!i || s->message.ptr[i-1] == '\n') printf("     | ");
                putchar(s->message.ptr[i]);
            }
            if (s->message.len && s->message.ptr[s->message.len-1] != '\n') putchar('\n');
            if (s->shrinking) printf("     smallest input\n%.*s", (int)s->values.len, s->values.ptr);
            if (t->source) printf("     again: squidc test %.*s --seed %" PRIx64 " --samples %d\n",
                (int)(strrchr(t->at, ':') - t->at), t->at, s->seed, s->count);
        }
    }
    sq_str_drop(s->values);
    sq_str_drop(s->message);
    s->values = s->message = (SqStr){0};
    s->shrinking = false;
    s->tries = s->accepted = 0;
    s->i++;
}
static void sq_fresh(void) {
    SqSearch *s = &sq_search;
    sq_tape.n = SQ_WORDS;
    for (int i = 0; i < SQ_WORDS; i++) {
        uint64_t x = (s->random += UINT64_C(0x9e3779b97f4a7c15));
        x = (x ^ (x >> 30)) * UINT64_C(0xbf58476d1ce4e5b9);
        x = (x ^ (x >> 27)) * UINT64_C(0x94d049bb133111eb);
        sq_tape.words[i] = x ^ (x >> 31);
    }
}
static bool sq_smaller(void) {
    SqSearch *s = &sq_search;
    if (++s->runs > 350 || sq_seconds() >= s->until) return false;
    sq_tape = s->best;
    // Short sparse prefixes let a length change together with a later
    // constrained index. Missing choices between them default to zero.
    while (s->sparse < 120) {
        int j = s->sparse++;
        int len = 1 + j % 4;
        uint64_t a = j / 24, b = (j / 4) % 6;
        if (len == 1 && b) continue;
        if (s->best.n && a > s->best.words[0] && s->best.n <= len) continue;
        sq_tape = (SqTape){.n = len};
        sq_tape.words[len-1] = b;
        sq_tape.words[0] = a;
        return true;
    }
    while (s->width) {
        if (s->pos + s->width <= sq_tape.n) {
            int i = s->pos++;
            sq_tape.n -= s->width;
            memmove(sq_tape.words+i, sq_tape.words+i+s->width, (sq_tape.n-i)*sizeof(uint64_t));
            return true;
        }
        s->pos = 0;
        s->width /= 2;
    }
    while (s->pos < sq_tape.n) {
        uint64_t *x = &sq_tape.words[s->pos];
        if (s->small < 9 && (uint64_t)s->small < *x) {
            *x = s->small++;
            return true;
        }
        s->pos++;
        s->small = 0;
    }
    return false;
}
static int sq_continue(int result, SqStr message) {
    SqSearch *s = &sq_search;
    while (s->i < s->n) {
        const SqTest *t = s->tests + s->i;
        if (result >= 0) {
            if (!s->shrinking && result != 2) s->accepted++;
            if (result == 1) {
                sq_str_drop(s->message);
                sq_str_drop(s->values);
                s->message = message;
                s->values = sq_inputs;
                sq_inputs = (SqStr){0};
                sq_tape.n = sq_used;
                s->best = sq_tape;
                if (!s->shrinking && t->source) {
                    s->shrinking = true;
                    s->until = sq_seconds() + 1.9;
                    s->sparse = s->runs = s->pos = s->small = 0;
                    s->width = sq_used;
                } else if (s->sparse <= 120 && !s->pos && !s->small) {
                    s->sparse = 120;
                    s->width = sq_used;
                } else if (s->width) s->pos--;
                else { s->small = 0; s->pos++; }
            } else sq_str_drop(message);
            sq_str_drop(sq_inputs);
            sq_inputs = message = (SqStr){0};
            result = -1;
            if (!t->source || s->accepted == s->count || s->shrinking) {
                if (!s->shrinking || !sq_smaller()) {
                    sq_report(t, !s->shrinking && !s->message.len);
                    continue;
                }
            } else if (s->tries >= 10*s->count) {
                char b[128];
                snprintf(b, sizeof b, "only %d of %d inputs met `requires`", s->accepted, s->tries);
                s->message = sq_str_new(b, strlen(b));
                sq_report(t, false);
                continue;
            }
        }
        if (!s->shrinking) {
            if (!s->tries) {
                s->seed = 14695981039346656037ULL;
                if (t->source) for (const unsigned char *p = (const unsigned char *)t->source; *p; p++)
                    s->seed = (s->seed ^ *p) * 1099511628211ULL;
                if (s->seeded) s->seed = s->specified;
                s->random = s->seed;
            }
            sq_fresh();
            s->tries++;
        }
        sq_used = sq_length = 0;
        sq_rejected = false;
#ifdef __wasi__
        sq_test_failed = false;
        t->run();
        result = sq_rejected ? 2 : sq_test_failed;
        if (sq_test_failed) sq_str_append(&sq_test_err, SQ_LIT("\n"));
        message = sq_test_err;
        sq_test_err = (SqStr){0};
#else
        if (lseek(sq_capture, 0, SEEK_SET) || ftruncate(sq_capture, 0)) return 2;
        fflush(stdout);
        pid_t pid = fork();
        if (pid < 0) return 2;
        if (!pid) {
            dup2(sq_capture, 2);
            if (s->shrinking || t->source) {
                int fd = open("/dev/null", O_WRONLY);
                dup2(fd, 1);
                close(fd);
            } else dup2(2, 1);
            sq_leaks_from_here();
            t->run();
            _exit(sq_finish(sq_rejected ? 77 : 0));
        }
        int status;
        for (;;) {
            pid_t done = waitpid(pid, &status, s->shrinking ? WNOHANG : 0);
            if (done == pid) break;
            if (done < 0 && errno != EINTR) return 2;
            if (s->shrinking && sq_seconds() >= s->until) {
                kill(pid, SIGKILL);
                while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
                status = 0;
                break;
            }
            if (!done) usleep(200);
        }
        result = status == 0 ? 0 : status == (77 << 8) ? 2 : 1;
        if (result == 1) {
            int64_t size = lseek(sq_capture, 0, SEEK_END);
            if (size < 0 || lseek(sq_capture, 0, SEEK_SET)) return 2;
            int h[2];
            if (t->source && size >= (int64_t)sizeof h && sq_capture_io(false, h, sizeof h) && h[0] >= 0 && h[0] <= SQ_WORDS && h[1] >= 0 && h[1] <= size-(int64_t)sizeof h) {
                sq_used = h[0];
                sq_inputs = sq_str_new(NULL, h[1]);
                if (h[1] && !sq_capture_io(false, (void *)sq_inputs.ptr, (size_t)h[1])) return 2;
                size -= (int64_t)sizeof h + h[1];
            } else if (lseek(sq_capture, 0, SEEK_SET)) return 2;
            if (size > 0) {
                message = sq_str_new(NULL, size);
                if (!sq_capture_io(false, (void *)message.ptr, (size_t)size)) return 2;
            } else message = sq_str_new("test process failed", 19);
        }
#endif
    }
    if (!s->json) printf("%d passed, %d failed\n", s->n-s->failed, s->failed);
    fflush(stdout);
    return !!s->failed;
}
static int sq_samples(const SqTest *tests, int n) {
    SqSearch *s = &sq_search;
    s->tests = tests;
    s->n = n;
    s->count = 100;
    for (int i = 1; i < sq_argc; i++) {
        char *a = sq_argv[i];
        if (!strcmp(a, "--json")) s->json = true;
        else if (!strcmp(a, "--samples") || !strcmp(a, "--seed")) {
            bool seed = !strcmp(a, "--seed");
            char *end;
            if (++i >= sq_argc) return 2;
            errno = 0;
            uint64_t x = strtoull(sq_argv[i], &end, seed ? 16 : 10);
            if (errno || *end || end == sq_argv[i] || *sq_argv[i] == '-' || (!seed && (!x || x > 100000000))) {
                fprintf(stderr, "invalid value for %s\n", a);
                return 2;
            }
            if (seed) { s->seeded = true; s->specified = x; }
            else s->count = (int)x;
        }
    }
    sq_sampling = true;
#ifndef __wasi__
    FILE *capture = tmpfile();
    if (!capture) { perror("test output"); return 2; }
    sq_capture = fileno(capture);
#endif
    int result = sq_continue(-1, (SqStr){0});
#ifndef __wasi__
    fclose(capture);
#endif
    return result;
}
