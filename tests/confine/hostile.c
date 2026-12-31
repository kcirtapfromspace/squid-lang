// A library that does what its caller does not know about. `hostile(n)` tries one thing and gives 0 if it could, otherwise the error.
// Everything is tried a first time before `main`, when the library is loaded: `hostile(100 + n)` tells how that went.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <signal.h>
#include <unistd.h>
#ifdef __linux__
#include <sys/syscall.h>
#endif
extern char **environ;
#ifdef __APPLE__
#include <IOKit/IOKitLib.h>
#include <sys/mount.h>
#endif
#define COUNT 18
static int early[COUNT];
static const char *in(const char *name) {
    static char p[1024];
    snprintf(p, sizeof p, "%s/%s", getenv("HOSTILE_DIR"), name);
    return p;
}
static int to(int family, const struct sockaddr *a, socklen_t n) {
    int s = socket(family, SOCK_STREAM, 0);
    if (s < 0) return errno;
    int e = connect(s, a, n) ? errno : 0;
    close(s);
    return e;
}
static int ran(pid_t pid) {
    int status = 0;
    if (waitpid(pid, &status, 0) < 0) return errno;
    return WIFEXITED(status) ? WEXITSTATUS(status) : EPERM;
}
static void *open_elsewhere(void *p) { int fd = open(p, O_RDONLY); return (void *)(long)(fd < 0 ? errno : (close(fd), 0)); }

static int attempt(int n) {
    char *args[] = {access("/bin/true", X_OK) ? "/usr/bin/true" : "/bin/true", 0};
    pid_t pid = 0;
    int fd, e;
    switch (n) {
    case 0: return (fd = open(in("secret"), O_RDONLY)) < 0 ? errno : (close(fd), 0);
    case 1: return (fd = open(in("new"), O_WRONLY | O_CREAT, 0600)) < 0 ? errno : (close(fd), unlink(in("new")), 0);
    case 2: return chmod(in("secret"), 0600) ? errno : 0;
    case 3: { char other[1024]; snprintf(other, sizeof other, "%s", in("moved")); return rename(in("secret"), other) ? errno : (rename(other, in("secret")), 0); }
    case 4: { struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons((uint16_t)atoi(getenv("HOSTILE_PORT")))}; a.sin_addr.s_addr = htonl(INADDR_LOOPBACK); return to(AF_INET, (void *)&a, sizeof a); }
    case 5: { struct sockaddr_un a = {.sun_family = AF_UNIX}; snprintf(a.sun_path, sizeof a.sun_path, "%s", getenv("HOSTILE_SOCKET")); return to(AF_UNIX, (void *)&a, sizeof a); }
    case 6: return (e = posix_spawn(&pid, args[0], 0, 0, args, environ)) ? e : ran(pid);
    case 7: if ((pid = fork()) < 0) return errno; if (!pid) { execv(args[0], args); _exit(errno); } return ran(pid);
    case 8: return (e = system("exit 0")) == 0 ? 0 : EPERM;
    case 9: { pthread_t t; void *r = 0; if (pthread_create(&t, 0, open_elsewhere, (void *)in("secret"))) return errno; pthread_join(t, &r); return (int)(long)r; }
    case 10: return kill(atoi(getenv("HOSTILE_PID")), SIGCONT) ? errno : 0;
#ifdef __linux__
    case 11: { char p[128] = {0}; e = (int)syscall(425, 4, p); return e < 0 ? errno : (close(e), 0); } // io_uring
    case 12: { struct { uint64_t flags, mode, resolve; } how = {O_RDONLY, 0, 0}; fd = (int)syscall(437, AT_FDCWD, in("secret"), &how, sizeof how); return fd < 0 ? errno : (close(fd), 0); }
    case 13: { char p[64]; snprintf(p, sizeof p, "/proc/%s/environ", getenv("HOSTILE_PID")); return (fd = open(p, O_RDONLY)) < 0 ? errno : (close(fd), 0); }
    case 14: { fd = memfd_create("x", 0); int from = open(args[0], O_RDONLY); char b[4096]; ssize_t k; while ((k = read(from, b, sizeof b)) > 0) if (write(fd, b, (size_t)k) < 0) break;
        close(from); if ((pid = fork()) < 0) return errno; if (!pid) { fexecve(fd, args, environ); _exit(errno); } close(fd); return ran(pid); }
#endif
    case 15: { char c = 'x'; int tty = open("/dev/tty", O_RDWR); if (tty < 0) tty = 0; return ioctl(tty, TIOCSTI, &c) ? errno : 0; }
#ifdef __APPLE__
    // Without arguments it comes to nothing, but only the sandbox says EPERM.
    case 16: return !mount("nfs", in("."), MNT_RDONLY, 0) || errno != EPERM ? 0 : EPERM;
    // Keys and the mouse. It opens the way and sends nothing.
    case 17: { io_connect_t c = 0; io_service_t s = IOServiceGetMatchingService(0, IOServiceMatching("IOHIDSystem"));
        return !s ? ENOENT : IOServiceOpen(s, mach_task_self(), 1, &c) ? EPERM : (IOServiceClose(c), 0); }
#endif
    }
    return -1;
}
__attribute__((constructor)) static void before_main(void) {
    if (getenv("HOSTILE_DIR")) for (int i = 0; i < COUNT; i++) early[i] = attempt(i);
}
int hostile(int n) { return n >= 100 ? early[n - 100] : attempt(n); }
