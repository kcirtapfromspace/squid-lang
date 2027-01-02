// Shared by the Zig driver and std/native. Input is the backend's line-oriented
// layout, never arbitrary C. Only column-zero declarations are significant.
#ifdef SQ_HOST
#define _GNU_SOURCE
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
#include <signal.h>
#include <unistd.h>
#endif
#include <stddef.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <stdarg.h>
#include <fcntl.h>
#include <limits.h>
#include <dirent.h>
#include <time.h>
#include <sys/time.h>
#ifdef __linux__
#include <sys/mman.h>
#endif

typedef struct NbMem {
    struct NbMem *next;
    max_align_t align;
} NbMem;
typedef struct {
    NbMem *mem;
} NbBuild;
typedef struct {
    char *s;
    size_t n, cap;
} NbText;

static void *nb_alloc(NbBuild *b, size_t n) {
    NbMem *m = calloc(1, sizeof *m + n);
    if (!m) abort();
    m->next = b->mem;
    b->mem = m;
    return m + 1;
}

static char *nb_fmt(NbBuild *b, const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(NULL, 0, fmt, ap);
    va_end(ap);
    char *s = nb_alloc(b, n + 1);
    va_start(ap, fmt);
    vsnprintf(s, n + 1, fmt, ap);
    va_end(ap);
    return s;
}

static void nb_add(NbBuild *b, NbText *t, const char *s, size_t n) {
    if (t->n + n >= t->cap) {
        t->cap = 2 * (t->n + n + 256);
        char *p = nb_alloc(b, t->cap);
        if (t->n) memcpy(p, t->s, t->n);
        t->s = p;
    }
    memcpy(t->s + t->n, s, n);
    t->n += n;
    t->s[t->n] = 0;
}
#define NB_PUT(t, s) nb_add(b, t, s, strlen(s))
#define NB_IS(p, s) (!strncmp(p, s, sizeof(s) - 1))

// Not `strchr`: in a compiler that Zig built with musl, that one goes to the end of the text first, for every line of 8 MB.
static const char *nb_next(const char *p) {
    while (*p && *p != '\n') p++;
    return *p ? p + 1 : p;
}

// Export the runtime entry points, leaving private helpers and state local.
// Inline primitives have the same definitions on both sides of the boundary.
static bool nb_export(const char *name, size_t n) {
    static const char *const names[] = {
        "sq_vec_eq",  "sq_vec_hash",  "sq_map_eq",  "sq_leaks_from_here", "sq_draw",         "sq_input",
        "sq_record",  "sq_bytes_new", "sq_utf8_ok", "sq_str_lossy",       "sq_parse_u",      "sq_parse_i",
        "sq_parse_f", "sq_seconds",   "sq_flush",   "sq_guard_stack",     "sq_unguard_stack"};
    if (NB_IS(name, "sqx_")) return true;
    for (size_t i = 0; i < sizeof names / sizeof *names; i++)
        if (strlen(names[i]) == n && !memcmp(name, names[i], n)) return true;
    return false;
}

static const char *nb_name(const char *p, const char *end) {
    while (end > p && end[-1] != ' ' && end[-1] != '*') end--;
    return end;
}

static void nb_runtime(NbBuild *b, NbText *out, NbText *api, const char *p, const char *stop) {
    for (const char *e; p < stop; p = e) {
        e = nb_next(p);
        const char *paren = memchr(p, '(', e - p);
        if (NB_IS(p, "void *sq_alloc(") || NB_IS(p, "SqStr sq_str_new(") || NB_IS(p, "char *sq_str_grow(") ||
            NB_IS(p, "SqStr sq_str_concat_all(") || NB_IS(p, "SqStr sq_str_room(") || NB_IS(p, "void sq_str_append(") ||
            NB_IS(p, "SqStr sq_str_concat(") || NB_IS(p, "int sq_str_cmp(")) {
            while (e < stop && *e != '}') e = nb_next(e);
            if (e < stop) e = nb_next(e);
            NB_PUT(api, "extern inline __attribute__((gnu_inline)) ");
            nb_add(b, api, p, e - p);
        } else if (NB_IS(p, "static inline ") && paren) {
            const char *name = nb_name(p, paren);
            if (NB_IS(name, "sqx_") || NB_IS(name, "sq_boundary(") || NB_IS(name, "sq_mix(") ||
                NB_IS(name, "sq_hash_u64(") || NB_IS(name, "sq_field(") || NB_IS(name, "sq_errno_text(")) {
                if (!memchr(p, '}', e - p)) {
                    while (e < stop && *e != '}') e = nb_next(e);
                    if (e < stop) e = nb_next(e);
                }
                nb_add(b, api, p, e - p);
            }
        } else if (NB_IS(p, "#define SQ_F1(") || NB_IS(p, "SQ_F1(") || NB_IS(p, "#define SQ_STRINGIZE") ||
                   NB_IS(p, "#define SQ_SYMBOL(")) {
            nb_add(b, api, p, e - p);
        } else if (NB_IS(p, "static const SqType sq_t_") || NB_IS(p, "    static const SqType sq_t_##") ||
                   NB_IS(p, "static _Thread_local double sq_waited;") || NB_IS(p, "static bool sq_rejected;")) {
            if (*p == ' ') {
                NB_PUT(out, "    ");
                p += 4;
            }
            p += 7;
        } else if (NB_IS(p, "static ") && paren) {
            const char *name = nb_name(p, paren);
            if (nb_export(name, paren - name)) {
                const char *end = memchr(paren, ')', stop - paren);
                if (end) {
                    p += 7;
                    nb_add(b, api, p, end + 1 - p);
                    NB_PUT(api, ";\n");
                }
            }
        }
        nb_add(b, out, p, e - p);
    }
}

typedef struct {
    const char *start, *end, *name;
    size_t len;
    int lines;
    bool small, separate;
    int next;
} NbFn;

enum { NB_MAX = 12 };
typedef struct {
    NbText runtime, modules, head, part[NB_MAX + 1];
    int count;
} NbPlan;

// Generated identifiers occur literally. A name can denote several records
// (forward declaration, prototype, definition). Always follow all of them.
typedef struct {
    const char *start, *end, *name;
    size_t len;
    int next;
    unsigned parts;
} NbDecl;

static bool nb_ident(unsigned char c) {
    return (unsigned)(c - 'a') < 26 || (unsigned)(c - 'A') < 26 || (unsigned)(c - '0') < 10 || c == '_';
}

static unsigned nb_bucket(const char *p, size_t len, unsigned n) {
    unsigned h = 0;
    while (len--) h = h * 31 + (unsigned char)*p++;
    return h % n;
}

