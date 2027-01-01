// The other half of each harness in this folder. `tests/cfuzz.py` puts it behind the C of a Squid program, in the same file,
// so what it drives is the runtime exactly as it is compiled into that program, and the program's function `one`.
//
// The program calls cfuzz_run(), which gives it inputs until there are no more. With -DCFUZZ_LIBFUZZER they come from libFuzzer, which
// picks the next one by what the last ones reached in the code. Without it they are the files and folders named on the command line,
// each file once: that replays a saved input on a machine that has no libFuzzer.
//
// An input begins with two bytes for this file, and the rest is for the code under test:
//   byte 0   how long the pieces are in which it arrives (0: all at once)
//   byte 1   low six bits, times eight: so many bytes arrive together before the pieces begin; high two bits: which handler (ws)
// A piece is sent when the other side has read the one before, so a reader sees the same pieces each time. After sixteen pieces the
// rest arrives whole: a long input in pieces of one byte would take longer than it tells.
//
// Where the program is the client, a server in a thread of this file answers it with the input (cfuzz_listen): as it is, after the
// welcome of a WebSocket, or as a PostgreSQL server would, one part of the input for each thing the client asks.
//
// libFuzzer changes bytes and joins inputs anywhere. Most of what it makes that way is turned away at the first line or frame, so
// with -DCFUZZ_LIBFUZZER this file also joins them where a line, a frame or a message ends (LLVMFuzzerCustomCrossOver): a whole
// header line or frame of one input goes into another, which is how a request gets two fields that no saved request has together.
//
// What counts as a failure, beside what the sanitizers report and a trap in the library:
//   a server that still holds the connection CFUZZ_PATIENCE seconds (4) after the client has said everything and closed its side
//   (in a replay, the files after `--quiet` come from a client that says no more and does not close, those after `--deaf` from
//   one that does not read the answers either: the server's own patience, a second in server.sq, has to end it. A search has
//   no such inputs, each would cost it that second.)
//   blocks that a call of `one` leaves behind, twice in a row (the first time something may have been made to keep)
//   an input that takes longer or needs more memory than the limits (libFuzzer's own, or CFUZZ_SECONDS and CFUZZ_MB in a replay)
//   an input that never got to the code it is for, after three tries: the program did not come to the server that holds it, or
//   the program's own server was gone before a byte went out. That says nothing about the runtime, and a run that let it pass
//   would say it had tried what it has not. In a replay one such input is a failure; a search, which can be out of ports for
//   a moment, counts them and fails after fifty in a row.
//
// A server works in threads of its own, and is not asked whether it is done with an input: the driver sees the connection close. What a
// thread of the server still does after that (giving back what the request held) can fail while the next input is on its way, and then
// libFuzzer names the wrong one of the two. Whatever is found is therefore replayed alone before it is believed.

#include <arpa/inet.h>
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <stdarg.h>
#include <strings.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <sys/resource.h>
#include <sys/stat.h>

// What this file allocates is not the program's, and must not be counted as such.
#undef malloc
#undef calloc
#undef realloc
#undef free

// cfuzz.py has given `_exit` this name in all of the program. A trap ends with `_exit(134)`, which libFuzzer would not see.
#undef _exit
_Noreturn void _exit(int);
#ifdef CFUZZ_LINES
int __llvm_profile_write_file(void);
#endif
static void cf_say_input(void);
_Noreturn void cfuzz_exit(int code) {
#ifdef CFUZZ_LINES
    __llvm_profile_write_file();
#endif
    if (code == 134) {
        cf_say_input();
        abort();
    }
    _exit(code);
}

enum { CF_CALL, CF_SERVER, CF_CLIENT };
enum { CF_RAW, CF_H2, CF_WS, CF_PG, CF_PG_SAME };
static int cf_mode, cf_speaks;
/// A replay can ask for a stranger who does not hang up after the input (`--quiet` before a file), or who does not read either what
/// the server answers (`--deaf`): the server has to end it itself.
enum { CF_POLITE, CF_QUIET, CF_DEAF };
static int cf_manner;
static int64_t cf_port;
static double cf_patience = 4;
/// The file that is being replayed. The thread that watches the clock reads it too, when it has to say which input was too much.
static char cf_file[1024];
static pthread_mutex_t cf_file_lock = PTHREAD_MUTEX_INITIALIZER;
static void cf_file_is(const char *path) {
    pthread_mutex_lock(&cf_file_lock);
    snprintf(cf_file, sizeof cf_file, "%s", path);
    pthread_mutex_unlock(&cf_file_lock);
}
/// Says which file it was, in the words that cfuzz.py looks for, when a trap or a sanitizer ends a replay. Nothing here may wait
/// for a lock, so the name is read as it stands.
static void cf_say_input(void) {
    if (!*cf_file) return;
    static const char words[] = "cfuzz: the input was ";
    if (write(2, words, sizeof words - 1) < 0 || write(2, cf_file, strnlen(cf_file, sizeof cf_file)) < 0 || write(2, "\n", 1) < 0) return;
}
void __sanitizer_set_death_callback(void (*)(void));
static _Atomic double cf_began;
/// How many inputs there were, how many of them never got to what the harness is there for, and which was the last that did.
static _Atomic int64_t cf_inputs, cf_slow, cf_misses, cf_last_there;

/// Seconds in which the machine was awake. A laptop that is closed in the middle of an input has not made that input slow, and
/// the program's own clock goes on while it sleeps.
static double cf_now(void) {
#ifdef __APPLE__
    return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
#else
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
#endif
}
/// libFuzzer's clock is a signal, and a signal ends a wait early.
static int cf_poll(struct pollfd *w, nfds_t n, int ms) {
    for (double until = cf_now() + ms / 1000.0;;) {
        int ready = poll(w, n, ms);
        if (ready >= 0 || errno != EINTR) return ready;
        if (ms >= 0 && (ms = (int)((until - cf_now()) * 1000)) < 0) ms = 0;
    }
}
static _Noreturn void cf_fail(const char *how, ...) {
    va_list a;
    va_start(a, how);
    fprintf(stderr, "cfuzz: ");
    vfprintf(stderr, how, a);
    va_end(a);
    // The lock is kept: whoever fails ends the program, and the name does not change under the one that prints it.
    pthread_mutex_lock(&cf_file_lock);
    fprintf(stderr, "%s%s\n", *cf_file ? "\ncfuzz: the input was " : "", cf_file);
    abort();
}

