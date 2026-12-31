#include "squid.h"
#include <curl/curl.h>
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
    rc = curl_easy_perform(c);
    if (rc) goto fail;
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
    curl_easy_cleanup(c);
    return NULL;
}