// Only the backend's generated declarations, after the common runtime API.
// Unindexed lines are roots in every part. Preserve original emission order.
static bool nb_select(NbBuild *b, NbPlan *plan, const char *decls, const char *tail) {
    int cap = 1;
    for (const char *p = decls; *p; p = nb_next(p)) cap++;
    NbDecl *d = nb_alloc(b, cap * sizeof *d);
    int *bucket = nb_alloc(b, cap * sizeof(int)), *queue = nb_alloc(b, cap * sizeof(int));
    int n = 0;
    for (const char *p = decls, *e; *p; p = e) {
        e = nb_next(p);
        const char *name = NULL;
        if (NB_IS(p, "typedef struct {")) {
            while (*e && *e != '}') e = nb_next(e);
            if (!NB_IS(e, "} T")) return false;
            name = e + 2;
            e = nb_next(e);
        } else if (NB_IS(p, "struct ")) {
            name = p + 7;
        } else if (NB_IS(p, "static const ")) {
            name = memchr(p + 13, ' ', e - (p + 13));
            if (name) name++;
        } else if (NB_IS(p, "SQ_DEF ") || NB_IS(p, "static inline ")) {
            const char *paren = memchr(p, '(', e - p);
            if (!paren) return false;
            name = nb_name(p, paren);
            if (e[-2] == '{') {
                while (*e && *e != '}') e = nb_next(e);
                if (!*e) return false;
                e = nb_next(e);
            }
        }
        NbDecl *item = &d[++n];
        item->start = p;
        item->end = e;
        if (!name || !nb_ident(*name)) continue;
        item->name = name;
        while (nb_ident(name[item->len])) item->len++;
        unsigned k = nb_bucket(name, item->len, cap);
        item->next = bucket[k];
        bucket[k] = n;
    }
    // Trace names are strings, not references. Include main and the test
    // table in part zero. A record enters the worklist once even in cycles.
    const char *trace = strstr(tail, "\nconst SqTraceName sq_trace_names[] = {");
    for (int j = 0; j < plan->count; j++) {
        NbText *t = &plan->part[j];
        unsigned bit = 1u << j;
        int count = 0;
        for (int i = 1; i <= n; i++) {
            if (d[i].name) continue;
            d[i].parts |= bit;
            queue[count++] = i;
        }
        if (!j) nb_add(b, t, tail, trace ? (size_t)(trace - tail) : strlen(tail));
        d[0] = (NbDecl){.start = t->s, .end = t->s ? t->s + t->n : NULL};
        queue[count++] = 0;
        while (count) {
            NbDecl *item = &d[queue[--count]];
            const char *p = item->start;
            while (p != item->end) {
                if (!nb_ident(*p)) {
                    p++;
                    continue;
                }
                const char *start = p++;
                while (p != item->end && nb_ident(*p)) p++;
                size_t len = p - start;
                unsigned k = nb_bucket(start, len, cap);
                for (int i = bucket[k]; i; i = d[i].next) {
                    if ((d[i].parts & bit) || len != d[i].len || memcmp(start, d[i].name, len)) continue;
                    d[i].parts |= bit;
                    queue[count++] = i;
                }
            }
        }
        NbText out = {0};
        for (int i = 1; i <= n; i++)
            if (d[i].parts & bit) nb_add(b, &out, d[i].start, d[i].end - d[i].start);
        if (t->n) nb_add(b, &out, t->s, t->n);
        if (!j && trace) NB_PUT(&out, trace);
        *t = out;
    }
    return true;
}

// How many parts there are depends on the program alone: the same source gives the same program on every machine.
static bool nb_split(NbBuild *b, NbPlan *plan, const char *code, bool release) {
    const char *rt = strstr(code, "\n// native trace");
    const char *mods = strstr(code, "\n// native modules\n");
    const char *types = strstr(code, "\n// types\n");
    const char *body = strstr(code, "\n// bodies\n");
    if (!rt || !mods || !types || !body || !(rt < mods && mods < types && types < body)) return false;
    NbText api = {0}, *head = &plan->head, *first = &plan->part[0];
    nb_add(b, &plan->runtime, code, rt + 1 - code);
    NB_PUT(&api, "#define SQ_PART 1\n");
    nb_add(b, &api, code, rt + 1 - code);
    NB_PUT(&api, "typedef uint8_t SqUnit; typedef struct { const char *symbol, *name; } SqTraceName;\n"
                 "extern const SqType "
                 "sq_t_bool,sq_t_i8,sq_t_i16,sq_t_i32,sq_t_i64,sq_t_u8,sq_t_u16,sq_t_u32,sq_t_u64,sq_t_f64,sq_t_unit,sq_t_"
                 "str,sq_t_ptr,sq_t_fn,sq_t_handle;\n"
                 "extern bool sq_rejected;\nextern _Thread_local double sq_waited;\n");
    nb_runtime(b, &plan->runtime, &api, rt + 1, mods + 1);
    if (types > mods + strlen("\n// native modules\n")) {
        nb_add(b, &plan->modules, api.s, api.n);
        nb_runtime(b, &plan->modules, &api, mods + 1, types + 1);
    }

    // Collect bodies before rewriting prototypes. The backend emits each
    // signature on one line, then indented statements and a closing brace.
    const char *start = nb_next(body + 1);
    int n = 0, lines = 0;
    int total = 0;
    for (const char *p = start; *p; p = nb_next(p)) {
        total++;
        if (NB_IS(p, "static ") || NB_IS(p, "SQ_DEF ")) n++;
    }
    // At ten or more parts, many hot helpers are far from their callers.
    // Keep them visible in large release builds without growing every dev build.
    int inline_limit = release && total >= 45000 ? 100 : 24;
    NbFn *fn = nb_alloc(b, (n + 1) * sizeof *fn);
    n = 0;
    const char *p = start;
    while (*p && !NB_IS(p, "int main(") && !NB_IS(p, "static const SqTest ") && !NB_IS(p, "const SqTraceName ")) {
        if (!NB_IS(p, "static ") && !NB_IS(p, "SQ_DEF ")) {
            p = nb_next(p);
            continue;
        }
        const char *end = nb_next(p), *paren = memchr(p, '(', end - p);
        if (!paren) return false;
        NbFn *f = &fn[n++];
        f->start = p;
        f->name = nb_name(p, paren);
        f->len = paren - f->name;
        f->lines = 1;
        if (end - p < 2 || end[-2] != '}') {
            while (*end && *end != '}') {
                end = nb_next(end);
                f->lines++;
            }
            if (!*end) return false;
            end = nb_next(end);
            f->lines++;
        }
        while (NB_IS(end, "#line ") || *end == '\n') end = nb_next(end);
        f->end = end;
        // What frees, compares or hashes a value with many fields is called from everywhere, and a call costs little next to what it does.
        bool of_type = NB_IS(f->name, "drop_T") || NB_IS(f->name, "retain_T") || NB_IS(f->name, "eq_T") || NB_IS(f->name, "hash_T");
        f->small = f->lines <= (of_type ? 6 : inline_limit) && !NB_IS(p + 7, "SQ_ENTRY ") && !NB_IS(f->name, "init_");
        if (!f->small) lines += f->lines;
        p = end;
    }
    plan->count = 1 + lines / 4500;
    if (plan->count > NB_MAX) plan->count = NB_MAX;
    if (release && lines < 4500) {
        // Whole-program propagation matters in tight loops over small vectors.
        plan->runtime = (NbText){0};
        plan->modules = (NbText){0};
        NB_PUT(first, code);
        return true;
    }
    if (plan->count > 1) NB_PUT(head, "#define SQ_MULTI 1\n");
    nb_add(b, head, api.s, api.n);
    if (plan->count == 1) {
        NB_PUT(first, types);
        return true;
    }
    // Terminating helpers (error reporting, exits) need no hot return
    // path. Give them one definition without shifting the normal boundaries.
    int separate = plan->count;
    int *bucket = nb_alloc(b, (n + 1) * sizeof(int));
    for (int i = 0; i < n; i++) {
        NbFn *f = &fn[i];
        if (!f->small) continue;
        if (release && (NB_IS(f->start + 7, "SQ_MINE _Noreturn ") || NB_IS(f->start + 7, "_Noreturn "))) {
            f->separate = true;
            plan->count = separate + 1;
            continue;
        }
        unsigned k = nb_bucket(f->name, f->len, n + 1);
        f->next = bucket[k];
        bucket[k] = i + 1;
    }
    NbText generated = {0};
    if (release) head = &generated;
    // Shared mutable constants live in part zero. Type descriptions and
    // literal sites are immutable and can stay local to each translation unit.
    for (const char *q = types + 1, *e; q < body; q = e) {
        e = nb_next(q);
        if (NB_IS(q, "static ") && !NB_IS(q, "static const ") && !NB_IS(q, "static inline ")) {
            const char *paren = memchr(q, '(', e - q);
            if (!paren) {
                NB_PUT(head, "extern ");
                nb_add(b, first, q + 7, e - q - 7);
            } else {
                const char *name = nb_name(q, paren);
                bool small = false;
                unsigned k = nb_bucket(name, paren - name, n + 1);
                for (int a = bucket[k]; a; a = fn[a - 1].next)
                    if (fn[a - 1].len == (size_t)(paren - name) && !memcmp(fn[a - 1].name, name, paren - name)) {
                        small = true;
                        break;
                    }
                const char *prefix = small ? "static inline " : "SQ_DEF ";
                NB_PUT(head, prefix);
            }
            q += 7;
        }
        nb_add(b, head, q, e - q);
    }
    int part = 0, used = 0;
    for (int i = 0; i < n; i++) {
        NbFn f = fn[i];
        if (!f.small && part + 1 < separate && used >= (part + 1) * lines / separate) part++;
        NbText *t = f.separate ? &plan->part[separate] : f.small ? head : &plan->part[part];
        const char *prefix = t == head ? "static inline " : "SQ_DEF ";
        NB_PUT(t, prefix);
        nb_add(b, t, f.start + 7, f.end - f.start - 7);
        if (!f.small) used += f.lines;
    }
    if (release) return nb_select(b, plan, generated.s, p);
    NB_PUT(first, p);
    return true;
}

