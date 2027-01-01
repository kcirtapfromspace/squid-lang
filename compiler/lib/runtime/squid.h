// The Squid runtime: values, traps, and what generated code needs inline.
// The native driver defines SQ_MULTI only when distributing function bodies.
#ifdef SQ_MULTI
#define SQ_DEF __attribute__((visibility("hidden")))
#else
#define SQ_DEF static
#endif
#ifndef SQUID_H
#define SQUID_H
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <errno.h>
#include <float.h>
#include <inttypes.h>
#include <limits.h>
#include <math.h>
#ifndef __wasi__
#include <pthread.h>
#include <signal.h>
#endif
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#ifdef SQ_TRACE_HOOK
extern const char *(*sq_frame_hook)(uintptr_t);
#endif
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/stat.h>

// What `squidc profile` counts besides time: bytes asked for, bytes copied because a value had two
// holders, and nanoseconds spent waiting for a `Mutex`.
#ifdef SQ_PROFILE
enum { SQ_ALLOC = 1, SQ_COPY = 2, SQ_WAIT = 3 };
void sq_profile_note(int kind, int64_t weight, int64_t every);
void sq_profile_thread(void);
void sq_profile_thread_end(void);
static void sq_profile_start(void);
void sq_profile_end(void);
#else
#define sq_profile_note(kind, weight, every) ((void)0)
#define sq_profile_thread() ((void)0)
#define sq_profile_thread_end() ((void)0)
#define sq_profile_start() ((void)0)
#define sq_profile_end() ((void)0)
#endif

// WebAssembly has one thread and no signals here. What the library asks of them does nothing.
#ifdef __wasi__
typedef int pthread_mutex_t;
static inline int pthread_mutex_init(pthread_mutex_t *l, const void *a) { return *l = 0; }
static inline int pthread_mutex_destroy(pthread_mutex_t *l) { return 0; }
static inline int pthread_mutex_lock(pthread_mutex_t *l) { return 0; }
static inline int pthread_mutex_trylock(pthread_mutex_t *l) { return 0; }
static inline int pthread_mutex_unlock(pthread_mutex_t *l) { return 0; }
static inline int sq_pid(void) { return 1; }
#define flockfile(f) ((void)(f))
#define funlockfile(f) ((void)(f))
#else
static inline int sq_pid(void) { return (int)getpid(); }
#endif
char *sq_mkdtemp(char *tmpl);
bool sq_random(void *dst, size_t n);

// With SQ_LEAKS, the program counts its heap blocks and says at the end how many were never freed.
#ifdef SQ_LEAKS
#ifdef SQ_PART
extern _Atomic int64_t sq_live;
#else
_Atomic int64_t sq_live;
#endif
static void *sq_count(void *p) {
    if (p) sq_live++;
    return p;
}
static void *sq_count_realloc(void *old, size_t n) {
    void *p = realloc(old, n);
    if (p && !old) sq_live++;
    return p;
}
static void sq_count_free(void *p) {
    if (p) sq_live--;
    free(p);
}
#define malloc(n) sq_count(malloc(n))
#define calloc(n, m) sq_count(calloc(n, m))
#define realloc(p, n) sq_count_realloc(p, n)
#define free(p) sq_count_free(p)
#endif

#define SQ_UNLIKELY(x) __builtin_expect(!!(x), 0)
#define SQ_LIKELY(x) __builtin_expect(!!(x), 1)
#define SQ_COLD __attribute__((cold, noinline))
#define SQ_UNUSED __attribute__((unused))
/// Of a constant that is read as a whole, 16 bytes at a time. One that lies across two pages made a program with trees run at half its speed.
#define SQ_WHOLE __attribute__((aligned(64)))
/// Runs often, but is called from so many places that a copy in each would make a program a quarter larger.
#define SQ_APART __attribute__((noinline))
// A function that gets a struct by value. Clang (18 to 20 at least) notes that it only reads the struct, then makes a
// loop of its last call to itself, which writes the next one there. Put into its caller, that changes the caller's own.
// So on x86-64 and in WebAssembly. Clang only heeds this on a function's first declaration.
#ifdef __clang__
#define SQ_BY_VALUE __attribute__((disable_tail_calls))
#else
#define SQ_BY_VALUE
#endif

// ---- heap objects

/// Starts every shared heap block. Counts are plain until the first thread starts, then atomic.
typedef struct {
    int64_t rc;
} SqHdr;

extern bool sq_threads;
extern _Atomic(void (*)(void)) sq_terminal_cleanup;
static inline void sq_restore_terminal(void) { void (*f)(void) = sq_terminal_cleanup; if (f) f(); }
extern _Atomic int sq_tasks;
/// SIGINT or SIGTERM has come since `proc.catch_stop`.
extern _Atomic bool sq_stop_flag;

static inline void sq_retain(SqHdr *h) {
    if (!h) return;
    if (SQ_UNLIKELY(sq_threads)) __atomic_fetch_add(&h->rc, 1, __ATOMIC_RELAXED);
    else h->rc++;
}

/// True when the caller held the last count and must free the block.
static inline bool sq_release(SqHdr *h) {
    if (!h) return false;
    if (SQ_UNLIKELY(sq_threads)) {
        if (__atomic_load_n(&h->rc, __ATOMIC_ACQUIRE) == 1) return true;
        return __atomic_fetch_sub(&h->rc, 1, __ATOMIC_ACQ_REL) == 1;
    }
    return --h->rc == 0;
}

static inline bool sq_unique(const SqHdr *h) {
    if (SQ_UNLIKELY(sq_threads)) return __atomic_load_n(&h->rc, __ATOMIC_ACQUIRE) == 1;
    return h->rc == 1;
}

void *sq_alloc(size_t n);
void *sq_realloc(void *p, size_t n);
void *sq_realloc_n(void *p, int64_t n, size_t size);
/// Room for `n` things. In WebAssembly a `size_t` has 32 bits, so the product may not fit.
void *sq_alloc_n(int64_t n, size_t size);

typedef struct SqType SqType;

