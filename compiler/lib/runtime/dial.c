#include "squid.h"
// ---- a TCP connection to a host, or a socket that listens there
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#define SQ_DIAL 1

/// 0, an errno, or what `getaddrinfo` said less 10,000. `ms` is for each address, below 0 for no limit.
static int sq_dial_here(const char *name, int *port, int ms, bool server, int *out) {
    char service[8];
    snprintf(service, sizeof service, "%d", *port);
    struct addrinfo hints = {.ai_socktype = SOCK_STREAM, .ai_flags = AI_NUMERICSERV}, *list;
    int e = getaddrinfo(name, service, &hints, &list);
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
                struct pollfd p = {fd, POLLOUT, 0};
                int r;
                do r = poll(&p, 1, ms);
                while (r < 0 && errno == EINTR);
                socklen_t n = sizeof e;
                e = r > 0 ? 0 : r == 0 ? ETIMEDOUT : errno;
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
