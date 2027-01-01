#include "squid.h"
// ---- the gate: a second, small process that the program starts before it gives anything up. docs/confinement.md
//
// It does for the program what the kernel no longer lets the program do itself, as far as the limits name it. It hands over
// what it made, and never more than that; what it is asked comes from code that nobody trusts.
#define SQ_GATE 1
#include <fcntl.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <sys/wait.h>
#ifdef __APPLE__
#include <libproc.h>
#include <mach/mach.h>
extern char *sandbox_extension_issue_file_to_process(const char *kind, const char *path, uint32_t flags, audit_token_t to);
/// Who may use the extensions.
static audit_token_t sq_gate_program;
#else
#include <sys/prctl.h>
#include <sys/syscall.h>
#ifndef SYS_close_range
#define SYS_close_range 436
#endif
#endif

/// The program's ends of the sockets between it and its gates: one for connections, and on a Mac one for files.
static int sq_gate_net = -1;
SQ_UNUSED static int sq_gate_files = -1;
static void sq_confine_now(uint32_t may, char **env);
static char sq_limit_next(const char **at, char *out);

/// Half of the limits hold and the rest cannot: nobody asked for that program.
SQ_UNUSED static _Noreturn void sq_gate_stop(const char *why) {
    fprintf(stderr, "error: the program stops, because it is held to a part of its limits only: %s\n", why);
    _exit(1);
}

static bool sq_gate_all(int fd, void *p, size_t n, bool put) {
    for (char *at = p; n;) {
        const ssize_t k = put ? write(fd, at, n) : read(fd, at, n);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) return false;
        at += k;
        n -= (size_t)k;
    }
    return true;
}
/// A text is its length and then its bytes.
SQ_UNUSED static bool sq_gate_put(int fd, const char *text, size_t n) {
    uint32_t len = (uint32_t)n;
    return sq_gate_all(fd, &len, sizeof len, true) && sq_gate_all(fd, (void *)(uintptr_t)text, n, true);
}
/// With a zero after it, which is not counted.
SQ_UNUSED static char *sq_gate_get(int fd, size_t most, size_t *n) {
    uint32_t len;
    if (!sq_gate_all(fd, &len, sizeof len, false) || len > most) return NULL;
    char *p = sq_alloc((size_t)len + 1);
    p[len] = 0;
    if (sq_gate_all(fd, p, len, false)) { *n = len; return p; }
    free(p);
    return NULL;
}
/// A descriptor travels beside the bytes, if there is one.
static bool sq_gate_give(int to, void *p, size_t n, int fd, int flags) {
    struct iovec v = {p, n};
    union { struct cmsghdr h; char room[CMSG_SPACE(sizeof(int))]; } c;
    memset(&c, 0, sizeof c);
    struct msghdr m = {.msg_iov = &v, .msg_iovlen = 1};
    if (fd >= 0) {
        c.h.cmsg_level = SOL_SOCKET;
        c.h.cmsg_type = SCM_RIGHTS;
        c.h.cmsg_len = CMSG_LEN(sizeof fd);
        memcpy(CMSG_DATA(&c.h), &fd, sizeof fd);
        m.msg_control = &c;
        m.msg_controllen = sizeof c.room;
    }
    ssize_t k;
    do k = sendmsg(to, &m, flags);
    while (k < 0 && errno == EINTR);
    return k == (ssize_t)n;
}
static ssize_t sq_gate_take(int from, void *p, size_t n, int *fd) {
    struct iovec v = {p, n};
    union { struct cmsghdr h; char room[CMSG_SPACE(sizeof(int))]; } c;
    struct msghdr m = {.msg_iov = &v, .msg_iovlen = 1, .msg_control = &c, .msg_controllen = sizeof c.room};
    ssize_t k;
    do k = recvmsg(from, &m, 0);
    while (k < 0 && errno == EINTR);
    *fd = -1;
    if (k > 0 && m.msg_controllen >= sizeof c.h && c.h.cmsg_type == SCM_RIGHTS) memcpy(fd, CMSG_DATA(&c.h), sizeof *fd);
    if (*fd >= 0) fcntl(*fd, F_SETFD, FD_CLOEXEC);
    return k;
}