/// What a thread keeps for itself. Small blocks come and go by the million: a freed one waits here for the next of its size.
/// Each comes from `malloc` alone, so it may be freed by any thread, and one too many goes back.
typedef struct SqFree { struct SqFree *next; } SqFree;
typedef struct SqLater SqLater;
enum { SQ_SMALL = 128 };
typedef struct {
    SqFree *free[SQ_SMALL / 16];
    /// How many more may wait.
    uint32_t room[SQ_SMALL / 16];
    /// How many went back to `malloc` since it last had to be asked, and how much the room may still grow for that.
    uint32_t spilled[SQ_SMALL / 16], spare[SQ_SMALL / 16];
    /// How deep `sq_free_deep` is, and what waits for it to come back up.
    int depth;
    SqLater *later;
    size_t later_n, later_cap;
} SqPool;
extern SqPool sq_main_pool;
extern _Thread_local SqPool *sq_thread_pool;
SqPool *sq_pool_new(void);
static inline SqPool *sq_pool(void) {
    if (SQ_LIKELY(!sq_threads)) return &sq_main_pool;
    SqPool *p = sq_thread_pool;
    return SQ_LIKELY(p != 0) ? p : sq_pool_new();
}

/// A block whose size the one who frees it knows: `sq_block_free` gets the same `n`. A block that grows goes through `sq_block_grow`, with the size that it `had`, and how much of that is `used`.
#if defined(SQ_LEAKS) || defined(SQ_TSAN)
// The tools want to see every block. That sizes agree is checked here.
#define sq_block(n) sq_alloc(n)
void *sq_block_grow(void *p, size_t had, size_t used, size_t n);
void sq_block_free(void *p, size_t n);
#else
void *sq_block_new(SqPool *p, size_t k);
static inline void *sq_block(size_t n) {
    if (SQ_UNLIKELY(n > SQ_SMALL)) return sq_alloc(n);
    SqPool *p = sq_pool();
    size_t k = (n - 1) / 16;
    SqFree *b = p->free[k];
    if (SQ_UNLIKELY(!b)) return sq_block_new(p, k);
    sq_profile_note(SQ_ALLOC, (int64_t)n, 1 << 18);
    p->free[k] = b->next;
    p->room[k]++;
    return b;
}
static inline void sq_block_free(void *block, size_t n) {
    if (SQ_LIKELY(n <= SQ_SMALL)) {
        SqPool *p = sq_pool();
        size_t k = (n - 1) / 16;
        if (SQ_LIKELY(p->room[k])) {
            p->room[k]--;
            SqFree *b = block;
            b->next = p->free[k];
            p->free[k] = b;
            return;
        }
        p->spilled[k]++;
    }
    free(block);
}
void *sq_block_grow(void *p, size_t had, size_t used, size_t n);
#endif

// ---- types, described for the generic parts of the runtime

typedef struct SqStr SqStr;

enum { SQ_UNIT, SQ_BOOL, SQ_I8, SQ_I16, SQ_I32, SQ_I64, SQ_U8, SQ_U16, SQ_U32, SQ_U64, SQ_F64, SQ_STR, SQ_PTR, SQ_HANDLE, SQ_VEC, SQ_MAP, SQ_STRUCT, SQ_ENUM, SQ_FN, SQ_ARRAY };

typedef struct {
    const char *name;
    uint32_t offset;
    bool boxed;
    const SqType *type;
    /// What a box that is null stands for: the first variant without a payload. Null when a box never is.
    const void *hollow;
} SqField;

typedef struct {
    const char *name;
    int32_t n;
    const SqField *fields;
} SqVariant;

struct SqType {
    int32_t kind;
    uint32_t size;
    const char *name;
    /// Null when there is nothing to do.
    void (*retain)(const void *);
    void (*drop)(void *);
    bool (*eq)(const void *, const void *);
    uint64_t (*hash)(const void *, uint64_t);
    /// The program's own `show`.
    SqStr (*show)(const void *);
    int32_t n;
    const SqField *fields;
    const SqVariant *variants;
    const SqType *elem;
    const SqType *value;
    /// Fills in the fields whose bit is not set, 64 to a word. False if one has no default; its number goes to `lack`.
    bool (*defaults)(void *, const uint64_t *given, int32_t *lack);
};

static inline void sq_retain_as(const SqType *t, const void *p) {
    if (t->retain) t->retain(p);
}
static inline void sq_drop_as(const SqType *t, void *p) {
    if (t->drop) t->drop(p);
}

/// The size of a value of this type in a block of its own, with its count.
static inline size_t sq_box_size(const SqType *t) { return (sizeof(SqHdr) + t->size + 7) / 8 * 8; }

/// Frees a block and all it holds: 100 deep by recursion, the rest from a list, so that a long chain cannot run out of stack.
void sq_free_later(SqPool *p, void *block, void (*free_block)(void *, const SqType *), const SqType *t);
void sq_free_rest(SqPool *p);
static inline void sq_free_deep(void *block, void (*free_block)(void *, const SqType *), const SqType *t) {
    SqPool *p = sq_pool();
    if (SQ_UNLIKELY(p->depth >= 100)) return sq_free_later(p, block, free_block, t);
    p->depth++;
    free_block(block, t);
    if (--p->depth == 0 && SQ_UNLIKELY(p->later_n != 0)) sq_free_rest(p);
}

// ---- traps

/// A place in the source: "file.sq:12:5", and the function it is in.
typedef struct {
    const char *at;
    const char *fn;
} SqSite;
/// For the many places of a program: their names stay out of its table of symbols.
/// The sanitizers need the names: Clang makes others of them for ELF, which the assembler then does not find.
#ifdef __has_feature
#if __has_feature(address_sanitizer) || __has_feature(thread_sanitizer)
#define SQ_NAMED
#endif
#endif
#if defined(SQ_NAMED) || defined(SQ_LEAKS) || defined(SQ_TSAN)
#define SQ_NAMELESS(name)
#elif defined(__APPLE__)
#define SQ_NAMELESS(name) __asm__("l_" name)
#elif defined(__ELF__)
#define SQ_NAMELESS(name) __asm__(".L" name)
#else
#define SQ_NAMELESS(name)
#endif

extern _Thread_local const SqSite *sq_site;

