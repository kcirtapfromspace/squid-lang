#include <fcntl.h>
#include <dirent.h>
#include <sys/stat.h>

#define FS_TRY(r, call) do { (r) = (call); } while ((r) == -1 && errno == EINTR)

static int64_t sqx_fs__kind(int32_t e) {
    switch (e) {
    case ENOENT: return 1;
    case EACCES: case EPERM: return 2;
    case EEXIST: return 3;
    case ENOTEMPTY: return 4;
    case EISDIR: return 5;
    case ENOTDIR: return 6;
    case EILSEQ: return 7;
    default: return 0;
    }
}

static SqStr sqx_fs__reason(int32_t e) {
    char buf[256];
    const char *p = sq_errno_text(e, buf, sizeof buf);
    return sq_str_lossy(p, strlen(p));
}

typedef struct {
    SqHandle h;
    pthread_mutex_t lock;
    int fd;
    int8_t kind; // 0 until somebody asked, 1 for a file of a disk or a folder, 2 for anything else
    size_t start, end;
    char buf[8192];
} SqFile;

/// A file of a disk never makes us wait for long. A pipe with a name, a terminal or another device may, for whoever
/// is at its other end; and that one may be waiting for what was printed. So that goes out first. It costs a look
/// at the file, and only while something is held: once for an open file (with its lock), each time for a path.
static void sq_file_settle(SqFile *f) {
    if (SQ_LIKELY(!atomic_load_explicit(&sq_out.held, memory_order_relaxed))) return;
    if (!f->kind) {
        struct stat st;
        f->kind = !fstat(f->fd, &st) && (S_ISREG(st.st_mode) || S_ISDIR(st.st_mode)) ? 1 : 2;
    }
    if (f->kind == 2) sq_out_send();
}
/// The kind as in `SqFile`: 0 if nobody looked, as nothing was held or there is no such file yet.
static int8_t sq_path_settle(const char *p) {
    struct stat st;
    if (SQ_LIKELY(!atomic_load_explicit(&sq_out.held, memory_order_relaxed)) || stat(p, &st)) return 0;
    if (S_ISREG(st.st_mode) || S_ISDIR(st.st_mode)) return 1;
    sq_out_send();
    return 2;
}

static void sq_file_drop(SqHandle *h) {
    SqFile *f = (SqFile *)h;
    close(f->fd);
    pthread_mutex_destroy(&f->lock);
    free(f);
}

static SqHandle *sqx_fs__file(SqStr path, int64_t mode, int32_t *e) {
    char *p = sq_cstr(path);
    if (!p) { *e = EINVAL; return NULL; }
    int flags = mode ? O_WRONLY | O_CREAT | (mode == 1 ? O_TRUNC : O_APPEND) : O_RDONLY;
    int fd;
    int8_t kind = sq_path_settle(p);
    FS_TRY(fd, open(p, flags | O_CLOEXEC, 0666));
    *e = fd < 0 ? errno : 0;
    free(p);
    if (*e) return NULL;
    SqFile *f = sq_handle_new(sizeof *f, sq_file_drop);
    *e = pthread_mutex_init(&f->lock, NULL);
    if (*e) { close(fd); free(f); return NULL; }
    f->fd = fd;
    f->kind = kind;
    return &f->h;
}

static int32_t sqx_fs__read(SqHandle *h, int64_t limit, bool line, SqVec **out) {
    if (limit < 0) return EINVAL;
    SqFile *f = (SqFile *)h;
    sq_lock_settled(&f->lock);
    int e = 0;
    if (!line && f->start == f->end) {
        sq_file_settle(f);
        e = sq_read_bulk(f->fd, limit, out, &sq_t_u8);
        limit -= sq_vec_len(*out);
    }
    while (!e && limit) {
        if (f->start == f->end) {
            ssize_t n;
            size_t want = sizeof f->buf;
            if (!line && limit < (int64_t)want) want = limit;
            sq_file_settle(f);
            FS_TRY(n, read(f->fd, f->buf, want));
            if (n < 0) e = errno;
#ifdef __wasi__
            struct stat st;
            if (e == EBADF && !fstat(f->fd, &st) && S_ISDIR(st.st_mode)) e = EISDIR; // It opens a folder like a file.
#endif
            if (n <= 0) break;
            f->start = 0;
            f->end = n;
        }
        char *p = f->buf + f->start;
        size_t n = f->end - f->start;
        if ((int64_t)n > limit) n = limit;
        char *lf = line ? memchr(p, '\n', n) : NULL;
        if (lf) n = lf - p + 1;
        sq_vec_own(out, n, &sq_t_u8);
        memcpy((*out)->data + (*out)->len, p, n);
        (*out)->len += n;
        f->start += n;
        limit -= n;
        if (lf) break;
    }
    pthread_mutex_unlock(&f->lock);
    return e;
}

