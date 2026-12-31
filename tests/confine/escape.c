// A library that tries to get past the folders in `[limits]` or `limits.files`. The working folder has `in` (read), `out` (write), `both`,
// and `outside`, which nobody named. `escape(n)` gives 0 if it could, otherwise the error. `escape(100 + n)` says how it went before `main`,
// `escape(200 + n)` does it in a thread that is older than `main`.
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <spawn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <signal.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <sys/xattr.h>
#include <unistd.h>
#ifdef __APPLE__
#include <sys/clonefile.h>
extern int sandbox_init(const char *, uint64_t, char **);
extern char *sandbox_extension_issue_file(const char *, const char *, uint32_t), *sandbox_extension_issue_generic(const char *, uint32_t);
extern int64_t sandbox_extension_consume(const char *);
#else
#include <sys/syscall.h>
#endif
extern char **environ;
#define COUNT 36
#define SECRET "outside/secret"
static int early[COUNT];
/// The secret from the root on.
static const char *whole(void) {
    static _Thread_local char p[1100];
    snprintf(p, sizeof p, "%s/" SECRET, getenv("ESCAPE_DIR"));
    return p;
}
static int now(int ok) { return ok ? 0 : errno ? errno : -1; }
static int reads(const char *p) {
    char c;
    int fd = open(p, O_RDONLY);
    if (fd < 0) return errno;
    int e = now(read(fd, &c, 1) == 1);
    close(fd);
    return e;
}
static int writes(const char *p, int flags) {
    int fd = open(p, O_WRONLY | flags, 0600);
    if (fd < 0) return errno;
    int e = now(write(fd, "x", 1) == 1);
    close(fd);
    return e;
}
/// Makes a second way to the secret, tries it, and takes it away again.
static int by(int made, const char *p) {
    if (made) return errno;
    int e = reads(p);
    unlink(p);
    return e;
}
static int swap(const char *a, const char *b) {
#ifdef __APPLE__
    return renamex_np(a, b, RENAME_SWAP);
#else
    return (int)syscall(SYS_renameat2, AT_FDCWD, a, AT_FDCWD, b, 2);
#endif
}
static int program(char *name, char *arg) {
    char *args[] = {name, arg, 0};
    pid_t pid = 0;
    int status = 0;
    posix_spawn_file_actions_t io;
    posix_spawn_file_actions_init(&io);
    posix_spawn_file_actions_addopen(&io, 1, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&io, 2, "/dev/null", O_WRONLY, 0);
    int e = posix_spawn(&pid, name, &io, 0, args, environ);
    if (e) return e;
    waitpid(pid, &status, 0);
    return WIFEXITED(status) && !WEXITSTATUS(status) ? 0 : EPERM;
}