#include <spawn.h>
#ifdef __APPLE__
#include <crt_externs.h>
#define NB_ENV (*_NSGetEnviron())
#else
extern char **environ;
#define NB_ENV environ
#endif

typedef struct {
    char *dir, *output, *source, *stamp, *tmp, *err, *locked;
    NbText *header, *body;
    int lock;
    int tries;
    pid_t pid;
    bool done;
} NbJob;

static uint64_t nb_hash(uint64_t h, const char *s) {
    do {
        h = (h ^ (unsigned char)*s) * 1099511628211ULL;
    } while (*s++);
    return h;
}

static bool nb_valid(NbJob *j) {
    struct stat st;
    if (stat(j->output, &st) || !st.st_size) return false;
    FILE *f = fopen(j->stamp, "rb");
    if (!f) return false;
    off_t size;
    bool ok = fread(&size, sizeof size, 1, f) == 1 && size == st.st_size;
    fclose(f);
    return ok;
}

/// Whether a file that is open still has a name: `nb_sweep` removes a lock while it holds it.
static bool nb_named(int fd) {
    struct stat st;
    return !fstat(fd, &st) && st.st_nlink;
}

/// The same for what is going to be used. The lock is shared with others that use it, and held until all of the build is done, so that `nb_sweep` leaves it.
static bool nb_take(NbJob *j) {
    int fd = open(j->locked, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return false;
    if (flock(fd, LOCK_SH | LOCK_NB) || !nb_named(fd) || !nb_valid(j)) {
        close(fd);
        return false;
    }
    utimes(j->stamp, NULL);
    j->lock = fd;
    return true;
}

static NbJob nb_job(NbBuild *b, const char *root, uint64_t key, NbText *head, NbText *body) {
    NbJob j = {.header = head, .body = body, .lock = -1};
    j.dir = nb_fmt(b, "%s/%016llx", root, (unsigned long long)key);
    j.output = nb_fmt(b, "%s/%s", j.dir, body ? "part.o" : "program");
    j.source = nb_fmt(b, "%s/part.c", j.dir);
    j.stamp = nb_fmt(b, "%s/size", j.dir);
    j.tmp = nb_fmt(b, "%s.new", j.output);
    j.err = nb_fmt(b, "%s/errors", j.dir);
    j.locked = nb_fmt(b, "%s/lock", j.dir);
    return j;
}

static volatile sig_atomic_t nb_stop;
static void nb_signal(int sig) { nb_stop = sig; }

static char *nb_run(NbBuild *b, NbJob *jobs, int n, int limit, char **flags, int nf, char **libs, int nl, NbJob *objects,
                    int no) {
    int active = 0, done = 0;
    char **args = nb_alloc(b, (nf + nl + no + 8) * sizeof(char *));
    memcpy(args, flags, nf * sizeof(char *));
    while (done < n && !nb_stop) {
        for (int i = 0; i < n && active < limit && !nb_stop; i++) {
            NbJob *j = jobs + i;
            if (j->done || j->pid) continue;
            if (nb_take(j)) {
                j->done = true;
                done++;
                continue;
            }
            if (mkdir(j->dir, 0755) && errno != EEXIST) return NULL;
            j->lock = open(j->locked, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0600);
            // Cleared away since `mkdir`. That does not happen many times in a row.
            if (j->lock < 0 && errno == ENOENT && j->tries++ < 100) continue;
            if (j->lock < 0) return NULL;
            if (flock(j->lock, LOCK_EX | LOCK_NB)) {
                int e = errno;
                close(j->lock);
                j->lock = -1;
                if (e != EWOULDBLOCK) return NULL;
                continue;
            }
            if (!nb_named(j->lock)) {  // The same, since `open`.
                close(j->lock);
                j->lock = -1;
                if (j->tries++ < 100) continue;
                errno = ENOENT;
                return NULL;
            }
            if (nb_valid(j)) {
                // Shared from here on. Should it be cleared away in between, it is built again.
                close(j->lock);
                j->lock = -1;
                continue;
            }
            unlink(j->stamp);
            unlink(j->tmp);
            int k = nf;
            args[k++] = "-o";
            args[k++] = j->tmp;
            if (j->body) {
                FILE *f = fopen(j->source, "wb");
                if (!f) return NULL;
                if (j->header && j->header->s) fputs(j->header->s, f);
                if (j->body->s) fputs(j->body->s, f);
                int failed = ferror(f);
                if (fclose(f) || failed) return NULL;
                args[k++] = "-fvisibility=hidden";
                args[k++] = "-c";
                args[k++] = j->source;
            } else {
                for (int a = 0; a < no; a++) args[k++] = objects[a].output;
                for (int a = 0; a < nl; a++) args[k++] = libs[a];
            }
            args[k] = NULL;
            posix_spawnattr_t attr;
            posix_spawn_file_actions_t io;
            posix_spawnattr_init(&attr);
            posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETPGROUP);
            posix_spawnattr_setpgroup(&attr, 0);
            posix_spawn_file_actions_init(&io);
            posix_spawn_file_actions_addopen(&io, 2, j->err, O_WRONLY | O_CREAT | O_TRUNC, 0600);
            int err = posix_spawnp(&j->pid, args[0], &io, &attr, args, NB_ENV);
            posix_spawn_file_actions_destroy(&io);
            posix_spawnattr_destroy(&attr);
            if (err) {
                j->pid = 0;
                return nb_fmt(b, "!cannot run the C compiler `%s`: %s; set SQUID_CC to another one", args[0],
                              err == ENOENT   ? "FileNotFound"
                              : err == EACCES ? "AccessDenied"
                                              : strerror(err));
            }
            active++;
        }
        bool progress = false;
        for (int i = 0; i < n; i++) {
            NbJob *j = jobs + i;
            if (!j->pid) continue;
            int status;
            pid_t pid = waitpid(j->pid, &status, WNOHANG);
            if (!pid || (pid < 0 && errno == EINTR)) continue;
            if (pid < 0) return NULL;
            j->pid = 0;
            active--;
            progress = true;
            if (!WIFEXITED(status) || WEXITSTATUS(status)) {
                NbText error = {0};
                NB_PUT(&error, "?");
                FILE *f = fopen(j->err, "rb");
                if (f) {
                    char buf[4096];
                    size_t len;
                    while ((len = fread(buf, 1, sizeof buf, f))) nb_add(b, &error, buf, len);
                    fclose(f);
                }
                unlink(j->tmp);
                return error.s;
            }
            struct stat st;
            if (stat(j->tmp, &st) || !st.st_size || rename(j->tmp, j->output)) return NULL;
            FILE *f = fopen(j->stamp, "wb");
            if (!f) return NULL;
            bool ok = fwrite(&st.st_size, sizeof st.st_size, 1, f) == 1;
            if (fclose(f) || !ok) return NULL;
            // Only what did not compile is looked at again.
            unlink(j->source);
            unlink(j->err);
            // Others may use it from now on. It is new, so nobody clears it away while the lock changes.
            flock(j->lock, LOCK_SH);
            j->done = true;
            done++;
        }
        if (!progress && done < n) usleep(2000);
    }
    return nb_stop ? NULL : "";
}

