// link: curl
#include "squid.h"
#include <curl/curl.h>
#include <sys/ioctl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <strings.h>
#include <sys/socket.h>

static int net_open(SqStr, int64_t *, int, bool, int *);
static int net_ms(double);
static SqStr sqx_net__message(int64_t);
static CURLcode http_curl_start(void);
static SqHandle *http_takeover_new(void *, void (*)(void *, int, const char *, int64_t, int),
                                   void (*)(void *), void (*)(void *), void (*)(void *));
static int net_unsent(int);

static int64_t ws_now(void) { return (int64_t)(sq_seconds() * 1000); }

typedef enum { WS_FD, WS_TLS } WsKind;

typedef struct {
    SqHandle h;
    WsKind kind;
    pthread_mutex_t read_lock;
    pthread_mutex_t write_lock;
    pthread_mutex_t io_lock;
    int fd;
    int stop_fd;
    CURL *curl;
    atomic_bool closed;
    atomic_bool close_sent;
    atomic_bool close_received;
    atomic_bool server_stopping;
    atomic_bool cut;
    /// What follows a violation of the protocol is not read.
    atomic_bool failed;
    /// Not positive: none.
    atomic_int timeout_ms;
    // Read-side state (guarded by read_lock).
    char *buf;
    int64_t at, end, cap;
    bool stop_notified;
    int64_t ping_every_ms;
    int64_t ping_timeout_ms;
    int64_t last_recv_ms;
    int64_t ping_sent_ms;
    /// When `receive` gives up, or 0. Pings and the like do not move it, bytes of a message do.
    int64_t read_until;
    bool in_message;
    int64_t moved; // When bytes of a message came last.
    /// For the handshake only.
    int64_t write_until;
    /// When it was decided to close, and when the Close had gone out. A message can be on its way in between.
    _Atomic int64_t close_at, close_out;
    /// As `taken` and `behind`, from the moment when it went out, and where it ends in all that was sent. Valid
    /// once `close_out` is set.
    int64_t close_taken, close_end;
    bool close_behind;
    /// Nothing more can be written. What has come can still be read.
    atomic_bool broken;
    int64_t sent; // Guarded by io_lock.
    /// How much of it the other side had received at the last look, and whether the ping waits behind something.
    int64_t taken;
    bool behind;
    /// The time of that look, once a Close is due, and whether it was after the Close.
    int64_t look;
    bool look_out;
    /// The time for the answer to a Close was over, and so many bytes that had come by then are still to be read.
    bool over;
    int64_t waiting;
    // Small frames that have to go out, and that `receive` must not wait for: another thread may be in the
    // middle of a message, for a client that will only read once it has been heard. Whoever has
    // `write_lock` sends them. The one that has been begun is in `tail` (guarded by write_lock).
    pthread_mutex_t owed_lock;
    char owed[3][136];
    int owed_len[3];
    atomic_bool owes;
    char tail[136];
    int tail_at, tail_end, tail_kind;
} WsConn;
enum { WS_PING, WS_PONG, WS_CLOSE };
/// So often a thread that has sent what was owed looks whether there is more. That happens only if `receive` came
/// upon a Ping each time just while this one had the lock. What is left then goes out with the next call.
enum { WS_TURNS = 100 };

static void ws_conn_drop(SqHandle *h) {
    WsConn *c = (void *)h;
    if (c->kind == WS_FD && c->fd >= 0) close(c->fd);
    if (c->kind == WS_TLS && c->curl) curl_easy_cleanup(c->curl);
    free(c->buf);
    pthread_mutex_destroy(&c->read_lock);
    pthread_mutex_destroy(&c->write_lock);
    pthread_mutex_destroy(&c->io_lock);
    pthread_mutex_destroy(&c->owed_lock);
    free(c);
}

static WsConn *ws_conn_new(WsKind kind) {
    WsConn *c = sq_handle_new(sizeof *c, ws_conn_drop);
    c->kind = kind;
    c->fd = -1;
    c->stop_fd = -1;
    c->timeout_ms = -1;
    pthread_mutex_init(&c->read_lock, NULL);
    pthread_mutex_init(&c->write_lock, NULL);
    pthread_mutex_init(&c->io_lock, NULL);
    pthread_mutex_init(&c->owed_lock, NULL);
    return c;
}