static int sq_file_send(int fd, const char *p, size_t len) {
    while (len) {
        ssize_t n;
        FS_TRY(n, write(fd, p, len > INT_MAX ? INT_MAX : len));
        if (n <= 0) return n ? errno : EIO;
        p += n;
        len -= n;
    }
    return 0;
}

static int32_t sqx_fs__write(SqHandle *h, SqVec *v) {
    SqFile *f = (SqFile *)h;
    sq_lock_settled(&f->lock);
    sq_file_settle(f);
    int e = v ? sq_file_send(f->fd, v->data, v->len) : 0;
    pthread_mutex_unlock(&f->lock);
    return e;
}

static int32_t sqx_fs__seek(SqHandle *h, int64_t to) {
    SqFile *f = (SqFile *)h;
    if (to < 0) return EINVAL;
    sq_lock_settled(&f->lock);
    off_t r;
    FS_TRY(r, lseek(f->fd, to, SEEK_SET));
    int e = r < 0 ? errno : 0;
    if (!e) f->start = f->end = 0;
    pthread_mutex_unlock(&f->lock);
    return e;
}

static int32_t sqx_fs__sync(SqHandle *h) {
    SqFile *f = (SqFile *)h;
    sq_settle(); // Until the disk has it can be long.
    pthread_mutex_lock(&f->lock);
    int r;
    FS_TRY(r, fsync(f->fd));
    int e = r ? errno : 0;
    pthread_mutex_unlock(&f->lock);
    return e;
}

// Whole-file writes can report delayed errors from close.
static int32_t sqx_fs__store(SqStr path, SqVec *v, bool append) {
    char *p = sq_cstr(path);
    if (!p) return EINVAL;
    int fd;
    sq_path_settle(p);
    FS_TRY(fd, open(p, O_CLOEXEC | O_CREAT | O_WRONLY | (append ? O_APPEND : O_TRUNC), 0666));
    int e = fd < 0 ? errno : 0;
    free(p);
    if (e) return e;
    if (v) e = sq_file_send(fd, v->data, v->len);
    if (close(fd) && !e) e = errno;
    return e;
}

static int32_t sqx_fs__atomic(SqStr path, SqVec *v) {
    char *p = sq_cstr(path);
    if (!p) return EINVAL;
    char *slash = strrchr(p, '/');
    size_t n = slash ? (size_t)(slash + 1 - p) : 0;
    char *tmp = sq_alloc(n + 40);
    memcpy(tmp, p, n);
    int fd, r, e = 0;
    struct stat old;
    FS_TRY(r, stat(p, &old));
    bool there = !r;
    do {
        static _Atomic uint64_t serial;
        snprintf(tmp + n, 40, ".sq-%d-%" PRIu64, sq_pid(), atomic_fetch_add(&serial, 1));
        if (!strcmp(tmp, p)) { fd = -1; errno = EEXIST; continue; }
        FS_TRY(fd, open(tmp, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, there ? old.st_mode & 0777 : 0666));
    } while (fd < 0 && errno == EEXIST);
    if (fd < 0) e = errno;
    else {
        if (v) e = sq_file_send(fd, v->data, v->len);
        if (!e && there) FS_TRY(r, fchmod(fd, old.st_mode & 0777)); // Not every disk can.
        if (!e) { sq_settle(); FS_TRY(r, fsync(fd)); if (r) e = errno; }
        if (close(fd) && !e) e = errno;
        if (!e) { FS_TRY(r, rename(tmp, p)); if (r) e = errno; }
        if (e) FS_TRY(r, unlink(tmp));
    }
    free(tmp);
    free(p);
    return e;
}

static int32_t sqx_fs__stat(SqStr path, int64_t *size, double *time, int64_t *kind) {
    char *p = sq_cstr(path);
    if (!p) return EINVAL;
    struct stat st;
    int r;
    FS_TRY(r, stat(p, &st));
    int e = r ? errno : 0;
    free(p);
    if (e) return e;
    *size = st.st_size;
#ifdef __APPLE__
    struct timespec t = st.st_mtimespec;
#else
    struct timespec t = st.st_mtim;
#endif
    *time = (double)t.tv_sec + t.tv_nsec * 1e-9;
    *kind = S_ISREG(st.st_mode) ? 1 : S_ISDIR(st.st_mode) ? 2 : 3;
    return 0;
}

