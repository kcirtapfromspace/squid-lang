// link: curl
#include "squid.h"
#include <curl/curl.h>
#include <poll.h>
#include <sys/socket.h>
#include <netinet/tcp.h>
#include <netinet/in.h>
#include <strings.h>

static int net_open(SqStr, int64_t *, int, bool, int *);
static int net_accept(int);
static int net_flags(int);
static int net_ms(double);
static SqStr sqx_net__message(int64_t);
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
static bool http_line(SqStr *out, const SqType *t, char *f, bool server) {
    SqStr name = *(SqStr *)(f + t->fields[0].offset), value = *(SqStr *)(f + t->fields[1].offset);
    if (!http_token(name.ptr, name.len) || !http_value(value.ptr, value.len)) return false;
    if (http_eq(name, "Content-Length") || http_eq(name, "Transfer-Encoding")) return false;
    if (server && (http_eq(name, "Date") || http_eq(name, "Connection"))) return false;
    sq_str_append(out, name);
    sq_str_append(out, SQ_LIT(": "));
    sq_str_append(out, value);
    return true;
}

static pthread_once_t http_once = PTHREAD_ONCE_INIT;
static CURLcode http_init_code;
static void http_init(void) { http_init_code = curl_global_init(CURL_GLOBAL_DEFAULT); }
static pthread_mutex_t http_pool_lock = PTHREAD_MUTEX_INITIALIZER;
static CURL *http_pool[8];
static int http_count;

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
                              int64_t limit, SqVec **fields, SqVec **data, SqStr *message, const SqType *t) {
    HttpDownload d = {NULL, fields, data, t, limit, 0, NULL};
    char *u = sq_cstr(url), *m = sq_cstr(method);
    struct curl_slist *list = NULL;
    long status = 0;
    int ms = net_ms(timeout);
    pthread_once(&http_once, http_init);
    CURLcode rc = http_init_code;
    CURL *c = NULL;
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
    if (http_count) c = http_pool[--http_count];
    pthread_mutex_unlock(&http_pool_lock);
    if (!c) c = curl_easy_init();
    if (!c) {
        rc = CURLE_FAILED_INIT;
        goto done;
    }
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
#undef HTTP_SET
    rc = curl_easy_perform(c);
    if (!rc) rc = curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, &status);
done:
    if (c) {
        curl_easy_reset(c);
        pthread_mutex_lock(&http_pool_lock);
        if (http_count < 8) {
            http_pool[http_count++] = c;
            c = NULL;
        }
        pthread_mutex_unlock(&http_pool_lock);
        if (c) curl_easy_cleanup(c);
    }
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

