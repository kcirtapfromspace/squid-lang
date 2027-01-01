// link: curl
#include "squid.h"
#include <fcntl.h>
#include <curl/curl.h>
#include <poll.h>
#ifdef __linux__
#include <sys/epoll.h>
#include <sys/eventfd.h>
#else
#include <sys/event.h>
#endif
#include <sys/socket.h>
#include <sys/uio.h>
#include <netinet/tcp.h>
#include <netinet/in.h>
#include <strings.h>

static int net_open(SqStr, int64_t *, int, bool, int *);
static int net_accept(int);
static int net_flags(int);
static int net_ms(double);
static SqStr sqx_net__message(int64_t);
static int net_unsent(int);
static SqStr sqx_http__message(int64_t e) { return sqx_net__message(e); }

static bool http_token(const char *p, size_t n) {
    for (size_t i = 0; i < n; i++) {
        unsigned char c = p[i];
        if (!(c >= 'a' && c <= 'z') && !(c >= 'A' && c <= 'Z') && !(c >= '0' && c <= '9') &&
            (!c || !strchr("!#$%&'*+-.^_`|~", c)))
            return false;
    }
    return n > 0;
}
static bool http_value(const char *p, size_t n) {
    for (size_t i = 0; i < n; i++)
        if (((unsigned char)p[i] < 32 && p[i] != '\t') || p[i] == 127) return false;
    return true;
}
static bool http_eq(SqStr s, const char *z) { return s.len == (int64_t)strlen(z) && !strncasecmp(s.ptr, z, s.len); }
static void http_field(SqVec **v, const SqType *t, const char *p, size_t n, const char *x, size_t m) {
    sq_vec_own(v, 1, t);
    char *f = (*v)->data + (*v)->len++ * t->size;
    SqStr name = sq_str_new(p, n);
    for (size_t i = 0; i < n; i++)
        if (p[i] >= 'A' && p[i] <= 'Z') ((char *)name.ptr)[i] += 32;
    *(SqStr *)(f + t->fields[0].offset) = name;
    *(SqStr *)(f + t->fields[1].offset) = sq_str_lossy(x, m);
}
static bool http_ows(char b) { return b == ' ' || b == '\t'; }
static bool http_line(SqStr *out, const SqType *t, char *f, bool server) {
    SqStr name = *(SqStr *)(f + t->fields[0].offset), value = *(SqStr *)(f + t->fields[1].offset);
    if (!http_token(name.ptr, name.len) || !http_value(value.ptr, value.len)) return false;
    if (http_eq(name, "Content-Length") || http_eq(name, "Transfer-Encoding")) return false;
    if (server && (http_eq(name, "Date") || http_eq(name, "Connection"))) return false;
    sq_str_append(out, name);
    sq_str_append(out, SQ_LIT(": "));
    // Space around it is not part of it, and HTTP/2 allows none.
    while (value.len && http_ows(*value.ptr)) value.ptr++, value.len--;
    while (value.len && http_ows(value.ptr[value.len - 1])) value.len--;
    sq_str_append(out, value);
    return true;
}

static pthread_mutex_t http_pool_lock = PTHREAD_MUTEX_INITIALIZER;
static struct { CURL *curl; CURLM *multi; } http_pool[8]; // The connections are kept in `multi`.
static int http_count;
/// The connections in there are from when the program could reach what it could at this turn.
static int http_pool_turn;

typedef struct {
    CURL *curl;
    SqVec **fields, **body;
    const SqType *type;
    int64_t limit;
    size_t head;
    const char *error;
} HttpDownload;
static size_t http_body(char *p, size_t size, size_t count, void *data) {
    HttpDownload *d = data;
    size_t n = size * count;
    if (n > (uint64_t)(d->limit - sq_vec_len(*d->body))) {
        d->error = "response too large";
        return 0;
    }
    if (n) {
        sq_vec_own(d->body, n, &sq_t_u8);
        SqVec *v = *d->body;
        memcpy(v->data + v->len, p, n);
        v->len += n;
    }
    return n;
}
static size_t http_header(char *p, size_t size, size_t count, void *data) {
    HttpDownload *d = data;
    size_t n = size * count;
    if (n >= 5 && !memcmp(p, "HTTP/", 5)) {
        sq_vec_drop(*d->fields, d->type);
        *d->fields = NULL;
        sq_vec_drop(*d->body, &sq_t_u8);
        *d->body = NULL;
        d->head = 0;
        // "See other" asks for a GET. A method we have set would go along, without its body.
        char *code = memchr(p, ' ', n);
        if (code && p + n - code > 4 && !memcmp(code, " 303", 4)) curl_easy_setopt(d->curl, CURLOPT_CUSTOMREQUEST, NULL);
    }
    if (n > 65536 - d->head) {
        d->error = "response headers too large";
        return 0;
    }
    d->head += n;
    char *colon = memchr(p, ':', n);
    if (colon && http_token(p, colon - p)) {
        char *x = colon + 1, *end = p + n;
        while (x < end && (*x == ' ' || *x == '\t')) x++;
        while (end > x && strchr(" \t\r\n", end[-1])) end--;
        http_field(d->fields, d->type, p, colon - p, x, end - x);
    }
    return n;
}
static int64_t sqx_http__send(SqStr url, SqStr method, SqVec *headers, SqVec *body, double timeout, bool follow,
                              int64_t limit, SqVec **fields, SqVec **data, SqStr *message, int64_t *version, const SqType *t) {
    HttpDownload d = {NULL, fields, data, t, limit, 0, NULL};
    char *u = sq_cstr(url), *m = sq_cstr(method);
    struct curl_slist *list = NULL;
    long status = 0;
    int ms = net_ms(timeout);
    const int turn = sq_net_turn;
    CURLcode rc = tls_start();
    CURL *c = NULL;
    CURLM *multi = NULL;
    if (rc) goto done;
    if (!u || !m || !http_token(m, method.len) || ms <= 0 || limit < 0 || !http_value(u, url.len) ||
        (strncasecmp(u, "http://", 7) && strncasecmp(u, "https://", 8))) {
        d.error = "invalid HTTP request";
        goto done;
    }
    for (int64_t i = 0; i < sq_vec_len(headers); i++) {
        SqStr line = SQ_LIT("");
        if (!http_line(&line, t, headers->data + i * t->size, false)) {
            d.error = "invalid HTTP header";
            goto done;
        }
        char *z = sq_cstr(line), *colon = strchr(z, ':');
        sq_str_drop(line);
        // For curl, "Name:" means that it is not to be sent, and "Name;" that it has no value.
        if (!colon[1 + strspn(colon + 1, " \t")]) strcpy(colon, ";");
        struct curl_slist *next = curl_slist_append(list, z);
        free(z);
        if (!next) {
            rc = CURLE_OUT_OF_MEMORY;
            goto done;
        }
        list = next;
    }
    pthread_mutex_lock(&http_pool_lock);
    if (turn != http_pool_turn) {
        while (http_count) {
            curl_easy_cleanup(http_pool[--http_count].curl);
            curl_multi_cleanup(http_pool[http_count].multi);
        }
        http_pool_turn = turn;
    }
    if (http_count) c = http_pool[--http_count].curl, multi = http_pool[http_count].multi;
    pthread_mutex_unlock(&http_pool_lock);
    if (!c) c = curl_easy_init(), multi = curl_multi_init();
    if (!c || !multi) {
        rc = CURLE_FAILED_INIT;
        goto done;
    }
    curl_multi_setopt(multi, CURLMOPT_MAXCONNECTS, 5L); // As many as an easy handle keeps by itself.
    d.curl = c;
#define HTTP_SET(k, v)                                                                                               \
    do {                                                                                                             \
        rc = curl_easy_setopt(c, CURLOPT_##k, v);                                                                    \
        if (rc) goto done;                                                                                           \
    } while (0)
    HTTP_SET(URL, u);
#if LIBCURL_VERSION_NUM >= 0x075500
    HTTP_SET(PROTOCOLS_STR, "http,https");
    HTTP_SET(REDIR_PROTOCOLS_STR, "http,https");
#else
    HTTP_SET(PROTOCOLS, (long)(CURLPROTO_HTTP | CURLPROTO_HTTPS));
    HTTP_SET(REDIR_PROTOCOLS, (long)(CURLPROTO_HTTP | CURLPROTO_HTTPS));
#endif
    HTTP_SET(NOSIGNAL, 1L);
    HTTP_SET(TIMEOUT_MS, (long)ms);
    HTTP_SET(FOLLOWLOCATION, (long)follow);
    HTTP_SET(MAXREDIRS, 20L);
    HTTP_SET(ACCEPT_ENCODING, "gzip");
    HTTP_SET(USERAGENT, "libcurl/" LIBCURL_VERSION); // Some servers refuse a request without one.
    HTTP_SET(HTTPHEADER, list);
    HTTP_SET(WRITEFUNCTION, http_body);
    HTTP_SET(WRITEDATA, &d);
    HTTP_SET(HEADERFUNCTION, http_header);
    HTTP_SET(HEADERDATA, &d);
    if (!strcmp(m, "HEAD")) {
        HTTP_SET(NOBODY, 1L);
    } else {
        if (sq_vec_len(body) || !strcmp(m, "POST")) {
            HTTP_SET(POSTFIELDSIZE_LARGE, (curl_off_t)sq_vec_len(body));
            HTTP_SET(POSTFIELDS, body ? body->data : "");
        }
        if (strcmp(m, "POST") && (strcmp(m, "GET") || sq_vec_len(body))) {
            HTTP_SET(CUSTOMREQUEST, m);
            // On 301 and 302 only POST becomes GET. The rest is sent again as it was, with its body.
            HTTP_SET(POSTREDIR, (long)(CURL_REDIR_POST_301 | CURL_REDIR_POST_302));
        }
    }
    // Without it, libcurl goes on as if nobody had asked. The gate opens no socket for it.
    if (*version == 30 && !strncasecmp(u, "https://", 8) && !sq_gated() && curl_version_info(CURLVERSION_NOW)->features & CURL_VERSION_HTTP3)
        HTTP_SET(HTTP_VERSION, (long)CURL_HTTP_VERSION_3);
    *version = 11;
#undef HTTP_SET
    TlsGate gate;
    rc = tls_gate(&gate, c, NULL, ms);
    if (!rc) {
        rc = tls_perform(c, multi);
        if (!rc) curl_multi_remove_handle(multi, c);
    }
    const char *why = tls_gate_done(&gate, c, rc);
    if (!d.error) d.error = why;
    if (!rc) rc = curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, &status);
    long spoken = 0;
    if (!rc && !curl_easy_getinfo(c, CURLINFO_HTTP_VERSION, &spoken))
        *version = spoken == CURL_HTTP_VERSION_1_0 ? 10 : spoken == CURL_HTTP_VERSION_2_0 ? 20 : spoken == 30 ? 30 : 11;
done:
    if (c && multi) {
        curl_easy_reset(c);
        pthread_mutex_lock(&http_pool_lock);
        if (http_count < 8 && turn == sq_net_turn) {
            http_pool[http_count].curl = c;
            http_pool[http_count++].multi = multi;
            c = NULL;
            multi = NULL;
        }
        pthread_mutex_unlock(&http_pool_lock);
    }
    if (c) curl_easy_cleanup(c);
    if (multi) curl_multi_cleanup(multi);
    curl_slist_free_all(list);
    free(u);
    free(m);
    if (!status || rc) {
        sq_str_drop(*message);
        *message = sq_str_z(d.error ? d.error : curl_easy_strerror(rc));
        return 0;
    }
    return status;
}