#ifdef __APPLE__
/// Extensions for the paths that the program asks for, which only it can use. Once: a second time would undo what the first gave up.
static void sq_gate_serve_files(int fd) {
    size_t n, len = 1;
    char *text = sq_gate_get(fd, 1 << 16, &n), *out = sq_alloc(1);
    if (!text) return;
    *out = '=';
    for (const char *at = text; at < text + n; at += strlen(at) + 1) {
        char *real = realpath(at + 1, NULL);
        char *token = real ? sandbox_extension_issue_file_to_process(*at == 'r' ? "squid-read" : "squid-write", real, 0, sq_gate_program) : NULL;
        free(real);
        if (!token) {
            char wrong[1200];
            sq_gate_put(fd, wrong, (size_t)snprintf(wrong, sizeof wrong, "!%s: %.1000s: %s", *at == 'r' ? "read" : "write", at + 1, strerror(errno)));
            return;
        }
        const size_t k = strlen(token) + 1;
        out = sq_realloc(out, len + k);
        memcpy(out + len, token, k);
        len += k;
        free(token);
    }
    sq_gate_put(fd, out, len);
}
#endif

/// What `[limits]` allows, and later what `limits.network` leaves of it. Only what all of them name is allowed.
static const char *sq_gate_lists[2];
static _Atomic int sq_gate_count;
typedef enum { SQ_ASK_CONNECT, SQ_ASK_LISTEN, SQ_ASK_LESS } SqGateWish;
typedef struct { int32_t wish, port, ms; char host[256]; } SqGateAsk;
typedef struct { int32_t code, port; } SqGateAnswer;

/// An address that is a number, read by the same function that `sq_dial_here` connects with.
static bool sq_gate_number(const char *x, struct sockaddr_in6 *out) {
    struct addrinfo number = {.ai_flags = AI_NUMERICHOST, .ai_socktype = SOCK_STREAM}, *list;
    if (getaddrinfo(x, NULL, &number, &list)) return false;
    memset(out, 0, sizeof *out);
    memcpy(out, list->ai_addr, list->ai_addrlen < sizeof *out ? list->ai_addrlen : sizeof *out);
    freeaddrinfo(list);
    return true;
}
/// The same name, or the same number however it is written. What a name stands for has no part in it.
static bool sq_gate_same(char *a, char *b) {
    struct sockaddr_in6 x, y;
    size_t n = strlen(a), m = strlen(b);
    if (n > 1 && a[n - 1] == '.') a[--n] = 0;
    if (m > 1 && b[m - 1] == '.') b[--m] = 0;
    return !strcasecmp(a, b) || (sq_gate_number(a, &x) && sq_gate_number(b, &y) && !memcmp(&x, &y, sizeof x));
}
static bool sq_gate_allows(const SqGateAsk *ask) {
    static const char kinds[] = {'c', 'l'};
    for (int i = 0; i < sq_gate_count; i++) {
        const char *at = sq_gate_lists[i];
        char x[SQ_LIMITS_ROOM], k, asked[256];
        bool found = false;
        while (!found && (k = sq_limit_next(&at, x))) {
            if (k != kinds[ask->wish]) continue;
            char *colon = strrchr(x, ':'), *host = x;
            if (!strcmp(x, "*")) found = true;
            else if (atoi(colon ? colon + 1 : x) != ask->port) continue;
            else if (!colon) found = true;
            else {
                *colon = 0;
                if (*host == '[') { host++; colon[-1] = 0; }
                memcpy(asked, ask->host, sizeof asked);
                found = !strcmp(host, "*") || sq_gate_same(host, asked);
            }
        }
        if (!found) return false;
    }
    return true;
}

/// An address, or `localhost`. Any other name to listen on would be a question to whoever answers for it, with the program's own text in it.
static bool sq_gate_own(const char *host) {
    struct sockaddr_in6 x;
    return !strcasecmp(host, "localhost") || sq_gate_number(host, &x);
}