// Each worker owns its connections, including partial reads and writes.
typedef struct HttpWorker HttpWorker;
typedef struct HttpTakeovers HttpTakeovers;
typedef struct {
    SqHandle h;
    int fd, threads, idle;
    int64_t limit;
    atomic_bool stop, started;
    _Atomic int64_t drain_until;
    atomic_int error;
    SqFn handler;
    const SqType *field;
    unsigned epoch;
    HttpWorker *workers;
    HttpTakeovers *takeovers;
} HttpServer;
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
static SqHandle *http_make_reply(int64_t status, SqVec *fields, SqVec *body, SqHandle *takeover, const SqType *t) {
    HttpReply *r = sq_handle_new(sizeof *r, http_reply_drop);
    r->status = 500;
    if (takeover ? status != 101 : (status < 200 || status > 599)) return &r->h;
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
static SqHandle *sqx_http__reply_upgrade(int64_t status, SqVec *fields, SqHandle *takeover, const SqType *t) {
    return http_make_reply(status, fields, NULL, takeover, t);
}
static void http_server_drop(SqHandle *h) {
    HttpServer *s = (void *)h;
    if (s->fd >= 0) close(s->fd);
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
static int64_t http_now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

typedef struct {
    enum { HTTP_START, HTTP_FIELDS, HTTP_FIXED, HTTP_SIZE, HTTP_CHUNK, HTTP_CRLF, HTTP_TRAILERS } state;
    SqStr method, target;
    SqVec *fields, *body;
    bool old, head, close, keep, host, length, transfer, expect, unknown;
    size_t head_bytes;
    uint64_t left;
} HttpRequest;
typedef struct {
    HttpRequest req;
    SqStr in, out;
    size_t scan, sent;
    int64_t deadline;
    SqHandle *takeover;
    bool closing;
    /// The request was refused and more of it may come. Closing with that unread would make the system
    /// send a reset, which can overtake the reply; so it is read and dropped for a while.
    bool linger;
} HttpConn;
/// A thread and its connections, from 1 on; 0 is for new ones.
struct HttpWorker {
    HttpServer *s;
    /// Free only while a handler runs.
    pthread_mutex_t lock;
    struct pollfd *fds;
    HttpConn *cs;
    int n, cap;
    /// The connection that the handler runs for. The others can be taken over: their descriptor becomes -1.
    int at;
    int64_t woke;
};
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
static void http_response(HttpConn *c, int status, HttpReply *r) {
    HttpRequest *q = &c->req;
    bool upgrade = r && r->takeover && status == 101 && !q->old;
    if (r && r->takeover && !upgrade) {
        status = 426;
        r = NULL;
    }
    c->linger = !r;
    c->closing = !upgrade && (!r || r->close || q->close || (q->old && !q->keep));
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
    SqVec *body = r ? r->body : NULL;
    if (upgrade) {
        sq_str_append(&c->out, SQ_LIT("Connection: Upgrade\r\n"));
        sq_handle_drop(c->takeover);
        c->takeover = r->takeover;
        sq_retain(&c->takeover->h);
        body = NULL;
    } else {
        if (status != 204 && status != 304) {
            sq_str_append(&c->out, SQ_LIT("Content-Length: "));
            sq_show_i64(&c->out, sq_vec_len(body));
            sq_str_append(&c->out, SQ_LIT("\r\n"));
        } else
            body = NULL;
        if (c->closing)
            sq_str_append(&c->out, SQ_LIT("Connection: close\r\n"));
        else if (q->old)
            sq_str_append(&c->out, SQ_LIT("Connection: keep-alive\r\n"));
    }
    if (r) sq_str_append(&c->out, r->headers);
    sq_str_append(&c->out, SQ_LIT("\r\n"));
    if (body && !q->head) sq_str_append(&c->out, (SqStr){0, body->data, body->len});
}
static int http_hex(unsigned char b) {
    if (b >= '0' && b <= '9') return b - '0';
    if (b >= 'a' && b <= 'f') return b - 'a' + 10;
    if (b >= 'A' && b <= 'F') return b - 'A' + 10;
    return -1;
}
static int http_start(HttpRequest *q, char *p, char *end) {
    char *a = memchr(p, ' ', end - p);
    if (!a || !http_token(p, a - p)) return 400;
    char *x = a + 1, *b = memchr(x, ' ', end - x);
    if (!b || b == x || end - b != 9 || memcmp(b, " HTTP/1.", 8) || b[8] < '0' || b[8] > '9') return 400;
    bool star = b - x == 1 && *x == '*';
    if (star && (a - p != 7 || memcmp(p, "OPTIONS", 7))) return 400;
    for (char *i = x; i < b; i++) {
        if ((unsigned char)*i <= 32 || *i == 127 || *i == '#') return 400;
        if (*i == '%' && (b - i < 3 || http_hex(i[1]) < 0 || http_hex(i[2]) < 0)) return 400;
    }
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
static bool http_ows(char b) { return b == ' ' || b == '\t'; }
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
        if (q->host || x == end) return 400;
        for (char *i = x; i < end; i++)
            if (http_ows(*i) || strchr(",/@?#", *i)) return 400;
        char *port = x;
        if (*x == '[') {
            char *bracket = memchr(x, ']', end - x);
            if (!bracket || bracket == x + 1) return 400;
            port = bracket + 1;
        } else {
            while (port < end && *port != ':') {
                if (*port == '[' || *port == ']') return 400;
                port++;
            }
            if (port == x) return 400;
        }
        if (port < end) {
            if (*port++ != ':') return 400;
            while (port < end) {
                if (*port < '0' || *port > '9') return 400;
                port++;
            }
        }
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
        typedef SqHandle *(*Handler)(SqEnv *, SqStr, SqStr, SqVec *, SqVec *);
        w->at = (int)(c - w->cs);
        pthread_mutex_unlock(&w->lock);
        SqHandle *h = ((Handler)s->handler.fn)(s->handler.env, q->method, q->target, q->fields, q->body);
        pthread_mutex_lock(&w->lock);
        if (http_stopping(s) && http_now() >= s->drain_until) {
            sq_handle_drop(h);
            c->closing = true;
            return 0;
        }
        HttpReply *r = (void *)h;
        http_response(c, r->status, r);
        sq_handle_drop(h);
        http_clear(q, s->field);
        c->deadline = http_now() + s->idle;
    }
    return 0;
}

// ---- protocol takeovers (such as WebSocket)
// Kept in one block so the rest of http.c only has single-line hooks.
typedef struct HttpTakeover HttpTakeover;
struct HttpTakeover {
    SqHandle h;
    void *ctx;
    void (*run)(void *ctx, int fd, const char *extra, int64_t extra_len, int stop_fd);
    void (*stop)(void *ctx);
    void (*cut)(void *ctx);
    void (*drop)(void *ctx);
    atomic_bool started;
    HttpServer *server;
    pthread_t thread;
    HttpTakeover *prev, *next;
    int fd;
    SqStr extra;
};
static void http_takeover_drop(SqHandle *h) {
    HttpTakeover *t = (void *)h;
    sq_str_drop(t->extra);
    if (t->drop) t->drop(t->ctx);
    free(t);
}
static SqHandle *http_takeover_new(void *ctx,
                                   void (*run)(void *, int, const char *, int64_t, int),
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
    bool stopped;
};
static int http_takeovers_init(HttpServer *s) {
    HttpTakeovers *ts = sq_alloc(sizeof *ts);
    memset(ts, 0, sizeof *ts);
    ts->stop_pipe[0] = ts->stop_pipe[1] = -1;
    if (pipe(ts->stop_pipe) < 0) {
        int e = errno;
        free(ts);
        return e;
    }
    int e = net_flags(ts->stop_pipe[0]);
    if (!e) e = net_flags(ts->stop_pipe[1]);
    if (e) {
        close(ts->stop_pipe[0]);
        close(ts->stop_pipe[1]);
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
    HttpTakeovers *ts = t->server->takeovers;
    void *stack = sq_guard_stack();
    t->run(t->ctx, t->fd, t->extra.ptr, t->extra.len, ts->stop_pipe[0]);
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
static bool http_takeover_handoff(HttpServer *s, HttpConn *c, int *fdp) {
    HttpTakeovers *ts = s->takeovers;
    HttpTakeover *t = (HttpTakeover *)c->takeover;
    if (!ts || !t || atomic_exchange(&t->started, true)) return false;
    pthread_mutex_lock(&ts->lock);
    if (ts->stopped) {
        pthread_mutex_unlock(&ts->lock);
        return false;
    }
    t->server = s;
    t->fd = *fdp;
    t->extra = c->in;
    t->prev = NULL;
    t->next = ts->active;
    if (ts->active) ts->active->prev = t;
    ts->active = t;
    sq_retain(&t->h.h);
    pthread_attr_t attr;
    int e = pthread_attr_init(&attr);
    if (!e) {
        pthread_attr_setstacksize(&attr, 512 * 1024);
        e = pthread_create(&t->thread, &attr, http_takeover_thread, t);
        pthread_attr_destroy(&attr);
    }
    if (e) {
        ts->active = t->next;
        if (ts->active) ts->active->prev = NULL;
        t->next = NULL;
        t->extra = SQ_LIT("");
        pthread_mutex_unlock(&ts->lock);
        sq_handle_drop(&t->h);
        return false;
    }
    pthread_mutex_unlock(&ts->lock);
    c->in = SQ_LIT("");
    sq_handle_drop(c->takeover);
    c->takeover = NULL;
    *fdp = -1;
    return true;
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
static void http_takeover_drain(HttpServer *s) {
    HttpTakeovers *ts = s->takeovers;
    if (!ts) return;
    bool cut_done = false;
    for (;;) {
        http_takeover_reap(s);
        pthread_mutex_lock(&ts->lock);
        if (!ts->active && !ts->done) {
            pthread_mutex_unlock(&ts->lock);
            break;
        }
        if (ts->done) {
            pthread_mutex_unlock(&ts->lock);
            continue;
        }
        int64_t now = http_now();
        if (!cut_done && now >= s->drain_until) {
            for (HttpTakeover *t = ts->active; t; t = t->next)
                if (t->cut) t->cut(t->ctx);
            cut_done = true;
        }
        if (cut_done) {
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
    if (ts->stop_pipe[0] >= 0) close(ts->stop_pipe[0]);
    if (ts->stop_pipe[1] >= 0) close(ts->stop_pipe[1]);
    pthread_cond_destroy(&ts->done_cond);
    pthread_mutex_destroy(&ts->lock);
    free(ts);
    s->takeovers = NULL;
}

static bool http_io(HttpWorker *w, HttpConn *c, int *fdp, bool ready) {
    HttpServer *s = w->s;
    int fd = *fdp;
    int64_t now = http_now();
    if (c->linger && !c->out.len) {
        char rest[8192];
        ssize_t n = recv(fd, rest, sizeof rest, 0);
        return now < c->deadline && (n > 0 || (n < 0 && (errno == EAGAIN || errno == EINTR)));
    }
    if (now >= c->deadline && !ready) {
        if (c->out.len || (!c->in.len && c->req.state == HTTP_START)) return false;
        http_response(c, 408, NULL);
        c->deadline = now + 1000;
    }
    if (ready && !c->out.len) {
        ssize_t n;
        char *buf = sq_str_grow(&c->in, 8192);
        do n = recv(fd, buf, 8192, 0);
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
    for (;;) {
        if (c->out.len) {
            ssize_t n = send(fd, c->out.ptr + c->sent, c->out.len - c->sent, 0);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) return n < 0 && errno == EAGAIN;
            c->sent += n;
            c->deadline = now + s->idle;
            if (c->sent < (size_t)c->out.len) return true;
            if (c->takeover) {
                http_takeover_handoff(s, c, fdp);
                return false;
            }
            if (c->closing && !c->linger) return false;
            c->sent = 0;
            c->out.len = 0;
            if (c->linger) {
                shutdown(fd, SHUT_WR);
                c->deadline = now + 2000;
                return true;
            }
            if (((SqStrBuf *)c->out.buf)->cap > 65536) {
                sq_str_drop(c->out);
                c->out = SQ_LIT("");
            }
        }
        if (!c->in.len || http_stopping(s)) return true;
        int err = http_parse(w, c);
        now = http_now(); // A handler can take long.
        // Only now, as all of it may have come in time, while this thread was in a handler.
        if (!err && !c->out.len && !c->closing && now >= c->deadline) err = 408;
        if (err) http_response(c, err, NULL);
        if (!c->out.len) return !c->closing;
    }
}
static void http_forget(HttpConn *c, const SqType *t, int fd) {
    if (fd >= 0) close(fd);
    http_clear(&c->req, t);
    sq_str_drop(c->in);
    sq_str_drop(c->out);
    sq_handle_drop(c->takeover);
    c->takeover = NULL;
}
static void http_add(HttpWorker *w, struct pollfd fd, HttpConn c) {
    if (w->n == w->cap) {
        w->cap = w->cap ? w->cap * 2 : 32;
        w->fds = sq_realloc(w->fds, w->cap * sizeof *w->fds);
        w->cs = sq_realloc(w->cs, w->cap * sizeof *w->cs);
    }
    fd.revents = 0;
    w->fds[w->n] = fd;
    w->cs[w->n++] = c;
}
/// Takes over what waits for a thread that has been in handlers for a while. Without this, one slow answer
/// holds up everyone who happens to be on the same thread, while other threads have nothing to do.
static void http_relieve(HttpWorker *w, int64_t now) {
    for (int k = 0; k < w->s->threads; k++) {
        HttpWorker *o = w->s->workers + k;
        if (o == w || pthread_mutex_trylock(&o->lock)) continue;
        for (int i = 1; i < o->n && now - o->woke > 20; i++)
            if (i != o->at && o->fds[i].fd >= 0) {
                http_add(w, o->fds[i], o->cs[i]);
                o->fds[i].fd = -1;
            }
        pthread_mutex_unlock(&o->lock);
    }
}
static void *http_worker(void *arg) {
    HttpWorker *w = arg;
    HttpServer *s = w->s;
    void *stack = sq_guard_stack();
    pthread_mutex_lock(&w->lock);
    http_add(w, (struct pollfd){s->fd, POLLIN, 0}, (HttpConn){0});
    for (int64_t accept_at = 0, look_at = 0;;) {
        bool stop = http_stopping(s);
        int64_t now = http_now();
        if (stop && (now >= s->drain_until || w->n == 1)) break;
        if (!stop && now >= look_at) {
            http_relieve(w, now);
            look_at = now + 50;
        }
        w->fds[0].fd = stop || now < accept_at ? -1 : s->fd;
        int rc = poll(w->fds, w->n, stop ? 1 : 50);
        if (rc < 0) {
            if (errno == EINTR) continue;
            s->error = errno;
            s->stop = true;
            break;
        }
        w->woke = now = http_now();
        for (int i = w->n - 1; i > 0; i--) {
            HttpConn *c = w->cs + i;
            struct pollfd *p = w->fds + i;
            if (p->fd >= 0) {
                if (!stop && !p->revents && now < c->deadline) continue;
                if ((!http_stopping(s) || c->out.len) && http_io(w, c, &p->fd, p->revents != 0)) {
                    p->events = c->out.len ? POLLOUT : POLLIN;
                    continue;
                }
                http_forget(c, s->field, p->fd);
            }
            w->n--;
            *c = w->cs[w->n];
            *p = w->fds[w->n];
        }
        if (http_stopping(s) || !w->fds[0].revents) continue;
        int fd = net_accept(s->fd);
        if (fd >= 0) {
            int one = 1, unsent = 65536;
            setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
            // With megabytes waiting in the system, a slow client would seem to have stopped reading.
            setsockopt(fd, IPPROTO_TCP, TCP_NOTSENT_LOWAT, &unsent, sizeof unsent);
            http_add(w, (struct pollfd){fd, POLLIN, 0}, (HttpConn){.deadline = now + s->idle});
        } else if (http_stopping(s) || errno == EINTR || errno == EAGAIN || errno == ECONNABORTED) {
            continue;
        } else if (errno == EBADF || errno == EINVAL || errno == ENOTSOCK) {
            s->error = errno;
            s->stop = true;
        } else
            accept_at = now + 50; // Out of descriptors or memory. Others will give theirs back.
    }
    for (int i = 1; i < w->n; i++)
        if (w->fds[i].fd >= 0) http_forget(w->cs + i, s->field, w->fds[i].fd);
    w->n = 0;
    free(w->cs);
    free(w->fds);
    pthread_mutex_unlock(&w->lock);
    sq_unguard_stack(stack);
    return NULL;
}
// Install process-wide signal handlers while at least one server is running.
static pthread_mutex_t http_signals = PTHREAD_MUTEX_INITIALIZER;
static int http_running;
static int64_t sqx_http__run(SqHandle *h, SqVec *fields, SqFn handler, const SqType *t) {
    (void)fields;
    HttpServer *s = (void *)h;
    if (atomic_exchange(&s->started, true)) return EALREADY;
    s->handler = handler;
    s->field = t;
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
    if (signal_error) return signal_error;
    if (!sq_threads) sq_threads = true;
    int te = http_takeovers_init(s);
    if (te) {
        pthread_mutex_lock(&http_signals);
        if (!--http_running) {
            sigaction(SIGINT, &http_int, NULL);
            sigaction(SIGTERM, &http_term, NULL);
        }
        pthread_mutex_unlock(&http_signals);
        return te;
    }
    pthread_attr_t attr;
    pthread_t ids[1024];
    s->workers = sq_alloc(s->threads * sizeof *s->workers);
    for (int i = 0; i < s->threads; i++) {
        s->workers[i] = (HttpWorker){.s = s};
        pthread_mutex_init(&s->workers[i].lock, NULL);
    }
    int n = 0, e = pthread_attr_init(&attr);
    if (!e) {
        e = pthread_attr_setstacksize(&attr, 8 * 1024 * 1024);
        while (!e && n < s->threads && !http_stopping(s)) {
            e = pthread_create(&ids[n], &attr, http_worker, s->workers + n);
            if (!e) n++;
        }
        pthread_attr_destroy(&attr);
    }
    if (e) s->stop = true;
    // The caller keeps the shutdown deadline even when all workers are in handlers.
    while (!http_stopping(s)) {
        http_takeover_reap(s);
        poll(NULL, 0, 10);
    }
    s->drain_until = http_now() + 10000;
    shutdown(s->fd, SHUT_RDWR);
    http_takeover_stop(s);
    for (int i = 0; i < n; i++) pthread_join(ids[i], NULL);
    http_takeover_drain(s);
    for (int i = 0; i < s->threads; i++) pthread_mutex_destroy(&s->workers[i].lock);
    free(s->workers);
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