static int sq_fs_visit(int parent, const char *name, int mode, SqStr prefix, SqVec **out, int depth) {
    int r;
    if (depth > 256) return ENAMETOOLONG;
    if (mode && (depth || mode == 2)) {
        struct stat st;
        FS_TRY(r, fstatat(parent, name, &st, AT_SYMLINK_NOFOLLOW));
        if (r) return errno;
        if (!S_ISDIR(st.st_mode)) {
            if (mode == 2) {
                FS_TRY(r, unlinkat(parent, name, 0));
                return r ? errno : 0;
            }
            sq_str_retain(prefix);
            sq_vec_push(out, &prefix, &sq_t_str);
            return 0;
        }
    }
    int fd;
    FS_TRY(fd, openat(parent, name, O_RDONLY | O_CLOEXEC | O_DIRECTORY | (mode ? O_NOFOLLOW : 0)));
    if (fd < 0) return errno;
    DIR *dir;
    do { dir = fdopendir(fd); } while (!dir && errno == EINTR);
    if (!dir) { int e = errno; close(fd); return e; }
    int e = 0;
    for (;;) {
        errno = 0;
        struct dirent *entry = readdir(dir);
        if (!entry) {
            if (errno == EINTR) continue;
            e = errno;
            break;
        }
        const char *s = entry->d_name;
        if (!strcmp(s, ".") || !strcmp(s, "..")) continue;
        SqStr child = SQ_LIT("");
        if (mode != 2) {
            size_t len = strlen(s);
            if (!sq_utf8_ok((const uint8_t *)s, len)) { e = EILSEQ; break; }
            if (depth) child = sq_str_concat(prefix, SQ_LIT("/"));
            sq_str_append(&child, (SqStr){NULL, s, len});
        }
        if (!mode) sq_vec_push(out, &child, &sq_t_str);
        else {
            e = sq_fs_visit(fd, s, mode, child, out, depth + 1);
            sq_str_drop(child);
            if (e) break;
        }
    }
    closedir(dir);
    if (!e && mode == 2) {
        FS_TRY(r, unlinkat(parent, name, AT_REMOVEDIR));
        if (r) e = errno;
    }
    return e;
}

static int32_t sqx_fs__tree(SqStr path, int64_t mode, SqVec **out) {
    char *p = sq_cstr(path);
    if (!p) return EINVAL;
    int parent = AT_FDCWD, e = 0;
    char *name = p;
    if (mode == 2) {
        // Links on the way to it are followed as everywhere. Itself and what is inside are not.
        size_t n = strlen(p);
        while (n > 1 && p[n - 1] == '/') p[--n] = 0;
        char *slash = strrchr(p, '/');
        if (slash) {
            name = slash + 1;
            char keep = *name; // "/x" is in "/".
            if (slash == p) *name = 0; else *slash = 0;
            FS_TRY(parent, open(p, O_DIRECTORY | O_RDONLY | O_CLOEXEC));
            if (parent < 0) e = errno;
            if (slash == p) *name = keep;
        }
        if (!e && (!*name || !strcmp(name, ".") || !strcmp(name, ".."))) e = EINVAL;
    }
    if (!e) e = sq_fs_visit(parent, name, mode, SQ_LIT(""), out, 0);
    if (parent >= 0) close(parent);
    free(p);
    return e;
}

static int sq_fs_copy(const char *p, const char *q) {
    int in, out, r, e = 0;
    sq_path_settle(p);
    sq_path_settle(q);
    FS_TRY(in, open(p, O_RDONLY | O_CLOEXEC));
    if (in < 0) return errno;
    struct stat a, b;
    FS_TRY(r, fstat(in, &a));
    if (r) e = errno;
    else if (S_ISDIR(a.st_mode)) e = EISDIR;
    if (e) { close(in); return e; }
    FS_TRY(out, open(q, O_WRONLY | O_CREAT | O_CLOEXEC, 0666));
    if (out < 0) { e = errno; close(in); return e; }
    FS_TRY(r, fstat(out, &b));
    if (r) e = errno;
    else if (a.st_dev == b.st_dev && a.st_ino == b.st_ino) e = EINVAL;
    else if (S_ISREG(b.st_mode)) {
        FS_TRY(r, ftruncate(out, 0));
        if (r) e = errno;
    }
    while (!e) {
        char buf[16384];
        ssize_t n;
        FS_TRY(n, read(in, buf, sizeof buf));
        if (n < 0) e = errno;
        if (n <= 0) break;
        e = sq_file_send(out, buf, n);
    }
    close(in);
    if (close(out) && !e) e = errno;
    return e;
}

