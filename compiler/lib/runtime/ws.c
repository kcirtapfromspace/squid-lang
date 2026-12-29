// link: curl
#include "squid.h"
#include <curl/curl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <strings.h>
#include <sys/socket.h>

static int net_ms(double);
static SqHandle *http_takeover_new(void *, void (*)(void *, int, const char *, int64_t, int),
                                   void (*)(void *), void (*)(void *), void (*)(void *));

static pthread_once_t ws_curl_once = PTHREAD_ONCE_INIT;
static CURLcode ws_curl_code;
static void ws_curl_init(void) { ws_curl_code = curl_global_init(CURL_GLOBAL_DEFAULT); }

static int64_t ws_now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

typedef enum { WS_TCP_NET = 0, WS_FD = 1, WS_TLS = 2 } WsKind;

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
    atomic_int timeout_ms;
    // Read-side state (guarded by read_lock).
    char *buf;
    int64_t at, end, cap;
    bool stop_notified;
    int64_t ping_every_ms;
    int64_t ping_timeout_ms;
    int64_t last_recv_ms;
    int64_t ping_sent_ms;
    // Write-side state (guarded by write_lock).
    int close_partial;
} WsConn;

static void ws_conn_drop(SqHandle *h) {
    WsConn *c = (void *)h;
    if (c->kind == WS_FD && c->fd >= 0) close(c->fd);
    if (c->kind == WS_TLS && c->curl) curl_easy_cleanup(c->curl);
    free(c->buf);
    pthread_mutex_destroy(&c->read_lock);
    pthread_mutex_destroy(&c->write_lock);
    pthread_mutex_destroy(&c->io_lock);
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
        int64_t cap = c->cap ? c->cap * 2 : 32768;
        if (cap < c->end + need) cap = c->end + need;
        c->buf = sq_realloc(c->buf, (size_t)cap);
        c->cap = cap;
    }
}

static void ws_buf_maybe_shrink(WsConn *c) {
    if (c->at == c->end) {
        c->at = c->end = 0;
        if (c->cap > 65536) {
            c->buf = sq_realloc(c->buf, 32768);
            c->cap = 32768;
        }
    }
}

static void ws_set_err(SqStr *err, const char *msg) {
    sq_str_drop(*err);
    *err = sq_str_lossy(msg, strlen(msg));
}

// ---- locking and state

static SqHandle *sqx_ws__conn_tcp(void) { return &ws_conn_new(WS_TCP_NET)->h; }
static void sqx_ws__read_lock(SqHandle *h) { pthread_mutex_lock(&((WsConn *)h)->read_lock); }
static void sqx_ws__read_unlock(SqHandle *h) { pthread_mutex_unlock(&((WsConn *)h)->read_lock); }
static void sqx_ws__write_lock(SqHandle *h) { pthread_mutex_lock(&((WsConn *)h)->write_lock); }
static void sqx_ws__write_unlock(SqHandle *h) { pthread_mutex_unlock(&((WsConn *)h)->write_lock); }
static void sqx_ws__shutdown(SqHandle *h) { ws_conn_shutdown((WsConn *)h); }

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
    return f;
}

static bool sqx_ws__mark_close_sent(SqHandle *h) {
    return !atomic_exchange(&((WsConn *)h)->close_sent, true);
}

static void sqx_ws__mark_close_received(SqHandle *h) { ((WsConn *)h)->close_received = true; }

static void sqx_ws__mark_activity(SqHandle *h, bool is_pong) {
    WsConn *c = (void *)h;
    c->last_recv_ms = ws_now();
    if (is_pong) c->ping_sent_ms = 0;
}

static void sqx_ws__mark_ping_sent(SqHandle *h) { ((WsConn *)h)->ping_sent_ms = ws_now(); }

// ---- read buffer helpers (called under read_lock)

static int64_t sqx_ws__buf_available(SqHandle *h) {
    WsConn *c = (void *)h;
    return c->end - c->at;
}

static void sqx_ws__buf_push(SqHandle *h, SqVec *data) {
    WsConn *c = (void *)h;
    int64_t n = sq_vec_len(data);
    if (!n) return;
    ws_buf_reserve(c, n);
    memcpy(c->buf + c->end, data->data, (size_t)n);
    c->end += n;
}

static bool sqx_ws__buf_take(SqHandle *h, int64_t n, SqVec **out) {
    WsConn *c = (void *)h;
    if (n < 0 || c->end - c->at < n) return false;
    sq_vec_drop(*out, &sq_t_u8);
    *out = n ? sq_bytes_new(c->buf + c->at, n) : NULL;
    c->at += n;
    ws_buf_maybe_shrink(c);
    return true;
}