_Noreturn SQ_COLD void sq_trap(const SqSite *site, const char *what);
_Noreturn SQ_COLD void sq_trap_index(const SqSite *site, int64_t i, int64_t len);
_Noreturn SQ_COLD void sq_trap_key(const SqSite *site, const void *key, const SqType *t);
_Noreturn SQ_COLD void sq_trap_convert(const SqSite *site, const char *to);

// ---- str

// In a single translation unit the compiler can often prove that a
// whole line fits, eliminating all checks for flushing between pieces.
#if defined(SQ_PART) || defined(SQ_DEV) || defined(SQ_LEAKS) || defined(SQ_PROFILE)
#define SQ_LINE_INLINE
#else
#define SQ_LINE_INLINE __attribute__((always_inline))
#endif
typedef struct { size_t len; bool locked; char data[128]; } SqLine;

/// UTF-8 text. `buf` is null for literals; slices share it.
struct SqStr {
    SqHdr *buf;
    const char *ptr;
    int64_t len;
};

typedef struct {
    SqHdr h;
    int64_t cap;
} SqStrBuf;

static inline char *sq_str_data(SqStrBuf *b) { return (char *)(b + 1); }

// A byte vector is also a string block. Its text starts after len and
// cap, like a slice with a two-word prefix. Keep the usual small header
// for strings allocated on their own.
typedef struct {
    union {
        SqStrBuf str;
        struct { SqHdr h; int64_t str_cap; };
    };
    int64_t len;
    int64_t cap;
    char data[] __attribute__((aligned(16)));
} SqVec;

static inline void sq_vec_capacity(SqVec *v, int64_t cap) {
    v->cap = cap;
    v->str_cap = cap + (sizeof(SqVec) - sizeof(SqStrBuf));
}

#define SQ_LIT(s) ((SqStr){0, s, sizeof(s) - 1})

static inline void sq_str_retain(SqStr s) { sq_retain(s.buf); }
/// These free what has lost its last owner. Only the count is looked at in place.
SQ_APART void sq_str_gone(SqHdr *b);
static inline void sq_str_drop(SqStr s) {
    if (s.buf && sq_release(s.buf)) sq_str_gone(s.buf);
}
/// Whether `n` bytes are the same. Most texts are short, and a call to `memcmp` costs more than they do.
bool sq_bytes_eq(const char *a, const char *b, size_t n);
/// Of arrays of whole numbers, whose size the compiler knows.
static inline bool sq_same(const void *a, const void *b, size_t n) { return memcmp(a, b, n) == 0; }
static inline bool sq_str_eq(SqStr a, SqStr b) { return a.len == b.len && (a.ptr == b.ptr || sq_bytes_eq(a.ptr, b.ptr, (size_t)a.len)); }
int sq_str_cmp(SqStr a, SqStr b);
extern uint64_t sq_salt;
uint64_t sq_hash_bytes(const void *p, size_t n, uint64_t seed);
SqStr sq_str_new(const char *p, int64_t n);
SqStr sq_str_room(int64_t n);
SqStr sq_str_z(const char *p);
SqStr sq_str_concat(SqStr a, SqStr b);
SqStr sq_str_concat_all(int n, const SqStr *parts);
/// `*s += t`, in place when nobody shares the buffer.
void sq_str_append(SqStr *s, SqStr t);
/// Room for `n` more bytes at the end of `*s`, which becomes the only owner of its buffer.
char *sq_str_grow(SqStr *s, int64_t n);
/// Ends with a zero byte. The caller frees it. Null if there is a zero byte inside.
char *sq_cstr(SqStr s);

// ---- building strings

void sq_show_i64(SqStr *b, int64_t n);
void sq_show_u64(SqStr *b, uint64_t n);
void sq_show_f64(SqStr *b, double x);
void sq_show(SqStr *b, const void *p, const SqType *t, bool inner);

// ---- Vec

void sq_vec_free(void *v, const SqType *t);
SqVec *sq_vec_copy(const SqVec *v, int64_t cap, const SqType *t);

// Give the optimizer a checked bound for arithmetic on loop indices.
// Even growth beyond sq_vec_with's initial 2^44 limit fits on our targets.
static inline int64_t sq_vec_len(const SqVec *v) {
    int64_t n = v ? v->len : 0;
    if (SQ_UNLIKELY((uint64_t)n > (UINT64_C(1) << 58))) sq_trap(sq_site, "out of memory");
    return n;
}
SQ_APART void sq_vec_gone(SqVec *v, const SqType *t);
static inline void sq_vec_drop(SqVec *v, const SqType *t) {
    if (v && sq_release(&v->h)) sq_vec_gone(v, t);
}
static inline SqVec *sq_vec_with(int64_t cap, const SqType *t) {
    if (cap == 0) return 0;
    uint32_t sz = t->size ? t->size : 1;
    if (SQ_UNLIKELY(cap < 0 || (uint64_t)cap > (SIZE_MAX - sizeof(SqVec)) / sz || cap > (INT64_C(1) << 44))) sq_trap(sq_site, "out of memory");
    SqVec *v = sq_block(sizeof(SqVec) + (size_t)cap * t->size);
    v->h.rc = 1;
    v->len = 0;
    sq_vec_capacity(v, cap);
    return v;
}
/// What `sq_vec_own` does when there is something to do.
void sq_vec_make(SqVec **v, int64_t extra, const SqType *t);
/// Makes `*v` the only holder of its elements, with room for `extra` more.
static inline void sq_vec_own(SqVec **v, int64_t extra, const SqType *t) {
    SqVec *x = *v;
    if (x ? SQ_UNLIKELY(!sq_unique(&x->h) || extra > x->cap - x->len) : extra != 0) sq_vec_make(v, extra, t);
}
// Read a regular file into the result itself. The size is only a hint:
// leave EOF, short files, further data and error reporting to the caller.
static inline int sq_read_bulk(int fd, int64_t limit, SqVec **out, const SqType *byte) {
    struct stat st;
    if (limit < 8192 || fstat(fd, &st) || !S_ISREG(st.st_mode)) return 0;
    off_t pos = lseek(fd, 0, SEEK_CUR);
    if (pos < 0 || pos >= st.st_size) return 0;
    int64_t n = st.st_size - pos;
    if (n > limit) n = limit;
    if (n > (1 << 28)) n = 1 << 28; // bound speculative space for sparse files
    sq_vec_own(out, n, byte);
    ssize_t got;
    do got = read(fd, (*out)->data + (*out)->len, n); while (got < 0 && errno == EINTR);
    if (got < 0) return errno;
    (*out)->len += got;
    return 0;
}

