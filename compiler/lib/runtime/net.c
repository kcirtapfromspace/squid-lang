#include "squid.h"
#include <netdb.h>
#include <arpa/inet.h>
#include <poll.h>
#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/socket.h>

typedef struct {
    SqHandle h;
    int fd;
#ifdef SQ_TLS
    CURL *tls;
    struct curl_slist *route;
    pthread_mutex_t io;
#endif
    /// The descriptor stays open until the last copy is gone, so that no thread is left with a number
    /// that means another file by now. Closing only shuts the connection down.
    _Atomic bool closed;
    _Atomic int ms;
    /// One thread reads at a time, and one writes.
    pthread_mutex_t reading, writing;
    /// Received and not yet asked for: from `at` to `end`.
    char *buf;
    int64_t at, end, room;
} NetSocket;
enum { NET_ROOM = 16384 };
static void net_drop(SqHandle *h) {
    NetSocket *s = (void *)h;
#ifdef SQ_TLS
    if (s->tls) {
        tls_cleanup(s->tls);
        curl_slist_free_all(s->route);
        pthread_mutex_destroy(&s->io);
    } else
#endif
    if (s->fd >= 0) close(s->fd);
    pthread_mutex_destroy(&s->reading);
    pthread_mutex_destroy(&s->writing);
    free(s->buf);
    free(s);
}
static SqStr sqx_net__message(int64_t e) {
    char buf[256];
    const char *p = e < 0 ? gai_strerror((int)(e + 10000)) : sq_errno_text((int)e, buf, sizeof buf);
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
    if (sq_group) {
        double end = sq_seconds() + ms * .001;
        for (;;) {
            if (sq_stopping()) return ETIMEDOUT;
            r = poll(&p, 1, sq_slice(ms));
            if (r > 0) return 0;
            if (r < 0 && errno != EINTR) return errno;
            if (ms >= 0) {
                double left = end - sq_seconds();
                if (left <= 0) return ETIMEDOUT;
                ms = (int)ceil(left * 1000);
            }
        }
    }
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
    if (!*code) {
        *code = pthread_mutex_init(&s->writing, NULL);
        if (*code) pthread_mutex_destroy(&s->reading);
    }
    if (*code) {
        free(s);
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
/// Bytes that were sent and that the other side has not received yet.
static int net_unsent(int fd) {
    int n = 0;
#ifdef __APPLE__
    socklen_t size = sizeof n;
    getsockopt(fd, SOL_SOCKET, SO_NWRITE, &n, &size);
#else
    ioctl(fd, TIOCOUTQ, &n);
#endif
    return n;
}
static int net_open(SqStr host, int64_t *port, int ms, bool server, int *out) {
    if ((uint64_t)*port > 65535 || ms == -2) return EINVAL;
    if (!server && sq_stopping()) return ETIMEDOUT;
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
        if (!server && sq_stopping()) { e = ETIMEDOUT; break; }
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
    if (*code) return NULL;
    SqHandle *h = net_wrap(fd, code, server ? NULL : peer);
    if (!h) close(fd);
    return h;
}
#ifdef SQ_TLS
// Only host names and bare IP addresses may enter the URL and CONNECT_TO rule.
static bool net_host(SqStr host, char out[260]) {
    if (!host.len || host.len > 255) return false;
    char name[256];
    memcpy(name, host.ptr, host.len);
    name[host.len] = 0;
    if (strlen(name) != (size_t)host.len) return false;
    if (strchr(name, ':')) {
        struct in6_addr addr;
        if (inet_pton(AF_INET6, name, &addr) != 1) return false;
        snprintf(out, 260, "[%s]", name);
    } else {
        if (strspn(name, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.") != strlen(name))
            return false;
        strcpy(out, name);
    }
    return true;
}
static SqHandle *sqx_net__tls(SqStr host, int64_t port, double timeout, SqStr ca, SqStr server,
                              int64_t *code, SqStr *peer, SqStr *error) {
    char dest[260], name[260], url[288], rule[288];
    if (port < 1 || port > 65535 || !net_host(host, dest) || !net_host(server.len ? server : host, name)) {
        *code = EINVAL;
        return NULL;
    }
    snprintf(url, sizeof url, "https://%s:%d/", name, (int)port);
    snprintf(rule, sizeof rule, "::%s:%d", dest, (int)port);
    struct curl_slist *route = curl_slist_append(NULL, rule);
    if (!route) sq_trap(0, "out of memory");
    int fd;
    CURL *tls = tls_connect(url, net_ms(timeout), ca, route, &fd, error);
    NetSocket *s = tls ? (void *)net_wrap(fd, code, peer) : NULL;
    if (s) {
        int e = pthread_mutex_init(&s->io, NULL);
        if (!e) {
            s->tls = tls;
            s->route = route;
            return &s->h;
        }
        *code = e;
        s->fd = -1;
        sq_handle_drop(&s->h);
    }
    if (tls) tls_cleanup(tls);
    curl_slist_free_all(route);
    return NULL;
}

static ssize_t net_tls_io(NetSocket *s, void *buf, size_t len, bool writing) {
    size_t n = 0;
    pthread_mutex_lock(&s->io);
    CURLcode rc = writing ? tls_send(s->tls, buf, len, &n) : curl_easy_recv(s->tls, buf, len, &n);
    pthread_mutex_unlock(&s->io);
    if (!rc) return (ssize_t)n;
    errno = rc == CURLE_AGAIN ? EAGAIN : EIO;
    return -1;
}
#endif
static SqHandle *sqx_net__accept(SqHandle *h, int64_t *code, SqStr *peer) {
    int fd = ((NetSocket *)h)->fd;
    for (;;) {
        int c = net_accept(fd);
        if (c >= 0) {
            SqHandle *s = net_wrap(c, code, peer);
            if (!s) close(c);
            if (!*code || !s) return s;
            // The client is gone again. That says nothing about the next one.
            sq_handle_drop(s);
            *code = 0;
            continue;
        }
        if (errno == EINTR || errno == ECONNABORTED) continue;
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
/// Waits for more, and puts it behind what is there. Nothing more has come at the end of the stream.
static int net_more(NetSocket *s) {
    if (s->at == s->end) s->at = s->end = 0;
    if (s->end == s->room && s->at) {
        s->end -= s->at;
        memmove(s->buf, s->buf + s->at, s->end);
        s->at = 0;
    } else if (s->end == s->room) {
        s->room = s->room ? s->room * 2 : NET_ROOM;
        s->buf = sq_realloc(s->buf, s->room);
    }
    for (;;) {
        if (s->closed) return EBADF;
        ssize_t n;
#ifdef SQ_TLS
        if (s->tls) n = net_tls_io(s, s->buf + s->end, s->room - s->end, false);
        else
#endif
        n = recv(s->fd, s->buf + s->end, s->room - s->end, 0);
        if (n >= 0) {
            s->end += n;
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
    int e = s->at < s->end ? 0 : net_more(s);
    if (!e) {
        int64_t n = limit < s->end - s->at ? limit : s->end - s->at;
        sq_vec_drop(*data, &sq_t_u8);
        *data = sq_bytes_new(s->buf + s->at, n);
        s->at += n;
    }
    pthread_mutex_unlock(&s->reading);
    return e;
}
/// -1 at the end of the stream, -2 when no line ends within `limit`. What has come of a line stays in the
/// buffer until the rest is there, so that nothing is lost when time runs out in the middle.
static int64_t sqx_net__line(SqHandle *h, int64_t limit, SqStr *line) {
    NetSocket *s = (void *)h;
    int64_t e = 0, n = 0;
    char *lf = NULL;
    pthread_mutex_lock(&s->reading);
    for (;;) {
        int64_t have = s->end - s->at;
        if (have > n) lf = memchr(s->buf + s->at + n, '\n', have - n);
        n = lf ? lf - s->buf - s->at : have;
        if (n > limit) e = -2;
        if (e || lf) break;
        e = net_more(s);
        if (e || s->end - s->at == have) break; // The end of the stream ends a line too.
    }
    if (!e && !lf && !n) e = -1;
    if (!e) {
        char *from = s->buf + s->at;
        sq_str_drop(*line);
        *line = sq_str_lossy(from, lf && n && from[n - 1] == '\r' ? n - 1 : n);
        s->at += n + (lf != NULL);
    }
    pthread_mutex_unlock(&s->reading);
    return e;
}
/// Another thread's bytes wait until all of `data` is out.
static int64_t sqx_net__write(SqHandle *h, SqVec *data) {
    NetSocket *s = (void *)h;
    int e = 0;
    pthread_mutex_lock(&s->writing);
    for (int64_t i = 0; !e && i < sq_vec_len(data);) {
        ssize_t n = 0;
        if (!s->closed) {
#ifdef SQ_TLS
            if (s->tls) n = net_tls_io(s, data->data + i, data->len - i, true);
            else
#endif
            n = send(s->fd, data->data + i, data->len - i, 0);
        }
        if (n > 0) i += n;
        else if (s->closed) e = EBADF;
        else if (!n) e = EPIPE;
        else if (errno == EAGAIN) e = net_wait(s->fd, POLLOUT, s->ms);
        else if (errno != EINTR) e = errno;
    }
#ifdef SQ_TLS
    // A pending TLS record must never be retried with different bytes.
    if (e && s->tls) sqx_net__close(h);
#endif
    pthread_mutex_unlock(&s->writing);
    return e;
}
