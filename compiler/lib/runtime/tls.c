#include "squid.h"
#include <curl/curl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#define SQ_TLS 1

static pthread_once_t tls_once = PTHREAD_ONCE_INIT;
static CURLcode tls_init_code;
static void tls_init(void) { tls_init_code = curl_global_init(CURL_GLOBAL_DEFAULT); }
/// Older versions of curl must not start twice at once.
static CURLcode tls_start(void) {
    pthread_once(&tls_once, tls_init);
    return tls_init_code;
}

static void tls_error(SqStr *err, const char *msg) {
    sq_str_drop(*err);
    *err = sq_str_lossy(msg, strlen(msg));
}

// CONNECT_ONLY needs its multi handle until the socket is done.
static void tls_cleanup(CURL *c) {
    char *owner = NULL;
    curl_easy_getinfo(c, CURLINFO_PRIVATE, &owner);
    if (owner) {
        curl_multi_remove_handle((CURLM *)owner, c);
        curl_multi_cleanup((CURLM *)owner);
    }
    curl_easy_cleanup(c);
}
/// `curl_easy_perform`, but it can be stopped. The connections belong to `m`. On success `c` stays in it.
static CURLcode tls_perform(CURL *c, CURLM *m) {
    CURLcode rc = CURLE_FAILED_INIT;
    sq_settle();
    if (!curl_multi_add_handle(m, c)) {
        for (;;) {
            if (sq_stopping()) {
                rc = CURLE_OPERATION_TIMEDOUT;
                break;
            }
            int running;
            if (curl_multi_perform(m, &running)) break;
            if (!running) {
                int left;
                CURLMsg *msg = curl_multi_info_read(m, &left);
                if (msg && msg->msg == CURLMSG_DONE) rc = msg->data.result;
                break;
            }
#if LIBCURL_VERSION_NUM >= 0x074200
            if (curl_multi_poll(m, NULL, 0, sq_slice(1000), NULL)) break;
#else
            int ready;
            if (curl_multi_wait(m, NULL, 0, sq_slice(1000), &ready)) break;
            if (!ready) nanosleep(&(struct timespec){0, 1000000}, NULL);
#endif
        }
        if (rc) curl_multi_remove_handle(m, c);
    }
    return rc;
}
/// For a connection that stays open.
static CURLcode tls_open(CURL *c) {
    sq_settle();
    if (!sq_group) return curl_easy_perform(c);
    CURLM *m = curl_multi_init();
    if (!m) return CURLE_OUT_OF_MEMORY;
    CURLcode rc = tls_perform(c, m);
    if (!rc && !(rc = curl_easy_setopt(c, CURLOPT_PRIVATE, m))) return rc;
    curl_multi_remove_handle(m, c);
    curl_multi_cleanup(m);
    return rc;
}

/// In a program with a limited network, a socket of curl comes from the gate, connected to the host that the URL names, or `route`.
/// curl would otherwise look up the name itself; so it believes that everything is on this machine.
typedef struct {
    CURL *curl;
    const char *route;
    /// 0 for never.
    double until;
    int code;
    struct curl_slist *here;
} TlsGate;
static curl_socket_t tls_gate_socket(void *p, curlsocktype type SQ_UNUSED, struct curl_sockaddr *to SQ_UNUSED) {
    TlsGate *g = p;
    char *url = NULL, *host = NULL, *port = NULL, *name;
    int fd = -1;
    CURLU *parts = curl_url();
    g->code = EINVAL;
    if (g->route) {
        host = strdup(g->route);
        port = strrchr(host, ':');
        *port++ = 0;
    } else if (!curl_easy_getinfo(g->curl, CURLINFO_EFFECTIVE_URL, &url) && !curl_url_set(parts, CURLUPART_URL, url, 0) &&
               !curl_url_get(parts, CURLUPART_HOST, &host, 0)) curl_url_get(parts, CURLUPART_PORT, &port, CURLU_DEFAULT_PORT);
    if (host && port) {
        int n = atoi(port);
        name = host;
        if (*name == '[') { name[strlen(name) - 1] = 0; name++; }
        const double left = g->until - sq_seconds();
        g->code = g->until && left <= 0 ? ETIMEDOUT : sq_dial(name, &n, g->until ? (int)(left * 1000) + 1 : -1, true, false, &fd);
    }
    if (!g->route) curl_free(port);
    if (g->route) free(host); else curl_free(host);
    curl_url_cleanup(parts);
    return fd < 0 ? CURL_SOCKET_BAD : fd;
}
static int tls_gate_connected(void *p SQ_UNUSED, curl_socket_t fd SQ_UNUSED, curlsocktype type SQ_UNUSED) { return CURL_SOCKOPT_ALREADY_CONNECTED; }
/// `g` lasts until `curl_easy_perform` is over. Then `tls_gate_done`.
static CURLcode tls_gate(TlsGate *g, CURL *c, const char *route, int ms) {
    *g = (TlsGate){.curl = c, .route = route, .until = ms > 0 ? sq_seconds() + ms / 1000.0 : 0};
    if (!sq_gated()) return CURLE_OK;
    g->here = curl_slist_append(NULL, "::127.0.0.1:");
    CURLcode rc = g->here ? CURLE_OK : CURLE_OUT_OF_MEMORY;
    if (!rc) rc = curl_easy_setopt(c, CURLOPT_CONNECT_TO, g->here);
    // Nor by way of another host that the environment names.
    if (!rc) rc = curl_easy_setopt(c, CURLOPT_PROXY, "");
    if (!rc) rc = curl_easy_setopt(c, CURLOPT_OPENSOCKETDATA, g);
    if (!rc) rc = curl_easy_setopt(c, CURLOPT_OPENSOCKETFUNCTION, tls_gate_socket);
    return rc ? rc : curl_easy_setopt(c, CURLOPT_SOCKOPTFUNCTION, tls_gate_connected);
}
/// What went wrong at the gate, if it was there: curl knows only that there is no connection.
static const char *tls_gate_done(TlsGate *g, CURL *c, CURLcode rc) {
    if (g->here) {
        curl_easy_setopt(c, CURLOPT_CONNECT_TO, NULL);
        curl_easy_setopt(c, CURLOPT_OPENSOCKETFUNCTION, NULL);
        curl_easy_setopt(c, CURLOPT_SOCKOPTFUNCTION, NULL);
    }
    curl_slist_free_all(g->here);
    return !rc ? NULL : g->code == SQ_LIMITED ? "the limits of this program do not name that address" : g->code == ETIMEDOUT ? curl_easy_strerror(CURLE_OPERATION_TIMEDOUT) : g->code < 0 ? gai_strerror(g->code + 10000) : curl_easy_strerror(rc);
}