// ---- TLS, by way of what `http.certificate` brings along (ssl.c). A program without a certificate has no OpenSSL in it.
typedef struct HttpTls HttpTls;
typedef struct HttpServer HttpServer;
/// The port for HTTP/3 and its thread, which waits for the bell too. See quic.c.
typedef struct {
    int fd, bell[2];
    atomic_bool called, running;
    pthread_t thread;
} HttpQuic;
typedef struct {
    /// Null if there is no memory for it.
    HttpTls *(*open)(SqHandle *certificate, int fd, bool http2);
    /// 0 once it is done, EAGAIN, or an error.
    int (*handshake)(HttpTls *, bool *http2);
    /// As `recv` and `writev`. They may do a part, and what did not go out has to come again.
    ssize_t (*recv)(HttpTls *, void *, size_t);
    ssize_t (*send)(HttpTls *, const struct iovec *, int);
    /// Says goodbye.
    void (*end)(HttpTls *);
    void (*drop)(HttpTls *);
    /// HTTP/3: opens the port, or says why not; begins; gives it back.
    HttpQuic *(*quic)(HttpServer *, SqStr *);
    int (*quic_run)(HttpQuic *);
    void (*quic_drop)(HttpQuic *);
} HttpTlsCalls;
/// One connection's. Every call takes its lock, so one thread can read while another one writes.
struct HttpTls {
    const HttpTlsCalls *calls;
    /// What was tried last waits until the socket can be written.
    atomic_bool want_write;
};
typedef struct {
    SqHandle h;
    const HttpTlsCalls *calls;
} HttpCertificate;
/// A record of TLS holds that much. Whoever asks for it leaves nothing in OpenSSL that the system would not tell of.
enum { HTTP_RECORD = 16384 };
static ssize_t http_recv(HttpTls *tls, int fd, void *p, size_t n) { return tls ? tls->calls->recv(tls, p, n) : recv(fd, p, n, 0); }
static ssize_t http_writev(HttpTls *tls, int fd, const struct iovec *v, int n) { return tls ? tls->calls->send(tls, v, n) : writev(fd, v, n); }
static void http_tls_end(HttpTls *tls) { if (tls) tls->calls->end(tls); }
static void http_tls_free(HttpTls *tls) { if (tls) tls->calls->drop(tls); }

// Each worker owns its connections, including partial reads and writes.
typedef struct HttpWorker HttpWorker;
typedef struct HttpTakeovers HttpTakeovers;
/// A connection of HTTP/2 or HTTP/3. See _h2.c.
typedef struct HttpMux HttpMux;
/// What Squid does for one, and what it keeps of it. Without a type, the server does not speak that version.
typedef struct {
    SqFn start, feed, next, reply, pull, write, abandon, tick;
    const SqType *type;
} HttpCalls;
struct HttpServer {
    SqHandle h;
    SqGroup *group; // Borrowed until run has joined workers and takeovers.
    int fd, threads, idle;
    int64_t limit;
    HttpCertificate *certificate;
    atomic_bool stop, started;
    _Atomic int64_t drain_until;
    atomic_int error;
    SqFn handler;
    const SqType *field;
    unsigned epoch;
    HttpWorker *workers;
    /// How many of them have connections; see `http_plan`.
    atomic_int active;
    struct {
        int64_t requests;
        double worked, slow, waited;
        /// Of the calls since the last change.
        int calls;
        double rate, cores;
        /// How many threads there were before this attempt, or 0, and how much they did.
        int before;
        double usual;
        int clients;
        int way;
        bool changed;
        int rest[3], pause[3];
    } plan;
    HttpTakeovers *takeovers;
    HttpCalls http2, http3;
    HttpQuic *quic;
    /// It did not open since somebody else has the port.
    bool taken;
    /// The field that tells the others of it.
    SqStr alt;
    /// There has been a connection with many requests at once.
    atomic_bool muxes;
    /// Seconds that a handler takes; the last ones count most.
    _Atomic double usual;
};
/// The version times ten, method, target, fields and body.
typedef SqHandle *(*HttpHandler)(SqEnv *, int64_t, SqStr, SqStr, SqVec *, SqVec *);
typedef struct {
    SqHandle h;
    int status;
    SqStr headers;
    SqVec *body;
    SqHandle *takeover;
    bool close;
} HttpReply;

static void http_reply_drop(SqHandle *h) {
    HttpReply *r = (void *)h;
    sq_str_drop(r->headers);
    sq_vec_drop(r->body, &sq_t_u8);
    sq_handle_drop(r->takeover);
    free(h);
}
static bool http_is_stream(SqHandle *);
static SqHandle *http_make_reply(int64_t status, SqVec *fields, SqVec *body, SqHandle *takeover, const SqType *t) {
    HttpReply *r = sq_handle_new(sizeof *r, http_reply_drop);
    r->status = 500;
    bool upgrade = takeover && !http_is_stream(takeover);
    if (upgrade ? status != 101 : (status < 200 || status > 599)) return &r->h;
    for (int64_t i = 0; i < sq_vec_len(fields); i++) {
        char *f = fields->data + i * t->size;
        if (http_eq(*(SqStr *)(f + t->fields[0].offset), "Connection") &&
            http_eq(*(SqStr *)(f + t->fields[1].offset), "close")) {
            r->close = true;
            continue;
        }
        if (!http_line(&r->headers, t, f, true)) {
            sq_str_drop(r->headers);
            r->headers = SQ_LIT("");
            return &r->h;
        }
        sq_str_append(&r->headers, SQ_LIT("\r\n"));
    }
    r->status = (int)status;
    r->body = body;
    if (body) sq_retain(&body->h);
    r->takeover = takeover;
    if (takeover) sq_retain(&takeover->h);
    return &r->h;
}
static SqHandle *sqx_http__reply(int64_t status, SqVec *fields, SqVec *body, const SqType *t) {
    return http_make_reply(status, fields, body, NULL, t);
}
static SqHandle *sqx_http__reply_takeover(int64_t status, SqVec *fields, SqHandle *takeover, const SqType *t) {
    return http_make_reply(status, fields, NULL, takeover, t);
}
static void http_server_drop(SqHandle *h) {
    HttpServer *s = (void *)h;
    if (s->fd >= 0) close(s->fd);
    if (s->quic) s->certificate->calls->quic_drop(s->quic);
    sq_handle_drop((SqHandle *)s->certificate);
    for (int k = 0; k < 2; k++)
        for (int i = 0; i < 8; i++) sq_fn_drop((&(k ? &s->http3 : &s->http2)->start)[i]);
    sq_str_drop(s->alt);
    free(s);
}
static SqHandle *sqx_http__listen(SqStr host, int64_t *port, int64_t threads, int64_t limit, double idle,
                                  int64_t *code) {
    int ms = net_ms(idle), fd = -1;
    if (ms <= 0 || threads < 1 || threads > 1024 || limit < 0) {
        *code = EINVAL;
        return NULL;
    }
    *code = net_open(host, port, -1, true, &fd);
    if (*code) return NULL;
    HttpServer *s = sq_handle_new(sizeof *s, http_server_drop);
    s->fd = fd;
    s->threads = (int)threads;
    s->idle = ms;
    s->limit = limit;
    s->drain_until = INT64_MAX;
    return &s->h;
}
static void sqx_http__secure(SqHandle *h, SqHandle *certificate) {
    ((HttpServer *)h)->certificate = (HttpCertificate *)certificate;
    sq_retain(&certificate->h);
}
static void sqx_http__speaks(SqHandle *h, bool three, SqFn start, SqFn feed, SqFn next, SqFn reply, SqFn pull, SqFn write, SqFn abandon, SqFn tick, const SqType *t) {
    HttpServer *s = (void *)h;
    HttpCalls *c = three ? &s->http3 : &s->http2;
    *c = (HttpCalls){start, feed, next, reply, pull, write, abandon, tick, t};
    for (int i = 0; i < 8; i++) sq_retain((SqHdr *)(&c->start)[i].env);
}
/// The port for HTTP/3, the same as for the others. Gives what is wrong, and whether it is that somebody has it.
static SqStr sqx_http__quic(SqHandle *h, int64_t port, int64_t *taken) {
    HttpServer *s = (void *)h;
    *taken = 0;
    if (!s->certificate) return SQ_LIT("HTTP/3 needs a certificate");
    // Its one socket can send to any address, so it would undo a limit to certain ports, whoever opens it.
    if (sq_gated()) return SQ_LIT("HTTP/3 is not there in a program with a limited network; leave out `http3: true`");
    SqStr why = SQ_LIT("");
    s->quic = s->certificate->calls->quic(s, &why);
    *taken = s->taken;
    char text[64];
    int n = snprintf(text, sizeof text, "Alt-Svc: h3=\":%d\"; ma=86400", (int)port);
    if (s->quic) s->alt = sq_str_new(text, n);
    return why;
}
/// Whether an answer with these fields should say that there is HTTP/3 too.
static bool http_alt(const HttpServer *s, SqStr lines) {
    if (!s->alt.len) return false;
    if (!lines.len) return true;
    for (const char *p = lines.ptr, *end = p + lines.len; end - p > 8; p++) {
        if (!strncasecmp(p, "alt-svc:", 8)) return false;
        if (!(p = memchr(p, '\n', (size_t)(end - p)))) break;
    }
    return true;
}
static void sqx_http__stop(SqHandle *h) { ((HttpServer *)h)->stop = true; }
static atomic_uint http_epoch;
static struct sigaction http_int, http_term;
static void http_interrupt(int signo) {
    http_epoch++;
    // The program may wait for the signal too, with `proc.catch_stop`.
    struct sigaction *old = signo == SIGINT ? &http_int : &http_term;
    if (!(old->sa_flags & SA_SIGINFO) && old->sa_handler != SIG_DFL && old->sa_handler != SIG_IGN) old->sa_handler(signo);
}
static bool http_stopping(HttpServer *s) { return s->stop || s->epoch != http_epoch || sq_stop_flag; }
static int64_t http_now(void) { return (int64_t)(sq_seconds() * 1000); }
/// The time for that is over. Nothing begins any more.
static bool http_too_late(HttpServer *s) { return http_stopping(s) && http_now() >= s->drain_until; }

