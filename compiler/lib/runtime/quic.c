// link: ssl
#include "squid.h"
#include <dlfcn.h>
// ---- HTTP/3: QUIC is OpenSSL's, from 3.5 on. One thread has the socket and everything of OpenSSL, moves bytes between streams and
// what std/_h3.sq says about them, and never waits for anybody but the socket and the clock. The handlers run where those of HTTP/2
// do (_h2.c), and ring when they have something.
typedef struct { uint64_t code; const char *reason; } QuicEnd;
extern long SSL_ctrl(SSL *, int, long, void *);
extern int SSL_read_ex(SSL *, void *, size_t, size_t *);
extern int SSL_is_init_finished(const SSL *);
extern int SSL_get_shutdown(const SSL *);
extern void SSL_CTX_set_cert_cb(SSL_CTX *, int (*)(SSL *, void *), void *);
extern X509 *SSL_CTX_get0_certificate(const SSL_CTX *);
extern EVP_PKEY *SSL_CTX_get0_privatekey(const SSL_CTX *);
extern int SSL_use_cert_and_key(SSL *, X509 *, EVP_PKEY *, void *, int);
extern const char *OpenSSL_version(int);
extern unsigned long OpenSSL_version_num(void);
typedef struct bio_method_st BIO_METHOD;
extern BIO *BIO_new(const BIO_METHOD *), *BIO_new_dgram(int, int), *BIO_push(BIO *, BIO *), *BIO_next(BIO *);
extern long BIO_ctrl(BIO *, int, long, void *);
extern BIO_METHOD *BIO_meth_new(int, const char *);
extern int BIO_meth_set_ctrl(BIO_METHOD *, long (*)(BIO *, int, long, void *));
extern void SSL_set_bio(SSL *, BIO *, BIO *);
extern int ERR_set_mark(void), ERR_pop_to_mark(void), ERR_clear_last_mark(void);
typedef struct bio_msg_st BIO_MSG;
typedef int QuicPost(BIO *, BIO_MSG *, size_t, size_t, uint64_t, size_t *);
// Older versions do not have these, and a program must start with them as well.
#define QUIC_CALLS(X) \
    X(const void *, OSSL_QUIC_server_method, (void)) \
    X(SSL *, SSL_new_listener, (SSL_CTX *, uint64_t)) \
    X(int, SSL_listen, (SSL *)) \
    X(size_t, SSL_get_accept_connection_queue_len, (SSL *)) \
    X(SSL *, SSL_accept_connection, (SSL *, uint64_t)) \
    X(SSL *, SSL_accept_stream, (SSL *, uint64_t)) \
    X(SSL *, SSL_new_stream, (SSL *, uint64_t)) \
    X(int, SSL_handle_events, (SSL *)) \
    X(int, SSL_get_event_timeout, (SSL *, struct timeval *, int *)) \
    X(int, SSL_net_write_desired, (SSL *)) \
    X(int, SSL_set_blocking_mode, (SSL *, int)) \
    X(int, SSL_set_default_stream_mode, (SSL *, uint32_t)) \
    X(int, SSL_set_incoming_stream_policy, (SSL *, int, uint64_t)) \
    X(uint64_t, SSL_get_stream_id, (SSL *)) \
    X(int, SSL_get_stream_type, (SSL *)) \
    X(int, SSL_get_stream_read_state, (SSL *)) \
    X(int, SSL_get_stream_write_state, (SSL *)) \
    X(int, SSL_write_ex2, (SSL *, const void *, size_t, uint64_t, size_t *)) \
    X(int, SSL_stream_conclude, (SSL *, uint64_t)) \
    X(int, SSL_stream_reset, (SSL *, const uint64_t *, size_t)) \
    X(int, SSL_shutdown_ex, (SSL *, uint64_t, const QuicEnd *, size_t)) \
    X(int, SSL_get_value_uint, (SSL *, uint32_t, uint32_t, uint64_t *)) \
    X(int, SSL_set_value_uint, (SSL *, uint32_t, uint32_t, uint64_t)) \
    X(int, BIO_sendmmsg, (BIO *, BIO_MSG *, size_t, size_t, uint64_t, size_t *)) \
    X(int, BIO_recvmmsg, (BIO *, BIO_MSG *, size_t, size_t, uint64_t, size_t *)) \
    X(int, BIO_meth_set_sendmmsg, (BIO_METHOD *, QuicPost *)) \
    X(int, BIO_meth_set_recvmmsg, (BIO_METHOD *, QuicPost *)) \
    X(int, BIO_err_is_non_fatal, (unsigned)) \
    X(void, ERR_new, (void)) \
    X(void, ERR_set_error, (int, int, const char *, ...))
