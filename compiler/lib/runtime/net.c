#include "squid.h"
#include <netdb.h>
#include <arpa/inet.h>
#include <poll.h>
#include <fcntl.h>
#include <sys/socket.h>

typedef struct {
    SqHandle h;
    pthread_mutex_t lock;
    int fd, ms;
} NetSocket;
static void net_drop(SqHandle *h) {
    NetSocket *s = (void *)h;
    if (s->fd >= 0) close(s->fd);
    pthread_mutex_destroy(&s->lock);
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
    *code = pthread_mutex_init(&s->lock, NULL);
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
    NetSocket *s = (void *)h;
    int ms = net_ms(seconds);
    if (ms == -2) return EINVAL;
    pthread_mutex_lock(&s->lock);
    s->ms = ms;
    pthread_mutex_unlock(&s->lock);
    return 0;
}
static int64_t sqx_net__close(SqHandle *h) {
    NetSocket *s = (void *)h;
    int e = 0;
    pthread_mutex_lock(&s->lock);
    if (s->fd >= 0) {
        shutdown(s->fd, SHUT_RDWR);
        if (close(s->fd) < 0) e = errno;
        s->fd = -1;
    }
    pthread_mutex_unlock(&s->lock);
    return e;
}
// Pin the descriptor while another thread may close the stream.
static int net_pin(SqHandle *h, int *fd, int *ms) {
    NetSocket *s = (void *)h;
    pthread_mutex_lock(&s->lock);
    *ms = s->ms;
    do *fd = fcntl(s->fd, F_DUPFD_CLOEXEC, 0);
    while (*fd < 0 && errno == EINTR);
    int e = *fd < 0 ? errno : 0;
    pthread_mutex_unlock(&s->lock);
    return e;
}
static int64_t sqx_net__read(SqHandle *h, int64_t limit, SqVec **data) {
    if (limit <= 0) return EINVAL;
    int fd, ms, e = net_pin(h, &fd, &ms);
    if (e) return e;
    char buf[65536];
    for (;;) {
        ssize_t n = recv(fd, buf, limit > 65536 ? 65536 : limit, 0);
        if (n >= 0) {
            sq_vec_drop(*data, &sq_t_u8);
            *data = sq_bytes_new(buf, n);
            break;
        }
        if (errno == EINTR) continue;
        e = errno == EAGAIN ? net_wait(fd, POLLIN, ms) : errno;
        if (e) break;
    }
    close(fd);
    return e;
}
static int64_t sqx_net__write(SqHandle *h, SqVec *data) {
    int fd, ms, e = net_pin(h, &fd, &ms);
    if (e) return e;
    for (int64_t i = 0; i < sq_vec_len(data);) {
        ssize_t n = send(fd, data->data + i, data->len - i, 0);
        if (n > 0) {
            i += n;
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        e = !n ? EPIPE : errno == EAGAIN ? net_wait(fd, POLLOUT, ms) : errno;
        if (e) break;
    }
    close(fd);
    return e;
}