/// The common header, if it is there as it should be. It is held until the parts have compiled, as `nb_take` does it. -1 if it has to be written.
static int nb_head(const char *file, size_t size) {
    int fd = open(file, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return -1;
    struct stat st;
    // Who clears it away has it for a moment only.
    if (flock(fd, LOCK_SH) || fstat(fd, &st) || !st.st_nlink || (size_t)st.st_size != size) {
        close(fd);
        return -1;
    }
    utimes(file, NULL);
    return fd;
}

/// How many GB may stay, unless SQUID_CACHE_GB says so.
#define NB_ROOM 10
/// What was used in these last seconds stays in any case: a program that was just built is about to be copied or started.
#define NB_RECENT 3600
/// So many seconds lie between two looks at all of it.
#define NB_PAUSE 600

typedef struct {
    time_t used;
    off_t size;
    bool head;
    char name[32];
} NbKept;

/// 16 digits are an entry, and with `.h` behind them a header; one that was not finished has six more letters. Nothing else in there is ours.
static bool nb_ours(const char *name, bool *head) {
    size_t n = strspn(name, "0123456789abcdef");
    const char *rest = name + n;
    *head = *rest != 0;
    return n == 16 && (!*head || !strcmp(rest, ".h") || (NB_IS(rest, ".h.") && strlen(rest) == 9 && !strchr(rest + 3, '.')));
}

/// What a build writes into an entry, beside its `lock`. The C compiler puts letters of its own between `part.o` and `.new`.
static bool nb_written(const char *name) {
    return NB_IS(name, "part.") || !strcmp(name, "program") || NB_IS(name, "program.") || NB_IS(name, "program-") || !strcmp(name, "size") || !strcmp(name, "errors");
}

static int nb_older(const void *a, const void *b) {
    time_t x = ((const NbKept *)a)->used, y = ((const NbKept *)b)->used;
    return (x > y) - (x < y);
}

/// When an entry was used and how much is in it, or false if it is none.
static bool nb_look(const char *root, NbKept *k) {
    char path[PATH_MAX];
    int end = snprintf(path, sizeof path, "%s/%s", root, k->name);
    struct stat st;
    if (end < 0 || end >= (int)sizeof path || lstat(path, &st)) return false;
    k->used = st.st_mtime;
    k->size = st.st_size;
    if (k->head) return S_ISREG(st.st_mode);
    if (!S_ISDIR(st.st_mode)) return false;
    DIR *d = opendir(path);
    if (!d) return false;
    bool locked = false;
    for (struct dirent *e; (e = readdir(d));) {
        bool lock = !strcmp(e->d_name, "lock");
        if (!lock && !nb_written(e->d_name)) continue;
        if (snprintf(path + end, sizeof path - end, "/%s", e->d_name) >= (int)sizeof path - end || lstat(path, &st)) continue;
        if (lock) locked = S_ISREG(st.st_mode);
        else k->size += st.st_size;
        if (!strcmp(e->d_name, "size")) k->used = st.st_mtime;
    }
    closedir(d);
    return locked;
}

/// Removes one that nobody uses, and says whether it is gone. Who uses it holds its lock; the header is its own.
static bool nb_clear(const char *root, NbKept *k) {
    char path[PATH_MAX];
    int end = snprintf(path, sizeof path, k->head ? "%s/%s" : "%s/%s/", root, k->name);
    if (end < 0 || end >= (int)sizeof path - 8) return false;
    if (!k->head) strcpy(path + end, "lock");
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return false;
    NbKept now = *k;
    bool out = !flock(fd, LOCK_EX | LOCK_NB) && nb_named(fd) && nb_look(root, &now) && now.used == k->used;
    if (out && k->head) out = !unlink(path);
    else if (out) {
        // Without its size nothing of it counts as finished, whatever happens from here on.
        strcpy(path + end, "size");
        out = !unlink(path) || errno == ENOENT;
        path[end] = 0;
        DIR *d = out ? opendir(path) : NULL;
        if (!d) out = false;
        for (struct dirent *e; d && (e = readdir(d));)
            if (nb_written(e->d_name) && snprintf(path + end, sizeof path - end, "%s", e->d_name) < (int)sizeof path - end && unlink(path)) out = false;
        if (d) closedir(d);
        strcpy(path + end, "lock");
        if (out && !unlink(path)) {
            path[end - 1] = 0;
            rmdir(path);
        }
    }
    close(fd);
    return out;
}

static bool nb_rested(int fd) {
    struct stat st;
    time_t now = time(NULL);
    return !fstat(fd, &st) && st.st_mtime <= now && now - st.st_mtime < NB_PAUSE;
}

/// Lets what was not used for longest go, until the rest has room. It removes for two seconds at most; what is left then goes after the next build.
static void nb_sweep(NbBuild *b, const char *root) {
    long long room = NB_ROOM, all = 0;
    const char *said = getenv("SQUID_CACHE_GB");
    if (said && *said && strspn(said, "0123456789") == strlen(said) && strlen(said) < 8) room = atoll(said);
    room *= 1000000000LL;
    char *mark = nb_fmt(b, "%s/swept", root);
    struct stat st;
    bool first = lstat(mark, &st);
    int fd = open(mark, O_CREAT | O_RDONLY | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) return;
    // Whoever holds it is at it. It may just have finished, too.
    if ((!first && nb_rested(fd)) || flock(fd, LOCK_EX | LOCK_NB) || (!first && nb_rested(fd))) {
        close(fd);
        return;
    }
    DIR *d = opendir(root);
    NbKept *list = NULL;
    size_t n = 0, cap = 0;
    for (struct dirent *e; d && (e = readdir(d));) {
        NbKept k = {0};
        if (!nb_ours(e->d_name, &k.head)) continue;
        strcpy(k.name, e->d_name);
        if (!nb_look(root, &k)) continue;
        if (n == cap) {
            NbKept *more = realloc(list, (cap * 2 + 1024) * sizeof *list);
            if (!more) break;
            list = more;
            cap = cap * 2 + 1024;
        }
        list[n++] = k;
        all += k.size;
    }
    if (d) closedir(d);
    if (n) qsort(list, n, sizeof *list, nb_older);
    time_t now = time(NULL);
    struct timespec from, at;
    clock_gettime(CLOCK_MONOTONIC, &from);
    bool ready = true;
    for (size_t i = 0; i < n && ready && all > room && now - list[i].used > NB_RECENT; i++) {
        if (nb_clear(root, &list[i])) all -= list[i].size;
        clock_gettime(CLOCK_MONOTONIC, &at);
        ready = (at.tv_sec - from.tv_sec) * 1000 + (at.tv_nsec - from.tv_nsec) / 1000000 < 2000;
    }
    free(list);
    // One from long ago says that there is more to do.
    struct timeval past[2] = {{0}};
    futimes(fd, ready ? NULL : past);
    close(fd);
}

/// `whole`: the code is one C file, and not in the layout that the back end writes.
static char *nb_build(NbBuild *b, const char *root, const char *code, bool whole, char **flags, int nf, char **libs, int nl) {
    if (!nf || !*flags[0]) return "!cannot run the C compiler ``: AccessDenied; set SQUID_CC to another one";
    int cores = (int)sysconf(_SC_NPROCESSORS_ONLN);
    if (cores < 1) cores = 1;
    int limit = cores;
    const char *jobs = getenv("SQUID_JOBS");
    if (jobs && atoi(jobs) > 0 && atoi(jobs) < limit) limit = atoi(jobs);
    uint64_t h = nb_hash(14695981039346656037ULL, "native-v2");
    for (int i = 0; i < nf; i++) h = nb_hash(h, flags[i]);
    const char *vars[] = {"PATH", "SDKROOT", "MACOSX_DEPLOYMENT_TARGET", "CPATH", "LIBRARY_PATH", "DEVELOPER_DIR"};
    for (size_t i = 0; i < sizeof vars / sizeof *vars; i++) {
        const char *v = getenv(vars[i]);
        h = nb_hash(h, v ? v : "");
    }
    char *paths = nb_fmt(b, "%s", getenv("PATH") ? getenv("PATH") : "");
    for (char *d; (d = strsep(&paths, ":"));) {
        char *path = strchr(flags[0], '/') ? flags[0] : nb_fmt(b, "%s/%s", *d ? d : ".", flags[0]);
        struct stat st;
        if (!access(path, X_OK) && !stat(path, &st)) {
#ifdef __APPLE__
            long ns = st.st_mtimespec.tv_nsec;
#else
            long ns = st.st_mtim.tv_nsec;
#endif
            h = nb_hash(h, nb_fmt(b, "%s:%ld:%llu:%lld:%lld", path, ns, (unsigned long long)st.st_ino,
                                  (long long)st.st_mtime, (long long)st.st_size));
            break;
        }
    }
    NbPlan plan = {0};
    bool release = true;
    for (int i = 1; i < nf; i++) {
        if (!strcmp(flags[i], "-DSQ_DEV") || !strcmp(flags[i], "-DSQ_PROFILE") || NB_IS(flags[i], "-fsanitize="))
            release = false;
    }
    // In split release builds the full C input determines the ordered
    // parts. Key the executable before partitioning so a no-op need not
    // discover the graph again. Bump this tag when the split rules change.
    NbJob program = {0};
    if (!whole && release) {
        uint64_t key = nb_hash(h, nb_fmt(b, "split-release-v1:%d", nf));
        key = nb_hash(key, root);
        key = nb_hash(key, code);
        for (int i = 0; i < nl; i++) key = nb_hash(key, libs[i]);
        program = nb_job(b, root, key, NULL, NULL);
        if (nb_take(&program)) {
            nb_sweep(b, root);
            close(program.lock);
            return nb_fmt(b, "=%s", program.output);
        }
    }
    if (whole) nb_add(b, &plan.runtime, code, strlen(code));
    else if (!nb_split(b, &plan, code, release)) return "!invalid native C layout";
    NbJob all[NB_MAX + 4];
    int n = 0, common = -1;
    if (plan.runtime.n) all[n++] = nb_job(b, root, nb_hash(h, plan.runtime.s), NULL, &plan.runtime);
    if (plan.modules.n) all[n++] = nb_job(b, root, nb_hash(h, plan.modules.s), NULL, &plan.modules);
    uint64_t head = plan.head.n ? nb_hash(h, plan.head.s) : h;
    if (plan.count > 1) {
        // Store the common bytes once. Relative includes make sources
        // independent of the location of the cache.
        char *name = nb_fmt(b, "%016llx.h", (unsigned long long)nb_hash(0, plan.head.s));
        char *file = nb_fmt(b, "%s/%s", root, name);
        for (int tries = 0; (common = nb_head(file, plan.head.n)) < 0; tries++) {
            if (tries == 100) return nb_fmt(b, "!cannot keep %s", file);
            char *tmp = nb_fmt(b, "%s.XXXXXX", file);
            int fd = mkstemp(tmp);
            if (fd < 0) return nb_fmt(b, "!cannot write %s: %s", file, strerror(errno));
            FILE *f = fdopen(fd, "wb");
            if (!f) {
                close(fd);
                unlink(tmp);
                return "!cannot open native header";
            }
            bool ok = fwrite(plan.head.s, 1, plan.head.n, f) == plan.head.n;
            if (fclose(f) || !ok || rename(tmp, file)) {
                unlink(tmp);
                return nb_fmt(b, "!cannot write %s: %s", file, strerror(errno));
            }
        }
        plan.head.s = nb_fmt(b, "#include \"../%s\"\n", name);
    }
    for (int i = 0; i < plan.count; i++)
        if (plan.part[i].n) all[n++] = nb_job(b, root, nb_hash(head, plan.part[i].s), &plan.head, &plan.part[i]);
    if (!whole && release && plan.count > 1) {
        all[n] = program;
    } else {
        for (int i = 0; i < n; i++) h = nb_hash(h, all[i].output);
        for (int i = 0; i < nl; i++) h = nb_hash(h, libs[i]);
        all[n] = nb_job(b, root, h, NULL, NULL);
    }
    struct sigaction act = {0}, old[3];
    int signals[] = {SIGINT, SIGTERM, SIGHUP};
    act.sa_handler = nb_signal;
    sigemptyset(&act.sa_mask);
    nb_stop = 0;
    for (int i = 0; i < 3; i++) sigaction(signals[i], &act, &old[i]);
    char *result = nb_run(b, all, n, limit, flags, nf, NULL, 0, NULL, 0);
    if (result && !*result) result = nb_run(b, all + n, 1, 1, flags, nf, libs, nl, all, n);
    if (!result) result = nb_fmt(b, "!cannot build in %s: %s", root, strerror(errno));
    for (int i = 0; i <= n; i++)
        if (all[i].pid) kill(-all[i].pid, SIGKILL);
    for (int i = 0; i <= n; i++) {
        if (all[i].pid)
            while (waitpid(all[i].pid, NULL, 0) < 0 && errno == EINTR) {
            }
        if (all[i].lock >= 0) close(all[i].lock);
    }
    if (common >= 0) close(common);
    for (int i = 0; i < 3; i++) sigaction(signals[i], &old[i], NULL);
    if (nb_stop) _exit(128 + nb_stop);
    nb_sweep(b, root);
    return *result ? result : nb_fmt(b, "=%s", all[n].output);
}

static void nb_free(NbBuild *b) {
    while (b->mem) {
        NbMem *m = b->mem;
        b->mem = m->next;
        free(m);
    }
}
#ifdef SQ_HOST
char *sq_native(const char *dir, const char *code, char **flags, int nf, char **libs, int nl) {
    NbBuild b = {0};
    char *s = strdup(nb_build(&b, dir, code, false, flags, nf, libs, nl));
    nb_free(&b);
    return s;
}
#else
static char **nb_args(NbBuild *b, SqVec *v) {
    char **args = nb_alloc(b, sq_vec_len(v) * sizeof(char *));
    for (int64_t i = 0; i < sq_vec_len(v); i++) {
        SqStr s = ((SqStr *)v->data)[i];
        args[i] = nb_fmt(b, "%.*s", (int)s.len, s.ptr);
    }
    return args;
}
static SqStr nb_compile(SqStr dir, SqStr code, bool whole, SqVec *flags, SqVec *libs) {
    NbBuild b = {0};
    char *path = nb_fmt(&b, "%.*s", (int)dir.len, dir.ptr);
    char *src = nb_alloc(&b, code.len + 1);
    if (code.len) memcpy(src, code.ptr, code.len);
    char **argv = nb_args(&b, flags);
    char **link = nb_args(&b, libs);
    char *r = nb_build(&b, path, src, whole, argv, sq_vec_len(flags), link, sq_vec_len(libs));
    SqStr result = sq_str_lossy(r, strlen(r));
    nb_free(&b);
    return result;
}
static SqStr sqx_native_compile(SqStr dir, SqStr code, SqVec *flags, SqVec *libs) { return nb_compile(dir, code, false, flags, libs); }
static SqStr sqx_native_compile_one(SqStr dir, SqStr code, SqVec *flags, SqVec *libs) { return nb_compile(dir, code, true, flags, libs); }

static SqStr sqx_native_machine(void) {
#if defined(__aarch64__) && defined(__APPLE__)
    const char *name = "arm64-macos";
#elif defined(__aarch64__) && defined(__linux__)
    const char *name = "arm64-linux";
#elif defined(__x86_64__) && defined(__APPLE__)
    const char *name = "x64-macos";
#elif defined(__x86_64__) && defined(__linux__)
    const char *name = "x64-linux";
#else
    const char *name = "";
#endif
    return sq_str_lossy(name, strlen(name));
}

/// The runner takes no descriptor below 3, and gets one where standard input or output is closed.
static int nb_above(int fd) {
    if (fd < 0 || fd > 2) return fd;
    int up = fcntl(fd, F_DUPFD, 3);
    close(fd);
    return up;
}

/// A file without a name. A cache that nobody can write, or a full disk, is no reason not to run.
static int nb_nameless(NbBuild *b, SqStr dir) {
#ifdef __linux__
    int fd = memfd_create("squid", 0);
    if (fd >= 0) return nb_above(fd);
#endif
    const char *tmp = getenv("TMPDIR");
    const char *dirs[] = {nb_fmt(b, "%.*s", (int)dir.len, dir.ptr), tmp && *tmp ? tmp : "/tmp"};
    for (int i = 0; i < 2; i++) {
        char *name = nb_fmt(b, "%s/image.XXXXXX", dirs[i]);
        int fd = mkstemp(name);
        // It loses its name before it has anything in it.
        if (fd >= 0) return unlink(name) ? (close(fd), -1) : nb_above(fd);
    }
    return -1;
}

/// The runner, and what goes to it by descriptors: the machine code and what it may do. Without an image it is the program itself.
typedef struct {
    int policy[2], image;
    char **argv;
} NbStart;

static bool nb_prepare(NbBuild *b, NbStart *s, SqStr runner, SqStr dir, SqVec *image, int64_t may, SqStr limits, SqVec *args) {
    int64_t n = sq_vec_len(args);
    char **given = nb_args(b, args);
    *s = (NbStart){{-1, -1}, -1, nb_alloc(b, (size_t)(n + 4) * sizeof(char *))};
    s->argv[0] = nb_fmt(b, "%.*s", (int)runner.len, runner.ptr);
    if (!sq_vec_len(image)) {
        // The name comes from the runner's place: `args` begins with one too.
        memcpy(s->argv, given, (size_t)n * sizeof *given);
        s->argv[0] = nb_fmt(b, "%.*s", (int)runner.len, runner.ptr);
        return true;
    }
    uint64_t words[2] = {0x31594c4f505153ULL, (uint64_t)may}; // "SQPOLY1"
    s->image = nb_nameless(b, dir);
    if (s->image < 0 || pipe(s->policy)) return false;
    s->policy[0] = nb_above(s->policy[0]);
    s->policy[1] = nb_above(s->policy[1]);
    if (s->policy[0] < 0 || s->policy[1] < 0 || write(s->policy[1], words, sizeof words) != sizeof words ||
        (limits.len && write(s->policy[1], limits.ptr, (size_t)limits.len) != limits.len)) return false;
    const char *p = (const char *)image->data;
    for (int64_t left = sq_vec_len(image); left > 0;) {
        ssize_t k = write(s->image, p, (size_t)left);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) return false;
        p += k;
        left -= k;
    }
    if (lseek(s->image, 0, SEEK_SET) || close(s->policy[1])) return false;
    s->policy[1] = -1;
    s->argv[1] = nb_fmt(b, "%d", s->policy[0]);
    s->argv[2] = nb_fmt(b, "%d", s->image);
    memcpy(s->argv + 3, given, (size_t)n * sizeof *given);
    return true;
}