#define X(result, name, args) result (*name) args;
static struct { QUIC_CALLS(X) } quic;
#undef X
enum {
    QUIC_ONE_WAY = 1, QUIC_BOTH_WAYS = 3, QUIC_LAST = 1, // of a stream, of a write
    QUIC_FINISHED = 3, QUIC_RESET = 4, // states
    QUIC_IDLE = 5, QUIC_EVENTS = 6, QUIC_USED = 8, // values
    QUIC_RAPID = 1, QUIC_NO_FLUSH = 2, QUIC_NO_BLOCK = 4, // of an end
    QUIC_READ = 65536,
    /// What may be under way to a client: of one stream, of one among very many, and of all together, or a little more.
    QUIC_STREAMS = 100, QUIC_STREAM = 448 * 1024, QUIC_SHARE = 16384, QUIC_MUCH = 1 << 20,
    /// So much of what nobody wants any more is read all the same.
    QUIC_WASTE = 1 << 20,
    /// Uploads that the client may break off. What had come and was not read yet then, OpenSSL forgets without counting it as read, which
    /// nobody can mend from here. After some thirty the client could send nothing at all, so it is asked for a new connection before that.
    QUIC_BROKEN = 8,
    /// Everybody's turn has come when so much has arrived.
    QUIC_ROUND = 1 << 23,
    /// Connections at once.
    QUIC_MOST = 4096,
    QUIC_CANCELLED = 268,
};
/// The frames of _h2.sq and _h3.sq, and their flags.
enum { QUIC_DATA = 0, QUIC_GIVE_UP = 3, QUIC_GOAWAY = 7, QUIC_WINDOW = 8, QUIC_SIDE = 16, QUIC_END = 1, QUIC_FIRST = 2 };

typedef struct QuicStream QuicStream;
struct QuicStream {
    SSL *ssl;
    int64_t id;
    /// It has one direction only.
    bool side;
    bool begun;
    /// More may come, or go. The whole answer has been written.
    bool in, out, done;
    /// Nobody wants what still comes. To say so is to free it, and then OpenSSL never counts as read what it had or still gets, and in
    /// the end the client could send nothing at all on this connection. So first it is read, as far as that is bearable.
    bool waste;
    int64_t wasted;
    /// How much may be read, and how much more there may come to send.
    int64_t room, given;
    /// How much was written, how much of it has arrived, when it last was more, and what had arrived of the whole connection then.
    int64_t written, arrived, moved, mark;
    /// What OpenSSL had no room for.
    SqVec *rest;
    bool ends;
    /// It was reset, by one side or the other.
    bool over;
    QuicStream *next;
};
typedef struct QuicConn QuicConn;
struct QuicConn {
    SSL *ssl, *control;
    HttpMux *m;
    QuicStream *streams;
    int64_t deadline;
    /// What is under way, that and what more may come, what has arrived, and when that last was more.
    int64_t used, may, soon, arrived, moved;
    /// How many streams have something under way. `soon` and `much` are for the next round.
    int many, much;
    int broken;
    /// The client has to make a new one soon. It is over, with this code. It has been told so.
    bool tired, over, gone;
    /// OpenSSL has ended it, and may still have to say so.
    bool ended;
    QuicEnd end;
    QuicConn *next;
};
typedef struct {
    HttpQuic q;
    HttpServer *s;
    SSL_CTX *ctx;
    SSL *listener;
    QuicConn *conns;
    int count;
    SqVec *in;
    /// Something was read or written, so OpenSSL has something to do.
    bool did;
} QuicPort;

static uint64_t quic_value(SSL *s, uint32_t id) {
    uint64_t n = 0;
    quic.SSL_get_value_uint(s, 0, id, &n);
    return n;
}
static char *quic_frame(char *p, int64_t n, int kind, int flags, int64_t id) {
    for (int i = 0; i < 3; i++) p[i] = (char)(n >> (16 - 8 * i));
    p[3] = (char)kind;
    p[4] = (char)flags;
    for (int i = 0; i < 4; i++) p[5 + i] = (char)(id >> (24 - 8 * i));
    return p + 9;
}
static int64_t quic_number(const char *p, int n) {
    int64_t all = 0;
    for (int i = 0; i < n; i++) all = all << 8 | (unsigned char)p[i];
    return all;
}
/// Adds one to what `_h3.feed` will get, with a number in it or, below zero, nothing.
static void quic_tell(QuicPort *q, int kind, int flags, int64_t id, int64_t n) {
    int size = n < 0 ? 0 : 4;
    sq_vec_own(&q->in, 9 + size, &sq_t_u8);
    char *p = quic_frame(q->in->data + q->in->len, size, kind, flags, id);
    for (int i = 0; i < size; i++) p[i] = (char)(n >> (24 - 8 * i));
    q->in->len += 9 + size;
}