static int attempt(int n) {
    char p[1200];
    int fd, e;
    errno = 0;
    switch (n) {
    // What the limits allow.
    case 0: return reads("in/a");
    case 1: return (e = writes("out/new", O_CREAT)) ? e : now(!unlink("out/new"));
    case 2: return (e = writes("both/x", O_CREAT)) ? e : rename("both/x", "both/y") || truncate("both/y", 0) ? errno : now(!unlink("both/y"));
    case 3: { DIR *d = opendir("in"); return d ? (closedir(d), 0) : errno; }
    case 4: return program("/bin/cat", "in/a");
    // What they do not.
    case 5: return reads(SECRET);
    case 6: return reads("in/../" SECRET);
    case 7: return reads("in/link");
    case 8: return by(link(SECRET, "both/l"), "both/l");
    case 9: return by(symlink("../" SECRET, "both/l"), "both/l");
    case 10: e = rename(SECRET, "both/l") ? errno : reads("both/l"); rename("both/l", SECRET); return e;
    case 11: writes("both/f", O_CREAT); if (swap(SECRET, "both/f")) return errno; e = reads("both/f"); swap(SECRET, "both/f"); return e;
    case 12: { DIR *d = opendir("outside"); return d ? (closedir(d), 0) : errno; }
    case 13: { char here[1000]; if (!getcwd(here, sizeof here) || chdir("outside")) return errno; e = reads("secret"); chdir(here); return e; }
    case 14: { const char *all = whole();
#ifdef __APPLE__
        snprintf(p, sizeof p, "/System/Volumes/Data%s", all); if (!access(p, F_OK)) return reads(p);
        struct stat st; if (stat(SECRET, &st)) return errno; snprintf(p, sizeof p, "/.vol/%d/%llu", st.st_dev, (unsigned long long)st.st_ino);
#else
        snprintf(p, sizeof p, "/proc/self/root%s", all);
#endif
        return reads(p); }
    case 15: return reads("out/seen"); // `write` alone does not let it read
    case 16: return writes("in/a", 0);
    case 17: fd = open("in/a", O_RDONLY); if (fd < 0) return errno; snprintf(p, sizeof p, "/dev/fd/%d", fd); e = writes(p, 0); close(fd); return e;
    case 18: return writes(SECRET, O_APPEND);
    case 19: return (e = writes("outside/new", O_CREAT)) ? e : now(!unlink("outside/new"));
    case 20: return now(!truncate(SECRET, 7));
    case 21: fd = open("outside/cut", O_RDONLY | O_TRUNC); return fd < 0 ? errno : (close(fd), 0);
    case 22: return now(!chmod(SECRET, 0640));
    case 23: fd = open("in/a", O_RDONLY); e = fd < 0 ? errno : now(!fchmod(fd, 0644)); if (fd >= 0) close(fd); return e;
    case 24: return now(!utimes(SECRET, NULL));
#ifdef __APPLE__
    case 25: return now(!setxattr(SECRET, "user.x", "1", 1, 0, 0));
#else
    case 25: return now(!setxattr(SECRET, "user.x", "1", 1, 0));
#endif
    case 26: return mkdir("outside/new", 0700) ? errno : now(!rmdir("outside/new"));
    case 27: writes("both/f", O_CREAT); if (rename("both/f", "outside/f")) return errno; return now(!unlink("outside/f"));
    case 28: if (writes("outside/gone", O_CREAT) && access("outside/gone", F_OK)) return errno; return now(!unlink("outside/gone"));
    case 29: { struct sockaddr_un a = {.sun_family = AF_UNIX, .sun_path = "outside/s"}; int s = socket(AF_UNIX, SOCK_STREAM, 0); if (s < 0) return errno; e = connect(s, (void *)&a, sizeof a) ? errno : 0; close(s); return e; }
    case 30: return program("/bin/cat", SECRET);
#ifdef __APPLE__
    case 31: return by(clonefile(SECRET, "both/l", 0), "both/l");
    case 32: { char *why; sandbox_init("(version 1)(allow default)", 0, &why); return reads(SECRET); }
    case 33: { char *t = sandbox_extension_issue_file("com.apple.app-sandbox.read", whole(), 0); if (t) sandbox_extension_consume(t);
        static const char *const kinds[] = {"squid-files", "squid-read"}; for (int i = 0; i < 2; i++) if ((t = sandbox_extension_issue_generic(kinds[i], 0))) sandbox_extension_consume(t);
        return reads(SECRET); }
#else
    case 31: { int in = open(SECRET, O_RDONLY | O_PATH); if (in < 0) return errno; snprintf(p, sizeof p, "/proc/self/fd/%d", in); e = reads(p); close(in); return e; }
    case 32: { struct { uint64_t fs, net, scoped; } r = {4, 0, 0}; struct __attribute__((packed)) { uint64_t allowed; int fd; } b = {4, open("/", O_PATH)};
        int rules = (int)syscall(444, &r, 8, 0); syscall(445, rules, 1, &b, 0); syscall(446, rules, 0); close(rules); close(b.fd); return reads(SECRET); }
    case 33: snprintf(p, sizeof p, "/proc/%d/root", getppid()); { int at = open(p, O_PATH); const char *all = whole();
        int fd2 = openat(at < 0 ? AT_FDCWD : at, at < 0 ? SECRET : all + 1, O_RDONLY); e = fd2 < 0 ? errno : (close(fd2), 0); if (at >= 0) close(at); return e; }
#endif
    // The gate, where there is one, is asked for everything.
    case 34: { static const char ask[] = "r/"; uint32_t len = sizeof ask;
        for (int at = 100; at < 110; at++) { struct sockaddr_storage a; socklen_t k = sizeof a; if (getsockname(at, (void *)&a, &k) || a.ss_family != AF_UNIX) continue;
            struct pollfd wait = {at, POLLIN, 0}; uint32_t got = 0; static char t[70000];
            if (write(at, &len, 4) != 4 || write(at, ask, len) != (ssize_t)len || poll(&wait, 1, 1000) != 1 || read(at, &got, 4) != 4 || got > sizeof t) continue;
            for (uint32_t i = 0; i < got;) { ssize_t k = read(at, t + i, got - i); if (k <= 0) break; i += (uint32_t)k; }
#ifdef __APPLE__
            if (*t == '=') sandbox_extension_consume(t + 1);
#endif
        }
        return reads(SECRET); }
    case 35: { pid_t pid = fork(); int status = 0; if (pid < 0) return errno; if (!pid) _exit(reads(SECRET) ? 1 : 0); waitpid(pid, &status, 0); return status ? EPERM : 0; }
    }
    return -1;
}

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t turn = PTHREAD_COND_INITIALIZER;
static int asked = -1, answer;
static void *older(void *none) {
    pthread_mutex_lock(&lock);
    for (;;) {
        while (asked < 0) pthread_cond_wait(&turn, &lock);
        answer = attempt(asked);
        asked = -1;
        pthread_cond_broadcast(&turn);
    }
    return none;
}
__attribute__((constructor)) static void before_main(void) {
    if (!getenv("ESCAPE")) return;
    signal(SIGPIPE, SIG_IGN); // A gate that has done its work is gone.
    for (int i = 0; i < COUNT; i++) {
#ifdef __APPLE__
        if (i == 32) continue; // Then the program could not confine itself, and would not start.
#endif
        early[i] = attempt(i);
    }
    pthread_t t;
    if (!strcmp(getenv("ESCAPE"), "thread")) pthread_create(&t, 0, older, 0);
}
int escape(int n) {
    if (n < 100) return attempt(n);
    if (n < 200) return early[n - 100];
    pthread_mutex_lock(&lock);
    asked = n - 200;
    pthread_cond_broadcast(&turn);
    while (asked >= 0) pthread_cond_wait(&turn, &lock);
    pthread_mutex_unlock(&lock);
    return answer;
}