/// Takes over the element, of `size` bytes: a number that the C compiler knows, so that it stores instead of calling `memcpy`.
static inline __attribute__((always_inline)) void sq_vec_put(SqVec **v, const void *elem, const SqType *t, size_t size) {
    SqVec *x = *v;
    if (SQ_UNLIKELY(!x || !sq_unique(&x->h) || x->len == x->cap)) {
        sq_vec_make(v, 1, t);
        x = *v;
    }
    memcpy(x->data + x->len * (int64_t)size, elem, size);
    x->len++;
}
static inline void sq_vec_push(SqVec **v, const void *elem, const SqType *t) { sq_vec_put(v, elem, t, t->size); }
/// In a program the element is a variable of its type.
#define sqx_Vec_push(v, elem, t) sq_vec_put(v, elem, t, sizeof *(elem))
_Noreturn void sq_trap_slice(const SqSite *site, int64_t from, int64_t to, int64_t len);
_Noreturn void sq_trap_word(const SqSite *site, int64_t at, int64_t n, int64_t len);
/// `v.extend(more[from..to])` in one step. `more` may be `*v` itself.
static inline void sq_vec_extend_part(SqVec **v, const SqVec *more, int64_t from, int64_t to, const SqType *t, const SqSite *site) {
    int64_t len = sq_vec_len(more);
    if (SQ_UNLIKELY(from < 0 || to > len || from > to)) sq_trap_slice(site, from, to, len);
    int64_t n = to - from;
    if (n == 0) return;
    bool same = more == *v;
    sq_vec_own(v, n, t);
    SqVec *x = *v;
    if (same) more = x;
    const char *src = more->data + from * t->size;
    char *dst = x->data + x->len * t->size;
    if (t->size == 1 && n <= 16 && more->cap - from >= 16 && x->cap - x->len >= 16) {
        // A few bytes, as in most matches of a packed file: always sixteen, which needs no loop. Those after `n` do not count.
        char few[16];
        memcpy(few, src, sizeof few);
        memcpy(dst, few, sizeof few);
    } else {
        memcpy(dst, src, (size_t)n * t->size);
    }
    if (t->retain)
        for (int64_t i = 0; i < n; i++) t->retain(dst + i * t->size);
    x->len += n;
}
/// A heap of fewer bytes than this is in the fastest memory anyway.
enum { SQ_HEAP_FAR = 1 << 15 };
/// Where a long list lies, as a number for `sqx_heap__soon`; 0 for a short one.
static inline int64_t sqx_heap__far(const SqVec *v, const SqType *t) {
    return v && v->len >= SQ_HEAP_FAR / (int64_t)t->size ? (int64_t)(uintptr_t)v->data : 0;
}
/// A heap of `n` elements of `size` bytes goes down from place `i` to one of the two below it, and then to one of the four
/// below those. This tells the processor that those four will be read, so that it fetches them while the two are compared:
/// a long heap does not lie in the fastest memory, and each step would wait for the one before. It is a hint: nothing is
/// read, so that an address that is out of date does no harm, and nothing changes but the time.
static inline void sq_heap_soon(int64_t far, int64_t i, int64_t n, size_t size) {
    if (!far || i < 0 || n < 7 || i >= (n - 6) / 4) return;
    uintptr_t at = (uintptr_t)far + ((uintptr_t)i * 4 + 3) * size;
    __builtin_prefetch((const void *)at);
    __builtin_prefetch((const void *)(at + 4 * size - 1));
}
static inline void sqx_heap__soon(int64_t far, int64_t i, int64_t n, const SqType *t) { sq_heap_soon(far, i, n, t->size); }
// The emitters use one guard for a straight-line group on the same vector.
// All offsets are nonnegative relative to base and end includes the last width.
static inline bool sq_bytes_fit(const SqVec *v, int64_t base, int64_t end) {
    return base >= 0 && base <= sq_vec_len(v) - end;
}
/// `sq_vec_own` for bytes that somebody else holds as well.
void sq_bytes_own(SqVec **v);
static inline void sq_bytes_prepare(SqVec **v) {
    if (SQ_UNLIKELY(!sq_unique(&(*v)->h))) sq_bytes_own(v);
}
// Every target is little endian. The guarded helpers require sq_bytes_fit.
// Only the first store may have to copy, after evaluating all its arguments.
static inline uint16_t sq_bytes_u16_le(const SqVec *v, int64_t at) {
    uint16_t x;
    memcpy(&x, v->data + at, sizeof x);
    return x;
}
static inline void sq_bytes_set_u16_le(SqVec **v, int64_t at, uint16_t x, bool first) {
    if (first) sq_bytes_prepare(v);
    memcpy((*v)->data + at, &x, sizeof x);
}
static inline uint32_t sq_bytes_u32_le(const SqVec *v, int64_t at) {
    uint32_t x;
    memcpy(&x, v->data + at, sizeof x);
    return x;
}
static inline void sq_bytes_set_u32_le(SqVec **v, int64_t at, uint32_t x, bool first) {
    if (first) sq_bytes_prepare(v);
    memcpy((*v)->data + at, &x, sizeof x);
}
static inline uint64_t sq_bytes_u64_le(const SqVec *v, int64_t at) {
    uint64_t x;
    memcpy(&x, v->data + at, sizeof x);
    return x;
}
static inline void sq_bytes_set_u64_le(SqVec **v, int64_t at, uint64_t x, bool first) {
    if (first) sq_bytes_prepare(v);
    memcpy((*v)->data + at, &x, sizeof x);
}
static inline uint16_t sqx_bytes_u16_le(const SqVec *v, int64_t at, const SqSite *site) {
    if (SQ_UNLIKELY(!sq_bytes_fit(v, at, 2))) sq_trap_word(site, at, 2, sq_vec_len(v));
    return sq_bytes_u16_le(v, at);
}
static inline void sqx_bytes_set_u16_le(SqVec **v, int64_t at, uint16_t x, const SqSite *site) {
    if (SQ_UNLIKELY(!sq_bytes_fit(*v, at, 2))) sq_trap_word(site, at, 2, sq_vec_len(*v));
    sq_bytes_set_u16_le(v, at, x, true);
}
static inline uint32_t sqx_bytes_u32_le(const SqVec *v, int64_t at, const SqSite *site) {
    if (SQ_UNLIKELY(!sq_bytes_fit(v, at, 4))) sq_trap_word(site, at, 4, sq_vec_len(v));
    return sq_bytes_u32_le(v, at);
}
static inline void sqx_bytes_set_u32_le(SqVec **v, int64_t at, uint32_t x, const SqSite *site) {
    if (SQ_UNLIKELY(!sq_bytes_fit(*v, at, 4))) sq_trap_word(site, at, 4, sq_vec_len(*v));
    sq_bytes_set_u32_le(v, at, x, true);
}
static inline uint64_t sqx_bytes_u64_le(const SqVec *v, int64_t at, const SqSite *site) {
    if (SQ_UNLIKELY(!sq_bytes_fit(v, at, 8))) sq_trap_word(site, at, 8, sq_vec_len(v));
    return sq_bytes_u64_le(v, at);
}
static inline void sqx_bytes_set_u64_le(SqVec **v, int64_t at, uint64_t x, const SqSite *site) {
    if (SQ_UNLIKELY(!sq_bytes_fit(*v, at, 8))) sq_trap_word(site, at, 8, sq_vec_len(*v));
    sq_bytes_set_u64_le(v, at, x, true);
}
// How many bytes from `a[i]` and `b[j]` on are equal, `max` at most. Eight at a time: the lowest bit that differs is in the first byte that does.
static inline int64_t sqx_bytes_same(const SqVec *a, int64_t i, const SqVec *b, int64_t j, int64_t max, const SqSite *site) {
    int64_t la = sq_vec_len(a), lb = sq_vec_len(b);
    if (SQ_UNLIKELY(i < 0 || i > la)) sq_trap_slice(site, i, la, la);
    if (SQ_UNLIKELY(j < 0 || j > lb)) sq_trap_slice(site, j, lb, lb);
    if (max > la - i) max = la - i;
    if (max > lb - j) max = lb - j;
    if (max <= 0) return 0;
    const char *x = a->data + i, *y = b->data + j;
    int64_t n = 0;
    for (; max - n >= 8; n += 8) {
        uint64_t p, q;
        memcpy(&p, x + n, sizeof p);
        memcpy(&q, y + n, sizeof q);
        if (p != q) return n + (__builtin_ctzll(p ^ q) >> 3);
    }
    while (n < max && x[n] == y[n]) n++;
    return n;
}
/// An index into an array of `n`.
static inline int64_t sq_at(int64_t i, int64_t n, const SqSite *site) {
    if (SQ_UNLIKELY((uint64_t)i >= (uint64_t)n)) sq_trap_index(site, i, n);
    return i;
}
static inline void *sq_vec_at(const SqVec *v, int64_t i, uint32_t size, const SqSite *site) {
    if (SQ_UNLIKELY((uint64_t)i >= (uint64_t)sq_vec_len(v))) sq_trap_index(site, i, sq_vec_len(v));
    return (void *)(v->data + i * size);
}
static inline void *sq_vec_mut(SqVec **v, int64_t i, const SqType *t, const SqSite *site) {
    if (SQ_UNLIKELY((uint64_t)i >= (uint64_t)sq_vec_len(*v))) sq_trap_index(site, i, sq_vec_len(*v));
    sq_vec_own(v, 0, t);
    return (*v)->data + i * t->size;
}