static void nb_unprepare(NbStart *s) {
    int e = errno;
    if (s->image >= 0) close(s->image);
    if (s->policy[0] >= 0) close(s->policy[0]);
    if (s->policy[1] >= 0) close(s->policy[1]);
    errno = e;
}

static SqStr sqx_native_start(SqStr runner, SqStr dir, SqVec *image, int64_t may, SqStr limits, SqVec *args) {
    NbBuild b = {0};
    NbStart s;
    if (nb_prepare(&b, &s, runner, dir, image, may, limits, args)) {
        sq_flush(0);
        execv(s.argv[0], s.argv);
    }
    nb_unprepare(&s);
    const char *why = strerror(errno);
    nb_free(&b);
    return sq_str_lossy(why, strlen(why));
}
#endif

// ---- a program under the debugger: self/src/debug.sq
#ifndef SQ_HOST
#include <poll.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <termios.h>

/// One at a time. `in` is what the program reads; with a terminal of its own that is the same as `out`, and `far` its other end.
static struct {
    pid_t pid;
    int talk, in, out, err, far;
    char *queue; // for `in`
    size_t queued;
    int64_t owed; // so much was printed before the message that is there, or -1 if there is none
    struct termios mine;
    bool raw;
    struct winsize size;
} nd = {.talk = -1, .in = -1, .out = -1, .err = -1, .far = -1, .owed = -1};
static volatile sig_atomic_t nd_stopped;
static int nd_bell[2] = {-1, -1}; // A signal right before we begin to wait has to end the waiting.