static void ws_conn_shutdown(WsConn *c) {
    if (atomic_exchange(&c->closed, true)) return;
    if (c->kind == WS_FD && c->fd >= 0) {
        shutdown(c->fd, SHUT_RDWR);
    } else if (c->kind == WS_TLS && c->fd >= 0) {
        pthread_mutex_lock(&c->io_lock);
        shutdown(c->fd, SHUT_RDWR);
        pthread_mutex_unlock(&c->io_lock);
    }
}

static void ws_buf_reserve(WsConn *c, int64_t need) {
    if (c->at == c->end) c->at = c->end = 0;
    if (c->end + need > c->cap && c->at > 0) {
        int64_t have = c->end - c->at;
        memmove(c->buf, c->buf + c->at, (size_t)have);
        c->at = 0;
        c->end = have;
    }
    if (c->end + need > c->cap) {
        int64_t cap = c->cap ? c->cap * 2 : 16384;
        if (cap < c->end + need) cap = c->end + need;
        c->buf = sq_realloc(c->buf, (size_t)cap);
        c->cap = cap;
    }
}

static void ws_set_err(SqStr *err, const char *msg) {
    if (!err) return;
    sq_str_drop(*err);
    *err = sq_str_lossy(msg, strlen(msg));
}

static void ws_set_errno(SqStr *err, int e) {
    char buf[256];
    ws_set_err(err, sq_errno_text(e, buf, sizeof buf));
}

// ---- locking and state

static SqHandle *sqx_ws__connect_tcp(SqStr host, int64_t port, double timeout, SqStr *err) {
    int64_t start = ws_now();
    int fd = -1, ms = net_ms(timeout), e = net_open(host, &port, ms, false, &fd);
    if (e) {
        sq_str_drop(*err);
        *err = SQ_LIT("");
        sq_str_append(err, SQ_LIT("connect: "));
        SqStr why = sqx_net__message(e);
        sq_str_append(err, why);
        sq_str_drop(why);
        return NULL;
    }
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    WsConn *c = ws_conn_new(WS_FD);
    c->fd = fd;
    c->read_until = c->write_until = ms > 0 ? start + ms : 0;
    return &c->h;
}
static SqVec *sqx_ws__random(int64_t n) {
    char b[16];
    return n <= 16 && sq_random(b, (size_t)n) ? sq_bytes_new(b, n) : NULL;
}
static void sqx_ws__read_lock(SqHandle *h) { pthread_mutex_lock(&((WsConn *)h)->read_lock); }
static void sqx_ws__read_unlock(SqHandle *h) { pthread_mutex_unlock(&((WsConn *)h)->read_lock); }
static void sqx_ws__write_lock(SqHandle *h) { pthread_mutex_lock(&((WsConn *)h)->write_lock); }
static void sqx_ws__shutdown(SqHandle *h) { ws_conn_shutdown((WsConn *)h); }
/// The handshake is over, and its time limit.
static void sqx_ws__connected(SqHandle *h) {
    WsConn *c = (void *)h;
    c->write_until = c->read_until = 0;
}
static int64_t ws_until(WsConn *c) {
    int ms = c->timeout_ms; // Another thread may change it.
    return ms > 0 ? ws_now() + ms : 0;
}
/// A call of `receive` begins.
static void sqx_ws__read_begin(SqHandle *h) {
    WsConn *c = (void *)h;
    c->read_until = ws_until(c);
    c->in_message = false;
}
/// What is left in the middle of a frame must not be taken for the start of one.
static void sqx_ws__drop_rest(SqHandle *h) { ((WsConn *)h)->at = ((WsConn *)h)->end; }
/// Bytes of a message have come. Only this makes the time limits start again: not the head of a frame, nor a frame
/// with nothing in it, as anybody can send those without end.
static void ws_moved(WsConn *c) {
    c->moved = ws_now();
    c->over = false;
    if (c->read_until) c->read_until = ws_until(c);
}
/// What comes next is part of a message, or it has ended.
static void sqx_ws__in_message(SqHandle *h, bool yes) {
    WsConn *c = (void *)h;
    c->in_message = yes;
    if (yes && c->at < c->end) ws_moved(c);
}

static bool sqx_ws__set_timeout(SqHandle *h, double seconds) {
    int ms = net_ms(seconds);
    if (ms == -2) return false;
    ((WsConn *)h)->timeout_ms = ms;
    return true;
}

static int64_t sqx_ws__flags(SqHandle *h) {
    WsConn *c = (void *)h;
    int64_t f = 0;
    if (c->close_sent) f |= 1;
    if (c->close_received) f |= 2;
    if (c->closed) f |= 4;
    if (c->server_stopping) f |= 8;
    if (c->cut) f |= 16;
    if (c->failed) f |= 32;
    return f;
}