typedef struct {
    enum { HTTP_START, HTTP_FIELDS, HTTP_FIXED, HTTP_SIZE, HTTP_CHUNK, HTTP_CRLF, HTTP_TRAILERS } state;
    SqStr method, target;
    SqVec *fields, *body;
    bool old, head, close, keep, host, length, transfer, expect, unknown;
    size_t head_bytes;
    uint64_t left;
} HttpRequest;
typedef struct HttpConn HttpConn;
struct HttpConn {
    int fd;
    /// Its place in the worker's list.
    int at;
    HttpConn *next;
    const HttpServer *s;
    HttpTls *tls;
    /// The handshake is over.
    bool secure;
    /// It has had a request, or speaks HTTP/2.
    bool used;
    HttpMux *mux;
    HttpRequest req;
    SqStr in, out;
    /// What follows `out`, when it is too large to be copied for that.
    SqVec *body;
    size_t scan, sent;
    int64_t deadline;
    /// Of the reply, what the client had not received when the system had no more room.
    int unsent;
    /// Waits until it can write, not for something to read.
    bool writing;
    SqHandle *takeover;
    bool closing;
    /// The request was refused and more of it may come, or something else has. Closing with that unread would make
    /// the system send a reset, which can overtake the reply; so it is read and dropped for a while.
    bool linger;
};
/// A thread and its connections.
struct HttpWorker {
    HttpServer *s;
    /// The system's list of what to wait for: a kqueue or an epoll.
    int queue;
    /// Linux only, where a call is something to read.
    int bell;
    /// Free only while a handler runs. Then others can take over the connections that wait.
    pthread_mutex_t lock;
    HttpConn **cs;
    int n, cap;
    /// The one that the handler runs for, or `http_elsewhere`.
    _Atomic(HttpConn *) serving;
    /// Those that are over. An event may still name them until all of a round have been seen.
    HttpConn *grave;
    /// Requests over connections with many at once, for which no thread has come yet, and since when the first one waits.
    struct {
        pthread_mutex_t lock;
        _Atomic(HttpMux *) first;
        HttpMux *last;
        _Atomic int64_t since;
    } asks;
    /// Has answers that have not been sent, as more come right behind; guarded by `asks.lock`.
    _Atomic(HttpMux *) corked;
    int64_t corked_at;
    /// Waits, and has nothing to do.
    atomic_bool asleep;
    SqVec *input;
    SqStr date;
    int64_t date_len;
    time_t date_at;
    bool taken;
    int64_t woke;
    /// Connections that the accepting thread has added, and all of them together.
    pthread_mutex_t gate;
    _Atomic(HttpConn *) fresh;
    /// Nobody would look at them any more.
    bool ended;
    atomic_int load;
    /// So far: requests, and seconds of work without waiting for locks, in all and in slow handlers, and of waiting.
    _Atomic int64_t requests;
    _Atomic double worked, slow, waited;
};
/// Stands for a connection that is not in this worker's list.
static HttpConn http_elsewhere;

static bool mux_begin(HttpWorker *, HttpConn *);
static bool mux_step(HttpWorker *, HttpConn *, bool ready, bool own);
static void mux_leave(HttpConn *);
static void mux_watch(int queue, HttpConn *);
static void mux_unwatch(int queue, HttpConn *);
static bool mux_work(HttpWorker *);
static bool mux_look(HttpServer *);
static void mux_forget(HttpWorker *);