#ifndef CFUZZ_ONE
static void cf_no_one(SqVec *data, int64_t port) { (void)data, (void)port; }
#define CFUZZ_ONE cf_no_one
#endif

// ---- the other end of a connection of this same program

/// The socket that is connected to `fd`, or -1 while there is none. Both are in this program, and the system knows who speaks to whom.
static int cf_other_end(int fd) {
    static _Thread_local int last = -1;
    struct sockaddr_in me, peer, it, its;
    socklen_t n = sizeof me;
    if (getsockname(fd, (struct sockaddr *)&me, &n)) return -1;
    n = sizeof peer;
    if (getpeername(fd, (struct sockaddr *)&peer, &n)) return -1;
    for (int k = -1; k < 512; k++) {
        int x = k < 0 ? last : k;
        if (x < 3 || x == fd) continue;
        n = sizeof it;
        if (getpeername(x, (struct sockaddr *)&it, &n) || it.sin_family != AF_INET) continue;
        n = sizeof its;
        if (getsockname(x, (struct sockaddr *)&its, &n)) continue;
        if (it.sin_port == me.sin_port && it.sin_addr.s_addr == me.sin_addr.s_addr && its.sin_port == peer.sin_port && its.sin_addr.s_addr == peer.sin_addr.s_addr) return last = x;
    }
    return -1;
}
/// -1 if it is not to be found, CF_GONE if it has come and gone already: that one has hung up and will be told nothing.
enum { CF_GONE = -2 };
static int cf_wait_other_end(int fd) {
    for (double until = cf_now() + 2; cf_now() < until; sched_yield()) {
        int x = cf_other_end(fd);
        if (x >= 0) return x;
        char c;
        struct pollfd p = {fd, POLLIN, 0};
        if (cf_poll(&p, 1, 0) > 0 && recv(fd, &c, 1, MSG_PEEK | MSG_DONTWAIT) == 0) return CF_GONE;
    }
    return -1;
}
/// Waits until the other end has read all that was sent to it, and drops what it sends meanwhile. False if it has closed.
static bool cf_rung(void);
static bool cf_taken(int fd, int other) {
    char rest[4096];
    for (int turn = 0; turn < 1000; turn++) {
        if (cf_rung()) return false;
        ssize_t n = cf_manner == CF_DEAF ? -1 : recv(fd, rest, sizeof rest, MSG_DONTWAIT);
        if (!n || (n < 0 && cf_manner != CF_DEAF && errno != EAGAIN && errno != EINTR)) return false;
        if (n > 0) continue;
        int unread = 0;
        if (other < 0 || ioctl(other, FIONREAD, &unread) < 0) return false;
        if (!unread) return true;
        // The reader is awake already or about to be; a sleep would cost more than the wait.
        if (turn < 300) sched_yield();
        else usleep(150);
    }
    return true;
}
/// How much of it went out before the other end would take no more.
static size_t cf_sent(int fd, const uint8_t *p, size_t n) {
    size_t all = n;
    while (n) {
#ifdef MSG_NOSIGNAL
        ssize_t sent = send(fd, p, n, MSG_NOSIGNAL);
#else
        ssize_t sent = send(fd, p, n, 0);
#endif
        if (sent < 0 && errno == EINTR) continue;
        if (sent <= 0) break;
        p += sent;
        n -= (size_t)sent;
    }
    return all - n;
}
static bool cf_send(int fd, const uint8_t *p, size_t n) { return cf_sent(fd, p, n) == n; }
/// Sends it as the first two bytes of the input say.
/// False if not a byte of it went out: the other end was gone before it was told anything. Whoever hangs up in the middle of
/// it has heard enough, and that is an answer like another.
static bool cf_pieces(int fd, int other, const uint8_t *p, size_t n, int piece, size_t whole) {
    if (!piece) whole = n;
    if (whole > n) whole = n;
    size_t went = whole ? cf_sent(fd, p, whole) : 0;
    if (whole && (went < whole || !cf_taken(fd, other))) return went > 0;
    p += whole, n -= whole;
    // After so many, the rest comes together: each costs a turn of the reader, and the two bytes say where the pieces begin.
    for (int k = 0; n && k < 16; k++) {
        size_t m = (size_t)piece < n ? (size_t)piece : n;
        went = cf_sent(fd, p, m);
        if (went < m || !cf_taken(fd, other)) return whole || k || went;
        p += m, n -= m;
    }
    if (n) cf_send(fd, p, n);
    return true;
}
/// Small pieces go out at once, a reader that has gone is an error and not a signal, and one that does not read holds us for two seconds at most.
static void cf_ready(int fd) {
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
#ifdef SO_NOSIGPIPE
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
#endif
    struct timeval t = {2, 0};
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &t, sizeof t);
}
static int cf_connect(int64_t port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    // A stranger far away: there is room for little at a time, so a long answer cannot leave the server at once, and the server
    // has to go on from where it was. (On one machine a megabyte would go through as if it were a line.)
    setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &(int){2048}, sizeof(int));
    struct sockaddr_in to = {.sin_family = AF_INET, .sin_port = htons((uint16_t)port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    int e = fd < 0 || connect(fd, (struct sockaddr *)&to, sizeof to) ? errno : 0;
    if (e == EINTR) {
        // It goes on without us.
        struct pollfd w = {fd, POLLOUT, 0};
        socklen_t size = sizeof e;
        if (cf_poll(&w, 1, 2000) <= 0) e = ETIMEDOUT;
        else getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &size);
    }
    // A search opens hundreds of connections a second, and the system may be out of ports for a moment: the input was not delivered,
    // and the server has done nothing wrong.
    if (e == EADDRNOTAVAIL) {
        close(fd);
        return -1;
    }
    if (e) cf_fail("cannot reach the server: %s", strerror(e));
    cf_ready(fd);
    return fd;
}