// Loops keep the elements' address and number in variables of their own. In memory, any write could have changed them.

static inline void *sq_vec_data(const SqVec *v) { return v ? (void *)v->data : 0; }
static inline void *sq_seen_at(void *data, int64_t len, int64_t i, uint32_t size, const SqSite *site) {
    if (SQ_UNLIKELY((uint64_t)i >= (uint64_t)len)) sq_trap_index(site, i, len);
    return (char *)data + i * size;
}
/// `mine`: this loop has written before, so nobody else holds the elements.
static inline void *sq_seen_mut(SqVec **v, void **data, bool *mine, int64_t len, int64_t i, const SqType *t, const SqSite *site, uint32_t stride) {
    if (SQ_UNLIKELY((uint64_t)i >= (uint64_t)len)) sq_trap_index(site, i, len);
    if (SQ_UNLIKELY(!*mine)) {
        sq_vec_own(v, 0, t);
        *data = (*v)->data;
        *mine = true;
    }
    return (char *)*data + i * stride;
}

// `rows[at][i]` in a loop that changes neither `rows` nor `at`: `data` and `len` are those of `rows[at]`, or null and 0
// if there is none. The loop may not get to it, so that is no mistake before it does.
static inline SqVec *sq_row(void *rows, int64_t n, int64_t at) { return (uint64_t)at < (uint64_t)n ? ((SqVec **)rows)[at] : 0; }
static inline void *sq_row_at(void *data, int64_t len, int64_t i, uint32_t size, const SqSite *site, int64_t at, int64_t n, const SqSite *outer) {
    if (SQ_UNLIKELY((uint64_t)i >= (uint64_t)len)) {
        if ((uint64_t)at >= (uint64_t)n) sq_trap_index(outer, at, n);
        sq_trap_index(site, i, len);
    }
    return (char *)data + i * size;
}
static inline int64_t sq_row_len(int64_t len, int64_t at, int64_t n, const SqSite *outer) {
    if (SQ_UNLIKELY((uint64_t)at >= (uint64_t)n)) sq_trap_index(outer, at, n);
    return len;
}

// ---- HashMap: entries in the order they were added, and an index into them

typedef struct {
    SqHdr h;
    int64_t len;
    int64_t cap;
    /// `mask + 1` slots: the entry's number plus one, and above it 32 bits of its key's hash. 0 is a free one.
    uint64_t *index;
    int64_t mask;
    uint32_t value_at;
    uint32_t stride;
    const SqType *value;
    char data[] __attribute__((aligned(16)));
} SqMap;