static void http_clear(HttpRequest *q, const SqType *t) {
    sq_str_drop(q->method);
    sq_str_drop(q->target);
    sq_vec_drop(q->fields, t);
    sq_vec_drop(q->body, &sq_t_u8);
    *q = (HttpRequest){0};
}
static const char *http_reason(int status) {
    switch (status) {
    case 101: return "Switching Protocols";
    case 200: return "OK";
    case 201: return "Created";
    case 204: return "No Content";
    case 301: return "Moved Permanently";
    case 302: return "Found";
    case 304: return "Not Modified";
    case 400: return "Bad Request";
    case 404: return "Not Found";
    case 408: return "Request Timeout";
    case 413: return "Content Too Large";
    case 417: return "Expectation Failed";
    case 426: return "Upgrade Required";
    case 431: return "Request Header Fields Too Large";
    case 500: return "Internal Server Error";
    case 501: return "Not Implemented";
    default: return "";
    }
}
/// Nothing comes after the fields.
static bool http_bare(int status) { return status == 204 || status == 205 || status == 304; }
/// True for the first caller. A handler can give the same reply twice, but only one connection can have it.
static bool http_takeover_claim(SqHandle *, bool);
static void http_response(HttpConn *c, int status, HttpReply *r) {
    HttpRequest *q = &c->req;
    bool stream = r && r->takeover && http_is_stream(r->takeover);
    bool upgrade = r && r->takeover && !stream;
    bool has_body = !http_bare(status);
    if (upgrade && q->old) {
        status = 426;
        r = NULL;
        upgrade = false;
    } else if (upgrade || (stream && has_body && !q->head)) {
        if (http_takeover_claim(r->takeover, q->old)) {
            c->takeover = r->takeover;
            sq_retain(&c->takeover->h);
        } else {
            status = 500;
            r = NULL;
            upgrade = stream = false;
        }
    }
    c->linger = !r;
    c->closing = !upgrade && (stream || !r || r->close || q->close || (q->old && !q->keep));
    time_t now = time(NULL);
    static _Thread_local time_t last;
    static _Thread_local char date[64];
    if (now != last || !date[0]) {
        struct tm tm;
        gmtime_r(&now, &tm);
        strftime(date, sizeof date, "%a, %d %b %Y %H:%M:%S GMT", &tm);
        last = now;
    }
    char line[200];
    int n =
        snprintf(line, sizeof line, "HTTP/1.%d %d %s\r\nDate: %s\r\n", !q->old, status, http_reason(status), date);
    sq_str_append(&c->out, (SqStr){0, line, n});
    if (http_alt(c->s, r ? r->headers : SQ_LIT(""))) {
        sq_str_append(&c->out, c->s->alt);
        sq_str_append(&c->out, SQ_LIT("\r\n"));
    }
    SqVec *body = r ? r->body : NULL;
    if (upgrade) {
        sq_str_append(&c->out, SQ_LIT("Connection: Upgrade\r\n"));
    } else {
        if (stream) {
            if (has_body && !q->old) sq_str_append(&c->out, SQ_LIT("Transfer-Encoding: chunked\r\n"));
        } else if (has_body) {
            sq_str_append(&c->out, SQ_LIT("Content-Length: "));
            sq_show_i64(&c->out, sq_vec_len(body));
            sq_str_append(&c->out, SQ_LIT("\r\n"));
        } else {
            body = NULL;
            if (status == 205) sq_str_append(&c->out, SQ_LIT("Content-Length: 0\r\n"));
        }
        if (c->closing)
            sq_str_append(&c->out, SQ_LIT("Connection: close\r\n"));
        else if (q->old)
            sq_str_append(&c->out, SQ_LIT("Connection: keep-alive\r\n"));
    }
    if (r) sq_str_append(&c->out, r->headers);
    sq_str_append(&c->out, SQ_LIT("\r\n"));
    if (!body || q->head) return;
    if (body->len <= 16384) return sq_str_append(&c->out, (SqStr){0, body->data, body->len});
    c->body = body;
    sq_retain(&body->h);
}
static int http_hex(unsigned char b) {
    if (b >= '0' && b <= '9') return b - '0';
    if (b >= 'a' && b <= 'f') return b - 'a' + 10;
    if (b >= 'A' && b <= 'F') return b - 'A' + 10;
    return -1;
}
/// The path of a request and what follows it.
static bool http_target(const char *p, const char *end) {
    for (; p < end; p++) {
        if ((unsigned char)*p <= 32 || *p == 127 || *p == '#') return false;
        if (*p == '%' && (end - p < 3 || http_hex(p[1]) < 0 || http_hex(p[2]) < 0)) return false;
    }
    return true;
}
/// Name or address, and perhaps a port.
static bool http_host(const char *p, const char *end) {
    if (p == end) return false;
    for (const char *i = p; i < end; i++)
        if (http_ows(*i) || !*i || strchr(",/@?#", *i)) return false;
    const char *port = p;
    if (*p == '[') {
        const char *bracket = memchr(p, ']', end - p);
        if (!bracket || bracket == p + 1) return false;
        port = bracket + 1;
    } else {
        while (port < end && *port != ':') {
            if (*port == '[' || *port == ']') return false;
            port++;
        }
        if (port == p) return false;
    }
    if (port == end) return true;
    if (*port++ != ':') return false;
    while (port < end && *port >= '0' && *port <= '9') port++;
    return port == end;
}
static int http_start(HttpRequest *q, char *p, char *end) {
    char *a = memchr(p, ' ', end - p);
    if (!a || !http_token(p, a - p)) return 400;
    char *x = a + 1, *b = memchr(x, ' ', end - x);
    if (!b || b == x || end - b != 9 || memcmp(b, " HTTP/1.", 8) || b[8] < '0' || b[8] > '9') return 400;
    bool star = b - x == 1 && *x == '*';
    if (star && (a - p != 7 || memcmp(p, "OPTIONS", 7))) return 400;
    if (!http_target(x, b)) return 400;
    q->old = b[8] == '0';
    q->method = sq_str_new(p, a - p);
    q->head = sq_str_eq(q->method, SQ_LIT("HEAD"));
    if (!star && *x != '/') {
        int scheme = b - x >= 7 && !strncasecmp(x, "http://", 7)    ? 7
                     : b - x >= 8 && !strncasecmp(x, "https://", 8) ? 8
                                                                    : 0;
        if (!scheme) return 400;
        char *authority = x + scheme;
        x = authority;
        while (x < b && *x != '/' && *x != '?') {
            if (*x == '@') return 400;
            x++;
        }
        if (x == authority) return 400;
    }
    q->target = sq_str_lossy(x, b - x);
    if (!star && (x == b || *x == '?')) {
        SqStr path = sq_str_concat(SQ_LIT("/"), q->target);
        sq_str_drop(q->target);
        q->target = path;
    }
    q->state = HTTP_FIELDS;
    return 0;
}
static int http_tokens(HttpRequest *q, char *x, char *end, bool transfer) {
    for (;;) {
        while (x < end && http_ows(*x)) x++;
        char *start = x;
        while (x < end && *x != ',' && !http_ows(*x)) x++;
        // A list may have empty places.
        if (x == start && !transfer && (x == end || *x == ',')) {
            if (x++ == end) return 0;
            continue;
        }
        if (!http_token(start, x - start)) return 400;
        SqStr word = {0, start, x - start};
        if (transfer) {
            if (q->transfer) return 400;
            if (http_eq(word, "chunked"))
                q->transfer = true;
            else
                q->unknown = true;
        } else {
            if (http_eq(word, "close")) q->close = true;
            if (http_eq(word, "keep-alive")) q->keep = true;
        }
        while (x < end && http_ows(*x)) x++;
        if (x == end) return 0;
        if (*x++ != ',') return 400;
    }
}
static int http_parse_field(HttpRequest *q, const SqType *t, char *p, char *end) {
    char *colon = memchr(p, ':', end - p);
    if (!colon || !http_token(p, colon - p)) return 400;
    char *x = colon + 1;
    while (x < end && http_ows(*x)) x++;
    while (end > x && http_ows(end[-1])) end--;
    if (!http_value(x, end - x)) return 400;
    SqStr k = {0, p, colon - p}, v = {0, x, end - x};
    bool len = http_eq(k, "content-length"), te = http_eq(k, "transfer-encoding"), host = http_eq(k, "host");
    if (q->state == HTTP_TRAILERS) return len || te || host || http_eq(k, "connection") ? 400 : 0;
    http_field(&q->fields, t, p, colon - p, x, end - x);
    if (host) {
        if (q->host || !http_host(x, end)) return 400;
        q->host = true;
    } else if (len) {
        if (q->length || q->transfer || q->unknown || x == end) return 400;
        q->length = true;
        for (; x < end; x++) {
            if (*x < '0' || *x > '9') return 400;
            unsigned d = *x - '0';
            q->left = q->left > (UINT64_MAX - d) / 10 ? UINT64_MAX : q->left * 10 + d;
        }
    } else if (te) {
        if (q->length || q->old) return 400;
        return http_tokens(q, x, end, true);
    } else if (http_eq(k, "connection"))
        return http_tokens(q, x, end, false);
    else if (http_eq(k, "expect")) {
        if (!http_eq(v, "100-continue")) return 417;
        q->expect = true;
    }
    return 0;
}
static int http_chunk_size(HttpRequest *q, char *p, char *end, int64_t limit) {
    if (p == end || http_hex(*p) < 0) return 400;
    uint64_t n = 0;
    while (p < end && http_hex(*p) >= 0) {
        if (n > UINT64_MAX / 16) return 413;
        n = n * 16 + http_hex(*p++);
    }
    while (p < end) {
        while (p < end && http_ows(*p)) p++;
        if (p == end || *p++ != ';') return 400;
        while (p < end && http_ows(*p)) p++;
        char *start = p;
        while (p < end && http_token(p, 1)) p++;
        if (p == start) return 400;
        while (p < end && http_ows(*p)) p++;
        if (p < end && *p == '=') {
            p++;
            while (p < end && http_ows(*p)) p++;
            if (p < end && *p == '"') {
                p++;
                while (p < end && *p != '"') {
                    if (*p == '\\') p++;
                    if (p == end || !http_value(p++, 1)) return 400;
                }
                if (p == end) return 400;
                p++;
            } else {
                start = p;
                while (p < end && http_token(p, 1)) p++;
                if (start == p) return 400;
            }
        }
    }
    if (n > (uint64_t)(limit - sq_vec_len(q->body))) return 413;
    q->left = n;
    q->state = n ? HTTP_CHUNK : HTTP_TRAILERS;
    q->head_bytes = 0;
    return 0;
}
// Consume complete lines and body fragments. Keep only the unfinished line.
static int http_parse(HttpWorker *w, HttpConn *c) {
    HttpServer *s = w->s;
    HttpRequest *q = &c->req;
    char *base = (char *)c->in.ptr, *p = base, *end = base + c->in.len;
    bool done = false;
    while (p < end && !done) {
        if (q->state == HTTP_FIXED || q->state == HTTP_CHUNK) {
            size_t n = end - p;
            if (n > q->left) n = q->left;
            sq_vec_own(&q->body, n, &sq_t_u8);
            memcpy(q->body->data + q->body->len, p, n);
            q->body->len += n;
            p += n;
            q->left -= n;
            if (!q->left) {
                if (q->state == HTTP_FIXED)
                    done = true;
                else
                    q->state = HTTP_CRLF;
            }
            continue;
        }
        char *line = p, *e = p + c->scan;
        while (e < end && *e != '\r' && *e != '\n') e++;
        if (e < end && (*e != '\r' || (end - e > 1 && e[1] != '\n'))) return 400;
        if (end - e < 2) {
            if (q->head_bytes + (end - p) >= 65536)
                return q->state == HTTP_FIELDS || q->state == HTTP_START ? 431 : 400;
            c->scan = e - p;
            break;
        }
        p = e + 2;
        c->scan = 0;
        q->head_bytes += p - line;
        if (q->head_bytes > 65536) return 431;
        int err = 0;
        switch (q->state) {
        case HTTP_START:
            if (line != e) err = http_start(q, line, e); // Some clients end a body with an empty line.
            break;
        case HTTP_FIELDS:
            if (line != e)
                err = http_parse_field(q, s->field, line, e);
            else {
                if (!q->old && !q->host) return 400;
                if (q->unknown) return 501;
                if (q->left > (uint64_t)s->limit) return 413;
                if (q->transfer)
                    q->state = HTTP_SIZE;
                else if (q->left)
                    q->state = HTTP_FIXED;
                else
                    done = true;
                q->head_bytes = 0;
                if (!done) c->deadline = http_now() + s->idle;
                if (q->expect && !done && !q->old) sq_str_append(&c->out, SQ_LIT("HTTP/1.1 100 Continue\r\n\r\n"));
            }
            break;
        case HTTP_CRLF:
            if (line != e) return 400;
            q->state = HTTP_SIZE;
            q->head_bytes = 0;
            break;
        case HTTP_SIZE: err = http_chunk_size(q, line, e, s->limit); break;
        case HTTP_TRAILERS:
            if (e == line)
                done = true;
            else
                err = http_parse_field(q, s->field, line, e);
            break;
        default: return 400;
        }
        if (err) return err;
    }
    c->in.len = end - p;
    if (c->in.len && p != base) memmove(base, p, c->in.len);
    if (done) {
        // The answer would not go out any more, and the client may ask somebody else. So nothing must happen here.
        if (http_too_late(s)) {
            c->closing = true;
            return 0;
        }
        w->serving = c;
        c->used = true;
        double start = sq_seconds() - sq_waited;
        pthread_mutex_unlock(&w->lock);
        SqHandle *h = ((HttpHandler)s->handler.fn)(s->handler.env, q->old ? 10 : 11, q->method, q->target, q->fields, q->body);
        pthread_mutex_lock(&w->lock);
        w->serving = NULL;
        double took = sq_seconds() - sq_waited - start;
        if (took > 2e-3) w->slow = w->slow + took;
        w->requests++;
        if (http_too_late(s)) {
            sq_handle_drop(h);
            c->closing = true;
            return 0;
        }
        HttpReply *r = (void *)h;
        if (http_stopping(s)) q->close = true;
        http_response(c, r->status, r);
        sq_handle_drop(h);
        http_clear(q, s->field);
        c->deadline = http_now() + s->idle;
    }
    return 0;
}

// ---- waiting for many connections