static _Atomic int sq_gate_busy;
static void *sq_gate_talk(void *p) {
    const int fd = (int)(intptr_t)p;
    SqGateAsk ask;
    SqGateAnswer answer = {EPERM, 0};
    int made = -1;
    if (sq_gate_all(fd, &ask, sizeof ask, false)) {
        ask.host[sizeof ask.host - 1] = 0;
        answer.port = ask.port;
        if (ask.wish == SQ_ASK_LESS) {
            size_t n;
            static pthread_mutex_t one = PTHREAD_MUTEX_INITIALIZER;
            char *list = sq_gate_get(fd, SQ_LIMITS_ROOM, &n);
            pthread_mutex_lock(&one);
            // Once: the program can tell that somebody asked before.
            if (list && sq_gate_count < 2) {
                sq_gate_lists[1] = list;
                sq_gate_count = 2;
                answer.code = 0;
            }
            pthread_mutex_unlock(&one);
        } else if ((ask.wish == SQ_ASK_CONNECT || ask.wish == SQ_ASK_LISTEN) && ask.port >= 0 && ask.port <= 65535) {
            answer.code = sq_gate_allows(&ask) && (ask.wish == SQ_ASK_CONNECT || sq_gate_own(ask.host)) ? sq_dial_here(ask.host, &answer.port, ask.ms, ask.wish == SQ_ASK_LISTEN, &made) : SQ_LIMITED;
            // It may have become less while this waited for an answer.
            if (made >= 0 && !sq_gate_allows(&ask)) { close(made); made = -1; answer.code = SQ_LIMITED; }
        }
        sq_gate_give(fd, &answer, sizeof answer, made, 0);
        // Until the program has it, and closes its end: a Mac can lose a descriptor on its way when the sender closes it.
        char c;
        while (read(fd, &c, 1) < 0 && errno == EINTR) {}
    }
    if (made >= 0) close(made);
    close(fd);
    sq_gate_busy--;
    return NULL;
}
/// Every wish comes on a socket of its own, so that nobody waits for the slow connection of another thread.
static void sq_gate_serve_net(int fd) {
    extern char **environ;
    // What it needs is the network, and what it takes to look up a name.
    sq_confine_now(SQ_MAY_NET | SQ_HAS_C, environ);
#ifdef __linux__
    prctl(PR_SET_NAME, "squid-gate", 0, 0, 0);
#endif
    pthread_attr_t small;
    pthread_attr_init(&small);
    pthread_attr_setstacksize(&small, 256 << 10);
    pthread_attr_setdetachstate(&small, PTHREAD_CREATE_DETACHED);
    for (;;) {
        char c;
        int got;
        // Too many at once wait, but not for longer than the program lives. To send nothing fails when there is nobody.
        while (sq_gate_busy >= 512) {
            if (send(fd, "", 0, 0) < 0) return;
            usleep(1000);
        }
        if (sq_gate_take(fd, &c, 1, &got) <= 0) return;
        if (got < 0) continue;
        pthread_t t;
        sq_gate_busy++;
        if (pthread_create(&t, &small, sq_gate_talk, (void *)(intptr_t)got)) {
            SqGateAnswer no = {EAGAIN, 0};
            sq_gate_busy--;
            sq_gate_give(got, &no, sizeof no, -1, 0);
            close(got);
        }
    }
}

/// Everything from 3 on. One by one it takes 10 ms, as a program may have a million open.
static void sq_gate_close_all_but(int kept) {
#ifdef __APPLE__
    struct proc_fdinfo open[1024];
    const int n = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, open, sizeof open) / (int)sizeof *open;
    for (int i = 0; i < n; i++) if (open[i].proc_fd > 2 && open[i].proc_fd != kept) close(open[i].proc_fd);
    if (n > 0 && n < 1024) return;
#else
    if ((kept == 3 || !syscall(SYS_close_range, 3, kept - 1, 0)) && !syscall(SYS_close_range, kept + 1, ~0u, 0)) return;
#endif
    for (int i = 3, end = (int)sysconf(_SC_OPEN_MAX); i < end; i++) if (i != kept) close(i);
}

/// Starts it, for as long as the program has its end of the socket. Twice `fork`, so that the program has no child that it does not know.
static bool sq_gate_start(void (*serve)(int), int *wire) {
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair)) return false;
    // Not where the program or somebody that it starts would look for its input.
    *wire = fcntl(pair[0], F_DUPFD_CLOEXEC, 100);
    bool ready = *wire >= 0;
