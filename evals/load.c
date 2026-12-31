// Asks an HTTP/1.1 server for one page again and again, over connections that stay open, and says how many answers came in a second.
//   cc -O2 -o load load.c -lpthread && ./load PORT PATH CONNECTIONS SECONDS
// Each connection has a thread that waits for the whole answer before it asks again. It does as little as it can, since it usually runs on
// the machine of the server and takes away from it: `h2load` gets little more than half as many small pages from the same server.
#include <arpa/inet.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
static char ask[2048];
static int port, asked;
static double end;
static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}
static void fail(const char *why) {
    perror(why);
    exit(1);
}
static void *client(void *count) {
    static const size_t room = 1 << 18;
    char *in = malloc(room);
    struct sockaddr_in to = {.sin_family = AF_INET, .sin_port = htons((unsigned short)port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    int s = socket(AF_INET, SOCK_STREAM, 0), one = 1;
    if (!in || connect(s, (void *)&to, sizeof to)) fail("connect");
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    for (;;) {
        for (ssize_t sent = 0, n; sent < asked; sent += n)
            if ((n = send(s, ask + sent, (size_t)(asked - sent), 0)) <= 0) fail("send");
        size_t have = 0, body = 0;
        char *head = NULL;
        while (!head || have < body) {
            ssize_t n = recv(s, in + (head ? 0 : have), room - 1 - (head ? 0 : have), 0);
            if (n <= 0) fail("the server closed the connection");
            have += (size_t)n;
            if (head) continue;
            in[have] = 0;
            if (!(head = strstr(in, "\r\n\r\n"))) continue;
            char *length = strcasestr(in, "\r\ncontent-length:");
            if (strncmp(in, "HTTP/1.1 200", 12) || !length || length > head) return fprintf(stderr, "not what was expected: %.60s\n", in), exit(1), NULL;
            body = (size_t)(head + 4 - in) + strtoul(length + 17, NULL, 10);
        }
        if (now() >= end) break; // an answer that came too late does not count
        ++*(long *)count;
    }
    close(s);
    free(in);
    return NULL;
}
int main(int argc, char **argv) {
    if (argc != 5) return fprintf(stderr, "load PORT PATH CONNECTIONS SECONDS\n"), 2;
    port = atoi(argv[1]);
    double seconds = atof(argv[4]);
    if (!(seconds >= 0.1 && seconds <= 3600)) return fprintf(stderr, "from 0.1 to 3600 seconds\n"), 2;
    asked = snprintf(ask, sizeof ask, "GET %s HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n", argv[2]);
    enum { MOST = 1024 };
    static struct { pthread_t t; long count; char apart[128]; } c[MOST];
    int n = atoi(argv[3]);
    if (n < 1 || n > MOST) return fprintf(stderr, "from 1 to %d connections\n", MOST), 2;
    end = now() + seconds;
    for (int i = 0; i < n; i++)
        if (pthread_create(&c[i].t, NULL, client, &c[i].count)) fail("thread");
    long all = 0;
    for (int i = 0; i < n; i++) pthread_join(c[i].t, NULL), all += c[i].count;
    printf("%.0f\n", (double)all / seconds);
}