/// Returns byte length through `\r\n\r\n`, -1 if not found yet, -2 if buffer exceeds `limit`.
static int64_t sqx_ws__buf_find_head(SqHandle *h, int64_t limit) {
    WsConn *c = (void *)h;
    int64_t have = c->end - c->at;
    const char *p = c->buf + c->at;
    for (int64_t i = 0; i + 4 <= have; i++) {
        if (p[i] == '\r' && p[i + 1] == '\n' && p[i + 2] == '\r' && p[i + 3] == '\n') return i + 4;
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

/// Fills at least one chunk into `c->buf`.
/// Returns: 0 = got bytes, 1 = EOF, 2 = timeout, 3 = server stopping, 4 = ping due, 5 = ping dead, -1 = error.
static int64_t sqx_ws__raw_fill(SqHandle *h, SqStr *err) {
    WsConn *c = (void *)h;
    int64_t op_start = ws_now();
    for (;;) {
        if (c->cut) return 1;
        if (c->kind == WS_FD && c->server_stopping && !c->stop_notified) {
            c->stop_notified = true;
            return 3;
        }
        if (c->closed) return c->close_sent ? 1 : (ws_set_err(err, "connection closed"), -1);

        int64_t now = ws_now();
        int64_t wait_ms = -1;
        int u_ms = c->timeout_ms;
        if (u_ms > 0) {
            int64_t left = (op_start + u_ms) - now;
            if (left <= 0) return 2;
            wait_ms = left;
        }
        if (c->kind == WS_FD && c->ping_every_ms > 0 && !c->close_sent) {
            if (c->ping_sent_ms > 0) {
                int64_t left = (c->ping_sent_ms + c->ping_timeout_ms) - now;
                if (left <= 0) {
                    ws_conn_shutdown(c);
                    return 5;
                }
                if (wait_ms < 0 || left < wait_ms) wait_ms = left;
            } else {
                int64_t left = (c->last_recv_ms + c->ping_every_ms) - now;
                if (left <= 0) return 4;
                if (wait_ms < 0 || left < wait_ms) wait_ms = left;
            }
        }

        if (!c->buf) {
            char tmp[4096];
            if (c->kind == WS_FD) {
                ssize_t n;
                do n = recv(c->fd, tmp, sizeof tmp, 0);
                while (n < 0 && errno == EINTR);
                if (n > 0) {
                    ws_buf_reserve(c, n);
                    memcpy(c->buf + c->end, tmp, (size_t)n);
                    c->end += n;
                    return 0;
                }
                if (n == 0) return 1;
                if (errno != EAGAIN) {
                    if (c->cut || c->closed) return 1;
                    ws_set_err(err, strerror(errno));
                    return -1;
                }
            } else {
                size_t n = 0;
                pthread_mutex_lock(&c->io_lock);
                CURLcode rc = c->closed ? CURLE_RECV_ERROR : curl_easy_recv(c->curl, tmp, sizeof tmp, &n);
                pthread_mutex_unlock(&c->io_lock);
                if (rc == CURLE_OK) {
                    if (n == 0) return 1;
                    ws_buf_reserve(c, (int64_t)n);
                    memcpy(c->buf + c->end, tmp, n);
                    c->end += (int64_t)n;
                    return 0;
                }
                if (rc != CURLE_AGAIN) {
                    if (c->closed) return 1;
                    ws_set_err(err, curl_easy_strerror(rc));
                    return -1;
                }
            }
        } else {
            ws_buf_reserve(c, 16384);
            int64_t room = c->cap - c->end;
            if (c->kind == WS_FD) {
                ssize_t n;
                do n = recv(c->fd, c->buf + c->end, (size_t)room, 0);
                while (n < 0 && errno == EINTR);
                if (n > 0) {
                    c->end += n;
                    return 0;
                }
                if (n == 0) return 1;
                if (errno != EAGAIN) {
                    if (c->cut || c->closed) return 1;
                    ws_set_err(err, strerror(errno));
                    return -1;
                }
            } else {
                size_t n = 0;
                pthread_mutex_lock(&c->io_lock);
                CURLcode rc = c->closed ? CURLE_RECV_ERROR : curl_easy_recv(c->curl, c->buf + c->end, (size_t)room, &n);
                pthread_mutex_unlock(&c->io_lock);
                if (rc == CURLE_OK) {
                    if (n == 0) return 1;
                    c->end += (int64_t)n;
                    return 0;
                }
                if (rc != CURLE_AGAIN) {
                    if (c->closed) return 1;
                    ws_set_err(err, curl_easy_strerror(rc));
                    return -1;
                }
            }
        }

        struct pollfd fds[2];
        nfds_t nfds = 1;
        fds[0] = (struct pollfd){c->fd, POLLIN, 0};
        if (c->kind == WS_FD && c->stop_fd >= 0 && !c->stop_notified) {
            fds[1] = (struct pollfd){c->stop_fd, POLLIN, 0};
            nfds = 2;
        }
        int pms = wait_ms < 0 ? -1 : wait_ms > INT_MAX ? INT_MAX : (int)wait_ms;
        int r;
        do r = poll(fds, nfds, pms);
        while (r < 0 && errno == EINTR);
        if (r < 0) {
            ws_set_err(err, strerror(errno));
            return -1;
        }
    }
}

static bool ws_write_bytes(WsConn *c, const char *data, int64_t len, SqStr *err) {
    int64_t i = 0;
    while (i < len) {
        if (c->cut || c->closed) {
            ws_set_err(err, "connection closed");
            return false;
        }
        if (c->kind == WS_FD) {
            ssize_t n;
            do n = send(c->fd, data + i, (size_t)(len - i), 0);
            while (n < 0 && errno == EINTR);
            if (n > 0) {
                i += n;
                continue;
            }
            if (n == 0) {
                ws_set_err(err, "connection closed");
                return false;
            }
            if (errno != EAGAIN) {
                ws_set_err(err, strerror(errno));
                return false;
            }
        } else {
            size_t n = 0;
            pthread_mutex_lock(&c->io_lock);
            CURLcode rc = c->closed ? CURLE_SEND_ERROR : curl_easy_send(c->curl, data + i, (size_t)(len - i), &n);
            pthread_mutex_unlock(&c->io_lock);
            if (rc == CURLE_OK) {
                if (n == 0) {
                    ws_set_err(err, "connection closed");
                    return false;
                }
                i += (int64_t)n;
                continue;
            }
            if (rc != CURLE_AGAIN) {
                ws_set_err(err, curl_easy_strerror(rc));
                return false;
            }
        }
        struct pollfd p = {c->fd, POLLOUT, 0};
        int r;
        do r = poll(&p, 1, c->timeout_ms);
        while (r < 0 && errno == EINTR);
        if (r == 0) {
            ws_set_err(err, "write timed out");
            return false;
        }
        if (r < 0) {
            ws_set_err(err, strerror(errno));
            return false;
        }
    }
    return true;
}

/// Called under write_lock.
static bool sqx_ws__raw_write(SqHandle *h, SqVec *data, SqStr *err) {
    WsConn *c = (void *)h;
    if (c->close_partial > 0) {
        static const char close1001[4] = {(char)0x88, 0x02, 0x03, (char)0xe9};
        int left = 4 - c->close_partial;
        if (!ws_write_bytes(c, close1001 + c->close_partial, left, err)) return false;
        c->close_partial = 0;
    }
    int64_t n = sq_vec_len(data);
    return !n || ws_write_bytes(c, data->data, n, err);
}

/// Finishes any partial 1001 close frame started during server stop. Called under write_lock.
static bool sqx_ws__flush_partial_close(SqHandle *h, SqStr *err) {
    WsConn *c = (void *)h;
    if (c->close_partial <= 0) return true;
    static const char close1001[4] = {(char)0x88, 0x02, 0x03, (char)0xe9};
    int left = 4 - c->close_partial;
    if (!ws_write_bytes(c, close1001 + c->close_partial, left, err)) return false;
    c->close_partial = 0;
    return true;
}

// ---- TLS client connect via libcurl CONNECT_ONLY (HTTP/1.1)

static SqHandle *sqx_ws__connect_tls(SqStr url, double timeout, SqStr ca_file, SqStr *err) {
    pthread_once(&ws_curl_once, ws_curl_init);
    if (ws_curl_code) {
        ws_set_err(err, curl_easy_strerror(ws_curl_code));
        return NULL;
    }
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
    CURLcode rc = CURLE_OK;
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
    if (pthread_mutex_trylock(&c->write_lock) == 0) {
        if (!c->close_sent && !c->closed && c->kind == WS_FD && c->fd >= 0) {
            static const unsigned char frame[4] = {0x88, 0x02, 0x03, 0xe9};
            ssize_t n;
            do n = send(c->fd, frame, 4, 0);
            while (n < 0 && errno == EINTR);
            if (n == 4) {
                c->close_sent = true;
            } else if (n > 0 && n < 4) {
                c->close_partial = (int)n;
                c->close_sent = true;
            }
        }
        pthread_mutex_unlock(&c->write_lock);
    }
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
    } else if (stopping) {
        ws_stop_send_1001(conn);
    }
    typedef int64_t (*Handler)(SqEnv *, SqHandle *);
    ((Handler)t->fn.fn)(t->fn.env, &conn->h);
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
    int pe = net_ms(ping_every), pt = net_ms(ping_timeout);
    t->ping_every_ms = pe > 0 ? pe : 0;
    t->ping_timeout_ms = pt > 0 ? pt : 30000;
    pthread_mutex_init(&t->lock, NULL);
    return http_takeover_new(t, ws_takeover_run, ws_takeover_stop, ws_takeover_cut, ws_takeover_drop);
}