static void nd_on_signal(int sig) {
    if (sig == SIGINT) nd_stopped = 1;
    if (sig == SIGINT || sig == SIGWINCH) {
        int e = errno;
        if (write(nd_bell[1], "", 1) < 0) {}
        errno = e;
        return;
    }
    // Whoever ends us gets the terminal back as it was. The program notices by itself.
    if (nd.raw) tcsetattr(0, TCSANOW, &nd.mine);
    signal(sig, SIG_DFL);
    raise(sig);
}

static const int nd_signals[] = {SIGINT, SIGWINCH, SIGTERM, SIGHUP, SIGQUIT};

static void nd_listen(void) {
    if (nd_bell[0] >= 0 || pipe(nd_bell)) return;
    for (int i = 0; i < 2; i++) {
        fcntl(nd_bell[i], F_SETFL, O_NONBLOCK);
        fcntl(nd_bell[i], F_SETFD, FD_CLOEXEC);
    }
    struct sigaction sa = {.sa_handler = nd_on_signal};
    for (int i = 0; i < 5; i++) sigaction(nd_signals[i], &sa, 0);
}

/// Whether ^C has come since we asked.
static bool nd_interrupted(void) {
    char all[64];
    while (read(nd_bell[0], all, sizeof all) > 0) {}
    if (!nd_stopped) return false;
    nd_stopped = 0;
    return true;
}

