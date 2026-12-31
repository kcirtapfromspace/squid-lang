// link: ssl
#include "squid.h"
// ---- TLS for the server. Here only for programs that make a certificate (`squid:ssl` in std/http.sq); http.c and ws.c call it
// through the table at the end. No headers of OpenSSL: they differ from system to system, and these few have been the same since 1.1.1.
typedef struct ssl_ctx_st SSL_CTX;
typedef struct ssl_st SSL;
typedef struct bio_st BIO;
typedef struct x509_st X509;
typedef struct evp_pkey_st EVP_PKEY;
typedef int SslPassword(char *, int, int, void *);
extern int OPENSSL_init_ssl(uint64_t, const void *);
extern const void *TLS_server_method(void);
extern SSL_CTX *SSL_CTX_new(const void *);
extern void SSL_CTX_free(SSL_CTX *);
extern int SSL_CTX_up_ref(SSL_CTX *);
extern long SSL_CTX_ctrl(SSL_CTX *, int, long, void *);
extern uint64_t SSL_CTX_set_options(SSL_CTX *, uint64_t);
extern int SSL_CTX_set_cipher_list(SSL_CTX *, const char *);
extern int SSL_CTX_use_certificate(SSL_CTX *, X509 *);
extern int SSL_CTX_use_PrivateKey(SSL_CTX *, EVP_PKEY *);
extern void SSL_CTX_set_alpn_select_cb(SSL_CTX *, int (*)(SSL *, const unsigned char **, unsigned char *, const unsigned char *, unsigned, void *), void *);
extern SSL *SSL_new(SSL_CTX *);
extern void SSL_free(SSL *);
extern int SSL_set_fd(SSL *, int);
extern void SSL_set_accept_state(SSL *);
extern int SSL_do_handshake(SSL *);
extern int SSL_read(SSL *, void *, int);
extern int SSL_write(SSL *, const void *, int);
extern int SSL_shutdown(SSL *);
extern int SSL_get_error(const SSL *, int);
extern void SSL_get0_alpn_selected(const SSL *, const unsigned char **, unsigned *);
extern int SSL_set_ex_data(SSL *, int, void *);
extern void *SSL_get_ex_data(const SSL *, int);
extern BIO *BIO_new_mem_buf(const void *, int);
extern int BIO_free(BIO *);
extern X509 *PEM_read_bio_X509(BIO *, X509 **, SslPassword *, void *);
extern EVP_PKEY *PEM_read_bio_PrivateKey(BIO *, EVP_PKEY **, SslPassword *, void *);
extern int X509_check_private_key(const X509 *, const EVP_PKEY *);
extern void X509_free(X509 *);
extern void EVP_PKEY_free(EVP_PKEY *);
extern unsigned long ERR_peek_last_error(void);
extern void ERR_clear_error(void);
extern const char *ERR_reason_error_string(unsigned long);
enum { SSL_WANT_READ = 2, SSL_WANT_WRITE = 3, SSL_CLOSED = 6, SSL_RECORD = 16384 };

// ---- certificates

typedef struct {
    HttpCertificate c;
    pthread_mutex_t lock;
    SSL_CTX *ctx; // Guarded by the lock. Each connection counts the one that it began with.
} SslCertificate;