// ---- a stranger who speaks to the program's server

static const char cf_h2_first[] = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n";
static const char *const cf_ws_paths[] = {"echo", "small", "talk", "bye"};

/// False if the server was told nothing: it had let go of the connection before a byte went out.
static bool cf_to_server(const uint8_t *p, size_t n, int piece, int byte1) {
    int fd = cf_connect(cf_port);
    if (fd < 0) return false;
    int other = cf_wait_other_end(fd);
    // The same at the server's end of it, which is a socket of this process.
    if (other >= 0) setsockopt(other, SOL_SOCKET, SO_SNDBUF, &(int){4096}, sizeof(int));
    // The server has already let go, of a stranger whom a busy machine kept from speaking for a second: what is sent now would go
    // out and be read by nobody. Nothing was told, and the input is tried again. So it is where nothing would tell when the server
    // lets go of somebody who does not read.
    if (other == CF_GONE || (other < 0 && cf_manner == CF_DEAF)) {
        close(fd);
        return false;
    }
    char first[256];
    int len = 0;
    if (cf_speaks == CF_H2) len = snprintf(first, sizeof first, "%s", cf_h2_first);
    if (cf_speaks == CF_WS)
        len = snprintf(first, sizeof first,
                       "GET /%s HTTP/1.1\r\nHost: a\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nOrigin: https://good.example\r\n"
                       "Sec-WebSocket-Protocol: json\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n",
                       cf_ws_paths[byte1 >> 6]);
    bool told = true;
    if (len && !piece && n + (size_t)len <= 70000) {
        // All at once, and so what follows the first words is there before the server has answered them.
        static uint8_t all[70000];
        memcpy(all, first, (size_t)len);
        memcpy(all + len, p, n);
        told = cf_sent(fd, all, (size_t)len + n) > 0;
    } else if (len) {
        size_t went = cf_sent(fd, (const uint8_t *)first, (size_t)len);
        told = went > 0;
        if (went == (size_t)len && cf_taken(fd, other)) cf_pieces(fd, other, p, n, piece, (size_t)(byte1 & 63) * 8);
    } else if (n) told = cf_pieces(fd, other, p, n, piece, (size_t)(byte1 & 63) * 8);
    if (cf_manner == CF_POLITE) shutdown(fd, SHUT_WR);
    char rest[8192];
    struct sockaddr_in it;
    socklen_t size = sizeof it;
    for (double until = cf_now() + cf_patience;;) {
        double left = until - cf_now();
        if (left <= 0)
            cf_fail("the server still holds the connection %g s after the client has said everything and %s", cf_patience,
                    cf_manner == CF_DEAF ? "stopped reading" : cf_manner == CF_QUIET ? "gone quiet" : "closed its side");
        if (cf_manner == CF_DEAF) {
            // Nothing is read, so nothing says that the server has hung up, but its socket is gone then.
            if (getpeername(other, (struct sockaddr *)&it, &size)) break;
            usleep(2000);
            continue;
        }
        struct pollfd w = {fd, POLLIN, 0};
        if (cf_poll(&w, 1, (int)(left * 1000) + 1) <= 0) continue;
        ssize_t got = recv(fd, rest, sizeof rest, 0);
        if (!got || (got < 0 && errno != EINTR && errno != EAGAIN)) break;
    }
    close(fd);
    // The next input should meet a server that is done with this one.
    size = sizeof it;
    for (int turn = 0; other >= 0 && turn < 600 && !getpeername(other, (struct sockaddr *)&it, &size); turn++, size = sizeof it) {
        if (turn < 300) sched_yield();
        else usleep(100);
    }
    return told;
}

// ---- a server that the program speaks to, and that answers with the input

static struct {
    pthread_mutex_t lock;
    pthread_cond_t changed;
    int fd, bell[2];
    const uint8_t *p;
    size_t n, at;
    int piece;
    size_t whole;
    /// An input is there.
    bool going;
    /// How many have come to the door since it is.
    int came;
    /// The program says that it did not get to what it is there for (cfuzz_missed).
    bool missed;
} cf_host = {.lock = PTHREAD_MUTEX_INITIALIZER, .changed = PTHREAD_COND_INITIALIZER};

/// The program is done with the input, so nobody reads what is still to be sent.
static bool cf_rung(void) {
    struct pollfd w = {cf_host.bell[0], POLLIN, 0};
    return cf_mode == CF_CLIENT && cf_poll(&w, 1, 0) > 0;
}
static bool cf_read(int fd, void *into, size_t n, int ms) {
    for (char *p = into; n;) {
        struct pollfd w[2] = {{fd, POLLIN, 0}, {cf_host.bell[0], POLLIN, 0}};
        if (cf_poll(w, 2, ms) <= 0 || !(w[0].revents & (POLLIN | POLLHUP | POLLERR))) return false;
        ssize_t got = recv(fd, p, n, 0);
        if (got < 0 && errno == EINTR) continue;
        if (got <= 0) return false;
        p += got, n -= (size_t)got;
    }
    return true;
}