void sq_map_free(void *m, const SqType *k);
// A slot, or -1 for an empty map. The slot itself may be empty on a miss.
__attribute__((pure)) int64_t sq_map_slot_str(const SqMap *m, const SqStr *key);
__attribute__((pure)) int64_t sq_map_slot_64(const SqMap *m, const uint64_t *key);
__attribute__((pure)) int64_t sq_map_slot_any(const SqMap *m, const void *key, const SqType *k);
static inline int64_t sq_map_lookup(const SqMap *m, const void *key, const SqType *k) {
    if (!m || m->len == 0) return -1;
    if (k->kind == SQ_STR) return sq_map_slot_str(m, key);
    if (k->kind == SQ_I64 || k->kind == SQ_U64) return sq_map_slot_64(m, key);
    return sq_map_slot_any(m, key, k);
}
static inline int64_t sq_map_entry(const SqMap *m, int64_t s) { return (int64_t)(uint32_t)m->index[s] - 1; }
static inline int64_t sq_map_find(const SqMap *m, const void *key, const SqType *k) {
    int64_t s = sq_map_lookup(m, key, k);
    return s < 0 ? -1 : sq_map_entry(m, s);
}

int64_t sq_map_get_or_zero(SqMap **mp, void *key, const SqType *k, const SqType *v, int64_t hint);
uint64_t sq_decimal_product(uint64_t m, int scale);
void sq_map_insert(SqMap **m, void *key, void *value, const SqType *k, const SqType *v);
void sq_map_replace(void *at, void *value, const SqType *v);
void *sq_map_mut_or_str(SqMap **m, const SqStr *key, void *start, const SqType *v);
void *sq_map_mut_or_64(SqMap **m, const uint64_t *key, void *start, const SqType *v);
void *sq_map_mut_or_any(SqMap **m, const void *key, void *start, const SqType *k, const SqType *v);
void sq_map_own(SqMap **m, const SqType *k, const SqType *v);

/// Where the value of `key` lies, for `m.entry(key, start)`: a missing key is added with `start` first.
static inline void *sq_map_mut_or(SqMap **m, const void *key, void *start, const SqType *k, const SqType *v) {
    if (k->kind == SQ_STR) return sq_map_mut_or_str(m, key, start, v);
    if (k->kind == SQ_I64 || k->kind == SQ_U64) return sq_map_mut_or_64(m, key, start, v);
    return sq_map_mut_or_any(m, key, start, k, v);
}

static inline int64_t sq_map_len(const SqMap *m) { return m ? m->len : 0; }
static inline void *sq_map_key(const SqMap *m, int64_t i) { return (void *)(m->data + i * m->stride); }
static inline void *sq_map_value(const SqMap *m, int64_t i) { return (void *)(m->data + i * m->stride + m->value_at); }
SQ_APART void sq_map_gone(SqMap *m, const SqType *k);
static inline void sq_map_drop(SqMap *m, const SqType *k, const SqType *v SQ_UNUSED) {
    if (m && sq_release(&m->h)) sq_map_gone(m, k);
}
static inline void *sq_map_at(const SqMap *m, const void *key, const SqType *k, const SqSite *site) {
    int64_t i = sq_map_find(m, key, k);
    if (SQ_UNLIKELY(i < 0)) sq_trap_key(site, key, k);
    return sq_map_value(m, i);
}
static inline void *sq_map_mut(SqMap **m, const void *key, const SqType *k, const SqType *v, const SqSite *site) {
    int64_t i = sq_map_find(*m, key, k);
    if (SQ_UNLIKELY(i < 0)) sq_trap_key(site, key, k);
    sq_map_own(m, k, v);
    return sq_map_value(*m, i);
}

/// `m[k] = value` for the entry `i`, which a search has just found. Takes over the value.
static inline void sq_map_set(SqMap **m, int64_t i, void *value, const SqType *k, const SqType *v) {
    if (SQ_UNLIKELY(!sq_unique(&(*m)->h))) sq_map_own(m, k, v);
    if (v->drop) sq_map_replace(sq_map_value(*m, i), value, v);
    else memcpy(sq_map_value(*m, i), value, v->size);
}

// ---- functions as values

/// What a closure holds. `drop` frees the whole block.
typedef struct {
    SqHdr h;
    void (*drop)(void *, const SqType *);
} SqEnv;

typedef struct {
    void (*fn)(void);
    SqEnv *env;
} SqFn;

SQ_APART void sq_fn_gone(SqEnv *e);
static inline void sq_fn_drop(SqFn f) {
    if (f.env && sq_release(&f.env->h)) sq_fn_gone(f.env);
}

#define SQ_HEAP_LESS(a, b) ((a) < (b))
#define SQ_HEAP_LESS_STR(a, b) (sq_str_cmp(a, b) < 0)
/// Every type that has an order: its kind, its name here, and what it is in C.
#define SQ_HEAP_KINDS(DO) \
    DO(SQ_I8, i8, int8_t, SQ_HEAP_LESS) DO(SQ_I16, i16, int16_t, SQ_HEAP_LESS) DO(SQ_I32, i32, int32_t, SQ_HEAP_LESS) DO(SQ_I64, i64, int64_t, SQ_HEAP_LESS) \
    DO(SQ_U8, u8, uint8_t, SQ_HEAP_LESS) DO(SQ_U16, u16, uint16_t, SQ_HEAP_LESS) DO(SQ_U32, u32, uint32_t, SQ_HEAP_LESS) DO(SQ_U64, u64, uint64_t, SQ_HEAP_LESS) \
    DO(SQ_F64, f64, double, SQ_HEAP_LESS) DO(SQ_STR, str, SqStr, SQ_HEAP_LESS_STR)

#define SQ_HEAP_ASKS(KIND, name, E, LESS) bool sq_heap_less_##name(SqEnv *env, E a, E b);
SQ_HEAP_KINDS(SQ_HEAP_ASKS)
#define SQ_HEAP_IS(KIND, name, E, LESS) \
    case KIND: return order.fn == (void (*)(void))sq_heap_less_##name;
/// Whether `order` is the runtime's own `<` for the type, which `heap.new` puts into a heap. Such a heap needs no
/// questions asked through a function: `squid.c` works it, as the Squid in `std/heap` would.
static inline bool sqx_heap__plain(SqFn order, const SqType *t) {
    switch (t->kind) { SQ_HEAP_KINDS(SQ_HEAP_IS) }
    return false;
}