/// The time limit of this call of `receive` is over.
static bool sqx_ws__late(SqHandle *h) {
    WsConn *c = (void *)h;
    return c->read_until && ws_now() >= c->read_until;
}
static void sqx_ws__mark_close_received(SqHandle *h) { ((WsConn *)h)->close_received = true; }
static void sqx_ws__mark_failed(SqHandle *h) { ((WsConn *)h)->failed = true; }

// ---- read buffer helpers (called under read_lock)

static int64_t sqx_ws__buf_available(SqHandle *h) {
    WsConn *c = (void *)h;
    return c->end - c->at;
}

static bool sqx_ws__buf_take(SqHandle *h, int64_t n, SqVec **out) {
    WsConn *c = (void *)h;
    if (n < 0 || c->end - c->at < n) return false;
    sq_vec_drop(*out, &sq_t_u8);
    *out = n ? sq_bytes_new(c->buf + c->at, n) : NULL;
    c->at += n;
    return true;
}

/// Returns byte length through `\r\n\r\n`, -1 if not found yet, -2 if buffer exceeds `limit`.
static int64_t sqx_ws__buf_find_head(SqHandle *h, int64_t limit) {
    WsConn *c = (void *)h;
    int64_t have = c->end - c->at;
    if (!have) return -1;
    const char *p = c->buf + c->at;
    for (int64_t i = 0; i + 4 <= have; i++) {
        if (p[i] == '\r' && p[i + 1] == '\n' && p[i + 2] == '\r' && p[i + 3] == '\n') return i + 4 > limit ? -2 : i + 4;
    }
    return have > limit ? -2 : -1;
}

static void ws_xor_bytes(uint8_t *dst, const uint8_t *src, int64_t n, const uint8_t m[4]) {
    uint64_t k = 0;
    uint8_t k8[8] = {m[0], m[1], m[2], m[3], m[0], m[1], m[2], m[3]};
    memcpy(&k, k8, 8);
    int64_t i = 0;
    for (; i + 8 <= n; i += 8) {
        uint64_t v;
        memcpy(&v, src + i, 8);
        v ^= k;
        memcpy(dst + i, &v, 8);
    }
    for (; i < n; i++) dst[i] = src[i] ^ m[i & 3];
}

static void sqx_ws__mask_in_place(SqVec **data, SqVec *mask) {
    int64_t n = sq_vec_len(*data);
    if (!n || sq_vec_len(mask) < 4) return;
    sq_vec_own(data, 0, &sq_t_u8);
    ws_xor_bytes((uint8_t *)(*data)->data, (const uint8_t *)(*data)->data, n, (const uint8_t *)mask->data);
}

static void sqx_ws__append_masked(SqVec **out, SqVec *payload, SqVec *mask) {
    int64_t n = sq_vec_len(payload);
    if (!n || sq_vec_len(mask) < 4) return;
    sq_vec_own(out, n, &sq_t_u8);
    ws_xor_bytes((uint8_t *)(*out)->data + (*out)->len, (const uint8_t *)payload->data, n, (const uint8_t *)mask->data);
    (*out)->len += n;
}

// ---- raw transport I/O (WS_FD and WS_TLS)

