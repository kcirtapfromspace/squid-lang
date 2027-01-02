#include "squid.h"
// ---- a TCP connection to a host, or a socket that listens there
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <sys/socket.h>
#define SQ_DIAL 1

/// Until `fd` is connected. The gate never stops: it is in no group of tasks.
static int sq_dial_wait(int fd, int ms) {
    struct pollfd p = {fd, POLLOUT, 0};
    sq_settle();
    const double until = sq_seconds() + ms / 1000.0;
    for (;;) {
        if (sq_stopping()) return ETIMEDOUT;
        const double left = until - sq_seconds();
        const int n = poll(&p, 1, sq_slice(ms < 0 ? -1 : left > 0 ? (int)(left * 1000) + 1 : 0));
        if (n > 0) return 0;
        if (n < 0 && errno != EINTR) return errno;
        if (ms >= 0 && sq_seconds() >= until) return ETIMEDOUT;
    }
}
/// 0, an errno, or what `getaddrinfo` said less 10,000. `ms` is for each address, below 0 for no limit.
static int sq_dial_here(const char *name, int *port, int ms, bool server, int *out) {
    char service[8];
    snprintf(service, sizeof service, "%d", *port);
    struct addrinfo hints = {.ai_socktype = SOCK_STREAM, .ai_flags = AI_NUMERICSERV}, *list;
    sq_settle(); // Looking a name up can take seconds.
    int e = getaddrinfo(name, service, &hints, &list);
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
        e = fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 || fcntl(fd, F_SETFL, O_NONBLOCK) < 0 ? errno : 0;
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
                socklen_t n = sizeof e;
                e = sq_dial_wait(fd, ms);
                if (!e && getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &n) < 0) e = errno;
            }
        }
        if (!e) {
            // What is written goes out at once. Otherwise the second of two small pieces waits until the other side has confirmed the first.
            const int now = 1;
            if (!server) setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &now, sizeof now);
            *out = fd;
            break;
        }
        close(fd);
    }
    freeaddrinfo(list);
    return e;
}