// ---- for `squidc debug` (debug.c)

/// One for each statement: whether to stop there.
typedef _Atomic uint8_t SqFlag;
typedef struct SqFrame SqFrame;
/// A call of one of the program's own functions.
struct SqFrame {
    SqFrame *up;
    SqFrame **top;
    void **vars;
    uint64_t id;
    int64_t first;
    int64_t count;
    int64_t at;
};

// ---- C objects shared by count: locks, sockets, databases

typedef struct SqHandle {
    SqHdr h;
    /// Frees what is inside, then the block itself.
    void (*drop)(struct SqHandle *);
} SqHandle;

void sq_handle_free(void *p, const SqType *t);
SQ_APART void sq_handle_gone(SqHandle *p);
static inline void sq_handle_drop(SqHandle *p) {
    if (p && sq_release(&p->h)) sq_handle_gone(p);
}
void *sq_handle_new(size_t size, void (*drop)(SqHandle *));

/// A lock for many threads that hold it for microseconds. See squid.c.
#ifdef __wasi__
typedef struct { bool held; } SqLock;
#else
typedef struct SqWaiter SqWaiter;
typedef struct {
    _Atomic bool held;
    /// Threads that try again and again, and threads that sleep.
    _Atomic int awake, asleep;
    _Atomic(const void *) holder;
    pthread_mutex_t door;
    SqWaiter *first, **last;
    double given;
} SqLock;
#endif
void sq_lock_init(SqLock *l);
void sq_lock_end(SqLock *l);
/// False when this thread holds it already.
bool sq_lock(SqLock *l);
void sq_unlock(SqLock *l);

/// The start of a `Mutex`; the value it guards follows.
typedef struct {
    SqHandle h;
#ifdef SQ_RUNNER
    // The native reader gives the lock 112 bytes regardless of libc.
    union { SqLock lock; unsigned char storage[112]; };
#else
    SqLock lock;
#endif
    const SqType *type;
    char value[] __attribute__((aligned(16)));
} SqMutex;

// ---- loops over `text.words()` and the like: one piece after the other

/// `at` is where to go on, 0 at first. The pieces are borrowed: they hold no count of their own.
bool sq_next_word(SqStr s, int64_t *at, SqStr *out);
bool sq_next_line(SqStr s, int64_t *at, SqStr *out);
bool sq_next_char(SqStr s, int64_t *at, SqStr *out);
bool sq_next_part(SqStr s, SqStr separator, int64_t *at, SqStr *out);

// ---- arithmetic: checked, with the trap out of the way
// `<<` on a signed number is a product, and has to fit; on an unsigned one it moves bits, some of them out.

// A checked product of nonnegative operands is nonnegative. LLVM loses
// this fact at the overflow intrinsic, affecting division and later sums.
#ifdef __clang__
#define SQ_PRODUCT_SIGN(a, b, r) __builtin_assume((a) < 0 || (b) < 0 || (r) >= 0)
#else
#define SQ_PRODUCT_SIGN(a, b, r) ((void)0)
#endif
#define SQ_ARITH(T, name)                                                                                                     \
    static inline T sq_add_##name(T a, T b, const SqSite *s) { T r; if (SQ_UNLIKELY(__builtin_add_overflow(a, b, &r))) sq_trap(s, "integer overflow"); return r; } \
    static inline T sq_sub_##name(T a, T b, const SqSite *s) { T r; if (SQ_UNLIKELY(__builtin_sub_overflow(a, b, &r))) sq_trap(s, "integer overflow"); return r; } \
    static inline T sq_mul_##name(T a, T b, const SqSite *s) { T r; if (SQ_UNLIKELY(__builtin_mul_overflow(a, b, &r))) sq_trap(s, "integer overflow"); SQ_PRODUCT_SIGN(a, b, r); return r; } \
    static inline T sq_shr_##name(T a, uint64_t b, const SqSite *s) { if (SQ_UNLIKELY(b >= sizeof(T) * 8)) sq_trap(s, "shift out of range"); return (T)(a >> b); }
#define SQ_DIV_S(T, name, min)                                                                                                \
    static inline T sq_div_##name(T a, T b, const SqSite *s) { if (SQ_UNLIKELY(b == 0)) sq_trap(s, "division by zero"); if (SQ_UNLIKELY(b == -1 && a == min)) sq_trap(s, "integer overflow"); return (T)(a / b); } \
    static inline T sq_rem_##name(T a, T b, const SqSite *s) { if (SQ_UNLIKELY(b == 0)) sq_trap(s, "division by zero"); if (b == -1) return 0; return (T)(a % b); } \
    static inline T sq_neg_##name(T a, const SqSite *s) { if (SQ_UNLIKELY(a == min)) sq_trap(s, "integer overflow"); return (T)-a; } \
    static inline T sq_shl_##name(T a, uint64_t b, const SqSite *s) { if (SQ_UNLIKELY(b >= sizeof(T) * 8)) sq_trap(s, "shift out of range"); T r = (T)((uint64_t)a << b); if (SQ_UNLIKELY((T)(r >> b) != a)) sq_trap(s, "integer overflow"); return r; }
#define SQ_DIV_U(T, name)                                                                                                     \
    static inline T sq_div_##name(T a, T b, const SqSite *s) { if (SQ_UNLIKELY(b == 0)) sq_trap(s, "division by zero"); return (T)(a / b); } \
    static inline T sq_rem_##name(T a, T b, const SqSite *s) { if (SQ_UNLIKELY(b == 0)) sq_trap(s, "division by zero"); return (T)(a % b); } \
    static inline T sq_shl_##name(T a, uint64_t b, const SqSite *s) { if (SQ_UNLIKELY(b >= sizeof(T) * 8)) sq_trap(s, "shift out of range"); return (T)((uint64_t)a << b); }