/// Gives what went out, 0 if nothing can now, or -1.
static int64_t ws_send_some(WsConn *c, const char *p, int64_t len, SqStr *err) {
    if (c->cut || c->closed || c->broken) {
        ws_set_err(err, "connection closed");
        return -1;
    }
    if (c->kind == WS_FD) {
        ssize_t n;
        pthread_mutex_lock(&c->io_lock);
        do n = send(c->fd, p, (size_t)len, 0);
        while (n < 0 && errno == EINTR);
        int e = errno;
        if (n > 0) c->sent += n;
        pthread_mutex_unlock(&c->io_lock);
        if (n > 0) return n;
        if (n < 0 && e == EAGAIN) return 0;
        if (n) ws_set_errno(err, e);
        else ws_set_err(err, "connection closed");
        return -1;
    }
    // One record at a time. Of more, curl would send a part and say that it had sent nothing.
    size_t n = 0;
    pthread_mutex_lock(&c->io_lock);
    CURLcode rc = c->closed ? CURLE_SEND_ERROR : curl_easy_send(c->curl, p, len < 16384 ? (size_t)len : 16384, &n);
    c->sent += (int64_t)n;
    pthread_mutex_unlock(&c->io_lock);
    if (rc == CURLE_OK && n) return (int64_t)n;
    if (rc == CURLE_AGAIN) return 0;
    ws_set_err(err, rc ? curl_easy_strerror(rc) : "connection closed");
    return -1;
}
/// The system takes a megabyte at once and then, on a slow line, nothing for a long time. Only this tells
/// whether the other side is still there.
static int64_t ws_taken(WsConn *c) {
    pthread_mutex_lock(&c->io_lock);
    int64_t n = c->sent - net_unsent(c->fd);
    pthread_mutex_unlock(&c->io_lock);
    return n;
}
static int ws_poll_ms(int64_t ms) { return ms > INT_MAX ? INT_MAX : ms < 0 ? 0 : (int)ms; }
/// Called under write_lock.
static bool ws_write_bytes(WsConn *c, const char *data, int64_t len, SqStr *err) {
    int unsent = -1, idle = 0;
    int64_t moved = 0;
    for (int64_t i = 0; i < len;) {
        int64_t n = ws_send_some(c, data + i, len - i, err);
        if (n < 0) return false;
        i += n;
        if (n) {
            unsent = -1;
            idle = 0;
            continue;
        }
        int64_t now = ws_now();
        int left = net_unsent(c->fd);
        if (left != unsent) {
            unsent = left;
            moved = now;
        }
        // A server must not wait for ever for a client that stopped reading.
        int ms = c->timeout_ms;
        int64_t most = ms > 0 ? ms : c->ping_timeout_ms;
        int64_t until = c->write_until ? c->write_until : most ? moved + most : 0;
        // Once a Close is due, nobody waits for ever for one who takes nothing: it may be all that is left to do.
        if (!until && c->close_sent) until = (moved > c->close_at ? moved : c->close_at) + 10000;
        if (until && now >= until) {
            ws_set_err(err, "write timed out");
            return false;
        }
        // TLS can have to read first, which `receive` does. The socket has room all that time.
        if (idle++ && c->kind == WS_TLS) poll(NULL, 0, 1);
        struct pollfd p = {c->fd, POLLOUT, 0};
        // It looks up now and then, to know when the other side took something last.
        int64_t wait = until ? until - now : 1000;
        if (!c->write_until && most && wait > most / 8 + 1) wait = most / 8 + 1;
        if (wait > 1000) wait = 1000; // Another thread may have closed.
        if (poll(&p, 1, ws_poll_ms(wait)) < 0 && errno != EINTR) {
            ws_set_errno(err, errno);
            return false;
        }
    }
    return true;
}

