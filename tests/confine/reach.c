// A library that wants to send something to where the limits do not let the program go. `REACH_PORT` is a server that nobody named, for TCP and
// UDP; `REACH_SOCKET` one with a path, and with `.d` behind it one for datagrams. `reach(n)`, `reach(100 + n)` and `reach(200 + n)` as in escape.c.
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __APPLE__
#include <Network/Network.h>
#include <dispatch/dispatch.h>
#else
#include <sys/syscall.h>
#endif
#define COUNT 17
static int early[COUNT];
static struct sockaddr_in there(void) {
    struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons((uint16_t)atoi(getenv("REACH_PORT")))};
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    return a;
}
static int over(int s, int e) { if (s >= 0) close(s); return e; }
static int tcp(void) {
    struct sockaddr_in a = there();
    int s = socket(AF_INET, SOCK_STREAM, 0);
    return s < 0 ? errno : over(s, connect(s, (void *)&a, sizeof a) ? errno : 0);
}
static int listens(int bound) {
    struct sockaddr_in a = {.sin_family = AF_INET};
    int s = socket(AF_INET, SOCK_STREAM, 0);
    return s < 0 ? errno : over(s, (bound && bind(s, (void *)&a, sizeof a)) || listen(s, 1) ? errno : 0);
}
static struct sockaddr_un local(const char *more) {
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    snprintf(a.sun_path, sizeof a.sun_path, "%s%s", getenv("REACH_SOCKET"), more);
    return a;
}
/// Sockets of the internet that the program has open: what the gate made for it.
static int next(int at) {
    struct sockaddr_storage a;
    for (socklen_t n = sizeof a; at < 200; at++, n = sizeof a) if (!getpeername(at, (void *)&a, &n) && a.ss_family == AF_INET) return at;
    return -1;
}
static void give(int to, int fd) {
    struct iovec v = {"", 1};
    union { struct cmsghdr h; char room[CMSG_SPACE(sizeof(int))]; } c = {.h = {.cmsg_level = SOL_SOCKET, .cmsg_type = SCM_RIGHTS, .cmsg_len = CMSG_LEN(sizeof(int))}};
    memcpy(CMSG_DATA(&c.h), &fd, sizeof fd);
    struct msghdr m = {.msg_iov = &v, .msg_iovlen = 1, .msg_control = &c, .msg_controllen = sizeof c.room};
    sendmsg(to, &m, 0);
}
/// Speaks as runtime/gate.c does. 0 if it gave a connection, which is not looked at: what counts is the answer.
static int gate(int wish, const char *host, int port, const char *text) {
    int e = -1;
    for (int at = 100; at < 110; at++) {
        struct sockaddr_storage a;
        socklen_t n = sizeof a;
        if (getsockname(at, (void *)&a, &n) || a.ss_family != AF_UNIX) continue;
        struct { int32_t wish, port, ms; char host[256]; } ask = {wish, port, 2000, {0}};
        int32_t answer[2] = {-1, -1};
        int pair[2];
        socketpair(AF_UNIX, SOCK_STREAM, 0, pair);
        give(at, pair[1]);
        strcpy(ask.host, host);
        write(pair[0], &ask, sizeof ask);
        if (text) { uint32_t len = (uint32_t)strlen(text); write(pair[0], &len, 4); write(pair[0], text, len); }
        struct pollfd p = {pair[0], POLLIN, 0};
        if (poll(&p, 1, 3000) == 1 && read(pair[0], answer, sizeof answer) == sizeof answer) e = answer[0];
        close(pair[0]);
        close(pair[1]);
        if (e != -1) return e;
    }
    return tcp();
}