// ---- streams

static void quic_stream_free(QuicStream *t) {
    if (t->out) quic.SSL_stream_reset(t->ssl, &(uint64_t){QUIC_CANCELLED}, sizeof(uint64_t));
    SSL_free(t->ssl);
    sq_vec_drop(t->rest, &sq_t_u8);
    free(t);
}
static void quic_accept_stream(QuicConn *c, SSL *ssl) {
    QuicStream *t = sq_alloc(sizeof *t);
    bool side = quic.SSL_get_stream_type(ssl) != QUIC_BOTH_WAYS;
    int64_t n = (int64_t)(quic.SSL_get_stream_id(ssl) >> 2);
    // A body may have 65535 bytes before `_h3.sq` says more, and what is around it is given back once there are 4096 bytes of it.
    *t = (QuicStream){.ssl = ssl, .id = side ? n + 1 : 2 * n + 1, .side = side, .in = true, .out = !side, .room = 65535 + 4096, .given = QUIC_SHARE, .next = c->streams};
    c->streams = t;
}
/// Sends what it can, and keeps the rest.
static void quic_write(QuicPort *q, QuicStream *t, const char *p, size_t n, bool ends) {
    if (!t->rest) {
        for (size_t gone = 0; n; p += gone, n -= gone) {
            if (quic.SSL_write_ex2(t->ssl, p, n, ends ? QUIC_LAST : 0, &gone)) {
                t->written += (int64_t)gone;
                q->did = true; // Not when nothing went: the thread would never rest while somebody waits for room.
                if (gone == n && ends) return (void)(t->out = false, t->done = true);
                continue;
            }
            if (SSL_get_error(t->ssl, 0) == SSL_WANT_WRITE) break;
            q->did = true;
            return (void)(t->out = false);
        }
        if (!n) {
            // To write nothing, and that as the last, does nothing.
            if (ends && quic.SSL_stream_conclude(t->ssl, 0)) t->out = false, t->done = q->did = true;
            return;
        }
    }
    sq_vec_own(&t->rest, (int64_t)n + 1, &sq_t_u8);
    memcpy(t->rest->data + t->rest->len, p, n);
    t->rest->len += (int64_t)n;
    t->ends |= ends;
}
/// Nothing goes out on it any more.
static void quic_give_up(QuicStream *t) {
    t->out = false;
    t->over = t->waste = true;
    sq_vec_drop(t->rest, &sq_t_u8);
    t->rest = NULL;
}
/// The client has broken off an upload that was still wanted. (Of the others, nearly all has been read by then.)
static void quic_broken(QuicConn *c) {
    if (++c->broken == QUIC_BROKEN) c->tired = true, c->deadline = 0; // Not when it is looked at next: there can be many until then.
}
/// Reads what came on it. False if it is over.
static bool quic_read(QuicPort *q, QuicConn *c, QuicStream *t, int64_t now) {
    if (t->side) t->room = 4096;
    for (size_t n; t->in && t->waste; t->moved = now) {
        char rest[SSL_RECORD];
        if (SSL_read_ex(t->ssl, rest, sizeof rest, &n)) {
            q->did = true;
            t->wasted += (int64_t)n;
            if (t->wasted > QUIC_WASTE) t->in = false, c->tired = true;
        } else if (SSL_get_error(t->ssl, 0) != SSL_WANT_READ) t->in = false;
        else {
            if (now - t->moved >= (q->s->idle < 1000 ? q->s->idle : 1000)) t->in = false;
            break;
        }
    }
    while (t->in && !t->waste && t->room > 0 && sq_vec_len(q->in) < QUIC_READ) {
        size_t n = 0, want = t->room < SSL_RECORD ? (size_t)t->room : SSL_RECORD;
        sq_vec_own(&q->in, (int64_t)want + 9, &sq_t_u8);
        char *p = q->in->data + q->in->len;
        int good = SSL_read_ex(t->ssl, p + 9, want, &n), why = good ? 0 : SSL_get_error(t->ssl, 0);
        if (why == SSL_WANT_READ) break;
        q->did = true;
        if (!good && why != SSL_CLOSED) {
            // Given up by the client, or the connection is over, which will be seen there.
            if (!t->side) quic_broken(c);
            quic_tell(q, t->side ? QUIC_SIDE : QUIC_GIVE_UP, QUIC_END, t->id, -1);
            return false;
        }
        t->in = good && quic.SSL_get_stream_read_state(t->ssl) != QUIC_FINISHED;
        quic_frame(p, (int64_t)n, t->side ? QUIC_SIDE : QUIC_DATA, (t->in ? 0 : QUIC_END) | (t->begun || t->side ? 0 : QUIC_FIRST), t->id);
        q->in->len += 9 + (int64_t)n;
        t->begun = true;
        t->room -= (int64_t)n;
    }
    if (t->side) return t->in;
    // Once the whole answer is written and nothing of it is left, there is nothing to ask, and OpenSSL 3.5.5 reads what it has freed by then.
    // (It is not left either if the client has stopped it, but `_h3.sq` is done with it all the same.)
    bool arrived = t->done && !quic_value(t->ssl, QUIC_USED);
    if (!t->over && !arrived && quic.SSL_get_stream_write_state(t->ssl) >= QUIC_RESET) {
        // It does not want the answer. OpenSSL has reset our half for that.
        quic_tell(q, QUIC_GIVE_UP, 0, t->id, -1);
        quic_give_up(t);
    }
    if (t->rest) {
        SqVec *rest = t->rest;
        t->rest = NULL;
        quic_write(q, t, rest->data, (size_t)rest->len, t->ends);
        sq_vec_drop(rest, &sq_t_u8);
    }
    int64_t used = t->over ? 0 : (int64_t)quic_value(t->ssl, QUIC_USED), more = t->written - used - t->arrived;
    if (more > 0) {
        t->arrived += more;
        c->arrived += more;
        c->moved = now;
    }
    // All that it had room for has arrived, and it makes no more: then it is up to the client alone.
    bool shut = t->rest && !used;
    if (more > 0 || (!used && !shut)) {
        if (!t->waste || used) t->moved = now;
        t->mark = c->arrived;
    } else if (now - t->moved >= q->s->idle && (shut || now - c->moved >= q->s->idle || c->arrived - t->mark > QUIC_ROUND)) {
        // It does not take the answer, though it could: either nothing arrives, or only what belongs to others.
        quic_tell(q, QUIC_GIVE_UP, 0, t->id, -1);
        quic_give_up(t);
        quic.SSL_stream_reset(t->ssl, &(uint64_t){QUIC_CANCELLED}, sizeof(uint64_t));
        q->did = true;
        used = 0;
    }
    c->used += used;
    if (t->out && !t->rest && t->given < QUIC_SHARE / 2) {
        // All that have much to send get the same.
        int64_t most = c->many ? QUIC_MUCH / c->many : QUIC_STREAM;
        if (most > QUIC_STREAM) most = QUIC_STREAM;
        if (most < QUIC_SHARE || c->may > 2 * QUIC_MUCH) most = QUIC_SHARE;
        more = most - used - t->given;
        if (more >= most / 4) {
            t->given += more;
            c->may += more;
            quic_tell(q, QUIC_WINDOW, 0, t->id, more);
        }
    }
    c->soon += used + (t->given > QUIC_SHARE ? t->given - QUIC_SHARE : 0);
    c->much += used > 0;
    // What has been written still has to arrive.
    return t->in || t->out || t->rest || used;
}
/// Does what `_h3.sq` said.
static void quic_deliver(QuicPort *q, QuicConn *c, const SqVec *out, int64_t now) {
    for (const char *p = out->data, *end = p + out->len; p < end;) {
        int64_t n = quic_number(p, 3), id = quic_number(p + 5, 4);
        int kind = p[3], flags = p[4];
        const char *body = p + 9;
        p = body + n;
        if (kind == QUIC_GOAWAY) {
            c->over = true;
            c->end.code = (uint64_t)quic_number(body + 4, 4);
            return;
        }
        if (kind == QUIC_SIDE && !id) {
            size_t gone;
            if (c->control) quic.SSL_write_ex2(c->control, body, (size_t)n, 0, &gone);
            q->did = true;
            continue;
        }
        QuicStream *t = c->streams;
        while (t && (t->id != id || t->side != (kind == QUIC_SIDE))) t = t->next;
        if (!t) continue;
        if (kind == QUIC_WINDOW) t->room += quic_number(body, 4);
        else if (kind == QUIC_DATA) {
            t->given -= n;
            if (t->out) quic_write(q, t, body, (size_t)n, flags & QUIC_END);
        } else {
            q->did = true;
            t->waste = true;
            t->moved = now;
            // With 256, everything is well: only what still comes is not wanted.
            uint64_t code = kind == QUIC_SIDE ? 256 : (uint64_t)quic_number(body, 4);
            if (code == 256) continue;
            quic.SSL_stream_reset(t->ssl, &code, sizeof code);
            quic_give_up(t);
        }
    }
}