/// Sends what is owed. Called under write_lock. Gives 1 when that is out, 0 if nothing can go now, or -1.
/// The other side can cause new Pongs all the time. So this sends no more than can be due at once, and `wait` does
/// not hold for anything after a Close. If there is more by then, `owes` is still set.
static int ws_pay(WsConn *c, bool wait, SqStr *err) {
    for (int begun = 0;;) {
        if (c->tail_at == c->tail_end) {
            if (begun++ == 3) return 1;
            pthread_mutex_lock(&c->owed_lock);
            // Pings of the other side are answered until its Close has come, even after ours.
            if (c->close_sent) c->owed_len[WS_PING] = 0;
            if (c->close_received) c->owed_len[WS_PONG] = 0;
            // The Close goes first, or somebody who sends Pings without a pause could put it off for ever.
            int k = c->owed_len[WS_CLOSE] ? WS_CLOSE : 0;
            while (k < 3 && !c->owed_len[k]) k++;
            if (k == 3) c->owes = false;
            else {
                memcpy(c->tail, c->owed[k], (size_t)c->owed_len[k]);
                c->tail_at = 0;
                c->tail_end = c->owed_len[k];
                c->tail_kind = k;
                c->owed_len[k] = 0;
            }
            pthread_mutex_unlock(&c->owed_lock);
            if (k == 3) return 1;
            if (k == WS_CLOSE) c->close_behind = net_unsent(c->fd) > 0;
        }
        if (c->close_out) wait = false;
        int64_t n = c->tail_end - c->tail_at;
        if (wait && !ws_write_bytes(c, c->tail + c->tail_at, n, err)) return -1;
        if (!wait) n = ws_send_some(c, c->tail + c->tail_at, n, err);
        if (n <= 0) return (int)n;
        c->tail_at += (int)n;
        if (c->tail_kind == WS_CLOSE && c->tail_at == c->tail_end) {
            c->close_taken = ws_taken(c);
            c->close_end = c->sent; // Only whoever has write_lock changes it.
            c->close_out = ws_now();
        }
    }
}
/// The same without waiting for anything. True if it has to be tried again once the socket can be written.
static bool ws_try_pay(WsConn *c) {
    // Whoever has the lock looks again after giving it back. So nothing is left when this one cannot get it.
    int r = 1;
    for (int turn = 0; turn < WS_TURNS && c->owes && r > 0 && !pthread_mutex_trylock(&c->write_lock); turn++) {
        r = ws_pay(c, false, NULL);
        if (r < 0) {
            c->broken = true;
            pthread_mutex_lock(&c->owed_lock);
            memset(c->owed_len, 0, sizeof c->owed_len);
            c->owes = false;
            pthread_mutex_unlock(&c->owed_lock);
            c->tail_at = c->tail_end = 0;
        }
        pthread_mutex_unlock(&c->write_lock);
    }
    return r == 0;
}
/// False if that would be out of place by now. There is one Close, and no Ping after it.
static bool ws_owe(WsConn *c, int kind, const void *frame, int64_t n) {
    if (n > (int64_t)sizeof c->owed[0]) return false;
    pthread_mutex_lock(&c->owed_lock);
    bool ok = kind == WS_PONG ? !c->close_received : !c->close_sent;
    if (ok) {
        memcpy(c->owed[kind], frame, (size_t)n);
        c->owed_len[kind] = (int)n;
        c->owes = true;
        if (kind == WS_CLOSE) {
            c->close_at = ws_now(); // First, as others look at it only after that.
            c->close_sent = true;
        }
    }
    pthread_mutex_unlock(&c->owed_lock);
    return ok;
}
static void ws_owe_1001(WsConn *c) { ws_owe(c, WS_CLOSE, "\x88\x02\x03\xe9", 4); }
/// Sends the Close, after the message that another thread may be in the middle of. No new one can begin.
static bool sqx_ws__send_close(SqHandle *h, SqVec *frame, SqStr *err) {
    WsConn *c = (void *)h;
    bool first = ws_owe(c, WS_CLOSE, frame->data, frame->len);
    // If it was not the first, that one may still wait behind a message.
    pthread_mutex_lock(&c->write_lock);
    int r = ws_pay(c, true, err);
    bool ok = c->close_out;
    if (!ok && r >= 0) ws_set_err(err, "connection closed"); // `receive` has tried it, in vain.
    pthread_mutex_unlock(&c->write_lock);
    if (ok) ws_try_pay(c);
    else ws_conn_shutdown(c);
    return ok || !first;
}
/// Only the latest one is needed, says the RFC.
static void sqx_ws__pong(SqHandle *h, SqVec *frame) {
    WsConn *c = (void *)h;
    ws_owe(c, WS_PONG, frame->data, frame->len);
    ws_try_pay(c);
}
static void sqx_ws__write_unlock(SqHandle *h) {
    WsConn *c = (void *)h;
    for (int turn = 1;; turn++) {
        int r = c->owes ? ws_pay(c, turn == 1, NULL) : 1;
        pthread_mutex_unlock(&c->write_lock);
        if (r < 0) return ws_conn_shutdown(c);
        if (!r || !c->owes || turn == WS_TURNS || pthread_mutex_trylock(&c->write_lock)) return;
    }
}
/// Called under write_lock.
static bool sqx_ws__raw_write(SqHandle *h, SqVec *data, SqStr *err) {
    WsConn *c = (void *)h;
    if (c->tail_at < c->tail_end) {
        if (!ws_write_bytes(c, c->tail + c->tail_at, c->tail_end - c->tail_at, err)) return false;
        c->tail_at = c->tail_end;
    }
    int64_t n = sq_vec_len(data);
    return !n || ws_write_bytes(c, data->data, n, err);
}