#ifdef __linux__
typedef struct epoll_event HttpEvent;
static int http_queue(void) { return epoll_create1(EPOLL_CLOEXEC); }
static void http_watch(int queue, HttpConn *c, bool first) {
    if (c->mux) return mux_watch(queue, c);
    struct epoll_event e = {.events = c->writing ? EPOLLOUT : EPOLLIN, .data.ptr = c};
    epoll_ctl(queue, first ? EPOLL_CTL_ADD : EPOLL_CTL_MOD, c->fd, &e);
}
static void http_unwatch(int queue, HttpConn *c) {
    if (c->mux) return mux_unwatch(queue, c);
    epoll_ctl(queue, EPOLL_CTL_DEL, c->fd, NULL);
}
static int http_wait(int queue, HttpEvent *e, int n, int ms) { return epoll_wait(queue, e, n, ms); }
/// Null when somebody has called.
static HttpConn *http_ready(HttpEvent *e) { return e->data.ptr; }
/// Lets others call the worker, or says why not.
static int http_bell(HttpWorker *w) {
    w->bell = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    // Each call is an event, so nobody has to read it.
    struct epoll_event e = {.events = EPOLLIN | EPOLLET, .data.ptr = NULL};
    return w->bell < 0 || epoll_ctl(w->queue, EPOLL_CTL_ADD, w->bell, &e) < 0 ? errno : 0;
}
static void http_wake(HttpWorker *w) {
    uint64_t one = 1;
    (void)!write(w->bell, &one, sizeof one);
}
#else
typedef struct kevent HttpEvent;
static int http_queue(void) {
    int fd = kqueue();
    if (fd >= 0) fcntl(fd, F_SETFD, FD_CLOEXEC);
    return fd;
}
static void http_watch(int queue, HttpConn *c, bool first) {
    if (c->mux) return mux_watch(queue, c);
    struct kevent e[2];
    EV_SET(&e[0], c->fd, c->writing ? EVFILT_WRITE : EVFILT_READ, EV_ADD, 0, 0, c);
    EV_SET(&e[1], c->fd, c->writing ? EVFILT_READ : EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
    kevent(queue, e, first ? 1 : 2, NULL, 0, NULL);
}
static void http_unwatch(int queue, HttpConn *c) {
    if (c->mux) return mux_unwatch(queue, c);
    struct kevent e;
    EV_SET(&e, c->fd, c->writing ? EVFILT_WRITE : EVFILT_READ, EV_DELETE, 0, 0, NULL);
    kevent(queue, &e, 1, NULL, 0, NULL);
}
static int http_wait(int queue, HttpEvent *e, int n, int ms) {
    return kevent(queue, NULL, 0, e, n, &(struct timespec){0, ms * 1000000L});
}
static HttpConn *http_ready(HttpEvent *e) { return e->udata; }
static int http_bell(HttpWorker *w) {
    struct kevent e;
    EV_SET(&e, 0, EVFILT_USER, EV_ADD | EV_CLEAR, 0, 0, NULL);
    return kevent(w->queue, &e, 1, NULL, 0, NULL) < 0 ? errno : 0;
}
static void http_wake(HttpWorker *w) {
    struct kevent e;
    EV_SET(&e, 0, EVFILT_USER, 0, NOTE_TRIGGER, 0, NULL);
    kevent(w->queue, &e, 1, NULL, 0, NULL);
}
#endif

// ---- protocol takeovers (such as WebSocket)
// Kept in one block so the rest of http.c only has single-line hooks.
typedef struct HttpTakeover HttpTakeover;
struct HttpTakeover {
    SqHandle h;
    void *ctx;
    /// The socket and `tls` are its own from then on.
    void (*run)(void *ctx, int fd, HttpTls *tls, const char *extra, int64_t extra_len, int stop_fd);
    void (*stop)(void *ctx);
    void (*cut)(void *ctx);
    void (*drop)(void *ctx);
    atomic_bool started;
    HttpServer *server;
    pthread_t thread;
    HttpTakeover *prev, *next;
    int fd;
    HttpTls *tls;
    SqStr extra;
};
static void http_takeover_drop(SqHandle *h) {
    HttpTakeover *t = (void *)h;
    sq_str_drop(t->extra);
    if (t->drop) t->drop(t->ctx);
    free(t);
}
static SqHandle *http_takeover_new(void *ctx,
                                   void (*run)(void *, int, HttpTls *, const char *, int64_t, int),
                                   void (*stop)(void *), void (*cut)(void *), void (*drop)(void *)) {
    HttpTakeover *t = sq_handle_new(sizeof *t, http_takeover_drop);
    t->ctx = ctx;
    t->run = run;
    t->stop = stop;
    t->cut = cut;
    t->drop = drop;
    return &t->h;
}
struct HttpTakeovers {
    pthread_mutex_t lock;
    pthread_cond_t done_cond;
    HttpTakeover *active;
    HttpTakeover *done;
    int stop_pipe[2];
    bool stopped, cut;
    int workers; // That run and can still add to `active`.
};
static int http_takeovers_init(HttpServer *s) {
    HttpTakeovers *ts = sq_alloc(sizeof *ts);
    memset(ts, 0, sizeof *ts);
    ts->stop_pipe[0] = ts->stop_pipe[1] = -1;
#ifdef __linux__
    int e = pipe2(ts->stop_pipe, O_CLOEXEC | O_NONBLOCK) < 0 ? errno : 0;
#else
    int e = pipe(ts->stop_pipe) < 0 ? errno : 0;
    if (!e) e = net_flags(ts->stop_pipe[0]);
    if (!e) e = net_flags(ts->stop_pipe[1]);
#endif
    if (e) {
        if (ts->stop_pipe[0] >= 0) close(ts->stop_pipe[0]);
        if (ts->stop_pipe[1] >= 0) close(ts->stop_pipe[1]);
        free(ts);
        return e;
    }
    pthread_mutex_init(&ts->lock, NULL);
#ifdef __APPLE__
    pthread_cond_init(&ts->done_cond, NULL);
#else
    pthread_condattr_t ca;
    pthread_condattr_init(&ca);
    pthread_condattr_setclock(&ca, CLOCK_MONOTONIC);
    pthread_cond_init(&ts->done_cond, &ca);
    pthread_condattr_destroy(&ca);
#endif
    s->takeovers = ts;
    return 0;
}
static void *http_takeover_thread(void *arg) {
    HttpTakeover *t = arg;
    sq_group = t->server->group;
    HttpTakeovers *ts = t->server->takeovers;
    void *stack = sq_guard_stack();
    // It may have got its turn only now.
    if (t->cut && http_too_late(t->server)) t->cut(t->ctx);
    t->run(t->ctx, t->fd, t->tls, t->extra.ptr, t->extra.len, ts->stop_pipe[0]);
    sq_str_drop(t->extra);
    t->extra = SQ_LIT("");
    sq_unguard_stack(stack);
    pthread_mutex_lock(&ts->lock);
    if (t->prev) t->prev->next = t->next;
    else ts->active = t->next;
    if (t->next) t->next->prev = t->prev;
    t->prev = NULL;
    t->next = ts->done;
    ts->done = t;
    pthread_cond_signal(&ts->done_cond);
    pthread_mutex_unlock(&ts->lock);
    return NULL;
}
/// Starts its thread. What it needs is in it already.
static int http_takeover_begin(HttpServer *s, HttpTakeover *t) {
    HttpTakeovers *ts = s->takeovers;
    pthread_mutex_lock(&ts->lock);
    t->server = s;
    t->prev = NULL;
    t->next = ts->active;
    if (ts->active) ts->active->prev = t;
    ts->active = t;
    sq_retain(&t->h.h);
    // The client has been promised a connection. If the server stops just now, it is told so there.
    if (ts->stopped && t->stop) t->stop(t->ctx);
    if (ts->cut && t->cut) t->cut(t->ctx);
    pthread_attr_t attr;
    int e = pthread_attr_init(&attr);
    if (!e) {
        pthread_attr_setstacksize(&attr, 8 << 20);
        e = pthread_create(&t->thread, &attr, http_takeover_thread, t);
        pthread_attr_destroy(&attr);
    }
    if (e) {
        ts->active = t->next;
        if (ts->active) ts->active->prev = NULL;
        t->next = NULL;
        sq_handle_drop(&t->h);
    }
    pthread_mutex_unlock(&ts->lock);
    return e;
}
/// On success the connection has no socket any more.
static void http_takeover_handoff(HttpWorker *w, HttpConn *c) {
    HttpTakeover *t = (HttpTakeover *)c->takeover;
    if (!w->s->takeovers || !t || http_too_late(w->s)) return;
    http_unwatch(w->queue, c);
    t->fd = c->fd;
    t->tls = c->tls;
    t->extra = c->in;
    if (http_takeover_begin(w->s, t)) {
        t->tls = NULL;
        t->extra = SQ_LIT("");
        return;
    }
    c->in = SQ_LIT("");
    sq_handle_drop(c->takeover);
    c->takeover = NULL;
    c->tls = NULL;
    c->fd = -1;
}
static void http_takeover_reap(HttpServer *s) {
    HttpTakeovers *ts = s->takeovers;
    if (!ts) return;
    pthread_mutex_lock(&ts->lock);
    HttpTakeover *list = ts->done;
    ts->done = NULL;
    pthread_mutex_unlock(&ts->lock);
    while (list) {
        HttpTakeover *next = list->next;
        pthread_join(list->thread, NULL);
        sq_handle_drop(&list->h);
        list = next;
    }
}
static void http_takeover_stop(HttpServer *s) {
    HttpTakeovers *ts = s->takeovers;
    if (!ts) return;
    pthread_mutex_lock(&ts->lock);
    ts->stopped = true;
    for (HttpTakeover *t = ts->active; t; t = t->next)
        if (t->stop) t->stop(t->ctx);
    if (ts->stop_pipe[1] >= 0) {
        close(ts->stop_pipe[1]);
        ts->stop_pipe[1] = -1;
    }
    pthread_mutex_unlock(&ts->lock);
}
static void http_takeover_workers(HttpServer *s, int more) {
    HttpTakeovers *ts = s->takeovers;
    pthread_mutex_lock(&ts->lock);
    ts->workers += more;
    pthread_cond_signal(&ts->done_cond);
    pthread_mutex_unlock(&ts->lock);
}
/// Waits for all workers and all connections that were taken over. Those have until `drain_until`, also when a
/// worker is in a handler for longer.
static void http_takeover_drain(HttpServer *s) {
    HttpTakeovers *ts = s->takeovers;
    if (!ts) return;
    for (;;) {
        http_takeover_reap(s);
        sq_settle(); // Nobody accepts any more, so what the handlers still print is sent here: every 50 ms.
        pthread_mutex_lock(&ts->lock);
        if (!ts->active && !ts->done && !ts->workers) {
            pthread_mutex_unlock(&ts->lock);
            break;
        }
        if (ts->done) {
            pthread_mutex_unlock(&ts->lock);
            continue;
        }
        int64_t now = http_now();
        if (!ts->cut && now >= s->drain_until) {
            for (HttpTakeover *t = ts->active; t; t = t->next)
                if (t->cut) t->cut(t->ctx);
            ts->cut = true;
        }
        if (ts->cut) {
            pthread_cond_wait(&ts->done_cond, &ts->lock);
        } else {
            int64_t wait_ms = s->drain_until - now;
            if (wait_ms > 50) wait_ms = 50;
            if (wait_ms < 1) wait_ms = 1;
#ifdef __APPLE__
            struct timespec rel = {wait_ms / 1000, (wait_ms % 1000) * 1000000L};
            pthread_cond_timedwait_relative_np(&ts->done_cond, &ts->lock, &rel);
#else
            struct timespec abs;
            clock_gettime(CLOCK_MONOTONIC, &abs);
            abs.tv_sec += wait_ms / 1000;
            abs.tv_nsec += (wait_ms % 1000) * 1000000L;
            if (abs.tv_nsec >= 1000000000L) {
                abs.tv_sec++;
                abs.tv_nsec -= 1000000000L;
            }
            pthread_cond_timedwait(&ts->done_cond, &ts->lock, &abs);
#endif
        }
        pthread_mutex_unlock(&ts->lock);
    }
}
static void http_takeovers_free(HttpServer *s) {
    HttpTakeovers *ts = s->takeovers;
    if (!ts) return;
    if (ts->stop_pipe[0] >= 0) close(ts->stop_pipe[0]);
    if (ts->stop_pipe[1] >= 0) close(ts->stop_pipe[1]);
    pthread_cond_destroy(&ts->done_cond);
    pthread_mutex_destroy(&ts->lock);
    free(ts);
    s->takeovers = NULL;
}

// ---- streamed replies

// A copy may outlive the callback. The writer owns the socket until it wakes all
// waiters with shutdown and takes the wait lock exclusively to retire both fds.
typedef struct {
    SqHandle h;
    pthread_mutex_t write;
    pthread_rwlock_t wait;
    atomic_bool ended;
    HttpTakeover *owner;
    HttpTls *tls;
    SqFn writer;
    int stop_fd;
    bool old;
    /// In HTTP/2 it is one of many on this connection, and its number. Then the thread has no socket of its own.
    HttpMux *mux;
    int64_t id;
} HttpStream;
static int mux_stream_write(HttpStream *, SqVec *);
static bool mux_stream_wait(HttpStream *, int64_t until);
static void mux_stream_wake(HttpStream *);
static void mux_stream_run(HttpStream *);

static void http_stream_drop(SqHandle *h) {
    HttpStream *s = (void *)h;
    pthread_mutex_destroy(&s->write);
    pthread_rwlock_destroy(&s->wait);
    sq_handle_drop((SqHandle *)s->mux);
    free(s);
}

// No next request on this connection. Read past pipelined bytes to see EOF.
static bool http_stream_alive(HttpStream *s) {
    if (s->ended || http_stopping(s->owner->server)) return false;
    char discard[4096];
    ssize_t n = http_recv(s->tls, s->owner->fd, discard, sizeof discard);
    return n > 0 || (n < 0 && (errno == EAGAIN || errno == EINTR));
}

static bool sqx_http__stream_wait(SqHandle *h, double seconds) {
    HttpStream *s = (void *)h;
    int64_t until = http_now() + (int64_t)ceil(fmin(fmax(seconds, 0), 1e9) * 1000);
    if (s->mux) return mux_stream_wait(s, until);
    pthread_rwlock_rdlock(&s->wait);
    bool alive = false;
    while (http_stream_alive(s)) {
        int64_t left = until - http_now();
        if (left <= 0 || sq_stopping()) {
            alive = true;
            break;
        }
        struct pollfd p[] = {{s->owner->fd, POLLIN, 0}, {s->stop_fd, POLLIN, 0}};
        if (poll(p, 2, sq_slice(left > INT_MAX ? INT_MAX : (int)left)) < 0 && errno != EINTR) break;
        if (p[1].revents) break;
    }
    pthread_rwlock_unlock(&s->wait);
    return alive;
}

static int http_stream_send(HttpStream *s, const char *data, size_t len) {
    if (!http_stream_alive(s)) return EPIPE;
    char size[32];
    int n = snprintf(size, sizeof size, "%zx\r\n", len);
    struct iovec v[] = {{size, (size_t)n}, {(char *)data, len}, {"\r\n", 2}};
    int end = s->old ? 2 : 3;
    int fd = s->owner->fd, idle = s->owner->server->idle;
    int pending = 0;
    int64_t until = http_now() + idle;
    for (int i = s->old ? 1 : 0; i < end;) {
        if (http_stopping(s->owner->server)) return EPIPE;
        ssize_t sent = http_writev(s->tls, fd, v + i, end - i);
        if (sent > 0) {
            until = http_now() + idle;
            pending = 0;
            while (i < end && (size_t)sent >= v[i].iov_len) sent -= v[i++].iov_len;
            if (i < end) {
                v[i].iov_base = (char *)v[i].iov_base + sent;
                v[i].iov_len -= sent;
            }
            continue;
        }
        if (!sent) return EPIPE;
        if (errno == EINTR) continue;
        if (errno != EAGAIN) return errno;
        int64_t left = until - http_now();
        if (sq_stopping()) return ETIMEDOUT;
        if (!pending) pending = net_unsent(fd);
        if (left <= 0) {
            // As for ordinary replies, count progress within the kernel send buffer.
            int now = net_unsent(fd);
            if (now >= pending) return ETIMEDOUT;
            pending = now;
            until = http_now() + idle;
            continue;
        }
        struct pollfd p[] = {{fd, POLLIN | POLLOUT, 0}, {s->stop_fd, POLLIN, 0}};
        if (poll(p, 2, sq_slice((int)left)) < 0 && errno != EINTR) return errno;
        if (p[1].revents || (p[0].revents && !http_stream_alive(s))) return EPIPE;
    }
    return 0;
}

static int64_t sqx_http__stream_write(SqHandle *h, SqVec *bytes) {
    HttpStream *s = (void *)h;
    pthread_mutex_lock(&s->write);
    int e;
    if (s->mux) e = mux_stream_write(s, bytes);
    else if (sq_vec_len(bytes)) e = http_stream_send(s, bytes->data, bytes->len);
    else e = http_stream_alive(s) ? 0 : EPIPE;
    if (e && !s->ended) {
        s->ended = true;
        if (!s->mux) shutdown(s->owner->fd, SHUT_RDWR);
    }
    pthread_mutex_unlock(&s->write);
    return e;
}

/// The server stops. Those of HTTP/1 see that by themselves.
static void http_stream_stop(void *ctx) {
    HttpStream *s = ctx;
    if (s->mux) mux_stream_wake(s);
}
static void http_stream_cut(void *ctx) {
    HttpStream *s = ctx;
    if (s->mux) return;
    pthread_rwlock_rdlock(&s->wait);
    if (!s->ended) shutdown(s->owner->fd, SHUT_RDWR);
    pthread_rwlock_unlock(&s->wait);
}

static void http_stream_run(void *ctx, int fd, HttpTls *tls, const char *extra, int64_t extra_len, int stop_fd) {
    HttpStream *s = ctx;
    if (s->mux) return mux_stream_run(s);
    s->stop_fd = stop_fd;
    s->tls = tls;
    sq_str_drop(s->owner->extra);
    s->owner->extra = SQ_LIT("");
    // One that never began has not said everything.
    if (http_stopping(s->owner->server)) s->ended = true;
    else ((void (*)(SqEnv *, SqHandle *))s->writer.fn)(s->writer.env, &s->h);
    pthread_mutex_lock(&s->write);
    // No write was refused, so the reply is whole, even when the server is stopping.
    // Then there is no time to wait: the end goes out now or not at all.
    if (!s->old && !s->ended) {
        if (http_stopping(s->owner->server)) (void)!http_writev(tls, fd, &(struct iovec){"0\r\n\r\n", 5}, 1);
        else http_stream_send(s, "", 0);
    }
    if (!s->ended) http_tls_end(tls);
    // Send the FIN before closing with unread pipelined input.
    shutdown(fd, SHUT_WR);
    s->ended = true;
    shutdown(fd, SHUT_RD);
    pthread_rwlock_wrlock(&s->wait);
    http_tls_free(tls);
    close(fd);
    pthread_rwlock_unlock(&s->wait);
    pthread_mutex_unlock(&s->write);
}

static void http_stream_release(void *ctx) {
    HttpStream *s = ctx;
    sq_fn_drop(s->writer);
    sq_handle_drop(&s->h);
}

static SqHandle *sqx_http__stream(SqFn fn) {
    HttpStream *s = sq_handle_new(sizeof *s, http_stream_drop);
    pthread_mutex_init(&s->write, NULL);
    pthread_rwlock_init(&s->wait, NULL);
    s->writer = fn;
    sq_retain((SqHdr *)fn.env);
    SqHandle *h = http_takeover_new(s, http_stream_run, http_stream_stop, http_stream_cut, http_stream_release);
    s->owner = (HttpTakeover *)h;
    return h;
}

static bool http_is_stream(SqHandle *h) { return ((HttpTakeover *)h)->run == http_stream_run; }
static bool http_takeover_claim(SqHandle *h, bool old) {
    HttpTakeover *t = (void *)h;
    if (atomic_exchange(&t->started, true)) return false;
    if (http_is_stream(h)) ((HttpStream *)t->ctx)->old = old;
    return true;
}

// ---- one connection

static size_t http_size(const HttpConn *c) { return (size_t)c->out.len + (size_t)sq_vec_len(c->body); }
static ssize_t http_send(HttpConn *c) {
    size_t head = (size_t)c->out.len, sent = c->sent;
    struct iovec v[2] = {{(char *)c->out.ptr + sent, head - sent}, {NULL, 0}};
    if (c->body && sent >= head) v[0] = (struct iovec){c->body->data + (sent - head), (size_t)c->body->len - (sent - head)};
    else if (c->body) v[1] = (struct iovec){c->body->data, (size_t)c->body->len};
    if (c->tls) return c->tls->calls->send(c->tls, v, v[1].iov_len ? 2 : 1);
    if (!v[1].iov_len) return send(c->fd, v[0].iov_base, v[0].iov_len, 0);
    return sendmsg(c->fd, &(struct msghdr){.msg_iov = v, .msg_iovlen = 2}, 0);
}
/// Nothing more goes out. What still comes is read and dropped for a while.
static void http_linger(HttpConn *c, int64_t now) {
    http_tls_end(c->tls);
    shutdown(c->fd, SHUT_WR);
    c->closing = c->linger = true;
    c->deadline = now + 2000;
}
static bool http_io(HttpWorker *w, HttpConn *c, bool ready) {
    HttpServer *s = w->s;
    int fd = c->fd;
    int64_t now = http_now();
    if (c->linger && !c->out.len) {
        char rest[8192];
        ssize_t n = recv(fd, rest, sizeof rest, 0);
        return now < c->deadline && (n > 0 || (n < 0 && (errno == EAGAIN || errno == EINTR)));
    }
    if (now >= c->deadline && !ready) {
        int unsent = c->out.len ? net_unsent(fd) : 0;
        if (unsent < c->unsent) {
            // Slow, but it goes on. The system takes a megabyte at once and then has no room for a long time.
            c->unsent = unsent;
            c->deadline = now + s->idle;
            return true;
        }
        if (c->out.len || (!c->in.len && c->req.state == HTTP_START)) return false;
        http_response(c, 408, NULL);
        c->deadline = now + 1000;
    }
    if (s->certificate && !c->secure) {
        // Only now, so that somebody who connects and says nothing costs no more than without TLS.
        if (!c->tls) c->tls = s->certificate->calls->open(&s->certificate->h, fd, s->http2.type != NULL);
        bool http2 = false;
        int e = c->tls ? c->tls->calls->handshake(c->tls, &http2) : ENOMEM;
        if (e == EAGAIN) return true;
        if (e) {
            // The client has been told what is wrong with it.
            http_linger(c, now);
            return true;
        }
        c->secure = true;
        if (http2) return mux_begin(w, c);
    }
    if (ready && !c->out.len) {
        ssize_t n;
        int room = c->tls ? HTTP_RECORD : 8192;
        char *buf = sq_str_grow(&c->in, room);
        do n = http_recv(c->tls, fd, buf, room);
        while (n < 0 && errno == EINTR);
        if (n < 0) return errno == EAGAIN;
        if (!n) {
            if (!c->in.len && c->req.state == HTTP_START) return false;
            http_response(c, 400, NULL);
        }
        // A head has `idle` seconds in all, a body has them for each piece.
        bool body = c->req.state >= HTTP_FIXED && c->req.state != HTTP_TRAILERS;
        if (body || (c->req.state == HTTP_START && !c->in.len)) c->deadline = now + s->idle;
        c->in.len += n;
    }
    for (int records = 0;;) {
        if (c->out.len) {
            ssize_t n = http_send(c);
            if (n < 0 && errno == EINTR) continue;
            if (n < 0 && errno == EAGAIN) {
                c->unsent = net_unsent(fd);
                return true;
            }
            if (n <= 0) return false;
            c->sent += n;
            c->deadline = now + s->idle;
            if (c->sent < http_size(c)) {
                // A megabyte of records, and then it is somebody else's turn.
                if (c->tls && ++records < 64) continue;
                c->unsent = net_unsent(fd);
                return true;
            }
            c->unsent = 0;
            sq_vec_drop(c->body, &sq_t_u8);
            c->body = NULL;
            if (c->takeover) {
                http_takeover_handoff(w, c);
                return false;
            }
            char more;
            if (c->closing && !c->linger) c->linger = c->in.len || recv(fd, &more, 1, MSG_PEEK) > 0;
            if (c->closing && !c->linger) return false;
            c->sent = 0;
            c->out.len = 0;
            if (c->linger) {
                http_linger(c, now);
                return true;
            }
            if (((SqStrBuf *)c->out.buf)->cap > 65536) {
                sq_str_drop(c->out);
                c->out = SQ_LIT("");
            }
        }
        if (!c->in.len) return true;
        // A client that knows what it speaks to. No request of HTTP/1 looks like this.
        if (!c->used && s->http2.type && c->in.len >= 16 && !memcmp(c->in.ptr, "PRI * HTTP/2.0\r\n", 16)) return mux_begin(w, c);
        int err = http_parse(w, c);
        now = http_now(); // A handler can take long.
        // Only now, as all of it may have come in time, while this thread was in a handler.
        if (!err && !c->out.len && !c->closing && now >= c->deadline) err = 408;
        if (err) http_response(c, err, NULL);
        if (!c->out.len) return !c->closing;
    }
}
static void http_add(HttpWorker *w, HttpConn *c) {
    if (w->n == w->cap) {
        w->cap = w->cap ? w->cap * 2 : 32;
        w->cs = sq_realloc(w->cs, w->cap * sizeof *w->cs);
    }
    c->at = w->n;
    w->cs[w->n++] = c;
}
static void http_forget(HttpWorker *w, HttpConn *c) {
    w->cs[c->at] = w->cs[--w->n];
    w->cs[c->at]->at = c->at;
    w->load--;
    if (c->fd >= 0) {
        http_unwatch(w->queue, c);
        if (c->mux) mux_leave(c);
        if (c->secure) http_tls_end(c->tls);
        http_tls_free(c->tls);
        close(c->fd);
        c->fd = -1;
    }
    http_clear(&c->req, w->s->field);
    sq_str_drop(c->in);
    sq_str_drop(c->out);
    sq_vec_drop(c->body, &sq_t_u8);
    sq_handle_drop(c->takeover);
    c->next = w->grave;
    w->grave = c;
}
static void http_bury(HttpWorker *w) {
    for (HttpConn *c = w->grave, *next; c; c = next) {
        next = c->next;
        free(c);
    }
    w->grave = NULL;
}
/// Puts what the accepting thread added to `from` into the list of `w`.
static void http_adopt(HttpWorker *w, HttpWorker *from) {
    if (!from->fresh) return;
    pthread_mutex_lock(&from->gate);
    HttpConn *c = from->fresh;
    from->fresh = NULL;
    pthread_mutex_unlock(&from->gate);
    while (c) {
        HttpConn *next = c->next;
        http_add(w, c);
        if (w != from) {
            http_unwatch(from->queue, c);
            from->load--;
            w->load++;
            http_watch(w->queue, c, true);
        }
        c = next;
    }
}
/// Takes over what waits for a thread that has been in handlers for a while. Without this, one slow answer
/// holds up everyone who happens to be on the same thread, while other threads have nothing to do.
static void http_relieve(HttpWorker *w, int64_t now) {
    for (int k = 0; k < w->s->threads; k++) {
        HttpWorker *o = w->s->workers + k;
        if (o == w || !o->serving || pthread_mutex_trylock(&o->lock)) continue;
        HttpConn *busy = o->serving;
        if (busy && now - o->woke > 20) {
            for (int i = 0; i < o->n; i++) {
                HttpConn *c = o->cs[i];
                if (c == busy) continue;
                http_unwatch(o->queue, c);
                o->load--;
                http_add(w, c);
                w->load++;
                http_watch(w->queue, c, true);
            }
            o->n = 0;
            if (busy != &http_elsewhere) {
                busy->at = 0;
                o->cs[0] = busy;
                o->n = 1;
            }
            o->taken = true;
            http_adopt(w, o);
        }
        pthread_mutex_unlock(&o->lock);
    }
}
static bool http_is_ready(const HttpConn *c) {
    struct pollfd p = {c->fd, c->writing ? POLLOUT : POLLIN, 0};
    return poll(&p, 1, 0) > 0;
}
static void http_step(HttpWorker *w, HttpConn *c, bool ready) {
    if (c->fd < 0) return;
    if (c->mux) {
        if (!mux_step(w, c, ready, true)) http_forget(w, c);
        return;
    }
    if (http_stopping(w->s) && !c->out.len && !c->linger) {
        // Requests that have come are answered still. Closing with them unread would make a reset of it.
        if (!http_is_ready(c)) return http_forget(w, c);
        ready = true;
    }
    if (!http_io(w, c, ready)) return http_forget(w, c);
    if (c->mux) return;
    if (c->writing == (c->out.len > 0 || (c->tls && !c->linger && c->tls->want_write))) return;
    c->writing = !c->writing;
    http_watch(w->queue, c, false);
}
/// The active thread that has the least to do.
static HttpWorker *http_least(HttpServer *s) {
    HttpWorker *best = s->workers;
    for (int i = 0, least = INT_MAX, n = s->active; i < n; i++) {
        HttpWorker *w = s->workers + i;
        int load = w->load + (w->serving ? 1 << 20 : 0);
        if (load >= least) continue;
        least = load;
        best = w;
    }
    return best;
}
/// False if the thread of `to` has ended, as the server stops.
static bool http_give(HttpWorker *to, HttpConn *c) {
    to->load++;
    // Nobody can adopt it, and perhaps close it, before it is watched.
    pthread_mutex_lock(&to->gate);
    bool ok = !to->ended;
    if (ok) {
        c->next = to->fresh;
        to->fresh = c;
        http_watch(to->queue, c, true);
    } else
        to->load--;
    pthread_mutex_unlock(&to->gate);
    return ok;
}
/// Gives connections away when others have fewer, and all of them when this thread is not active.
static void http_share(HttpWorker *w) {
    HttpServer *s = w->s;
    bool active = w - s->workers < s->active;
    while (w->n) {
        HttpWorker *to = http_least(s);
        if (to == w || (active && to->load + 1 >= w->n)) return;
        HttpConn *c = w->cs[--w->n];
        w->load--;
        http_unwatch(w->queue, c);
        if (http_give(to, c)) continue;
        http_add(w, c);
        w->load++;
        http_watch(w->queue, c, true);
        return;
    }
}
/// Decides how many threads have connections. Normally all do, so that no request waits for another. But
/// with very many small requests, threads would mostly fall asleep, wake each other and wait for the same
/// locks; then one can do more than two. How many are best depends on the machine and on the handler, so it
/// is tried: fewer stay if they do as much, and more if they do more.
static void http_plan(HttpServer *s, double seconds) {
    enum { DOWN, UP, ALL, FIRST = 10, OTHER = 40, LAST = 100 }; // Pauses, in calls of this function.
    int64_t requests = 0;
    double worked = 0, slow = 0, waited = 0;
    int clients = 0;
    for (int i = 0; i < s->threads; i++) {
        HttpWorker *w = s->workers + i;
        requests += w->requests;
        worked += w->worked;
        waited += w->waited;
        slow += w->slow;
        clients += w->load;
    }
    double rate = (double)(requests - s->plan.requests) / seconds, cores = (worked - s->plan.worked) / seconds;
    bool small = rate > 10000 && slow - s->plan.slow <= 0.2 * (worked - s->plan.worked);
    int n = s->active, before = s->plan.before, to = n;
    bool busy = cores + (waited - s->plan.waited) / seconds > 0.85 * n;
    s->plan.requests = requests;
    s->plan.worked = worked;
    s->plan.waited = waited;
    s->plan.slow = slow;
    int *rest = s->plan.rest, *pause = s->plan.pause;
    if (!small) {
        s->active = s->threads;
        s->plan.calls = s->plan.before = 0;
        s->plan.usual = 0;
        s->plan.changed = false;
        for (int i = 0; i < 3; i++) {
            rest[i] = 0;
            pause[i] = FIRST;
        }
        return;
    }
    for (int i = 0; i < 3; i++) rest[i] -= rest[i] > 0;
    double usual = s->plan.usual;
    bool other = usual > 0 && (rate > 1.3 * usual || rate < 0.7 * usual || clients > 1.5 * s->plan.clients);
    if (other && !before && s->plan.calls && n < s->threads && busy && !rest[ALL]) {
        // More than these can do: perhaps all are needed at once. In the first call, the load may have changed
        // in the middle of the time that was measured.
        bool sure = s->plan.changed;
        s->plan.changed = !sure;
        if (!sure) return;
        s->plan.calls = 0;
        s->plan.before = n;
        s->plan.usual = rate;
        s->plan.clients = clients;
        s->plan.way = ALL;
        s->active = s->threads;
        return;
    }
    s->plan.changed = false;
    // At first the connections still move.
    if (!s->plan.calls++) {
        s->plan.rate = s->plan.cores = 0;
        return;
    }
    s->plan.rate += rate;
    s->plan.cores += cores;
    if (s->plan.calls < 4 && (!before || rate > 0.85 * usual)) return;
    rate = s->plan.rate / (s->plan.calls - 1);
    cores = s->plan.cores / (s->plan.calls - 1);
    s->plan.calls = 0;
    if (before) {
        int way = s->plan.way, back = way == DOWN ? UP : DOWN;
        s->plan.before = 0;
        if (rate < usual * (way == DOWN ? 0.99 : 1.03)) {
            s->active = before;
            back = way;
        } else if (way == ALL)
            pause[ALL] = pause[DOWN] = FIRST;
        rest[back] = pause[back];
        if (pause[back] < LAST) pause[back] *= 2;
        if (back == way) return;
    } else if (other) {
        // Soon, but not at once: a load can go up and down all the time.
        for (int i = 0; i < 3; i++)
            if (rest[i] > OTHER) rest[i] = OTHER;
    }
    s->plan.usual = rate;
    s->plan.clients = clients;
    int enough = 1 + (int)(cores / 0.6);
    if (n > 1 && !rest[DOWN]) {
        to = enough < n ? enough : n - (n + 3) / 4;
        s->plan.way = DOWN;
    } else if (n < s->threads && !rest[UP] && busy) {
        to = n + (n + 1) / 2;
        s->plan.way = UP;
    }
    if (to == n) return;
    s->plan.before = n;
    s->active = to < s->threads ? to : s->threads;
}
static void http_close_all(HttpWorker *w) {
    http_adopt(w, w);
    while (w->n) http_forget(w, w->cs[w->n - 1]);
    http_bury(w);
    free(w->cs);
    w->cs = NULL;
    w->cap = 0;
}
static void *http_worker(void *arg) {
    HttpWorker *w = arg;
    HttpServer *s = w->s;
    void *stack = sq_guard_stack();
    sq_group = s->group;
    HttpEvent events[256];
    pthread_mutex_lock(&w->lock);
    bool more = false;
    for (int64_t look_at = 0;;) {
        bool stop = http_stopping(s);
        int64_t now = http_now();
        // As long as that is not set, more clients can come.
        if (stop && s->drain_until < INT64_MAX && (now >= s->drain_until || (!w->n && !w->fresh && !(s->quic && s->quic->running)))) {
            pthread_mutex_lock(&w->gate);
            w->ended = now >= s->drain_until || !w->fresh;
            pthread_mutex_unlock(&w->gate);
            if (w->ended) break;
        }
        w->asleep = !more;
        // What the thread of HTTP/3 has added since then, it did not call for.
        if (w->asks.first) more = true;
        int n = http_wait(w->queue, events, 256, more ? 0 : stop ? 1 : 50);
        w->asleep = false;
        w->woke = http_now();
        double start = sq_seconds() - sq_waited;
        http_adopt(w, w);
        // Another thread may take the rest over while a handler runs. It will be told of them again.
        w->taken = false;
        for (int i = 0; i < n && !w->taken; i++) {
            HttpConn *c = http_ready(&events[i]);
            if (c) http_step(w, c, true);
        }
        http_bury(w);
        more = s->muxes && mux_work(w);
        w->worked = w->worked + (sq_seconds() - sq_waited - start); // Not `+=`: gcc needs a library for that.
        w->waited = sq_waited;
        // What came while a handler ran is in time: only the next round sees it.
        now = w->woke;
        if (now < look_at && !http_stopping(s)) continue;
        look_at = now + 50;
        w->taken = false;
        for (int i = w->n - 1; i >= 0 && !w->taken; i--) {
            HttpConn *c = w->cs[i];
            // When all 256 were used, others may be ready too.
            if (http_stopping(s)) http_step(w, c, false);
            else if (now >= c->deadline) http_step(w, c, n == 256 && http_is_ready(c));
        }
        http_bury(w);
        if (!http_stopping(s)) http_share(w);
        http_relieve(w, now);
    }
    http_close_all(w);
    pthread_mutex_unlock(&w->lock);
    http_takeover_workers(s, -1);
    sq_unguard_stack(stack);
    return NULL;
}
/// False if nobody waits, or with `errno` if that failed.
static bool http_accept(HttpServer *s) {
    int fd = net_accept(s->fd);
    if (fd < 0) return false;
    int one = 1, unsent = 65536;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    // With megabytes waiting in the system, a slow client would seem to have stopped reading.
    setsockopt(fd, IPPROTO_TCP, TCP_NOTSENT_LOWAT, &unsent, sizeof unsent);
    HttpConn *c = sq_alloc(sizeof *c);
    *c = (HttpConn){.fd = fd, .s = s, .deadline = http_now() + s->idle};
    if (!http_give(http_least(s), c)) {
        close(fd);
        free(c);
    }
    return true;
}
static void http_accept_all(HttpServer *s) {
    struct pollfd p = {s->fd, POLLIN, 0};
    double planned = sq_seconds();
    for (int often = 0; !http_stopping(s); often -= often > 0) {
        if (sq_stopping()) {
            s->stop = true;
            break;
        }
        double now = sq_seconds();
        if (now - planned > 0.1) {
            http_plan(s, now - planned);
            http_takeover_reap(s);
            planned = now;
        }
        if (mux_look(s)) often = 10;
        // What was printed before the server began, and what handlers print: their threads wait in many places.
        sq_settle();
        if (poll(&p, 1, often ? 1 : 10) <= 0 || http_accept(s)) continue;
        if (errno == EBADF || errno == EINVAL || errno == ENOTSOCK) {
            s->error = errno;
            s->stop = true;
        } else if (errno != EINTR && errno != EAGAIN && errno != ECONNABORTED)
            poll(NULL, 0, 50); // Out of descriptors or memory. Others will give theirs back.
    }
    // For the system, these are connected already.
    for (int i = 0; i < SOMAXCONN && http_accept(s); i++) {}
}
// Install process-wide signal handlers while at least one server is running.
static pthread_mutex_t http_signals = PTHREAD_MUTEX_INITIALIZER;
static int http_running;
static int64_t sqx_http__run(SqHandle *h, SqVec *fields, SqFn handler, const SqType *t) {
    (void)fields;
    HttpServer *s = (void *)h;
    if (atomic_exchange(&s->started, true)) return EALREADY;
    s->group = sq_group;
    s->handler = handler;
    s->field = t;
    int e = http_takeovers_init(s);
    if (e) return e;
    pthread_mutex_lock(&http_signals);
    s->epoch = http_epoch;
    int signal_error = 0;
    if (!http_running) {
        struct sigaction sa = {.sa_handler = http_interrupt};
        sigemptyset(&sa.sa_mask);
        // `http_interrupt` needs the old ones from its first moment on.
        sigaction(SIGINT, NULL, &http_int);
        sigaction(SIGTERM, NULL, &http_term);
        if (sigaction(SIGINT, &sa, NULL) < 0)
            signal_error = errno;
        else if (sigaction(SIGTERM, &sa, NULL) < 0) {
            signal_error = errno;
            sigaction(SIGINT, &http_int, NULL);
        }
    }
    if (!signal_error) http_running++;
    pthread_mutex_unlock(&http_signals);
    if (signal_error) {
        http_takeovers_free(s);
        return signal_error;
    }
    if (!sq_threads) sq_threads = true;
    pthread_attr_t attr;
    pthread_t ids[1024];
    s->workers = sq_alloc(s->threads * sizeof *s->workers);
    s->active = s->threads;
    int n = 0;
    int attr_err = pthread_attr_init(&attr);
    e = attr_err;
    for (int i = 0; i < s->threads; i++) {
        s->workers[i] = (HttpWorker){.s = s, .queue = http_queue(), .bell = -1};
        if (s->workers[i].queue < 0 && !e) e = errno;
        pthread_mutex_init(&s->workers[i].lock, NULL);
        pthread_mutex_init(&s->workers[i].gate, NULL);
        pthread_mutex_init(&s->workers[i].asks.lock, NULL);
        if (!e) e = http_bell(s->workers + i);
    }
    if (!e) {
        e = pthread_attr_setstacksize(&attr, 8 * 1024 * 1024);
        while (!e && n < s->threads && !http_stopping(s)) {
            http_takeover_workers(s, 1);
            e = pthread_create(&ids[n], &attr, http_worker, s->workers + n);
            if (e) http_takeover_workers(s, -1);
            else n++;
        }
    }
    if (!attr_err) pthread_attr_destroy(&attr);
    if (e) s->stop = true;
    for (int i = n; i < s->threads; i++) {
        pthread_mutex_lock(&s->workers[i].gate);
        s->workers[i].ended = true;
        pthread_mutex_unlock(&s->workers[i].gate);
    }
    if (n < s->threads) s->active = n;
    if (!e && s->quic && (e = s->certificate->calls->quic_run(s->quic))) s->stop = true;
    // This thread also keeps the time for stopping, even when all others are in handlers.
    if (n) http_accept_all(s);
    s->drain_until = http_now() + 10000;
    shutdown(s->fd, SHUT_RDWR);
    http_takeover_stop(s);
    // If a thread could not be started, its clients are still there.
    for (int i = n; i < s->threads; i++) http_close_all(s->workers + i);
    http_takeover_drain(s);
    sq_settle();
    for (int i = 0; i < n; i++) pthread_join(ids[i], NULL);
    if (s->quic && s->quic->thread) pthread_join(s->quic->thread, NULL);
    http_takeovers_free(s);
    for (int i = 0; i < s->threads; i++) {
        HttpWorker *w = s->workers + i;
        mux_forget(w);
        if (w->queue >= 0) close(w->queue);
#ifdef __linux__
        if (w->bell >= 0) close(w->bell);
#endif
        pthread_mutex_destroy(&w->lock);
        pthread_mutex_destroy(&w->gate);
    }
    free(s->workers);
    if (s->quic) s->certificate->calls->quic_drop(s->quic);
    s->quic = NULL;
    close(s->fd);
    s->fd = -1;
    pthread_mutex_lock(&http_signals);
    if (!--http_running) {
        sigaction(SIGINT, &http_int, NULL);
        sigaction(SIGTERM, &http_term, NULL);
    }
    pthread_mutex_unlock(&http_signals);
    return e ? e : s->error;
}
