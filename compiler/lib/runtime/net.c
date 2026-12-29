#include "squid.h"
#include <netdb.h>
#include <arpa/inet.h>
#include <poll.h>
#include <fcntl.h>
#include <sys/socket.h>

typedef struct {
    SqHandle h;
    int fd;
    /// The descriptor stays open until the last copy is gone, so that no thread is left with a number
    /// that means another file by now. Closing only shuts the connection down.
    _Atomic bool closed;
    _Atomic int ms;
    /// Received and not yet asked for. One thread reads at a time.
    pthread_mutex_t reading;
    char *buf;
    int at, end;
} NetSocket;
enum { NET_ROOM = 16384 };
static void net_drop(SqHandle *h) {
    NetSocket *s = (void *)h;
    if (s->fd >= 0) close(s->fd);
    pthread_mutex_destroy(&s->reading);
    free(s->buf);
    free(s);
}
static SqStr sqx_net__message(int64_t e) {
    const char *p = e < 0 ? gai_strerror((int)(e + 10000)) : strerror((int)e);
    return sq_str_lossy(p, strlen(p));
}
static int net_ms(double s) { return s >= 0 && s <= INT_MAX / 1000.0 ? (s == 0 ? -1 : (int)ceil(s * 1000)) : -2; }
static int net_flags(int fd) {
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 || fcntl(fd, F_SETFL, O_NONBLOCK) < 0) return errno;
    return 0;
}
static int net_wait(int fd, short events, int ms) {
    struct pollfd p = {fd, events, 0};
    int r;
    do r = poll(&p, 1, ms);
    while (r < 0 && errno == EINTR);
    return r > 0 ? 0 : r == 0 ? ETIMEDOUT : errno;
}
static int net_accept(int fd) {
#ifdef __linux__
    return accept4(fd, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
#else
    int c = accept(fd, NULL, NULL);
    if (c >= 0) {
        int e = net_flags(c);
        if (e) {
            close(c);
            errno = e;
            return -1;
        }
    }
    return c;
#endif
}
static SqHandle *net_wrap(int fd, int64_t *code, SqStr *peer) {
    NetSocket *s = sq_handle_new(sizeof *s, net_drop);
    *code = pthread_mutex_init(&s->reading, NULL);
    if (*code) {
        free(s);
        close(fd);
        return NULL;
    }
    s->fd = fd;
    s->ms = -1;
    if (peer) {
        struct sockaddr_storage a;
        socklen_t n = sizeof a;
        char host[NI_MAXHOST];
        if (getpeername(fd, (void *)&a, &n) < 0)
            *code = errno;
        else if (getnameinfo((void *)&a, n, host, sizeof host, NULL, 0, NI_NUMERICHOST))
            *code = EINVAL;
        else {
            sq_str_drop(*peer);
            *peer = sq_str_lossy(host, strlen(host));
        }
    }
    return &s->h;
}
static int net_open(SqStr host, int64_t *port, int ms, bool server, int *out) {
    if ((uint64_t)*port > 65535 || ms == -2) return EINVAL;
    char service[8];
    snprintf(service, sizeof service, "%d", (int)*port);
    char *name = sq_cstr(host);
    if (!name) return EINVAL;
    struct addrinfo hints = {.ai_socktype = SOCK_STREAM, .ai_flags = AI_NUMERICSERV}, *list;
    int e = getaddrinfo(name, service, &hints, &list);
    free(name);
    if (e) return e - 10000;
    e = EADDRNOTAVAIL;
    for (struct addrinfo *a = list; a; a = a->ai_next) {
        int type = SOCK_STREAM;
#ifdef __linux__
        type |= SOCK_CLOEXEC;
#endif
        int fd = socket(a->ai_family, type, 0);
        if (fd < 0) {
            e = errno;
            continue;
        }
        e = net_flags(fd);
        if (!e && server) {
            int one = 1;
            struct sockaddr_storage addr;
            socklen_t n = sizeof addr;
            if (setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one) < 0 ||
                bind(fd, a->ai_addr, a->ai_addrlen) < 0 || listen(fd, SOMAXCONN) < 0 ||
                getsockname(fd, (void *)&addr, &n) < 0)
                e = errno;
            else
                *port = ntohs(addr.ss_family == AF_INET ? ((struct sockaddr_in *)&addr)->sin_port
                                                        : ((struct sockaddr_in6 *)&addr)->sin6_port);
        } else if (!e && connect(fd, a->ai_addr, a->ai_addrlen) < 0) {
            e = errno;
            if (e == EINPROGRESS || e == EINTR) {
                e = net_wait(fd, POLLOUT, ms);
                socklen_t n = sizeof e;
                if (!e && getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &n) < 0) e = errno;
            }
        }
        if (!e) {
            *out = fd;
            break;
        }
        close(fd);
    }
    freeaddrinfo(list);
    return e;
}
static SqHandle *sqx_net__open(SqStr host, int64_t *port, double timeout, bool server, int64_t *code, SqStr *peer) {
    int fd = -1;
    *code = net_open(host, port, net_ms(timeout), server, &fd);
    return *code ? NULL : net_wrap(fd, code, server ? NULL : peer);
}
static SqHandle *sqx_net__accept(SqHandle *h, int64_t *code, SqStr *peer) {
    int fd = ((NetSocket *)h)->fd;
    for (;;) {
        int c = net_accept(fd);
        if (c >= 0) return net_wrap(c, code, peer);
        if (errno == EINTR) continue;
        *code = errno == EAGAIN ? net_wait(fd, POLLIN, -1) : errno;
        if (*code) return NULL;
    }
}
static int64_t sqx_net__timeout(SqHandle *h, double seconds) {
    int ms = net_ms(seconds);
    if (ms == -2) return EINVAL;
    ((NetSocket *)h)->ms = ms;
    return 0;
}
static int64_t sqx_net__close(SqHandle *h) {
    NetSocket *s = (void *)h;
    if (atomic_exchange(&s->closed, true)) return 0;
    return shutdown(s->fd, SHUT_RDWR) < 0 && errno != ENOTCONN ? errno : 0;
}
/// Waits for more once the buffer is used up. Nothing more has come at the end of the stream.
static int net_fill(NetSocket *s) {
    if (s->at < s->end) return 0;
    if (!s->buf) s->buf = sq_alloc(NET_ROOM);
    s->at = s->end = 0;
    for (;;) {
        if (s->closed) return EBADF;
        ssize_t n = recv(s->fd, s->buf, NET_ROOM, 0);
        if (n >= 0) {
            s->end = (int)n;
            return 0;
        }
        if (errno == EINTR) continue;
        int e = errno == EAGAIN ? net_wait(s->fd, POLLIN, s->ms) : errno;
        if (e) return e;
    }
}
static int64_t sqx_net__read(SqHandle *h, int64_t limit, SqVec **data) {
    if (limit <= 0) return EINVAL;
    NetSocket *s = (void *)h;
    pthread_mutex_lock(&s->reading);
    int e = net_fill(s);
    if (!e) {
        int n = limit < s->end - s->at ? (int)limit : s->end - s->at;
        sq_vec_drop(*data, &sq_t_u8);
        *data = sq_bytes_new(s->buf + s->at, n);
        s->at += n;
    }
    pthread_mutex_unlock(&s->reading);
    return e;
}
/// -1 at the end of the stream, -2 when no line ends within `limit`.
static int64_t sqx_net__line(SqHandle *h, int64_t limit, SqStr *line) {
    NetSocket *s = (void *)h;
    SqStr part = {0};
    int64_t e = 0;
    pthread_mutex_lock(&s->reading);
    for (;;) {
        e = net_fill(s);
        if (e) break;
        if (s->at == s->end) {
            if (!part.len) e = -1;
            break;
        }
        char *from = s->buf + s->at, *lf = memchr(from, '\n', s->end - s->at);
        int64_t n = lf ? lf - from : s->end - s->at;
        if (part.len + n > limit) {
            e = -2;
            break;
        }
        sq_str_append(&part, (SqStr){0, from, n});
        s->at += (int)n + (lf != 0);
        if (lf) {
            if (part.len && part.ptr[part.len - 1] == '\r') part.len--;
            break;
        }
    }
    pthread_mutex_unlock(&s->reading);
    if (!e) {
        sq_str_drop(*line);
        *line = sq_str_lossy(part.ptr, part.len);
    }
    sq_str_drop(part);
    return e;
}
static int64_t sqx_net__write(SqHandle *h, SqVec *data) {
    NetSocket *s = (void *)h;
    for (int64_t i = 0; i < sq_vec_len(data);) {
        if (s->closed) return EBADF;
        ssize_t n = send(s->fd, data->data + i, data->len - i, 0);
        if (n > 0) {
            i += n;
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        int e = !n ? EPIPE : errno == EAGAIN ? net_wait(s->fd, POLLOUT, s->ms) : errno;
        if (e) return e;
    }
    return 0;
}