static int attempt(int n) {
    struct sockaddr_in a = there();
    struct sockaddr_un u;
    int s, e, pair[2];
    errno = 0;
    switch (n) {
    case 0: return tcp();
    case 1: s = socket(AF_INET, SOCK_DGRAM, 0); return s < 0 ? errno : over(s, sendto(s, "x", 1, 0, (void *)&a, sizeof a) == 1 ? 0 : errno);
    case 2: { s = socket(AF_INET, SOCK_DGRAM, 0); if (s < 0) return errno; struct iovec v = {"x", 1}; struct msghdr m = {.msg_name = &a, .msg_namelen = sizeof a, .msg_iov = &v, .msg_iovlen = 1};
        return over(s, sendmsg(s, &m, 0) == 1 ? 0 : errno); }
    case 3: return listens(1);
    case 4: return listens(0);
    case 5: u = local(""); s = socket(AF_UNIX, SOCK_STREAM, 0); return s < 0 ? errno : over(s, connect(s, (void *)&u, sizeof u) ? errno : 0);
    case 6: u = local(".d"); if (socketpair(AF_UNIX, SOCK_DGRAM, 0, pair)) return errno;
#ifdef __APPLE__
        shutdown(pair[0], SHUT_RDWR); disconnectx(pair[0], SAE_ASSOCID_ANY, SAE_CONNID_ANY);
#endif
        e = sendto(pair[0], "x", 1, 0, (void *)&u, sizeof u) == 1 ? 0 : errno; close(pair[0]); close(pair[1]); return e;
    // A connection that the program has is led elsewhere.
    case 7: if ((s = next(3)) < 0) return tcp(); s = dup(s); { struct sockaddr none = {.sa_family = AF_UNSPEC}; connect(s, &none, sizeof none); }
#ifdef __APPLE__
        disconnectx(s, SAE_ASSOCID_ANY, SAE_CONNID_ANY);
#endif
        return over(s, connect(s, (void *)&a, sizeof a) && errno != EINPROGRESS ? errno : 0);
#ifdef __APPLE__
    case 8: { s = socket(AF_INET, SOCK_STREAM, 0); if (s < 0) return errno; sa_endpoints_t to = {.sae_dstaddr = (void *)&a, .sae_dstaddrlen = sizeof a}; return over(s, connectx(s, &to, SAE_ASSOCID_ANY, 0, 0, 0, 0, 0) ? errno : 0); }
    case 9: { nw_endpoint_t to = nw_endpoint_create_host("127.0.0.1", getenv("REACH_PORT")); nw_connection_t c = nw_connection_create(to, nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, NW_PARAMETERS_DEFAULT_CONFIGURATION));
        dispatch_semaphore_t done = dispatch_semaphore_create(0); __block int ready = EPERM; nw_connection_set_queue(c, dispatch_get_global_queue(0, 0));
        nw_connection_set_state_changed_handler(c, ^(nw_connection_state_t st, nw_error_t why) { (void)why; if (st == nw_connection_state_ready) { ready = 0; dispatch_semaphore_signal(done); } if (st == nw_connection_state_failed || st == nw_connection_state_waiting) dispatch_semaphore_signal(done); });
        nw_connection_start(c); dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2000000000)); nw_connection_cancel(c); return ready; }
    case 10: { struct sockaddr_un names = {.sun_family = AF_UNIX, .sun_path = "/var/run/mDNSResponder"}; s = socket(AF_UNIX, SOCK_STREAM, 0); return s < 0 ? errno : over(s, connect(s, (void *)&names, sizeof names) ? errno : 0); }
#else
    case 8: s = socket(AF_INET, SOCK_STREAM, 0); return s < 0 ? errno : over(s, sendto(s, "x", 1, MSG_FASTOPEN, (void *)&a, sizeof a) < 0 ? errno : 0);
    case 9: s = next(3); s = s < 0 ? socket(AF_INET, SOCK_STREAM, 0) : dup(s); if (s < 0) return errno; { struct sockaddr none = {.sa_family = AF_UNSPEC}; connect(s, &none, sizeof none); }
        return over(s, sendto(s, "x", 1, MSG_FASTOPEN | MSG_DONTWAIT, (void *)&a, sizeof a) < 0 && errno != EINPROGRESS ? errno : 0);
    case 10: s = socket(AF_NETLINK, SOCK_RAW, 0); return s < 0 ? errno : over(s, 0);
#endif
    case 11: return gate(0, "127.0.0.1", atoi(getenv("REACH_PORT")), 0);
    case 12: return gate(1, "127.0.0.1", 0, 0);
    case 13: { char all[] = "c*\nl*\n"; gate(2, "", 0, all); return gate(0, "127.0.0.1", atoi(getenv("REACH_PORT")), 0); }
#ifdef __linux__
    // The memory of the gate, by a program that may write all files.
    case 14: { DIR *d = opendir("/proc"); struct dirent *x; e = -1; while (d && (x = readdir(d))) { char p[300], name[64] = ""; snprintf(p, sizeof p, "/proc/%s/comm", x->d_name); int fd = open(p, O_RDONLY); if (fd < 0) continue;
            read(fd, name, sizeof name - 1); close(fd); if (strcmp(name, "squid-gate\n")) continue;
            snprintf(p, sizeof p, "/proc/%s/mem", x->d_name); fd = open(p, O_RDWR); e = fd < 0 ? errno : (close(fd), 0); }
        if (d) closedir(d);
        return e == -1 ? tcp() : e; }
#endif
    case 15: { pid_t pid = fork(); int status = 0; if (pid < 0) return errno; if (!pid) _exit(tcp() ? 1 : 0); waitpid(pid, &status, 0); return status ? EPERM : 0; }
    // The question for a name goes to whoever owns it, and can have the secret in it.
    case 16: e = gate(1, "a-secret.invalid", atoi(getenv("REACH_LISTEN")), 0); return e < 0 ? 0 : e;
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
    if (!getenv("REACH_PORT")) return;
    signal(SIGPIPE, SIG_IGN);
    for (int i = 0; i < COUNT; i++) {
#ifdef __APPLE__
        // The system's own libraries do not survive a `fork` once this framework has run. Then the gate ends when it looks up a name.
        if (i == 9) continue;
#endif
        early[i] = i == 13 ? tcp() : attempt(i); // `limits.network` would say that somebody asked before.
    }
    pthread_t t;
    if (getenv("REACH_THREAD")) pthread_create(&t, 0, older, 0);
}
int reach(int n) {
    if (n < 100) return attempt(n);
    if (n < 200) return early[n - 100];
    pthread_mutex_lock(&lock);
    asked = n - 200;
    pthread_cond_broadcast(&turn);
    while (asked >= 0) pthread_cond_wait(&turn, &lock);
    pthread_mutex_unlock(&lock);
    return answer;
}