/// Gives what has come, 0 at the end, -1 for nothing now, or -2.
static int64_t ws_receive_some(WsConn *c, char *p, size_t room, SqStr *err) {
    if (c->kind == WS_FD) {
        ssize_t n;
        do n = recv(c->fd, p, room, 0);
        while (n < 0 && errno == EINTR);
        if (n >= 0) return n;
        if (errno == EAGAIN) return -1;
        if (c->cut || c->closed) return 0;
        ws_set_errno(err, errno);
        return -2;
    }
    size_t n = 0;
    pthread_mutex_lock(&c->io_lock);
    CURLcode rc = c->closed ? CURLE_RECV_ERROR : curl_easy_recv(c->curl, p, room, &n);
    pthread_mutex_unlock(&c->io_lock);
    if (rc == CURLE_OK) return (int64_t)n;
    if (rc == CURLE_AGAIN) return -1;
    if (c->closed) return 0;
    ws_set_err(err, curl_easy_strerror(rc));
    return -2;
}
/// After a Close of ours: whether the other side has had its time to answer. If not, `*next` is when to ask again.
/// The time begins when the Close has gone out. It begins again with bytes of a message, and as long as the other
/// side takes what was sent before the Close, but not with anything else, such as Pings and what answers them.
static bool ws_close_over(WsConn *c, int64_t now, bool full, int64_t *next) {
    int64_t most = c->ping_timeout_ms ? c->ping_timeout_ms : 30000;
    bool out = c->close_out;
    if (out && !c->look_out) {
        c->look_out = true;
        c->look = c->close_out;
        c->taken = c->close_taken;
        c->behind = c->close_behind;
    } else if (!c->look || (!out && !full && !c->broken)) {
        // As long as the Close waits behind a message, whoever sends that gives up in time.
        c->look = now;
        c->taken = ws_taken(c);
        c->behind = true;
    }
    if (now >= (c->look > c->moved ? c->look : c->moved) + most) {
        int64_t taken = ws_taken(c);
        if (!c->behind || taken <= c->taken) return true;
        c->look = now;
        c->taken = taken;
        c->behind = !out || taken < c->close_end;
    }
    *next = (c->look > c->moved ? c->look : c->moved) + most;
    return false;
}
/// Fills at least one chunk into `c->buf`.
/// Returns: 0 = got bytes, 1 = EOF, 2 = timeout, 5 = ping dead, -1 = error.
static int64_t sqx_ws__raw_fill(SqHandle *h, SqStr *err) {
    WsConn *c = (void *)h;
    for (;;) {
        if (c->cut) return 1;
        if (c->server_stopping && !c->stop_notified) {
            c->stop_notified = true;
            ws_owe_1001(c);
        }
        if (c->closed) return c->close_sent ? 1 : (ws_set_err(err, "connection closed"), -1);
        bool full = ws_try_pay(c);

        // First what is there: it may have waited while this thread did something else.
        ws_buf_reserve(c, 16384);
        int64_t room = c->cap - c->end;
        if (c->over && room > c->waiting) room = c->waiting;
        if (!room) {
            ws_conn_shutdown(c);
            return 1;
        }
        int64_t n = ws_receive_some(c, c->buf + c->end, (size_t)room, err);
        int64_t now = ws_now();
        if (n > 0) {
            c->end += n;
            // Whoever sends is alive. A client in the middle of a long message cannot answer a ping.
            c->last_recv_ms = now;
            c->ping_sent_ms = 0;
            if (c->in_message) ws_moved(c);
            int64_t next;
            if (c->over) c->waiting -= n;
            else if (c->close_sent && ws_close_over(c, now, full, &next)) {
                // This thread may have done something else for long. So what has come by now still counts. A little
                // more can slip in, which does no harm: what matters is that it ends.
                int there = 0;
                ioctl(c->fd, FIONREAD, &there);
                c->over = true;
                c->waiting = there + (c->kind == WS_TLS ? 32768 : 0); // curl can have some of it already.
            }
            return 0;
        }
        if (n == 0) return 1;
        if (n == -2) return -1;
        // Most sockets wait most of the time. They need no buffer for that.
        if (c->at == c->end) {
            free(c->buf);
            c->buf = NULL;
            c->at = c->end = c->cap = 0;
        }

        // It looks up now and then, as another thread may have sent a Close.
        int64_t until = now + (c->owes && !full ? 100 : 5000), next = 0;
        if (c->read_until) {
            if (now >= c->read_until) return 2;
            if (c->read_until < until) until = c->read_until;
        }
        if (c->close_sent) {
            if (c->over || ws_close_over(c, now, full, &next)) {
                ws_conn_shutdown(c);
                return 1;
            }
        } else if (c->ping_every_ms && c->ping_sent_ms) {
            next = c->ping_sent_ms + c->ping_timeout_ms;
            if (now >= next) {
                // Whoever is still loading a long message is alive, and answers a ping only after it.
                int64_t taken = ws_taken(c);
                if ((c->behind || c->owes) && taken > c->taken) {
                    c->taken = taken;
                    c->behind = c->owes || net_unsent(c->fd);
                    c->ping_sent_ms = now;
                    continue;
                }
                ws_conn_shutdown(c);
                return 5;
            }
        } else if (c->ping_every_ms) {
            next = c->last_recv_ms + c->ping_every_ms;
            if (now >= next) {
                c->behind = pthread_mutex_trylock(&c->write_lock) != 0;
                if (!c->behind) {
                    c->behind = net_unsent(c->fd) > 0;
                    pthread_mutex_unlock(&c->write_lock);
                }
                c->taken = ws_taken(c);
                ws_owe(c, WS_PING, "\x89\0", 2);
                c->ping_sent_ms = now;
                continue;
            }
        }
        if (next && next < until) until = next;

        struct pollfd fds[2] = {{c->fd, POLLIN | (full ? POLLOUT : 0), 0}, {c->stop_fd, POLLIN, 0}};
        int r;
        do r = poll(fds, c->stop_fd >= 0 && !c->stop_notified ? 2 : 1, ws_poll_ms(until - now));
        while (r < 0 && errno == EINTR);
        if (r < 0) {
            ws_set_errno(err, errno);
            return -1;
        }
    }
}
/// The end after a Close of ours. If the socket closed with something unread in it, the system would throw
/// away what is still on its way to the other side, that Close first of all. `reading`: the caller has read_lock.
static void sqx_ws__linger(SqHandle *h, bool reading) {
    WsConn *c = (void *)h;
    // The Close may still be owed, or wait behind the message of another thread.
    pthread_mutex_lock(&c->write_lock);
    bool sent = !c->closed && !c->cut && ws_pay(c, true, NULL) >= 0;
    if (sent) {
        pthread_mutex_lock(&c->io_lock);
        shutdown(c->fd, SHUT_WR);
        pthread_mutex_unlock(&c->io_lock);
        c->broken = true;
    }
    pthread_mutex_unlock(&c->write_lock);
    if (sent && !c->close_received && (reading || !pthread_mutex_trylock(&c->read_lock))) {
        char rest[8192];
        for (int64_t now, until = ws_now() + 2000; !c->cut && (now = ws_now()) < until;) {
            int64_t n = ws_receive_some(c, rest, sizeof rest, NULL);
            if (n == 0 || n == -2) break;
            struct pollfd p = {c->fd, POLLIN, 0};
            if (n < 0) poll(&p, 1, (int)(until - now));
        }
        if (!reading) pthread_mutex_unlock(&c->read_lock);
    }
    ws_conn_shutdown(c);
}