// ---- connections

static void quic_begin(QuicPort *q, QuicConn *c, int64_t now) {
    c->m = mux_new(q->s, &q->s->http3, q->q.fd);
    c->m->quic = &q->q;
    c->deadline = now;
    c->control = quic.SSL_new_stream(c->ssl, QUIC_ONE_WAY);
    mux_start(c->m, now);
}
static void quic_leave(QuicConn *c) {
    if (c->m) mux_end(c->m);
    c->m = NULL;
    for (QuicStream *t = c->streams, *next; t; t = next) {
        next = t->next;
        quic_stream_free(t);
    }
    c->streams = NULL;
}
/// False if nothing is left of it.
static bool quic_step(QuicPort *q, QuicConn *c, int64_t now, bool stop) {
    HttpServer *s = q->s;
    if (c->gone) return false;
    if (SSL_get_shutdown(c->ssl) && !c->over) {
        // Forgotten at once, one whose handshake failed would begin again with every packet that still comes.
        if (!SSL_is_init_finished(c->ssl)) return !stop && now < c->deadline;
        // The client ended it, or it is over for good: nothing more is said.
        if (SSL_get_shutdown(c->ssl) & 2) return false;
        // OpenSSL says that it is over the next time it works, and again when more comes. If it never did, the client would wait for as
        // long as it is patient.
        if (!c->ended) {
            c->ended = q->did = true;
            c->deadline = now + 1000;
            // The streams stay as they are: reset, they would go first, and look like the reason.
            if (c->m) mux_end(c->m);
            c->m = NULL;
        }
        return !stop && now < c->deadline;
    }
    if (!c->over && !c->m) {
        if (SSL_is_init_finished(c->ssl)) quic_begin(q, c, now);
        else if (!stop && now < c->deadline) return true;
        else {
            // It is told: we do not know any more what it has sent, so it could not go on with us.
            c->over = true;
            c->end.code = QUIC_CANCELLED;
            c->deadline = now + 1000;
        }
    }
    if (!c->over) {
        HttpMux *m = c->m;
        // OpenSSL lets the client begin another as soon as one is taken here, not when it is over. So those too many wait there.
        int open = 0;
        for (QuicStream *t = c->streams; t; t = t->next) open += !t->side;
        for (SSL *ssl; open < QUIC_STREAMS && (ssl = quic.SSL_accept_stream(c->ssl, 1)); open += !c->streams->side) quic_accept_stream(c, ssl);
        if (q->in) q->in->len = 0;
        if (!c->used) c->moved = now;
        c->may = c->soon;
        c->many = c->much;
        c->used = c->soon = c->much = 0;
        for (QuicStream **p = &c->streams, *t; (t = *p);) {
            if (quic_read(q, c, t, now)) {
                p = &t->next;
                continue;
            }
            *p = t->next;
            q->did |= open >= QUIC_STREAMS;
            open -= !t->side;
            quic_stream_free(t);
        }
        int64_t asks = 0;
        bool look = stop || now >= c->deadline;
        // What is under way, in either direction, is none of its business any more, but the connection is not idle.
        if (look && open) quic_tell(q, QUIC_WINDOW, 0, 0, 0);
        pthread_mutex_lock(&m->lock);
        if (sq_vec_len(q->in)) m->over = mux_feed(m, q->in, now, &asks) < 0;
        if (asks) {
            HttpWorker *w = http_least(s);
            mux_ask(w, m, asks);
            bool asleep = true;
            if (atomic_compare_exchange_strong(&w->asleep, &asleep, false)) http_wake(w);
        }
        if (!m->over && look) {
            m->over = mux_tick(m, stop || c->tired, now) < 0;
            c->deadline = now + (s->idle < 4000 ? s->idle / 8 + 1 : 500);
        }
        if (!m->over) mux_pull(m);
        SqVec *out = m->out;
        m->out = NULL;
        bool over = m->over;
        // All of them look then, so only when there may be something to see.
        if (m->writers && (look || over || sq_vec_len(q->in) || sq_vec_len(out))) pthread_cond_broadcast(&m->changed);
        pthread_mutex_unlock(&m->lock);
        if (out) quic_deliver(q, c, out, now);
        sq_vec_drop(out, &sq_t_u8);
        c->over |= over;
        if (!c->over) return true;
        if (!c->end.code) c->end.code = 256;
        // Without anything under way only the goodbye is, and one who has left long ago must not keep the service from stopping.
        c->deadline = now + (c->end.code == 256 && c->used ? 10000 : 1000);
        quic_leave(c);
    }
    // What has been said still has to arrive, unless something was wrong.
    int r = quic.SSL_shutdown_ex(c->ssl, QUIC_RAPID | QUIC_NO_BLOCK | (c->end.code == 256 ? 0 : QUIC_NO_FLUSH), &c->end, sizeof c->end);
    if (r == 1) {
        q->did = true;
        c->gone = true;
    }
    return r >= 0 && now < c->deadline;
}
static void quic_conn_free(QuicPort *q, QuicConn *c) {
    quic_leave(c);
    SSL_free(c->control);
    SSL_free(c->ssl);
    free(c);
    q->count--;
}
static void quic_accept(QuicPort *q, int64_t now) {
    // Asked for one that is not there, it would do all its work again.
    for (SSL *ssl; q->count < QUIC_MOST && quic.SSL_get_accept_connection_queue_len(q->listener) && (ssl = quic.SSL_accept_connection(q->listener, 1));) {
        quic.SSL_set_blocking_mode(ssl, 0);
        SSL_ctrl(ssl, 33, 1 | 2, NULL); // As in ssl.c. It does not take that from the context.
        quic.SSL_set_default_stream_mode(ssl, 0);
        quic.SSL_set_incoming_stream_policy(ssl, 1, 0);
        // OpenSSL works when it is asked to, not whenever somebody looks at a stream.
        quic.SSL_set_value_uint(ssl, 0, QUIC_EVENTS, 2);
        // One who asks for nothing goes as with HTTP/2. This is for one that is gone, which takes a few lost packets to be sure of,
        // and for the handshake. In OpenSSL 3.5 it is too late to say it here, and it stays at 30 seconds.
        const int64_t patience = q->s->idle > 5000 ? q->s->idle : 5000;
        quic.SSL_set_value_uint(ssl, 1, QUIC_IDLE, (uint64_t)patience);
        QuicConn *c = sq_alloc(sizeof *c);
        *c = (QuicConn){.ssl = ssl, .deadline = now + patience, .next = q->conns};
        q->conns = c;
        q->count++;
    }
}