SQ_ARITH(int8_t, i8) SQ_ARITH(int16_t, i16) SQ_ARITH(int32_t, i32) SQ_ARITH(int64_t, i64)
SQ_ARITH(uint8_t, u8) SQ_ARITH(uint16_t, u16) SQ_ARITH(uint32_t, u32) SQ_ARITH(uint64_t, u64)
SQ_DIV_S(int8_t, i8, INT8_MIN) SQ_DIV_S(int16_t, i16, INT16_MIN) SQ_DIV_S(int32_t, i32, INT32_MIN) SQ_DIV_S(int64_t, i64, INT64_MIN)
SQ_DIV_U(uint8_t, u8) SQ_DIV_U(uint16_t, u16) SQ_DIV_U(uint32_t, u32) SQ_DIV_U(uint64_t, u64)

/// Any integer to any other. `__builtin_add_overflow` checks the target's range whatever the types.
#define SQ_CONVERT(T, name)                                                                                                   \
    static inline T sq_to_##name##_s(int64_t x, const SqSite *s) { T r; if (SQ_UNLIKELY(__builtin_add_overflow(x, 0, &r))) sq_trap_convert(s, #name); return r; } \
    static inline T sq_to_##name##_u(uint64_t x, const SqSite *s) { T r; if (SQ_UNLIKELY(__builtin_add_overflow(x, 0u, &r))) sq_trap_convert(s, #name); return r; }
SQ_CONVERT(int8_t, i8) SQ_CONVERT(int16_t, i16) SQ_CONVERT(int32_t, i32) SQ_CONVERT(int64_t, i64)
SQ_CONVERT(uint8_t, u8) SQ_CONVERT(uint16_t, u16) SQ_CONVERT(uint32_t, u32) SQ_CONVERT(uint64_t, u64)
/// Towards zero. NaN and numbers out of range trap.
#define SQ_FROM_F64(T, name, lo, hi)                                                                                          \
    static inline T sq_to_##name##_f(double x, const SqSite *s) { if (SQ_UNLIKELY(!(x > lo && x < hi))) sq_trap_convert(s, #name); return (T)x; }
SQ_FROM_F64(int8_t, i8, -129.0, 128.0) SQ_FROM_F64(int16_t, i16, -32769.0, 32768.0) SQ_FROM_F64(int32_t, i32, -2147483649.0, 2147483648.0)
SQ_FROM_F64(int64_t, i64, -9223372036854777856.0, 9223372036854775808.0)
SQ_FROM_F64(uint8_t, u8, -1.0, 256.0) SQ_FROM_F64(uint16_t, u16, -1.0, 65536.0) SQ_FROM_F64(uint32_t, u32, -1.0, 4294967296.0) SQ_FROM_F64(uint64_t, u64, -1.0, 18446744073709551616.0)

// ---- the program

// The enclosing group outlives the callback and every thread it starts.
#ifndef __wasi__
typedef struct SqGroup {
    SqHandle h;
    struct SqGroup *parent;
    struct SqTask *first;
    int64_t tasks, look_at; // How many there are, and with how many to look for those that have ended.
    pthread_mutex_t lock;
    _Atomic bool stop;
    double until;
} SqGroup;
extern _Thread_local SqGroup *sq_group;
bool sq_stopping(void);
enum { SQ_SLICE_MS = 10 };
static inline int sq_slice(int ms) {
    return sq_group && (ms < 0 || ms > SQ_SLICE_MS) ? SQ_SLICE_MS : ms;
}
#endif

/// `held` is set while something that was printed may lie in the buffer of standard output. Whoever is about to
/// wait, for a clock, a reader, a lock or another thread, sends it first: `sq_settle`, with no lock of its own held
/// that others need, as the one who reads standard output may be slow.
/// The rest is for `squid.c`: how many lines may still go out alone, when that was last added to (in hundredths of a
/// second), and how many lines pass before the clock is asked again. Those change with stdout's lock only; they are
/// atomic because a tool that looks for races does not know that lock everywhere. All of it lies on a line of the
/// cache by itself: every `print` of every thread reads `held`.
typedef struct { _Atomic uint32_t held, left, look; _Atomic int64_t since; } __attribute__((aligned(64))) SqOut;
extern SqOut sq_out;
void sq_out_send(void);
static inline void sq_settle(void) {
    if (SQ_UNLIKELY(atomic_load_explicit(&sq_out.held, memory_order_relaxed))) sq_out_send();
}
/// For a lock that its holder keeps while it waits for the outside: that of a connection or a file while another
/// thread reads it. Waiting for such a lock is waiting for the outside too.
static inline void sq_lock_settled(pthread_mutex_t *m) {
    if (SQ_UNLIKELY(pthread_mutex_trylock(m) != 0)) {
        sq_settle();
        pthread_mutex_lock(m);
    }
}

extern int sq_argc;
extern char **sq_argv;
void sq_start(int argc, char **argv);
void sq_confine(void);
const char *sq_narrow_files(const char *limits);
const char *sq_narrow_net(const char *limits);
/// Opens a connection, or listens. In a program whose network is limited, `sq_gated`, another process does it.
/// `ms` is for each address, or there with `all` for everything, the lookup of the name included.
int sq_dial(const char *host, int *port, int ms, bool all, bool server, int *out);
bool sq_gated(void);
/// Grows when the program gives up addresses. A connection from before is not used for something new.
extern _Atomic int sq_net_turn;
enum { SQ_LIMITED = 1 << 20, SQ_LIMITS_ROOM = 8192 };
/// The bits of `sq_may`.
enum { SQ_MAY_FILES = 1, SQ_MAY_NET = 2, SQ_MAY_PROGRAMS = 4, SQ_MAY_LOCAL = 8, SQ_MAY_SIGNAL = 16, SQ_HAS_C = 32,
    // `[limits]` in squid.toml says something about files, about the network; and `std/limits` can do that later.
    SQ_LIMIT_FILES = 64, SQ_LIMIT_NET = 128, SQ_NARROW_FILES = 256, SQ_NARROW_NET = 512,
    // And that the graphics card may be used, which is refused otherwise.
    SQ_MAY_GRAPHICS = 1024 };
int sq_finish(int code);
typedef struct {
    const char *name;
    const char *at;
    void (*run)(void);
    const char *source;
} SqTest;
/// The `?` that ended the test.
extern const SqSite *sq_failed_at;
void sq_test_fail(SqStr msg);
int sq_run_tests(const SqTest *tests, int n);

#endif