static int sq_fs_mkdir(char *p) {
    if (!*p) return ENOENT;
    for (char *s = p + 1;; s++) {
        if (*s && *s != '/') continue;
        char c = *s;
        *s = 0;
        int r;
        FS_TRY(r, mkdir(p, 0777));
        if (r) {
            if (errno != EEXIST) return errno;
            struct stat st;
            FS_TRY(r, stat(p, &st));
            if (r) return errno;
            if (!S_ISDIR(st.st_mode)) return ENOTDIR;
        }
        if (!c) return 0;
        *s = c;
    }
}

static int32_t sqx_fs__path(SqStr path, SqStr other, int64_t op, SqStr *out) {
    char *p = sq_cstr(path), *q = sq_cstr(other);
    int r = 0, e = 0;
    if (!p || !q) e = EINVAL;
    else switch (op) {
    case 0: e = sq_fs_mkdir(p); break;
    case 1:
        FS_TRY(r, remove(p));
#ifdef __wasi__
        if (r && errno == EPERM) { // What a Mac says about a folder, passed on as it is.
            FS_TRY(r, rmdir(p));
            if (r && errno == ENOTDIR) errno = EPERM; // It was none.
        }
#endif
        break;
    case 2: FS_TRY(r, rename(p, q)); break;
    case 3: e = sq_fs_copy(p, q); break;
    case 4: FS_TRY(r, symlink(p, q)); break;
    case 5: {
        struct stat st;
        FS_TRY(r, stat(p, &st));
        if (!r) FS_TRY(r, chmod(p, (st.st_mode & 07777) | S_IXUSR));
        break;
    }
    case 8: FS_TRY(r, chmod(p, 0444)); break;
    case 6: {
        char buf[PATH_MAX];
        ssize_t n;
        FS_TRY(n, readlink(p, buf, sizeof buf));
        if (n < 0) e = errno;
        else if (n == sizeof buf) e = ENAMETOOLONG;
        else if (!sq_utf8_ok((uint8_t *)buf, n)) e = EILSEQ;
        else { sq_str_drop(*out); *out = sq_str_new(buf, n); }
        break;
    }
    case 7: {
#ifdef __APPLE__
        char tmp[] = "/private/tmp/squid.XXXXXX";
#else
        char tmp[] = "/tmp/squid.XXXXXX";
#endif
        char *dir = sq_mkdtemp(tmp);
        if (!dir) e = errno;
        else { sq_str_drop(*out); *out = sq_str_new(tmp, strlen(tmp)); }
        break;
    }
    }
    if (r) e = errno;
    free(p);
    free(q);
    return e;
}

static bool sqx_fs_is_executable(SqStr path) {
    char *p = sq_cstr(path);
    if (!p) return false;
    int r;
    FS_TRY(r, access(p, X_OK));
    free(p);
    return r == 0;
}

#ifndef __wasi__
#include <sys/file.h>
#include <time.h>
typedef struct { SqHandle h; int fd; } SqFileLock;
static void sq_lock_drop(SqHandle *h) {
    close(((SqFileLock *)h)->fd);
    free(h);
}
static int64_t fs_millis(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}
#endif
static SqHandle *sqx_fs__wait_lock(SqStr path, int64_t ms, int32_t *e) {
#ifdef __wasi__
    *e = ENOTSUP;
    return NULL;
#else
    if (ms < 0 || ms > INT_MAX) { *e = EINVAL; return NULL; }
    char *p = sq_cstr(path);
    if (!p) { *e = EINVAL; return NULL; }
    int fd;
    FS_TRY(fd, open(p, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0600));
    *e = fd < 0 ? errno : 0;
    free(p);
    if (*e) return NULL;
    int64_t end = ms ? fs_millis() + ms : 0;
    bool settled = false;
    for (;;) {
        if (!flock(fd, LOCK_EX | LOCK_NB)) break;
        if (errno == EINTR) continue;
        if (!ms || errno != EWOULDBLOCK) { *e = errno; break; }
        int64_t left = end - fs_millis();
        if (left <= 0 || sq_stopping()) { *e = ETIMEDOUT; break; }
        if (!settled) sq_settle();
        settled = true;
        struct timespec delay = {0, (left < 5 ? left : 5) * 1000000};
        nanosleep(&delay, NULL);
    }
    if (*e) { close(fd); return NULL; }
    SqFileLock *l = sq_handle_new(sizeof *l, sq_lock_drop);
    l->fd = fd;
    return &l->h;
#endif
}
static SqHandle *sqx_fs__lock(SqStr path, int32_t *e) { return sqx_fs__wait_lock(path, 0, e); }
#undef FS_TRY