static int ssl_no_password(char *buf SQ_UNUSED, int n SQ_UNUSED, int w SQ_UNUSED, void *asked) {
    *(bool *)asked = true;
    return -1; // Without this, OpenSSL asks in the terminal.
}
static void ssl_message(SqStr *error, const char *what) {
    sq_str_drop(*error);
    *error = sq_str_z(what);
    const char *why = ERR_reason_error_string(ERR_peek_last_error());
    // Only the kind of error. What was read is never part of it.
    if (why) {
        sq_str_append(error, SQ_LIT(": "));
        sq_str_append(error, (SqStr){0, why, (int64_t)strlen(why)});
    }
    ERR_clear_error();
}
/// The first protocol of ours that the client has as well.
static int ssl_choose(SSL *ssl, const unsigned char **out, unsigned char *n, const unsigned char *in, unsigned len, void *ctx SQ_UNUSED) {
    const char *ours[] = {SSL_get_ex_data(ssl, 0) ? "\2h2" : "", "\10http/1.1"};
    for (int k = 0; k < 2; k++)
        for (unsigned i = 0; *ours[k] && i < len; i += in[i] + 1u)
            if (in[i] == ours[k][0] && i + in[i] < len && !memcmp(in + i + 1, ours[k] + 1, in[i])) {
                *out = in + i + 1;
                *n = in[i];
                return 0;
            }
    return 2; // Ends the handshake. A client that spoke something else over this could be turned against others.
}
static SSL_CTX *ssl_context(SqStr chain, SqStr key, SqStr *error) {
    if (!OPENSSL_init_ssl(0, NULL)) return ssl_message(error, "OpenSSL does not start"), NULL;
    ERR_clear_error();
    SSL_CTX *ctx = SSL_CTX_new(TLS_server_method());
    BIO *b = BIO_new_mem_buf(chain.len ? chain.ptr : "", (int)chain.len), *k = BIO_new_mem_buf(key.len ? key.ptr : "", (int)key.len);
    X509 *x = NULL;
    EVP_PKEY *p = NULL;
    const char *what = "OpenSSL does not start";
    bool asked = false, good = false;
    if (!ctx || !b || !k) goto done;
    SSL_CTX_ctrl(ctx, 123, 0x0303, NULL); // TLS 1.2 is the oldest.
    // No renegotiation, no compression. An end without a goodbye is an end: HTTP says itself how long things are.
    SSL_CTX_set_options(ctx, 1u << 30 | 1u << 17 | 1u << 7);
    // Writing may do a part, from a buffer that has moved. A connection that waits gives its buffers back.
    SSL_CTX_ctrl(ctx, 33, 1 | 2 | 16, NULL);
    // For TLS 1.2, those that HTTP/2 allows.
    if (!SSL_CTX_set_cipher_list(ctx, "ECDHE+AESGCM:ECDHE+CHACHA20")) goto done;
    SSL_CTX_set_alpn_select_cb(ctx, ssl_choose, NULL);
    what = "there is no certificate in it";
    if (!(x = PEM_read_bio_X509(b, NULL, ssl_no_password, &asked))) goto done;
    what = "it cannot be used";
    if (SSL_CTX_use_certificate(ctx, x) != 1) goto done;
    for (X509 *next; (next = PEM_read_bio_X509(b, NULL, ssl_no_password, &asked));) {
        long ok = SSL_CTX_ctrl(ctx, 89, 1, next);
        X509_free(next);
        what = "one of the chain cannot be used";
        if (ok != 1) goto done;
    }
    // At the end stands "no start line". Anything else is a certificate that cannot be read.
    what = "one of the chain cannot be read";
    if ((ERR_peek_last_error() & 0x7fffff) != 108) goto done;
    ERR_clear_error();
    p = PEM_read_bio_PrivateKey(k, NULL, ssl_no_password, &asked);
    what = asked ? "the key has a password; take it off first" : "there is no key in it";
    if (!p) goto done;
    what = "the key does not belong to it";
    good = X509_check_private_key(x, p) == 1 && SSL_CTX_use_PrivateKey(ctx, p) == 1;
done:
    if (!good) {
        ssl_message(error, what);
        SSL_CTX_free(ctx);
        ctx = NULL;
    }
    BIO_free(b);
    BIO_free(k);
    X509_free(x);
    EVP_PKEY_free(p);
    return ctx;
}
static void ssl_certificate_drop(SqHandle *h) {
    SslCertificate *c = (void *)h;
    SSL_CTX_free(c->ctx);
    pthread_mutex_destroy(&c->lock);
    free(c);
}
static bool sqx_http__replace(SqHandle *h, SqStr chain, SqStr key, SqStr *error) {
    SslCertificate *c = (void *)h;
    SSL_CTX *ctx = NULL;
    if (chain.len > INT_MAX || key.len > INT_MAX) *error = sq_str_z("it is larger than 2 GB");
    else ctx = ssl_context(chain, key, error);
    if (!ctx) return false;
    pthread_mutex_lock(&c->lock);
    SSL_CTX *old = c->ctx;
    c->ctx = ctx;
    pthread_mutex_unlock(&c->lock);
    SSL_CTX_free(old);
    return true;
}

// ---- connections

typedef struct {
    HttpTls t;
    SSL *ssl;
    /// OpenSSL allows one call at a time. Nobody waits for the other side under it.
    pthread_mutex_t lock;
    /// So many bytes were given to it and could not go out. They have to come again before others.
    int owed;
    bool failed;
} SslConn;