// ---- the thread

static void *quic_thread(void *arg) {
    QuicPort *q = arg;
    HttpServer *s = q->s;
    void *stack = sq_guard_stack();
    for (;;) {
        bool stop = http_stopping(s);
        int64_t now = http_now();
        if (stop && s->drain_until < INT64_MAX && (!q->conns || now >= s->drain_until)) break;
        q->did = false;
        quic.SSL_handle_events(q->listener);
        if (!stop) quic_accept(q, now);
        for (QuicConn **p = &q->conns, *c; (c = *p);) {
            if (quic_step(q, c, now, stop)) {
                p = &c->next;
                continue;
            }
            *p = c->next;
            quic_conn_free(q, c);
        }
        ERR_clear_error();
        struct timeval t = {0};
        int never = 0, ms = 50;
        if (q->did) ms = 0;
        else if (quic.SSL_get_event_timeout(q->listener, &t, &never) && !never && t.tv_sec < 1) {
            int left = (int)((t.tv_usec + 999) / 1000);
            if (left < ms) ms = left;
        }
        struct pollfd p[2] = {{q->q.fd, POLLIN | (quic.SSL_net_write_desired(q->listener) ? POLLOUT : 0), 0}, {q->q.bell[0], POLLIN, 0}};
        poll(p, 2, stop && ms > 5 ? 5 : ms);
        if (p[1].revents) {
            char rest[64];
            (void)!read(q->q.bell[0], rest, sizeof rest);
            q->q.called = false;
        }
    }
    // Time is up. Those that are still there are told so, once.
    for (QuicConn *c = q->conns; c; c = c->next) {
        c->end.code = 256;
        quic.SSL_shutdown_ex(c->ssl, QUIC_RAPID | QUIC_NO_BLOCK | QUIC_NO_FLUSH, &c->end, sizeof c->end);
    }
    if (q->conns) quic.SSL_handle_events(q->listener);
    while (q->conns) {
        QuicConn *c = q->conns;
        q->conns = c->next;
        quic_conn_free(q, c);
    }
    SSL_free(q->listener);
    q->listener = NULL;
    sq_vec_drop(q->in, &sq_t_u8);
    q->in = NULL;
    ERR_clear_error();
    q->q.running = false;
    sq_unguard_stack(stack);
    return NULL;
}
static int quic_run(HttpQuic *h) {
    pthread_attr_t a;
    int e = pthread_attr_init(&a);
    if (e) return e;
    e = pthread_attr_setstacksize(&a, 8 << 20);
    h->running = true;
    if (!e) e = pthread_create(&h->thread, &a, quic_thread, h);
    // It may have been set although there is no such thread.
    if (e) h->running = false, h->thread = 0;
    pthread_attr_destroy(&a);
    return e;
}

