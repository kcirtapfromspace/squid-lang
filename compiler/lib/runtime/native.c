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
    bool small;
} NbFn;
enum { NB_MAX = 12 };
typedef struct {
    NbText runtime, modules, head, part[NB_MAX];
    int count;
} NbPlan;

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
        f->small = f->lines <= inline_limit && !NB_IS(p + 7, "SQ_ENTRY ") && !NB_IS(f->name, "init_");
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
                for (int i = 0; i < n; i++)
                    if (fn[i].small && fn[i].len == (size_t)(paren - name) && !memcmp(fn[i].name, name, fn[i].len)) {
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
        if (!f.small && part + 1 < plan->count && used >= (part + 1) * lines / plan->count) part++;
        NbText *t = f.small ? head : &plan->part[part];
        const char *prefix = f.small ? "static inline " : "SQ_DEF ";
        NB_PUT(t, prefix);
        nb_add(b, t, f.start + 7, f.end - f.start - 7);
        if (!f.small) used += f.lines;
    }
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
    char *dir, *output, *source, *stamp, *tmp, *err;
    NbText *header, *body;
    int lock;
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

static NbJob nb_job(NbBuild *b, const char *root, uint64_t key, NbText *head, NbText *body) {
    NbJob j = {.header = head, .body = body, .lock = -1};
    j.dir = nb_fmt(b, "%s/%016llx", root, (unsigned long long)key);
    j.output = nb_fmt(b, "%s/%s", j.dir, body ? "part.o" : "program");
    j.source = nb_fmt(b, "%s/part.c", j.dir);
    j.stamp = nb_fmt(b, "%s/size", j.dir);
    j.tmp = nb_fmt(b, "%s.new", j.output);
    j.err = nb_fmt(b, "%s/errors", j.dir);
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
            if (nb_valid(j)) {
                j->done = true;
                done++;
                continue;
            }
            if (mkdir(j->dir, 0755) && errno != EEXIST) return NULL;
            j->lock = open(nb_fmt(b, "%s/lock", j->dir), O_CREAT | O_RDWR | O_CLOEXEC, 0600);
            if (j->lock < 0) return NULL;
            if (flock(j->lock, LOCK_EX | LOCK_NB)) {
                int e = errno;
                close(j->lock);
                j->lock = -1;
                if (e != EWOULDBLOCK) return NULL;
                continue;
            }
            if (nb_valid(j)) {
                close(j->lock);
                j->lock = -1;
                j->done = true;
                done++;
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
                return error.s;
            }
            struct stat st;
            if (stat(j->tmp, &st) || !st.st_size || rename(j->tmp, j->output)) return NULL;
            FILE *f = fopen(j->stamp, "wb");
            if (!f) return NULL;
            bool ok = fwrite(&st.st_size, sizeof st.st_size, 1, f) == 1;
            if (fclose(f) || !ok) return NULL;
            close(j->lock);
            j->lock = -1;
            j->done = true;
            done++;
        }
        if (!progress && done < n) usleep(2000);
    }
    return nb_stop ? NULL : "";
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
    if (whole) nb_add(b, &plan.runtime, code, strlen(code));
    else if (!nb_split(b, &plan, code, release)) return "!invalid native C layout";
    NbJob all[NB_MAX + 3];
    int n = 0;
    if (plan.runtime.n) all[n++] = nb_job(b, root, nb_hash(h, plan.runtime.s), NULL, &plan.runtime);
    if (plan.modules.n) all[n++] = nb_job(b, root, nb_hash(h, plan.modules.s), NULL, &plan.modules);
    uint64_t head = plan.head.n ? nb_hash(h, plan.head.s) : h;
    if (plan.count > 1) {
        // Store the common bytes once. Relative includes make sources
        // independent of the location of the cache.
        char *name = nb_fmt(b, "%016llx.h", (unsigned long long)nb_hash(0, plan.head.s));
        char *file = nb_fmt(b, "%s/%s", root, name);
        struct stat st;
        if (stat(file, &st) || (size_t)st.st_size != plan.head.n) {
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
    for (int i = 0; i < n; i++) h = nb_hash(h, all[i].output);
    for (int i = 0; i < nl; i++) h = nb_hash(h, libs[i]);
    all[n] = nb_job(b, root, h, NULL, NULL);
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
    for (int i = 0; i < 3; i++) sigaction(signals[i], &old[i], NULL);
    if (nb_stop) _exit(128 + nb_stop);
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

static SqStr sqx_native_start(SqStr runner, SqStr dir, SqVec *image, int64_t may, SqStr limits, SqVec *args) {
    NbBuild b = {0};
    uint64_t words[2] = {0x31594c4f505153ULL, (uint64_t)may}; // "SQPOLY1"
    int policy[2] = {-1, -1};
    int fd = nb_nameless(&b, dir);
    bool ok = fd >= 0 && !pipe(policy);
    if (ok) {
        policy[0] = nb_above(policy[0]);
        policy[1] = nb_above(policy[1]);
        ok = policy[0] >= 0 && policy[1] >= 0 && write(policy[1], words, sizeof words) == sizeof words &&
             (!limits.len || write(policy[1], limits.ptr, (size_t)limits.len) == limits.len);
    }
    const char *p = (const char *)image->data;
    for (int64_t left = sq_vec_len(image); ok && left > 0;) {
        ssize_t n = write(fd, p, (size_t)left);
        if (n < 0 && errno == EINTR) continue;
        ok = n > 0;
        p += n;
        left -= n;
    }
    if (ok && lseek(fd, 0, SEEK_SET) == 0 && !close(policy[1])) {
        policy[1] = -1;
        int64_t n = sq_vec_len(args);
        char **given = nb_args(&b, args), **argv = nb_alloc(&b, (size_t)(n + 4) * sizeof *argv);
        argv[0] = nb_fmt(&b, "%.*s", (int)runner.len, runner.ptr);
        argv[1] = nb_fmt(&b, "%d", policy[0]);
        argv[2] = nb_fmt(&b, "%d", fd);
        memcpy(argv + 3, given, (size_t)n * sizeof *argv);
        sq_flush(0);
        execv(argv[0], argv);
    }
    const char *why = strerror(errno);
    if (fd >= 0) close(fd);
    if (policy[0] >= 0) close(policy[0]);
    if (policy[1] >= 0) close(policy[1]);
    nb_free(&b);
    return sq_str_lossy(why, strlen(why));
}
#endif