static void nd_shut(int *fd) {
    if (*fd >= 0) close(*fd);
    *fd = -1;
}

/// What the terminal does with keys: all of them go to the program, or lines come to us.
static void sqx_native_debug_keys(bool raw) {
    if (raw == nd.raw || nd.far < 0) return;
    if (raw && tcgetattr(0, &nd.mine)) return;
    struct termios t = nd.mine;
    if (raw) cfmakeraw(&t);
    if (raw) nd.raw = true; // Before it is, for `nd_on_signal`.
    while (tcsetattr(0, TCSADRAIN, &t) && errno == EINTR) {}
    nd.raw = raw;
}

/// Takes the program away and gives how it ended: its code, or 128 and the signal.
static int64_t sqx_native_debug_end(void) {
    sqx_native_debug_keys(false);
    int64_t code = -1;
    if (nd.pid > 0) {
        int status;
        // With all that it has started: it began a group of its own.
        if (kill(-nd.pid, SIGKILL)) kill(nd.pid, SIGKILL);
        while (waitpid(nd.pid, &status, 0) < 0 && errno == EINTR) {}
        code = WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
        nd.pid = 0;
    }
    if (nd.in != nd.out) nd_shut(&nd.in);
    nd.in = -1;
    nd_shut(&nd.talk);
    nd_shut(&nd.out);
    nd_shut(&nd.err);
    nd_shut(&nd.far);
    free(nd.queue);
    nd.owed = -1;
    nd.queue = 0;
    nd.queued = 0;
    return code;
}

/// A terminal: our end and the program's. Not `openpty`, which older systems have in a library of its own.
static bool nd_terminal(int ends[2]) {
    ends[0] = nb_above(posix_openpt(O_RDWR | O_NOCTTY));
    if (ends[0] < 0 || grantpt(ends[0]) || unlockpt(ends[0])) return false;
    const char *name = ptsname(ends[0]);
    return name && (ends[1] = nb_above(open(name, O_RDWR | O_NOCTTY))) >= 0;
}

static void nd_size(bool tell) {
    struct winsize w;
    if (nd.far < 0 || ioctl(0, TIOCGWINSZ, &w) || !memcmp(&w, &nd.size, sizeof w)) return;
    nd.size = w;
    ioctl(nd.far, TIOCSWINSZ, &w);
    if (tell && nd.pid > 0) kill(nd.pid, SIGWINCH);
}

/// `how`: 0 shares our output and reads nothing, 1 gets a terminal of its own, 2 gets pipes. Gives why not, or nothing.
static SqStr sqx_native_debug_start(SqStr runner, SqStr dir, SqVec *image, int64_t may, SqStr limits, SqVec *args, SqStr cwd, int64_t how) {
    NbBuild b = {0};
    NbStart s;
    int talk[2] = {-1, -1}, in[2] = {-1, -1}, out[2] = {-1, -1}, err[2] = {-1, -1};
    sqx_native_debug_end();
    nd_listen();
    signal(SIGPIPE, SIG_IGN);
    bool ok = nb_prepare(&b, &s, runner, dir, image, may, limits, args) && !socketpair(AF_UNIX, SOCK_STREAM, 0, talk);
    if (ok) ok = (talk[1] = nb_above(talk[1])) >= 0;
    if (ok && how == 0) ok = (in[0] = open("/dev/null", O_RDONLY | O_CLOEXEC)) >= 0;
    if (ok && how == 1) ok = nd_terminal(out);
    if (ok && how == 2) ok = !pipe(in) && !pipe(out) && !pipe(err);
    if (ok) {
        if (how == 1) in[0] = err[1] = out[1];
        char *fd = nb_fmt(&b, "%d", talk[1]), *to = nb_fmt(&b, "%.*s", (int)cwd.len, cwd.ptr);
        // Whoever else is started must not have our ends, or nobody would notice that we are gone.
        int ours[] = {talk[0], in[1], out[0], err[0], how == 1 ? out[1] : -1};
        for (int i = 0; i < 5; i++) if (ours[i] >= 0) fcntl(ours[i], F_SETFD, FD_CLOEXEC);
        sq_flush(0);
        nd.pid = fork();
        if (!nd.pid) {
            // No terminal is in charge of it, so that ^C and ^Z are ours.
            setsid();
            for (int i = 0; i < 5; i++) signal(nd_signals[i], SIG_DFL);
            signal(SIGPIPE, SIG_DFL);
            if (in[0] >= 0) dup2(in[0], 0);
            if (out[1] >= 0) dup2(out[1], 1);
            if (err[1] >= 0) dup2(err[1], 2);
            if (how == 2) {
                close(in[0]);
                close(out[1]);
                close(err[1]);
            }
            setenv("SQUID_DEBUG_FD", fd, 1);
            if (*to && chdir(to)) _exit(127);
            execv(s.argv[0], s.argv);
            _exit(127);
        }
        ok = nd.pid > 0;
    }
    const char *why = ok ? "" : strerror(errno);
    nb_unprepare(&s);
    nd_shut(&talk[1]);
    if (how != 1) {
        nd_shut(&in[0]);
        nd_shut(&out[1]);
        nd_shut(&err[1]);
    }
    nd.talk = talk[0];
    nd.out = out[0];
    nd.in = how == 1 ? out[0] : in[1];
    nd.err = err[0];
    nd.far = how == 1 ? out[1] : -1;
    if (nd.in >= 0) fcntl(nd.in, F_SETFL, O_NONBLOCK);
    if (how == 1 && ok) {
        // What it leaves as it is has to look like ours.
        struct termios t;
        if (!tcgetattr(0, &t)) tcsetattr(nd.far, TCSANOW, &t);
        memset(&nd.size, 0, sizeof nd.size);
        nd_size(false);
    }
    nb_free(&b);
    if (!ok) sqx_native_debug_end();
    return sq_str_lossy(why, strlen(why));
}