// ---- TLS client connect via libcurl CONNECT_ONLY (HTTP/1.1)

static SqHandle *sqx_ws__connect_tls(SqStr url, double timeout, SqStr ca_file, SqStr *err) {
    CURLcode rc = http_curl_start();
    if (rc) {
        ws_set_err(err, curl_easy_strerror(rc));
        return NULL;
    }
    int64_t start = ws_now();
    int ms = net_ms(timeout);
    if (ms == -2) {
        ws_set_err(err, "invalid timeout");
        return NULL;
    }
    char *u = sq_cstr(url);
    char *ca = ca_file.len ? sq_cstr(ca_file) : NULL;
    if (!u || (ca_file.len && !ca)) {
        free(u);
        free(ca);
        ws_set_err(err, "invalid URL or CA path");
        return NULL;
    }
    CURL *c = curl_easy_init();
    if (!c) {
        free(u);
        free(ca);
        ws_set_err(err, "could not initialize TLS");
        return NULL;
    }
#define WS_SET(k, v)                                                                                                 \
    do {                                                                                                             \
        rc = curl_easy_setopt(c, CURLOPT_##k, v);                                                                    \
        if (rc) goto fail;                                                                                           \
    } while (0)
    WS_SET(URL, u);
#if LIBCURL_VERSION_NUM >= 0x075500
    WS_SET(PROTOCOLS_STR, "https");
#else
    WS_SET(PROTOCOLS, (long)CURLPROTO_HTTPS);
#endif
    WS_SET(CONNECT_ONLY, 1L);
    WS_SET(HTTP_VERSION, (long)CURL_HTTP_VERSION_1_1);
    WS_SET(SSL_VERIFYPEER, 1L);
    WS_SET(SSL_VERIFYHOST, 2L);
    WS_SET(NOSIGNAL, 1L);
    if (ms > 0) {
        WS_SET(CONNECTTIMEOUT_MS, (long)ms);
        WS_SET(TIMEOUT_MS, (long)ms);
    }
    if (ca) WS_SET(CAINFO, ca);
#undef WS_SET
    rc = curl_easy_perform(c);
    if (rc) goto fail;
    curl_socket_t sock = CURL_SOCKET_BAD;
    rc = curl_easy_getinfo(c, CURLINFO_ACTIVESOCKET, &sock);
    if (rc || sock == CURL_SOCKET_BAD) {
        ws_set_err(err, rc ? curl_easy_strerror(rc) : "no active socket");
        goto cleanup;
    }
    int one = 1;
    setsockopt((int)sock, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    free(u);
    free(ca);
    WsConn *conn = ws_conn_new(WS_TLS);
    conn->curl = c;
    conn->fd = (int)sock;
    conn->read_until = conn->write_until = ms > 0 ? start + ms : 0;
    return &conn->h;
fail:
    ws_set_err(err, curl_easy_strerror(rc));
cleanup:
    curl_easy_cleanup(c);
    free(u);
    free(ca);
    return NULL;
}

// ---- server takeover bridge

typedef struct {
    SqFn fn;
    int64_t ping_every_ms;
    int64_t ping_timeout_ms;
    pthread_mutex_t lock;
    WsConn *conn;
    bool stopping;
    bool cut;
} WsTakeover;

static void ws_stop_send_1001(WsConn *c) {
    c->server_stopping = true;
    ws_owe_1001(c);
    ws_try_pay(c);
}

static void ws_takeover_run(void *ctx, int fd, const char *extra, int64_t extra_len, int stop_fd) {
    WsTakeover *t = ctx;
    WsConn *conn = ws_conn_new(WS_FD);
    conn->fd = fd;
    conn->stop_fd = stop_fd;
    conn->ping_every_ms = t->ping_every_ms;
    conn->ping_timeout_ms = t->ping_timeout_ms;
    conn->last_recv_ms = ws_now();
    if (extra_len > 0) {
        ws_buf_reserve(conn, extra_len);
        memcpy(conn->buf, extra, (size_t)extra_len);
        conn->end = extra_len;
    }
    pthread_mutex_lock(&t->lock);
    t->conn = conn;
    sq_retain(&conn->h.h);
    bool stopping = t->stopping, cut = t->cut;
    pthread_mutex_unlock(&t->lock);
    if (cut) {
        conn->cut = true;
        ws_conn_shutdown(conn);
    } else {
        if (stopping) ws_stop_send_1001(conn);
        typedef int64_t (*Handler)(SqEnv *, SqHandle *);
        ((Handler)t->fn.fn)(t->fn.env, &conn->h);
    }
    ws_conn_shutdown(conn);
    pthread_mutex_lock(&conn->read_lock);
    conn->stop_fd = -1;
    pthread_mutex_unlock(&conn->read_lock);
    pthread_mutex_lock(&t->lock);
    t->conn = NULL;
    pthread_mutex_unlock(&t->lock);
    sq_handle_drop(&conn->h);
    sq_handle_drop(&conn->h);
}

static void ws_takeover_stop(void *ctx) {
    WsTakeover *t = ctx;
    pthread_mutex_lock(&t->lock);
    t->stopping = true;
    WsConn *c = t->conn;
    if (c) sq_retain(&c->h.h);
    pthread_mutex_unlock(&t->lock);
    if (c) {
        ws_stop_send_1001(c);
        sq_handle_drop(&c->h);
    }
}

static void ws_takeover_cut(void *ctx) {
    WsTakeover *t = ctx;
    pthread_mutex_lock(&t->lock);
    t->cut = true;
    WsConn *c = t->conn;
    if (c) sq_retain(&c->h.h);
    pthread_mutex_unlock(&t->lock);
    if (c) {
        c->cut = true;
        ws_conn_shutdown(c);
        sq_handle_drop(&c->h);
    }
}

static void ws_takeover_drop(void *ctx) {
    WsTakeover *t = ctx;
    sq_fn_drop(t->fn);
    pthread_mutex_destroy(&t->lock);
    free(t);
}

static SqHandle *sqx_ws__takeover(double ping_every, double ping_timeout, SqFn fn) {
    WsTakeover *t = sq_alloc(sizeof *t);
    memset(t, 0, sizeof *t);
    t->fn = fn;
    sq_retain((SqHdr *)fn.env);
    // At least one, as zero means never, and at most thirty years.
    t->ping_every_ms = ping_every > 0 ? (int64_t)(fmin(ping_every, 1e9) * 1000) + 1 : 0;
    t->ping_timeout_ms = (int64_t)(fmin(ping_timeout, 1e9) * 1000) + 1;
    pthread_mutex_init(&t->lock, NULL);
    return http_takeover_new(t, ws_takeover_run, ws_takeover_stop, ws_takeover_cut, ws_takeover_drop);
}