static HttpTls *ssl_open(SqHandle *h, int fd, bool http2) {
    SslCertificate *c = (void *)h;
    pthread_mutex_lock(&c->lock);
    SSL *ssl = SSL_new(c->ctx);
    pthread_mutex_unlock(&c->lock);
    if (!ssl) return NULL;
    SSL_set_ex_data(ssl, 0, http2 ? c : NULL);
    SSL_set_accept_state(ssl);
    if (!SSL_set_fd(ssl, fd)) return SSL_free(ssl), NULL;
    SslConn *t = sq_alloc(sizeof *t);
    *t = (SslConn){.t.calls = c->c.calls, .ssl = ssl};
    pthread_mutex_init(&t->lock, NULL);
    return &t->t;
}
/// After a call that did nothing: 0 at the end of the stream, or -1 with `errno`.
static int ssl_result(SslConn *t, int r) {
    int why = SSL_get_error(t->ssl, r), e = errno;
    t->t.want_write = why == SSL_WANT_WRITE;
    if (why == SSL_WANT_READ || why == SSL_WANT_WRITE) return errno = EAGAIN, -1;
    t->failed = why != SSL_CLOSED;
    ERR_clear_error();
    if (why == SSL_CLOSED) return 0;
    errno = why == 5 && e && e != EAGAIN ? e : EPROTO;
    return -1;
}
static int ssl_handshake(HttpTls *h, bool *http2) {
    SslConn *t = (void *)h;
    pthread_mutex_lock(&t->lock);
    ERR_clear_error();
    errno = 0;
    int r = SSL_do_handshake(t->ssl);
    int e = r == 1 ? 0 : ssl_result(t, r) ? errno : EPROTO;
    if (!e) {
        const unsigned char *name;
        unsigned n;
        SSL_get0_alpn_selected(t->ssl, &name, &n);
        *http2 = n == 2;
        h->want_write = false;
    }
    pthread_mutex_unlock(&t->lock);
    return e;
}
/// Asked for a whole record, it leaves nothing behind that `poll` would not know of.
static ssize_t ssl_recv(HttpTls *h, void *p, size_t n) {
    SslConn *t = (void *)h;
    pthread_mutex_lock(&t->lock);
    ERR_clear_error();
    errno = 0;
    int r = t->failed ? (errno = EPIPE, -1) : SSL_read(t->ssl, p, n > INT_MAX ? INT_MAX : (int)n);
    if (r <= 0 && !t->failed) r = ssl_result(t, r);
    int e = errno;
    pthread_mutex_unlock(&t->lock);
    errno = e;
    return r;
}
static ssize_t ssl_send(HttpTls *h, const struct iovec *v, int count) {
    SslConn *t = (void *)h;
    char all[SSL_RECORD];
    size_t n = 0;
    const char *p = all;
    // Pieces go out as one record. A single one needs no copy.
    if (count == 1) {
        p = v->iov_base;
        n = v->iov_len < SSL_RECORD ? v->iov_len : SSL_RECORD;
    } else
        for (int i = 0; i < count && n < SSL_RECORD; i++) {
            size_t k = v[i].iov_len < SSL_RECORD - n ? v[i].iov_len : SSL_RECORD - n;
            memcpy(all + n, v[i].iov_base, k);
            n += k;
        }
    if (!n) return 0;
    pthread_mutex_lock(&t->lock);
    ERR_clear_error();
    errno = 0;
    int r = t->failed ? (errno = EPIPE, -1) : SSL_write(t->ssl, p, t->owed && t->owed <= (int)n ? t->owed : (int)n);
    if (r > 0) {
        t->owed = 0;
        h->want_write = false;
    } else if (!t->failed) {
        if (!t->owed) t->owed = (int)n;
        r = ssl_result(t, r);
        if (!r) errno = EPIPE, r = -1;
    }
    int e = errno;
    pthread_mutex_unlock(&t->lock);
    errno = e;
    return r;
}
/// Says goodbye, if there is room for it.
static void ssl_end(HttpTls *h) {
    SslConn *t = (void *)h;
    pthread_mutex_lock(&t->lock);
    if (!t->failed && !t->owed) SSL_shutdown(t->ssl);
    t->failed = true;
    ERR_clear_error();
    pthread_mutex_unlock(&t->lock);
}
static void ssl_free(HttpTls *h) {
    SslConn *t = (void *)h;
    SSL_free(t->ssl);
    pthread_mutex_destroy(&t->lock);
    free(t);
}
// In quic.c, which follows.
static HttpQuic *quic_open(HttpServer *, SqStr *error);
static int quic_run(HttpQuic *);
static void quic_drop(HttpQuic *);
static const HttpTlsCalls ssl_calls = {ssl_open, ssl_handshake, ssl_recv, ssl_send, ssl_end, ssl_free, quic_open, quic_run, quic_drop};

static SqHandle *sqx_http__certificate(SqStr chain, SqStr key, SqStr *error) {
    SslCertificate *c = sq_handle_new(sizeof *c, ssl_certificate_drop);
    c->c.calls = &ssl_calls;
    pthread_mutex_init(&c->lock, NULL);
    sqx_http__replace(&c->c.h, chain, key, error);
    return &c->c.h;
}