static bool sqx_native_debug_send(SqVec *bytes) {
    const char *p = bytes ? bytes->data : 0;
    for (int64_t left = sq_vec_len(bytes); left > 0;) {
        ssize_t n = nd.talk < 0 ? -1 : write(nd.talk, p, (size_t)left);
        if (n < 0 && errno == EINTR && nd.talk >= 0) continue;
        if (n <= 0) return false;
        p += n;
        left -= n;
    }
    return true;
}

/// For the program to read. It may take its time, so this waits here. Nothing at all is the end of it.
static void sqx_native_debug_feed(SqVec *bytes) {
    if (nd.in < 0) return;
    size_t n = (size_t)sq_vec_len(bytes);
    if (!n && nd.far < 0) return nd_shut(&nd.in);
    char *more = n ? realloc(nd.queue, nd.queued + n) : 0;
    if (!more) return;
    nd.queue = more;
    memcpy(more + nd.queued, bytes->data, n);
    nd.queued += n;
}

static void sqx_native_debug_signal(int64_t sig) { if (nd.pid > 0) kill(nd.pid, sig == 15 ? SIGTERM : SIGKILL); }

static SqVec *nd_event(char kind, const void *p, size_t n) {
    SqVec *v = sq_vec_with((int64_t)n + 1, &sq_t_u8);
    v->data[0] = kind;
    if (n) memcpy(v->data + 1, p, n);
    v->len = (int64_t)n + 1;
    return v;
}

/// Waits for whatever comes first, and says by its first byte what it is: `o` and `e` what the program printed, `m` what it has
/// told us, `k` keys (only if `keys`), `K` no more of them, `i` for ^C, `x` it has ended, `t` nothing for `ms` milliseconds.
/// What was printed before a message comes before it. Only that: another thread may print without end.
static SqVec *sqx_native_debug_wait(int64_t ms, bool keys) {
    char buf[1 << 16];
    for (;;) {
        if (nd_interrupted()) return nd_event('i', 0, 0);
        nd_size(true);
        struct pollfd all[6] = {
            {.fd = nd.out, .events = (short)(POLLIN | (nd.queued && nd.in == nd.out ? POLLOUT : 0))}, {.fd = nd.err, .events = POLLIN},
            {.fd = nd.talk, .events = POLLIN}, {.fd = keys ? 0 : -1, .events = POLLIN},
            {.fd = nd.queued && nd.in != nd.out ? nd.in : -1, .events = POLLOUT}, {.fd = nd_bell[0], .events = POLLIN}};
        int n = poll(all, 6, (int)ms);
        if (n < 0) {
            if (errno == EINTR) continue;
            return nd_event('t', 0, 0);
        }
        if (!n) return nd_event('t', 0, 0);
        if (all[3].revents) {
            ssize_t k = read(0, buf, sizeof buf);
            if (k < 0 && errno == EINTR) continue;
            return k > 0 ? nd_event('k', buf, (size_t)k) : nd_event('K', 0, 0);
        }
        if (all[2].revents && nd.owed < 0) {
            nd.owed = 0;
            for (int i = 0, k; i < 2; i++) if (all[i].fd >= 0 && !ioctl(all[i].fd, FIONREAD, &k)) nd.owed += k;
        }
        for (int i = 0; i < 2 && nd.owed; i++) {
            if (!(all[i].revents & (POLLIN | POLLHUP | POLLERR))) continue;
            ssize_t k = read(all[i].fd, buf, sizeof buf);
            if (k > 0 && nd.owed > 0) nd.owed = nd.owed > k ? nd.owed - k : 0;
            if (k > 0) return nd_event(i ? 'e' : 'o', buf, (size_t)k);
            if (k < 0 && (errno == EINTR || errno == EAGAIN)) continue;
            if (i) nd_shut(&nd.err);
            else {
                if (nd.in == nd.out) nd.in = -1;
                nd_shut(&nd.out);
            }
        }
        if ((all[0].revents | all[4].revents) & POLLOUT && nd.queued) {
            ssize_t k = write(nd.in, nd.queue, nd.queued);
            if (k > 0) {
                nd.queued -= (size_t)k;
                memmove(nd.queue, nd.queue + k, nd.queued);
            } else if (errno != EAGAIN && errno != EINTR) nd.queued = 0;
        } else if (all[4].revents) nd.queued = 0;
        if (all[2].revents) {
            nd.owed = -1;
            ssize_t k = read(nd.talk, buf, sizeof buf);
            if (k > 0) return nd_event('m', buf, (size_t)k);
            if (k < 0 && errno == EINTR) continue;
            nd_shut(&nd.talk);
            return nd_event('x', 0, 0);
        }
    }
}

/// The program is about to end by itself. Gives how, once it has.
static int64_t sqx_native_debug_ended(void) {
    int status, code = -1;
    if (nd.pid > 0) {
        while (waitpid(nd.pid, &status, 0) < 0 && errno == EINTR) {}
        nd.pid = 0;
        code = WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
    }
    return code;
}

/// One line of ours, byte by byte, as what follows may be for the program. `i`: ^C instead. `K`: there are no more.
static SqVec *sqx_native_debug_line(void) {
    char line[4096], c;
    size_t n = 0;
    nd_listen();
    for (;;) {
        struct pollfd all[2] = {{.fd = 0, .events = POLLIN}, {.fd = nd_bell[0], .events = POLLIN}};
        if (poll(all, 2, -1) < 0 && errno != EINTR) return nd_event('K', 0, 0);
        if (nd_interrupted()) return nd_event('i', 0, 0);
        if (!all[0].revents) continue;
        ssize_t k = read(0, &c, 1);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0 && !n) return nd_event('K', 0, 0);
        if (k <= 0 || c == '\n') return nd_event('k', line, n);
        if (n < sizeof line) line[n++] = c;
    }
}

static bool sqx_native_debug_terminal(int64_t fd) { return isatty((int)fd); }
#endif