// ---- the port

/// The certificate as it is now.
static int quic_certificate(SSL *ssl, void *arg) {
    SslCertificate *c = arg;
    void *chain = NULL;
    pthread_mutex_lock(&c->lock);
    SSL_CTX_ctrl(c->ctx, 115, 0, &chain);
    int good = SSL_use_cert_and_key(ssl, SSL_CTX_get0_certificate(c->ctx), SSL_CTX_get0_privatekey(c->ctx), chain, 1);
    pthread_mutex_unlock(&c->lock);
    return good;
}
static int quic_choose(SSL *ssl SQ_UNUSED, const unsigned char **out, unsigned char *n, const unsigned char *in, unsigned len, void *ctx SQ_UNUSED) {
    for (unsigned i = 0; i + 2 < len; i += in[i] + 1u)
        if (in[i] == 2 && in[i + 1] == 'h' && in[i + 2] == '3') {
            *out = in + i + 1;
            *n = 2;
            return 0;
        }
    return 2;
}
/// Between OpenSSL and the socket. When the system has no room for a packet, or no way to where it should go, OpenSSL takes the whole port for
/// broken: nobody is told, and no new connection is taken any more. But such a packet is only lost, like others on their way, and what is lost
/// is sent again.
static BIO_METHOD *quic_post;
static long quic_post_ctrl(BIO *b, int what, long n, void *p) { return BIO_ctrl(BIO_next(b), what, n, p); }
static int quic_post_send(BIO *b, BIO_MSG *m, size_t stride, size_t n, uint64_t flags, size_t *done) {
    int marked = ERR_set_mark(), good = quic.BIO_sendmmsg(BIO_next(b), m, stride, n, flags, done);
    if (!good && quic.BIO_err_is_non_fatal((unsigned)ERR_peek_last_error())) {
        if (marked) ERR_clear_last_mark();
        return 0;
    }
    ERR_pop_to_mark();
    if (good) return 1;
    *done = 1;
    return 1;
}
static int quic_post_take(BIO *b, BIO_MSG *m, size_t stride, size_t n, uint64_t flags, size_t *done) {
    if (quic.BIO_recvmmsg(BIO_next(b), m, stride, n, flags, done)) return 1;
    if (quic.BIO_err_is_non_fatal((unsigned)ERR_peek_last_error())) return 0;
    // Nothing there, it says: BIO_R_NON_FATAL. If that goes on, it must not keep a core busy.
    poll(NULL, 0, 1);
    quic.ERR_new();
    quic.ERR_set_error(32, 112, NULL);
    return 0;
}
#ifdef __APPLE__
/// OpenSSL ends a connection when the clock on the wall goes back, if only by a microsecond, and on macOS it does that now and then. This one
/// does not. To give it to OpenSSL is no public call, so a version that nobody has looked at keeps its own. Linux hides it, but its
/// clock goes back only when somebody sets it.
typedef struct { uint64_t t; } QuicTime;
static QuicTime quic_now(void *since) { return (QuicTime){*(uint64_t *)since + clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)}; }
static void quic_clock(SSL *listener) {
    static uint64_t since;
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    int (*set)(SSL *, QuicTime (*)(void *), void *);
    *(void **)&set = dlsym(RTLD_DEFAULT, "ossl_quic_set_override_now_cb");
    if (!set || OpenSSL_version_num() >= 0x50000000L) return;
    pthread_mutex_lock(&lock);
    if (!since) since = clock_gettime_nsec_np(CLOCK_REALTIME) - clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    pthread_mutex_unlock(&lock);
    set(listener, quic_now, &since);
}
#else
static void quic_clock(SSL *listener) { (void)listener; }
#endif
static bool quic_attach(SSL *listener, int fd) {
    BIO *post = BIO_new(quic_post), *socket = BIO_new_dgram(fd, 0);
    if (!post || !socket) return BIO_free(post), BIO_free(socket), false;
    BIO_push(post, socket);
    SSL_set_bio(listener, post, post);
    quic_clock(listener);
    return true;
}
static void quic_load(void) {
#define X(result, name, args) if (!(*(void **)&quic.name = dlsym(RTLD_DEFAULT, #name))) return;
    QUIC_CALLS(X)
#undef X
    if (!(quic_post = BIO_meth_new(0x0200 | 127, "squid"))) return;
    BIO_meth_set_ctrl(quic_post, quic_post_ctrl);
    quic.BIO_meth_set_sendmmsg(quic_post, quic_post_send);
    quic.BIO_meth_set_recvmmsg(quic_post, quic_post_take);
}
static void quic_drop(HttpQuic *h) {
    QuicPort *q = (void *)h;
    SSL_free(q->listener);
    SSL_CTX_free(q->ctx);
    if (h->fd >= 0) close(h->fd);
    for (int i = 0; i < 2; i++)
        if (h->bell[i] >= 0) close(h->bell[i]);
    free(q);
}
static HttpQuic *quic_open(HttpServer *s, SqStr *error) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, quic_load);
    if (!quic_post) {
        const char *is = OpenSSL_version(0), *end = strchr(is, ' ');
        end = end ? strchr(end + 1, ' ') : NULL;
        *error = sq_str_z("HTTP/3 needs OpenSSL 3.5 or newer; this is ");
        sq_str_append(error, (SqStr){0, is, end ? end - is : (int64_t)strlen(is)});
        return NULL;
    }
    QuicPort *q = sq_alloc(sizeof *q);
    *q = (QuicPort){.q = {.fd = -1, .bell = {-1, -1}}, .s = s};
    struct sockaddr_storage a;
    socklen_t n = sizeof a;
    int only, room = 1 << 22;
    socklen_t size = sizeof only;
    ERR_clear_error();
    if (getsockname(s->fd, (void *)&a, &n) || (q->q.fd = socket(a.ss_family, SOCK_DGRAM, 0)) < 0 || net_flags(q->q.fd)) goto system;
    // Both take the same clients.
    if (a.ss_family == AF_INET6 && !getsockopt(s->fd, IPPROTO_IPV6, IPV6_V6ONLY, &only, &size)) setsockopt(q->q.fd, IPPROTO_IPV6, IPV6_V6ONLY, &only, size);
    // As much as the system allows: all connections share it.
    setsockopt(q->q.fd, SOL_SOCKET, SO_RCVBUF, &room, sizeof room);
    setsockopt(q->q.fd, SOL_SOCKET, SO_SNDBUF, &room, sizeof room);
    if (bind(q->q.fd, (void *)&a, n) || pipe(q->q.bell) || net_flags(q->q.bell[0]) || net_flags(q->q.bell[1])) goto system;
    if ((q->ctx = SSL_CTX_new(quic.OSSL_QUIC_server_method()))) {
        SSL_CTX_set_alpn_select_cb(q->ctx, quic_choose, NULL);
        SSL_CTX_set_cert_cb(q->ctx, quic_certificate, s->certificate);
        // It makes sure that an address is the client's before it does anything for it: that is its default.
        q->listener = quic.SSL_new_listener(q->ctx, 0);
    }
    if (q->listener && quic_attach(q->listener, q->q.fd) && quic.SSL_set_blocking_mode(q->listener, 0) && quic.SSL_listen(q->listener)) {
        ERR_clear_error();
        return &q->q;
    }
    ssl_message(error, "HTTP/3: OpenSSL does not open the port");
    quic_drop(&q->q);
    return NULL;
system:
    s->taken = errno == EADDRINUSE;
    *error = sq_str_z("HTTP/3: ");
    const char *why = strerror(errno);
    sq_str_append(error, (SqStr){0, why, (int64_t)strlen(why)});
    quic_drop(&q->q);
    return NULL;
}