static void cf_sha1(const uint8_t *p, size_t n, uint8_t out[20]) {
    uint32_t h[5] = {0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0};
    uint8_t block[128] = {0};
    size_t rest = n % 64, full = n - rest, last = rest < 56 ? 64 : 128;
    memcpy(block, p + full, rest);
    block[rest] = 0x80;
    for (int i = 0; i < 8; i++) block[last - 1 - i] = (uint8_t)((uint64_t)n * 8 >> 8 * i);
    for (size_t at = 0; at < full + last; at += 64) {
        const uint8_t *b = at < full ? p + at : block + (at - full);
        uint32_t w[80], a = h[0], bb = h[1], c = h[2], d = h[3], e = h[4];
        for (int i = 0; i < 16; i++) w[i] = (uint32_t)b[4 * i] << 24 | (uint32_t)b[4 * i + 1] << 16 | (uint32_t)b[4 * i + 2] << 8 | b[4 * i + 3];
        for (int i = 16; i < 80; i++) {
            uint32_t x = w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16];
            w[i] = x << 1 | x >> 31;
        }
        for (int i = 0; i < 80; i++) {
            uint32_t f = i < 20 ? (bb & c) | (~bb & d) : i < 40 ? bb ^ c ^ d : i < 60 ? (bb & c) | (bb & d) | (c & d) : bb ^ c ^ d;
            uint32_t k = i < 20 ? 0x5a827999 : i < 40 ? 0x6ed9eba1 : i < 60 ? 0x8f1bbcdc : 0xca62c1d6;
            uint32_t t = (a << 5 | a >> 27) + f + e + k + w[i];
            e = d, d = c, c = bb << 30 | bb >> 2, bb = a, a = t;
        }
        h[0] += a, h[1] += bb, h[2] += c, h[3] += d, h[4] += e;
    }
    for (int i = 0; i < 20; i++) out[i] = (uint8_t)(h[i / 4] >> 8 * (3 - i % 4));
}
/// Reads the request of a WebSocket client and agrees to it. What follows that answer is the input's.
static bool cf_ws_welcome(int fd) {
    char head[4096], *key = NULL;
    size_t n = 0;
    while (n < 4 || memcmp(head + n - 4, "\r\n\r\n", 4)) {
        if (n == sizeof head - 1 || !cf_read(fd, head + n, 1, 2000)) return false;
        n++;
    }
    head[n] = 0;
    for (char *p = head; (p = strchr(p, '\n')); p++)
        if (!strncasecmp(p + 1, "sec-websocket-key:", 18)) key = p + 19;
    if (!key) return false;
    while (*key == ' ') key++;
    char both[128];
    int len = snprintf(both, sizeof both, "%.*s258EAFA5-E914-47DA-95CA-C5AB0DC85B11", (int)strcspn(key, "\r\n "), key);
    if (len < 0 || len >= (int)sizeof both) return false;
    uint8_t sum[21] = {0};
    cf_sha1((const uint8_t *)both, (size_t)len, sum);
    static const char letters[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    char said[29] = {0};
    for (int i = 0; i < 7; i++) {
        uint32_t x = (uint32_t)sum[3 * i] << 16 | (uint32_t)sum[3 * i + 1] << 8 | sum[3 * i + 2];
        for (int k = 0; k < 4; k++) said[4 * i + k] = letters[x >> (18 - 6 * k) & 63];
    }
    said[27] = '=';
    char reply[256];
    len = snprintf(reply, sizeof reply, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n", said);
    return cf_send(fd, (const uint8_t *)reply, (size_t)len);
}
// PostgreSQL. A client begins, and then asks. The answer to each of these is the next part of the input: up to the first message
// "ready for a question" (Z), or all that is left if its messages do not add up. A program can have several connections open.

static size_t cf_pg_part(const uint8_t *p, size_t n) {
    for (size_t at = 0; n - at >= 5;) {
        uint32_t len = (uint32_t)p[at + 1] << 24 | (uint32_t)p[at + 2] << 16 | (uint32_t)p[at + 3] << 8 | p[at + 4];
        if (len < 4 || len > n - at - 1) break;
        at += 1 + (size_t)len;
        if (p[at - 1 - len] == 'Z') return at;
    }
    return n;
}
typedef struct {
    int fd;
    bool begun;
    /// It counts among those who have come (cf_host.came).
    bool came;
    size_t n;
    /// Room for the longest statement of the harness `sql`, of which every byte that is not text becomes three.
    uint8_t in[16384];
} CfPg;
/// The one that was answered last: if an answer was cut in two, it is the one that waits for the rest.
static CfPg *cf_pg_last;
/// False when there is nothing left to say, or nobody to say it to.
static bool cf_pg_answer(CfPg *c) {
    size_t left = cf_host.n - cf_host.at, part = cf_pg_part(cf_host.p + cf_host.at, left);
    if (!left) return false;
    size_t went = cf_sent(c->fd, cf_host.p + cf_host.at, part);
    // Somebody has come when something of the input went out to them, even if they hung up in the middle of it.
    if (went && !c->came) c->came = true, cf_host.came++;
    if (went < part) return false;
    cf_host.at += part;
    cf_pg_last = c;
    return true;
}
static bool cf_pg_say(int fd, char kind, const char *body, size_t n) {
    uint8_t head[5] = {(uint8_t)kind, (uint8_t)((n + 4) >> 24), (uint8_t)((n + 4) >> 16), (uint8_t)((n + 4) >> 8), (uint8_t)(n + 4)};
    return cf_send(fd, head, 5) && cf_send(fd, (const uint8_t *)body, n);
}
#define CF_SAY(fd, kind, text) cf_pg_say(fd, kind, text, sizeof text - 1)
/// The server of the harness `sql`, where the input is what the program asks and not what it is told: the same to everybody. A client
/// is welcome, a setting is set, and every other question has a mistake in it.
static bool cf_pg_same(int fd, bool arrives, const uint8_t *p, size_t size) {
    if (arrives)
        return CF_SAY(fd, 'R', "\0\0\0\0") && CF_SAY(fd, 'S', "server_version\0" "16.4\0") && CF_SAY(fd, 'S', "client_encoding\0" "UTF8\0") &&
               CF_SAY(fd, 'S', "standard_conforming_strings\0" "on\0") && CF_SAY(fd, 'K', "\0\0\0\7\0\0\0\11") && CF_SAY(fd, 'Z', "I");
    if (p[0] == 'Q' && size >= 9 && !memcmp(p + 5, "SET ", 4)) return CF_SAY(fd, 'C', "SET\0") && CF_SAY(fd, 'Z', "I");
    return CF_SAY(fd, 'E', "SERROR\0" "VERROR\0" "C42601\0" "Msyntax error at or near \"that\"\0" "\0") && CF_SAY(fd, 'Z', "I");
}
/// Looks at what a client has sent. False if the connection is over.
static bool cf_pg_heard(CfPg *c) {
    ssize_t got;
    do got = recv(c->fd, c->in + c->n, sizeof c->in - c->n, 0);
    while (got < 0 && errno == EINTR);
    if (got <= 0) return false;
    c->n += (size_t)got;
    for (;;) {
        uint8_t *p = c->in;
        size_t head = c->begun ? 5 : 4, size = 0;
        if (c->n >= head) size = ((size_t)p[head - 4] << 24 | (size_t)p[head - 3] << 16 | (size_t)p[head - 2] << 8 | p[head - 1]) + (head - 4);
        if (c->n < head || c->n < size) return c->n < sizeof c->in;
        if (size < head) return false;
        bool asks = c->begun ? p[0] == 'Q' || p[0] == 'S' : true, arrives = !c->begun;
        if (!c->begun) {
            uint32_t code = size >= 8 ? (uint32_t)p[4] << 24 | (uint32_t)p[5] << 16 | (uint32_t)p[6] << 8 | p[7] : 0;
            // It asks for TLS, or for GSS. Neither is there.
            if (code == 80877103 || code == 80877104) {
                asks = false;
                if (!cf_send(c->fd, (const uint8_t *)"N", 1)) return false;
            } else c->begun = true;
        } else if (p[0] == 'X') return false;
        bool nothing = cf_speaks == CF_PG && cf_host.at == cf_host.n;
        bool told = !asks || (cf_speaks == CF_PG_SAME ? cf_pg_same(c->fd, arrives, p, size) : cf_pg_answer(c));
        // And when their first words were heard and the input has nothing to answer, or the server that says the same to all has greeted them.
        if (arrives && asks && !c->came && (cf_speaks == CF_PG_SAME ? told : nothing)) c->came = true, cf_host.came++;
        memmove(p, p + size, c->n -= size);
        if (!told) return false;
    }
}
/// A client that waits and is told nothing would wait until its own time is up, a second for each input of that kind. So after a
/// silence the next part goes to the one that was answered last, or it is hung up on. A client that is only slow would get an answer
/// to a question that it has not asked yet: the silence must be longer than a program is ever kept from running (CFUZZ_SILENCE, in ms).
static int cf_silence = 20;
static void cf_pg_serve(void) {
    CfPg *cs[8];
    int count = 0;
    cf_pg_last = NULL;
    for (;;) {
        struct pollfd w[10] = {{cf_host.bell[0], POLLIN, 0}, {cf_host.fd, POLLIN, 0}};
        for (int i = 0; i < count; i++) w[2 + i] = (struct pollfd){cs[i]->fd, POLLIN, 0};
        int ready = cf_poll(w, 2 + (nfds_t)count, cf_silence);
        if (ready < 0) continue;
        if (w[0].revents) break;
        if (!ready && count && cf_speaks == CF_PG) {
            // Only to one that has said its first words: whoever is still on the way there has not been kept waiting by us.
            int it = -1;
            for (int i = 0; i < count; i++)
                if (cs[i]->begun) it = i;
            for (int i = 0; i < count; i++)
                if (cs[i] == cf_pg_last) it = i;
            if (it >= 0 && !cf_pg_answer(cs[it])) w[2 + it].revents = POLLHUP;
        }
        for (int i = count - 1; i >= 0; i--) {
            if (!w[2 + i].revents || ((w[2 + i].revents & POLLIN) && cf_pg_heard(cs[i]))) continue;
            close(cs[i]->fd);
            if (cf_pg_last == cs[i]) cf_pg_last = NULL;
            free(cs[i]);
            cs[i] = cs[--count];
        }
        if (!w[1].revents) continue;
        int fd = accept(cf_host.fd, NULL, NULL);
        if (fd < 0) continue;
        if (count == 8) {
            close(fd);
            continue;
        }
        cf_ready(fd);
        cs[count] = calloc(1, sizeof **cs);
        cs[count++]->fd = fd;
    }
    while (count) {
        close(cs[--count]->fd);
        free(cs[count]);
    }
    // Nobody stays at the door for the next input. Whoever is sent away here was told nothing, and does not count as having come.
    for (struct pollfd door = {cf_host.fd, POLLIN, 0}; cf_poll(&door, 1, 0) > 0;) {
        int fd = accept(cf_host.fd, NULL, NULL);
        if (fd >= 0) close(fd);
    }
}
/// A harness whose way to the code it aims at does not depend on the input says here that it did not get there. So does the
/// false server, for its own first words.
void cfuzz_missed(void) {
    pthread_mutex_lock(&cf_host.lock);
    cf_host.missed = true;
    pthread_mutex_unlock(&cf_host.lock);
}
static void cf_serve(int fd) {
    int other = cf_wait_other_end(fd);
    // Whoever has hung up before a word was said has not come, and the input waits for the next one.
    if (other == CF_GONE) {
        close(fd);
        return;
    }
    cf_ready(fd);
    // One connection gets the input. Whoever comes after it is told nothing.
    // Somebody has come when the first of the input went out to them, or when the input has nothing to say.
    if (cf_host.at < cf_host.n) {
        // The words before a WebSocket's frames are the same for every input. Where they fail, the input was not read by anybody.
        if (cf_speaks == CF_WS && !cf_ws_welcome(fd)) cfuzz_missed();
        else if (cf_pieces(fd, other, cf_host.p, cf_host.n, cf_host.piece, cf_host.whole)) cf_host.came++;
        cf_host.at = cf_host.n;
    } else if (!cf_host.n) cf_host.came++;
    // Nothing more comes. What the program still says is read, so that it does not wait for room.
    shutdown(fd, SHUT_WR);
    for (char rest[4096];;) {
        struct pollfd w[2] = {{fd, POLLIN, 0}, {cf_host.bell[0], POLLIN, 0}};
        if (cf_poll(w, 2, 3000) <= 0 || !w[0].revents) break;
        ssize_t got = recv(fd, rest, sizeof rest, 0);
        if (!got || (got < 0 && errno != EINTR)) break;
    }
    close(fd);
}
static void *cf_host_thread(void *arg) {
    (void)arg;
    // libFuzzer's clock is for the thread that runs the input.
    sigset_t clock;
    sigemptyset(&clock);
    sigaddset(&clock, SIGALRM);
    pthread_sigmask(SIG_BLOCK, &clock, NULL);
    for (;;) {
        pthread_mutex_lock(&cf_host.lock);
        while (!cf_host.going) pthread_cond_wait(&cf_host.changed, &cf_host.lock);
        pthread_mutex_unlock(&cf_host.lock);
        while (cf_speaks < CF_PG) {
            struct pollfd w[2] = {{cf_host.fd, POLLIN, 0}, {cf_host.bell[0], POLLIN, 0}};
            if (cf_poll(w, 2, -1) < 0) continue;
            if (w[0].revents) {
                int fd = accept(cf_host.fd, NULL, NULL);
                if (fd >= 0) cf_serve(fd);
                continue;
            }
            if (w[1].revents) break;
        }
        if (cf_speaks >= CF_PG) cf_pg_serve();
        char c;
        while (read(cf_host.bell[0], &c, 1) != 1)
            if (errno != EINTR) cf_fail("cannot hear the ring: %s", strerror(errno));
        pthread_mutex_lock(&cf_host.lock);
        cf_host.going = false;
        pthread_cond_broadcast(&cf_host.changed);
        pthread_mutex_unlock(&cf_host.lock);
    }
    return NULL;
}
/// Opens the port of that server and gives its number. `speaks`: 0 whatever the input says, 2 WebSocket, 3 PostgreSQL, 4 PostgreSQL that
/// says the same whatever the input is.
int64_t cfuzz_listen(int64_t speaks) {
    cf_speaks = (int)speaks;
    struct sockaddr_in at = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t n = sizeof at;
    cf_host.fd = socket(AF_INET, SOCK_STREAM, 0);
    pthread_t t;
    if (cf_host.fd < 0 || bind(cf_host.fd, (struct sockaddr *)&at, sizeof at) || listen(cf_host.fd, 16) ||
        getsockname(cf_host.fd, (struct sockaddr *)&at, &n) || pipe(cf_host.bell) || pthread_create(&t, NULL, cf_host_thread, NULL))
        cf_fail("cannot open a port: %s", strerror(errno));
    return ntohs(at.sin_port);
}

// ---- one input

#ifdef CFUZZ_LIBFUZZER
#define CF_MISSES 50
#else
#define CF_MISSES 1
#endif
static void cf_call(const uint8_t *p, size_t n) {
    SqVec *data = sq_bytes_new(p, (int64_t)n);
    CFUZZ_ONE(data, cf_port);
    sq_vec_drop(data, &sq_t_u8);
}
/// Whether the program came to the server of the input that cf_with_host() ran last, and did not say that it got no further.
static bool cf_got_there;
/// The server of cfuzz_listen() answers with the input while `one` speaks to it. Gives how many blocks that left behind.
static int64_t cf_with_host(const uint8_t *p, size_t n, int piece, int byte1) {
    pthread_mutex_lock(&cf_host.lock);
    cf_host.p = p, cf_host.n = n, cf_host.at = 0;
    cf_host.piece = piece, cf_host.whole = (size_t)(byte1 & 63) * 8;
    cf_host.came = 0, cf_host.missed = false;
    cf_host.going = true;
    pthread_cond_broadcast(&cf_host.changed);
    pthread_mutex_unlock(&cf_host.lock);
    int64_t before = sq_live;
    cf_call(p, n);
    int64_t left = sq_live - before;
    while (write(cf_host.bell[1], "", 1) != 1)
        if (errno != EINTR) cf_fail("cannot ring: %s", strerror(errno));
    pthread_mutex_lock(&cf_host.lock);
    while (cf_host.going) pthread_cond_wait(&cf_host.changed, &cf_host.lock);
    cf_got_there = cf_host.came && !cf_host.missed;
    pthread_mutex_unlock(&cf_host.lock);
    return left;
}
static int cf_one(const uint8_t *p, size_t n) {
    cf_began = cf_now();
    cf_inputs++;
    int piece = n > 0 ? p[0] : 0, byte1 = n > 1 ? p[1] : 0;
    // An input too short for its two bytes of how is one that says nothing: somebody connects and is gone, or answers nothing.
    size_t how = n < 2 ? n : 2;
    int64_t left = 0;
    bool there = true;
    // A server that let go of a stranger who was kept from speaking for a second by a busy machine, and a program that waited two
    // seconds for the false server and gave up, have not been told the input. They get it again, twice at most.
    if (cf_mode == CF_SERVER) {
        for (int again = 0; again < 3 && (again == 0 || !there); again++) there = cf_to_server(p + how, n - how, piece, byte1);
    } else if (cf_mode == CF_CLIENT) {
        for (int again = 0; again < 3 && (again == 0 || !there); again++) {
            left = cf_with_host(p + how, n - how, piece, byte1);
            there = cf_got_there;
        }
        // The first time, something may have been made that is kept. Not the second time.
        if (left > 0) left = cf_with_host(p + how, n - how, piece, byte1);
    } else {
        int64_t before = sq_live;
        cf_call(p, n);
        if (sq_live > before) {
            before = sq_live;
            cf_call(p, n);
            left = sq_live - before;
        }
    }
    // CFUZZ_LEAKS=later goes on, so that the program's end can say which blocks they are.
    if (left > 0 && !getenv("CFUZZ_LEAKS")) cf_fail("%lld blocks are left behind by this input", (long long)left);
    // A program that gives up before it is connected returns as it does after an answer, and nothing of the input was read. So
    // does one that says so itself. In a replay that is a failure at once. A search opens hundreds of connections a second, and
    // the system may be out of ports for a moment; there it is one when it goes on.
    static int missed;
    if (there) missed = 0, cf_last_there = cf_inputs;
    else if (cf_misses++, ++missed >= CF_MISSES) cf_fail("the input has not got to the program, %d inputs in a row: nobody came to the server that holds it, or not past its greeting, or the program's server was gone before a byte went out", missed);
    cf_began = 0;
    return 0;
}

#ifdef CFUZZ_LIBFUZZER
// libFuzzer changes bytes and joins inputs at any byte. What is under test thinks in lines, frames and messages, and the fault that
// needs two of them together (this field and that one, this frame after that one) would wait for a lucky cut. So one more way to join two
// inputs: a whole line, frame or message goes between two of the first input, or takes the place of one. It comes from the second
// input, or from the words of the dictionary that are whole ones themselves.

/// How long the line, frame or message that begins at `p` says it is; 0 if it does not say. `head`: still in the lines before a
/// WebSocket's frames.
static uint64_t cf_unit_says(const uint8_t *p, size_t n, bool *head) {
    if (cf_speaks == CF_H2) return n >= 9 ? 9 + ((uint64_t)p[0] << 16 | (uint64_t)p[1] << 8 | p[2]) : 0;
    if (cf_speaks == CF_PG) return n >= 5 ? 1 + ((uint64_t)p[1] << 24 | (uint64_t)p[2] << 16 | (uint64_t)p[3] << 8 | p[4]) : 0;
    if (cf_speaks == CF_WS && !*head) {
        if (n < 2) return 0;
        uint64_t first = 2, body = p[1] & 127;
        if (body == 126) {
            if (n < 4) return 0;
            first = 4, body = (uint64_t)p[2] << 8 | p[3];
        } else if (body == 127) {
            if (n < 10) return 0;
            first = 10, body = 0;
            for (int i = 2; i < 10; i++) body = body << 8 | p[i];
            // Longer than any input: it does not end here.
            if (body > UINT32_MAX) return UINT32_MAX;
        }
        return first + (p[1] & 128 ? 4 : 0) + body;
    }
    const uint8_t *end = memchr(p, '\n', n);
    if (end && end - p <= 1) *head = false;
    return end ? (uint64_t)(end - p) + 1 : 0;
}
static size_t cf_unit(const uint8_t *p, size_t n, bool *head) {
    uint64_t len = cf_unit_says(p, n, head);
    return len && len < n ? (size_t)len : n;
}
/// Nothing but whole lines, frames or messages.
static bool cf_whole(const uint8_t *w, size_t n, bool head) {
    for (size_t at = 0; at < n;) {
        uint64_t len = cf_unit_says(w + at, n - at, &head);
        if (!len || len > n - at) return false;
        at += (size_t)len;
    }
    return n > 0;
}
static struct {
    uint8_t *p;
    size_t n;
} cf_words[256];
static uint32_t cf_word_count;
/// CFUZZ_WORDS names the dictionary that libFuzzer reads too, as cfuzz.py writes it: "\xNN\xNN" on each line.
static void cf_read_words(void) {
    const char *path = getenv("CFUZZ_WORDS");
    FILE *f = path ? fopen(path, "r") : NULL;
    static char line[1 << 18];
    while (f && cf_word_count < 256 && fgets(line, sizeof line, f)) {
        size_t n = 0;
        uint8_t *w = malloc(strlen(line) / 4 + 1);
        for (char *x = line + 1; x[0] == '\\' && x[1] == 'x' && isxdigit((unsigned char)x[2]) && isxdigit((unsigned char)x[3]); x += 4)
            w[n++] = (uint8_t)strtoul((char[]){x[2], x[3], 0}, NULL, 16);
        // A client of a WebSocket gets lines first, and frames after them.
        if (cf_whole(w, n, false) || (cf_speaks == CF_WS && cf_mode == CF_CLIENT && cf_whole(w, n, true))) cf_words[cf_word_count].p = w, cf_words[cf_word_count++].n = n;
        else free(w);
    }
    if (f) fclose(f);
    if (getenv("CFUZZ_TELL")) fprintf(stderr, "cfuzz: %u words of the dictionary are whole lines, frames or messages\n", cf_word_count);
}
size_t LLVMFuzzerCustomCrossOver(const uint8_t *a, size_t an, const uint8_t *b, size_t bn, uint8_t *out, size_t room, unsigned int seed) {
    if (cf_mode == CF_CALL || an < 2) return 0;
    uint32_t r = seed * 2654435761u + 1, count = 0;
#define CF_NEXT (r ^= r << 13, r ^= r >> 17, r ^= r << 5)
    const uint8_t *unit = NULL;
    size_t len = 0, where = 2;
    bool head = cf_mode == CF_CLIENT, there = head;
    if (cf_word_count && (bn <= 2 || (CF_NEXT & 1))) {
        uint32_t k = CF_NEXT % cf_word_count;
        unit = cf_words[k].p, len = cf_words[k].n;
    } else {
        for (size_t at = 2; at < bn;) {
            size_t one = cf_unit(b + at, bn - at, &head);
            if (CF_NEXT % ++count == 0) unit = b + at, len = one;
            at += one;
        }
    }
    if (!unit) return 0;
    head = cf_mode == CF_CLIENT, count = 0;
    for (size_t at = 2;;) {
        if (CF_NEXT % ++count == 0) where = at, there = head;
        if (at >= an) break;
        at += cf_unit(a + at, an - at, &head);
    }
    size_t skip = (CF_NEXT & 3) == 0 && where < an ? cf_unit(a + where, an - where, &there) : 0;
#undef CF_NEXT
    if (an - skip + len > room) return 0;
    memcpy(out, a, where);
    memcpy(out + where, unit, len);
    memcpy(out + where + len, a + where + skip, an - where - skip);
    return an - skip + len;
}
int LLVMFuzzerRunDriver(int *argc, char ***argv, int (*one)(const uint8_t *, size_t));
/// cfuzz.py takes these from the inputs that libFuzzer says it ran: they did not get to what the harness is there for.
static void cf_tell_misses(void) {
    fprintf(stderr, "cfuzz: %lld inputs missed their server, the last that did not was input %lld\n", (long long)cf_misses, (long long)cf_last_there);
}
static int cf_all(void) {
    cf_read_words();
    atexit(cf_tell_misses);
    return LLVMFuzzerRunDriver(&sq_argc, &sq_argv, cf_one);
}
#else
// ---- without libFuzzer: the files that were named, each once

static double cf_seconds = 20, cf_megabytes = 2048;
/// The most memory that the program has had so far, which the system remembers.
static void cf_memory(void) {
    struct rusage u;
    getrusage(RUSAGE_SELF, &u);
#ifdef __APPLE__
    double mb = (double)u.ru_maxrss / (1 << 20);
#else
    double mb = (double)u.ru_maxrss / (1 << 10);
#endif
    if (mb > cf_megabytes) cf_fail("more than %g MB of memory", cf_megabytes);
}
/// Ten times a second, for the input that does not end. The one that ends is looked at when it does (cf_file_one).
static void *cf_watch(void *arg) {
    (void)arg;
    for (;; usleep(100000)) {
        double began = cf_began;
        if (began && cf_now() - began > cf_seconds && cf_began == began) cf_fail("the input takes longer than %g s", cf_seconds);
        cf_memory();
    }
    return NULL;
}
static void cf_file_one(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) cf_fail("cannot read %s: %s", path, strerror(errno));
    static uint8_t data[1 << 20];
    size_t n = fread(data, 1, sizeof data, f);
    bool more = n == sizeof data && fgetc(f) != EOF;
    if (more || ferror(f)) cf_fail("cannot read all of %s (an input has at most %zu bytes)", path, sizeof data);
    fclose(f);
    cf_file_is(path);
    // A copy of its own length, so that a read past its end is seen.
    uint8_t *exact = malloc(n ? n : 1);
    memcpy(exact, data, n);
    double began = cf_now();
    cf_one(exact, n);
    if (cf_now() - began > cf_seconds) cf_fail("the input takes longer than %g s", cf_seconds);
    cf_memory();
    // CFUZZ_TELL=MS names the inputs that take longer than that.
    if (getenv("CFUZZ_TELL") && (cf_now() - began) * 1000 > atof(getenv("CFUZZ_TELL"))) fprintf(stderr, "cfuzz: %.0f ms for %s\n", (cf_now() - began) * 1000, path);
    free(exact);
    cf_file_is("");
}
static int cf_by_name(const void *a, const void *b) { return strcmp(*(char *const *)a, *(char *const *)b); }
static int cf_all(void) {
    if (getenv("CFUZZ_SECONDS")) cf_seconds = atof(getenv("CFUZZ_SECONDS"));
    if (getenv("CFUZZ_MB")) cf_megabytes = atof(getenv("CFUZZ_MB"));
    pthread_t t;
    int no = pthread_create(&t, NULL, cf_watch, NULL);
    if (no) cf_fail("nothing watches the clock and the memory: %s", strerror(no));
    __sanitizer_set_death_callback(cf_say_input);
    for (int i = 1; i < sq_argc; i++) {
        if (!strcmp(sq_argv[i], "--quiet") || !strcmp(sq_argv[i], "--deaf")) {
            cf_manner = sq_argv[i][2] == 'q' ? CF_QUIET : CF_DEAF;
            continue;
        }
        DIR *d = opendir(sq_argv[i]);
        if (!d) {
            cf_file_one(sq_argv[i]);
            continue;
        }
        char **names = NULL;
        size_t n = 0, room = 0;
        for (struct dirent *e; (errno = 0, e = readdir(d)) || errno;) {
            if (!e) cf_fail("cannot read all of %s: %s", sq_argv[i], strerror(errno));
            if (e->d_name[0] == '.') continue;
            if (n == room) names = realloc(names, (room = room ? room * 2 : 256) * sizeof *names);
            size_t len = strlen(sq_argv[i]) + strlen(e->d_name) + 2;
            names[n] = malloc(len);
            snprintf(names[n++], len, "%s/%s", sq_argv[i], e->d_name);
        }
        closedir(d);
        qsort(names, n, sizeof *names, cf_by_name);
        for (size_t k = 0; k < n; k++) {
            cf_file_one(names[k]);
            free(names[k]);
        }
        free(names);
    }
    fprintf(stderr, "cfuzz: %lld inputs replayed\n", (long long)cf_inputs);
    return 0;
}
#endif

/// Called by the program, once. `mode`: 0 gives each input to `one`; 1 sends it to the program's server at `port`; 2 makes it what
/// the server of cfuzz_listen() answers, while `one` speaks to that.
int64_t cfuzz_run(int64_t mode, int64_t port) {
    cf_mode = (int)mode;
    cf_port = port;
    const char *speaks = getenv("CFUZZ_SPEAKS");
    if (mode == CF_SERVER && speaks) cf_speaks = !strcmp(speaks, "h2") ? CF_H2 : !strcmp(speaks, "ws") ? CF_WS : CF_RAW;
    if (getenv("CFUZZ_PATIENCE")) cf_patience = atof(getenv("CFUZZ_PATIENCE"));
    if (getenv("CFUZZ_SILENCE") && atoi(getenv("CFUZZ_SILENCE")) > 0) cf_silence = atoi(getenv("CFUZZ_SILENCE"));
    signal(SIGPIPE, SIG_IGN);
    return cf_all();
}