#ifdef __APPLE__
    mach_msg_type_number_t words = TASK_AUDIT_TOKEN_COUNT;
    ready = ready && !task_info(mach_task_self(), TASK_AUDIT_TOKEN, (task_info_t)&sq_gate_program, &words);
#endif
    const pid_t child = ready ? fork() : -1;
    if (!child) {
#ifdef __linux__
        // Nobody opens its memory, from its first moment on.
        prctl(PR_SET_DUMPABLE, 0, 0, 0, 0);
#endif
        const pid_t second = fork();
        if (second) _exit(second < 0);
        setsid();
        signal(SIGPIPE, SIG_IGN);
        // Nobody waits for an end of a pipe that the gate still holds.
        const int nothing = open("/dev/null", O_RDWR), channel = dup2(pair[1], 3 + (pair[1] == 3));
        for (int i = 0; i < 3; i++) dup2(nothing, i);
        sq_gate_close_all_but(channel);
        if (chdir("/")) _exit(1);
        serve(channel);
        _exit(0);
    }
    close(pair[0]);
    close(pair[1]);
    int status = 1;
    while (child > 0 && waitpid(child, &status, 0) < 0 && errno == EINTR) {}
    if (child > 0 && !status) return true;
    if (*wire >= 0) close(*wire);
    *wire = -1;
    return false;
}

/// The program's side. Gives an errno, or what the gate said. `most`: how many milliseconds it may take in all, below 0 for no limit.
static int sq_gate_ask(SqGateAsk *ask, const char *text, int most, SqGateAnswer *answer, int *made) {
    int pair[2], e = 0;
    // Without a gate, nothing is allowed.
    if (sq_gate_net < 0) return SQ_LIMITED;
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair)) return errno;
    for (int i = 0; i < 2; i++) fcntl(pair[i], F_SETFD, FD_CLOEXEC);
    const double until = sq_seconds() + most / 1000.0;
    sq_settle(); // The gate takes its time, and before that there may be no room.
    // When very many ask at once there may be no room.
    while (!e && !sq_gate_give(sq_gate_net, "", 1, pair[1], MSG_DONTWAIT)) {
        e = errno != EAGAIN && errno != ENOBUFS ? EPIPE : sq_stopping() || (most >= 0 && sq_seconds() >= until) ? ETIMEDOUT : 0;
        if (!e) usleep(1000);
    }
    if (!e && (!sq_gate_all(pair[0], ask, sizeof *ask, true) || (text && !sq_gate_put(pair[0], text, strlen(text))))) e = EPIPE;
    // The other end stays open here for the same reason as there. So the end of the gate shows on the first socket.
    struct pollfd p[2] = {{pair[0], POLLIN, 0}, {sq_gate_net, POLLIN, 0}};
    while (!e) {
        const double left = until - sq_seconds();
        const int n = poll(p, 2, sq_slice(most < 0 ? -1 : left > 0 ? (int)(left * 1000) + 1 : 0));
        if (sq_stopping() || (!n && most >= 0 && sq_seconds() >= until)) { e = ETIMEDOUT; break; }
        if (!n || (n < 0 && errno == EINTR)) continue;
        if (n > 0 && p[0].revents) {
            if (sq_gate_take(pair[0], answer, sizeof *answer, made) != sizeof *answer) e = EPIPE;
            break;
        }
        e = EPIPE;
    }
    close(pair[0]);
    close(pair[1]);
    return e ? e : answer->code;
}
static int sq_gate_open(const char *host, int *port, int ms, bool all, bool server, int *out) {
    SqGateAsk ask = {server ? SQ_ASK_LISTEN : SQ_ASK_CONNECT, *port, ms, {0}};
    SqGateAnswer answer = {0, 0};
    if (strlen(host) >= sizeof ask.host) return EINVAL;
    memcpy(ask.host, host, strlen(host));
    const int e = sq_gate_ask(&ask, NULL, all ? ms : -1, &answer, out);
    if (!e) *port = answer.port;
    return !e && *out < 0 ? EMFILE : e;
}