// Hold the connection's I/O lock for one call only. Poll without it so the other direction can progress.
static CURLcode tls_send(CURL *c, const void *p, size_t len, size_t *n) {
    // One record at a time. Otherwise curl can send a part and report nothing sent.
    return curl_easy_send(c, p, len < 16384 ? len : 16384, n);
}

// CONNECT_ONLY performs the handshake. A route connects directly to a separate TCP destination.
/// `ca` is text, not a path: whoever reads a file says `!fs`.
static CURL *tls_connect(const char *u, int ms, SqStr ca, struct curl_slist *route, int *fd, SqStr *err) {
    CURLcode rc = tls_start();
    if (rc) {
        tls_error(err, curl_easy_strerror(rc));
        return NULL;
    }
    if (ms == -2) {
        tls_error(err, "invalid timeout");
        return NULL;
    }

    if (!u) {
        tls_error(err, "invalid URL");
        return NULL;
    }
    CURL *c = curl_easy_init();
    if (!c) {
        tls_error(err, "could not initialize TLS");
        return NULL;
    }
#define TLS_SET(k, v)                                                                                                 \
    do {                                                                                                             \
        rc = curl_easy_setopt(c, CURLOPT_##k, v);                                                                    \
        if (rc) goto fail;                                                                                           \
    } while (0)
    TLS_SET(URL, u);
    if (route) {
        TLS_SET(PROXY, "");
        TLS_SET(CONNECT_TO, route);
        TLS_SET(SSL_ENABLE_ALPN, 0L);
    }
#if LIBCURL_VERSION_NUM >= 0x075500
    TLS_SET(PROTOCOLS_STR, "https");
#else
    TLS_SET(PROTOCOLS, (long)CURLPROTO_HTTPS);
#endif
    TLS_SET(CONNECT_ONLY, 1L);
    TLS_SET(HTTP_VERSION, (long)CURL_HTTP_VERSION_1_1);
    TLS_SET(SSL_VERIFYPEER, 1L);
    TLS_SET(SSL_VERIFYHOST, 2L);
    TLS_SET(SSLVERSION, (long)CURL_SSLVERSION_TLSv1_2);
    TLS_SET(NOSIGNAL, 1L);
    if (ms > 0) {
        TLS_SET(CONNECTTIMEOUT_MS, (long)ms);
        TLS_SET(TIMEOUT_MS, (long)ms);
    }
    if (ca.len) {
#if LIBCURL_VERSION_NUM >= 0x074d00
        const struct curl_blob blob = {(void *)ca.ptr, (size_t)ca.len, CURL_BLOB_COPY};
        TLS_SET(CAINFO_BLOB, &blob);
#else
        rc = CURLE_NOT_BUILT_IN;
        goto fail;
#endif
    }
#undef TLS_SET
    TlsGate gate;
    rc = tls_gate(&gate, c, route ? route->data + 2 : NULL, ms);
    if (!rc) rc = tls_open(c);
    const char *why = tls_gate_done(&gate, c, rc);
    if (rc) {
        tls_error(err, why);
        goto cleanup;
    }
    curl_socket_t sock = CURL_SOCKET_BAD;
    rc = curl_easy_getinfo(c, CURLINFO_ACTIVESOCKET, &sock);
    if (rc || sock == CURL_SOCKET_BAD) {
        tls_error(err, rc ? curl_easy_strerror(rc) : "no active socket");
        goto cleanup;
    }
    int one = 1;
    setsockopt((int)sock, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    *fd = (int)sock;
    return c;
fail:
    tls_error(err, curl_easy_strerror(rc));
cleanup:
    tls_cleanup(c);
    return NULL;
}
