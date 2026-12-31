// link: curl
#include "squid.h"
// ---- connections with many requests at once
// What HTTP/2 is stands in std/_h2.sq. Here are the socket, the threads and the time. (With HTTP/3, quic.c has the socket, and only the
// requests and answers are here.) One worker waits for the connection, as for any
// other. But whoever has something for it, such as an answer, sends that itself, under the lock of the connection. What waits for
// what is never decided by an edge: a socket that can be read is read until it is empty or its turn is over, and as long as something
// could not be sent, the worker also waits for room. Order of locks: worker, connection, list of requests.

typedef struct HttpMux HttpMux;
struct HttpMux {
    SqHandle h;
    HttpServer *s;
    const HttpCalls *calls;
    /// With HTTP/3, who sends what is in `out`.
    HttpQuic *quic;
    pthread_mutex_t lock;
    /// A writer waits for room, or for the end.
    pthread_cond_t changed;
    int writers;
    /// Null and below zero when the connection is over. Then nobody touches `state` either.
    HttpConn *c;
    int fd;
    HttpTls *tls;
    /// Where it is waited for, or below zero while it moves.
    int queue;
    /// It waits for room. It does not listen any more. The client has broken the rules.
    bool writing, deaf, wrong;
    void *state;
    /// The start of a frame whose rest has not come, and what has not gone out.
    SqVec *in, *out;
    int64_t sent;
    /// When something of it went out, and how much the client had not received at the last look.
    int64_t moved;
    int unsent;
    /// `out` is the last.
    bool over;
    /// Requests for whom no thread has come yet, and whose list has it or had it last. The lock of that list guards the rest.
    HttpWorker *home;
    HttpMux *next;
    atomic_int asks;
    int turns;
    bool listed;
};
/// Seconds. A handler that takes longer is better run by a thread that has nothing else to do.
#define MUX_QUICK 1e-4
enum { MUX_READ = 65536, MUX_ROUNDS = 16, MUX_FULL = 65536, MUX_TOO_MUCH = 1 << 22 };

// Squid's functions take a pointer to the state, whose type has no name here. As `void *` it is passed the same way,
// but the sanitizer for calls compares the letters. It is off for these few, and for nothing else.
#ifdef __clang__
#define MUX_CALLER __attribute__((no_sanitize("function")))
#else
#define MUX_CALLER
#endif
#define MUX_CALL(name, result, ...) ((result (*)(SqEnv *, void *, __VA_ARGS__))m->calls->name.fn)
MUX_CALLER static void mux_start(HttpMux *m, int64_t now) {
    // It calculates with the limit, and "as much as there is" would be too much for that.
    const int64_t most = m->s->limit < (int64_t)1 << 53 ? m->s->limit : (int64_t)1 << 53;
    MUX_CALL(start, void, int64_t, int64_t, int64_t, SqVec **)(m->calls->start.env, m->state, most, m->s->idle, now, &m->out);
}
MUX_CALLER static int64_t mux_feed(HttpMux *m, SqVec *data, int64_t now, int64_t *asks) { return MUX_CALL(feed, int64_t, SqVec *, int64_t, int64_t *, SqVec **)(m->calls->feed.env, m->state, data, now, asks, &m->out); }
MUX_CALLER static int64_t mux_next(HttpMux *m, HttpRequest *q) { return MUX_CALL(next, int64_t, SqStr *, SqStr *, SqVec **, SqVec **)(m->calls->next.env, m->state, &q->method, &q->target, &q->fields, &q->body); }
MUX_CALLER static bool mux_reply(HttpMux *m, int64_t id, int64_t status, SqStr date, SqStr lines, SqVec *body, bool writer) {
    return MUX_CALL(reply, bool, int64_t, int64_t, SqStr, SqStr, SqVec *, bool, int64_t, SqVec **)(m->calls->reply.env, m->state, id, status, date, lines, body, writer, http_now(), &m->out);
}
MUX_CALLER static void mux_pull(HttpMux *m) { MUX_CALL(pull, void, int64_t, int64_t, SqVec **)(m->calls->pull.env, m->state, MUX_FULL, http_now(), &m->out); }
MUX_CALLER static int64_t mux_write(HttpMux *m, int64_t id, SqVec *piece, bool ends) { return MUX_CALL(write, int64_t, int64_t, SqVec *, bool, int64_t, SqVec **)(m->calls->write.env, m->state, id, piece, ends, http_now(), &m->out); }
MUX_CALLER static void mux_abandon(HttpMux *m, int64_t id) { MUX_CALL(abandon, void, int64_t, SqVec **)(m->calls->abandon.env, m->state, id, &m->out); }
MUX_CALLER static int64_t mux_tick(HttpMux *m, bool stop, int64_t now) { return MUX_CALL(tick, int64_t, bool, int64_t, SqVec **)(m->calls->tick.env, m->state, stop, now, &m->out); }
#undef MUX_CALL
#undef MUX_CALLER

static void mux_drop(SqHandle *h) {
    HttpMux *m = (void *)h;
    sq_vec_drop(m->in, &sq_t_u8);
    sq_vec_drop(m->out, &sq_t_u8);
    pthread_cond_destroy(&m->changed);
    pthread_mutex_destroy(&m->lock);
    free(m);
}

// ---- waiting

/// Called under the lock.
/// Once it is over, nobody reads what still comes. To be told of it all the same would never end while the farewell waits for room.
static void mux_wants(HttpMux *m) {
    m->deaf = m->over;
    if (m->queue < 0) return;
#ifdef __linux__
    struct epoll_event e = {.events = (m->deaf ? 0 : EPOLLIN) | (m->writing ? EPOLLOUT : 0), .data.ptr = m->c};
    if (epoll_ctl(m->queue, EPOLL_CTL_MOD, m->fd, &e) < 0 && errno == ENOENT) epoll_ctl(m->queue, EPOLL_CTL_ADD, m->fd, &e);
#else
    struct kevent e[2];
    EV_SET(&e[0], m->fd, EVFILT_READ, EV_ADD | (m->deaf ? EV_DISABLE : EV_ENABLE), 0, 0, m->c);
    EV_SET(&e[1], m->fd, EVFILT_WRITE, m->writing ? EV_ADD : EV_DELETE, 0, 0, m->c);
    kevent(m->queue, e, 2, NULL, 0, NULL);
#endif
}
static void mux_watch(int queue, HttpConn *c) {
    HttpMux *m = c->mux;
    pthread_mutex_lock(&m->lock);
    m->queue = queue;
    mux_wants(m);
    pthread_mutex_unlock(&m->lock);
}
static void mux_unwatch(int queue, HttpConn *c) {
    HttpMux *m = c->mux;
    pthread_mutex_lock(&m->lock);
#ifdef __linux__
    epoll_ctl(queue, EPOLL_CTL_DEL, m->fd, NULL);
#else
    struct kevent e[2];
    EV_SET(&e[0], m->fd, EVFILT_READ, EV_DELETE, 0, 0, NULL);
    EV_SET(&e[1], m->fd, EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
    // One of them may not be there, which must not keep the other.
    kevent(queue, e, 1, NULL, 0, NULL);
    kevent(queue, e + 1, 1, NULL, 0, NULL);
#endif
    m->queue = -1;
    pthread_mutex_unlock(&m->lock);
}

// ---- requests that wait for a thread. Each worker has a list for its own connections, and who has nothing to do takes from others.

static void mux_list(HttpWorker *w, HttpMux *m) {
    if (w->asks.last) w->asks.last->next = m;
    else w->asks.first = m;
    w->asks.last = m;
    m->next = NULL;
    sq_retain(&m->h.h);
}
/// Called under the lock of the connection.
static void mux_ask(HttpWorker *w, HttpMux *m, int64_t asks) {
    // It is in one list only. When it has moved to another worker, that can still be the old one's.
    HttpWorker *home = m->home ? m->home : w;
    pthread_mutex_lock(&home->asks.lock);
    m->asks = (int)asks;
    bool listed = m->listed;
    pthread_mutex_unlock(&home->asks.lock);
    if (listed) return;
    m->home = w;
    pthread_mutex_lock(&w->asks.lock);
    m->listed = true;
    if (!w->asks.first) w->asks.since = http_now();
    mux_list(w, m);
    pthread_mutex_unlock(&w->asks.lock);
}
/// Somebody else's turn comes after so many quick requests, whose answers go out together, or after each slow one.
enum { MUX_TURNS = 32 };
/// The next one in turn, counted for the caller.
static HttpMux *mux_take(HttpWorker *w) {
    if (!w->asks.first) return NULL;
    pthread_mutex_lock(&w->asks.lock);
    HttpMux *m = w->asks.first;
    if (m && --m->asks > 0 && ++m->turns < MUX_TURNS && w->s->usual < MUX_QUICK) sq_retain(&m->h.h);
    else if (m) {
        w->asks.first = m->next;
        if (!m->next) w->asks.last = NULL;
        m->turns = 0;
        if (m->asks > 0) mux_list(w, m);
        else m->listed = false;
    }
    w->asks.since = http_now();
    pthread_mutex_unlock(&w->asks.lock);
    return m;
}
/// Wakes up to `n` threads that have nothing to do, and gives how many.
static int mux_call(HttpServer *s, int n) {
    int called = 0;
    for (int i = 0; i < s->threads && called < n; i++) {
        HttpWorker *w = s->workers + i;
        bool asleep = true;
        if (!w->asleep || !atomic_compare_exchange_strong(&w->asleep, &asleep, false)) continue;
        http_wake(w);
        called++;
    }
    return called;
}

// ---- in and out, all under the lock

/// Sends what there is, as far as it goes now. False if the connection is broken.
static bool mux_flush(HttpMux *m) {
    bool good = true;
    int64_t left = 0;
    for (int64_t gone = 0;;) {
        left = sq_vec_len(m->out) - m->sent;
        if (left < MUX_FULL / 2 && !m->over) {
            if (m->sent) {
                memmove(m->out->data, m->out->data + m->sent, (size_t)left);
                m->out->len = left;
                m->sent = 0;
            }
            mux_pull(m);
            left = sq_vec_len(m->out);
        }
        // A megabyte, and then it is somebody else's turn.
        if (!left || gone > 1 << 20) break;
        ssize_t n = http_writev(m->tls, m->fd, &(struct iovec){m->out->data + m->sent, (size_t)left}, 1);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            good = n < 0 && errno == EAGAIN;
            // Only what goes out changes this, or it would never be less when somebody looks.
            if (gone || !m->writing) m->unsent = net_unsent(m->fd);
            break;
        }
        m->sent += n;
        gone += n;
        m->moved = http_now();
    }
    if (!left && m->out) {
        m->sent = 0;
        m->out->len = 0;
        if (m->out->cap > 2 * MUX_FULL) {
            sq_vec_drop(m->out, &sq_t_u8);
            m->out = NULL;
        }
    }
    bool writing = good && (left || (m->tls && m->tls->want_write));
    if (writing != m->writing || m->over != m->deaf) {
        if (writing && !m->writing) m->moved = http_now();
        m->writing = writing;
        mux_wants(m);
    }
    if (m->writers) pthread_cond_broadcast(&m->changed);
    return good;
}
/// For whoever is not the worker that has it: that one closes it.
static void mux_send(HttpMux *m) {
    if (m->quic) {
        if (!atomic_exchange(&m->quic->called, true)) (void)!write(m->quic->bell[1], "", 1);
    } else if (!mux_flush(m)) shutdown(m->fd, SHUT_RDWR);
}
/// Reads what there is. False at the end.
static bool mux_read(HttpWorker *w, HttpMux *m) {
    bool open = true;
    int64_t asks = 0, now = http_now();
    // Bodies wait until there is room, but a client that asks and asks and never reads has to go.
    if (sq_vec_len(m->out) - m->sent > MUX_TOO_MUCH) return false;
    for (int i = 0; i < MUX_ROUNDS && !m->over; i++) {
        // Most frames come whole. So there is one place to read for all, and only what is left of them is kept.
        bool rest = sq_vec_len(m->in) > 0;
        SqVec **into = rest ? &m->in : &w->input;
        if (!rest && w->input) w->input->len = 0;
        int room = rest ? HTTP_RECORD : MUX_READ;
        ssize_t n;
        sq_vec_own(into, room, &sq_t_u8);
        do n = http_recv(m->tls, m->fd, (*into)->data + (*into)->len, (size_t)room);
        while (n < 0 && errno == EINTR);
        if (n <= 0) {
            open = n < 0 && errno == EAGAIN;
            break;
        }
        (*into)->len += n;
        int64_t used = mux_feed(m, *into, now, &asks), left = (*into)->len - used;
        if (used < 0) {
            m->over = m->wrong = true;
            left = 0;
        }
        if (!rest) {
            if (left) {
                sq_vec_own(&m->in, left, &sq_t_u8);
                memcpy(m->in->data, w->input->data + used, (size_t)left);
                m->in->len = left;
            }
        } else if (left) {
            if (used) memmove(m->in->data, m->in->data + used, (size_t)left);
            m->in->len = left;
        } else {
            sq_vec_drop(m->in, &sq_t_u8);
            m->in = NULL;
        }
    }
    if (asks) mux_ask(w, m, asks);
    return open;
}

/// Nobody else has the socket from now on.
static void mux_end(HttpMux *m) {
    pthread_mutex_lock(&m->lock);
    m->fd = m->queue = -1;
    m->tls = NULL;
    m->c = NULL;
    sq_drop_as(m->calls->type, m->state);
    free(m->state);
    m->state = NULL;
    pthread_cond_broadcast(&m->changed);
    pthread_mutex_unlock(&m->lock);
    sq_handle_drop(&m->h);
}
static void mux_leave(HttpConn *c) {
    mux_end(c->mux);
    c->mux = NULL;
}
/// Reads and writes. False if it is over. With `own`, the caller is the worker that has it, and then says goodbye.
static bool mux_step(HttpWorker *w, HttpConn *c, bool ready, bool own) {
    HttpMux *m = c->mux;
    HttpServer *s = w->s;
    bool stop = http_stopping(s);
    int64_t now = http_now();
    pthread_mutex_lock(&m->lock);
    bool good = !(ready || stop) || m->over || mux_read(w, m);
    if (good && !m->over && (stop || now >= c->deadline)) {
        m->over = mux_tick(m, stop, now) < 0;
        if (m->writers) pthread_cond_broadcast(&m->changed);
        if (own) c->deadline = now + (s->idle < 4000 ? s->idle / 8 + 1 : 500);
    }
    if (good) good = mux_flush(m);
    bool unsent = m->writing;
    // Whoever has broken the rules and does not even take the farewell need not be waited for as long as others.
    if (own && good && unsent && now - m->moved >= (m->wrong && s->idle > 2000 ? 2000 : s->idle)) {
        // As for HTTP/1: the system takes a megabyte at once, and then has no room for a long time.
        int left = net_unsent(m->fd);
        good = left < m->unsent;
        m->unsent = left;
        m->moved = now;
    }
    bool over = m->over && !unsent;
    // The end may have been in what was read, and that does not come again. So the worker is told in a way that it cannot miss.
    if (!good && !own) shutdown(m->fd, SHUT_RDWR);
    pthread_mutex_unlock(&m->lock);
    if (!good || !own) return good && !over;
    if (over) {
        http_unwatch(w->queue, c);
        mux_leave(c);
        c->writing = false;
        http_watch(w->queue, c, true);
        http_linger(c, now);
    }
    return true;
}
static HttpMux *mux_new(HttpServer *s, const HttpCalls *calls, int fd) {
    HttpMux *m = sq_handle_new(sizeof *m, mux_drop);
    pthread_mutex_init(&m->lock, NULL);
#ifdef __APPLE__
    pthread_cond_init(&m->changed, NULL);
#else
    pthread_condattr_t a;
    pthread_condattr_init(&a);
    pthread_condattr_setclock(&a, CLOCK_MONOTONIC);
    pthread_cond_init(&m->changed, &a);
    pthread_condattr_destroy(&a);
#endif
    m->s = s;
    m->calls = calls;
    m->fd = fd;
    m->queue = -1;
    m->state = sq_alloc(calls->type->size);
    memset(m->state, 0, calls->type->size);
    m->moved = http_now();
    s->muxes = true;
    return m;
}
/// From now on, this connection speaks HTTP/2. What it has said already is in `in`.
static bool mux_begin(HttpWorker *w, HttpConn *c) {
    HttpMux *m = mux_new(w->s, &w->s->http2, c->fd);
    m->c = c;
    m->tls = c->tls;
    if (c->in.len) m->in = sq_bytes_new(c->in.ptr, c->in.len);
    sq_str_drop(c->in);
    c->in = SQ_LIT("");
    mux_start(m, m->moved);
    // It is looked at from now on, and not only when a request of HTTP/1 would be late.
    c->deadline = m->moved;
    http_unwatch(w->queue, c);
    c->mux = m;
    mux_watch(w->queue, c);
    if (m->in) {
        int64_t asks = 0, used = mux_feed(m, m->in, m->moved, &asks);
        if (used < 0) m->over = m->wrong = true;
        else {
            m->in->len -= used;
            memmove(m->in->data, m->in->data + used, (size_t)m->in->len);
        }
        if (asks) mux_ask(w, m, asks);
    }
    return mux_step(w, c, true, true);
}

// ---- answers

/// The date, and that there is HTTP/3 too, unless the answer says something about that itself.
static SqStr mux_date(HttpWorker *w, bool alt) {
    time_t now = time(NULL);
    if (now != w->date_at || !w->date.len) {
        struct tm tm;
        char text[64];
        gmtime_r(&now, &tm);
        size_t n = strftime(text, sizeof text, "Date: %a, %d %b %Y %H:%M:%S GMT", &tm);
        sq_str_drop(w->date);
        w->date = sq_str_new(text, (int64_t)n);
        w->date_len = w->date.len;
        w->date_at = now;
        if (w->s->alt.len) {
            sq_str_append(&w->date, SQ_LIT("\r\n"));
            sq_str_append(&w->date, w->s->alt);
        }
    }
    return alt ? w->date : (SqStr){0, w->date.ptr, w->date_len};
}
static void mux_writer(HttpMux *m, int64_t id, HttpTakeover *t);
/// Sends what the answers so far have left behind.
static void mux_uncork(HttpWorker *w) {
    pthread_mutex_lock(&w->asks.lock);
    HttpMux *m = w->corked;
    w->corked = NULL;
    pthread_mutex_unlock(&w->asks.lock);
    if (!m) return;
    pthread_mutex_lock(&m->lock);
    if (m->fd >= 0) mux_send(m);
    pthread_mutex_unlock(&m->lock);
    sq_handle_drop(&m->h);
}
/// Runs the handler for one request of `m`. The worker's lock is free meanwhile, as others may take over its connections.
static void mux_answer(HttpWorker *w, HttpMux *m) {
    HttpServer *s = w->s;
    HttpRequest q = {0};
    int64_t id = 0;
    pthread_mutex_lock(&m->lock);
    // Those that were given up in the meantime are not there any more.
    if (m->fd >= 0 && !http_too_late(s)) id = mux_next(m, &q);
    pthread_mutex_unlock(&m->lock);
    if (!id) return;
    w->serving = &http_elsewhere;
    double start = sq_seconds() - sq_waited;
    pthread_mutex_unlock(&w->lock);
    HttpReply *r = (void *)((HttpHandler)s->handler.fn)(s->handler.env, m->quic ? 30 : 20, q.method, q.target, q.fields, q.body);
    double took = sq_seconds() - sq_waited - start;
    s->usual = s->usual * 0.9 + took * 0.1;
    bool stream = r->takeover && http_is_stream(r->takeover), quiet = http_bare(r->status) || sq_str_eq(q.method, SQ_LIT("HEAD"));
    int status = r->takeover && !stream ? 0 : r->status;
    // The same reply for a second request.
    if (stream && !quiet && !http_takeover_claim(r->takeover, false)) {
        status = 500;
        stream = false;
    }
    SqStr date = mux_date(w, !m->quic && http_alt(s, r->headers));
    bool writer = false, more = false;
    pthread_mutex_lock(&m->lock);
    if (m->fd >= 0) {
        writer = mux_reply(m, id, status, date, status == r->status ? r->headers : SQ_LIT(""), r->body, stream);
        // Small answers that take no time go out together.
        more = m->asks > 0 && s->usual < MUX_QUICK && took < 1e-3 && sq_vec_len(m->out) - m->sent < MUX_FULL / 2;
        if (!more) mux_send(m);
    }
    pthread_mutex_unlock(&m->lock);
    if (writer) mux_writer(m, id, (HttpTakeover *)r->takeover);
    sq_handle_drop(&r->h);
    http_clear(&q, s->field);
    if (more) {
        pthread_mutex_lock(&w->asks.lock);
        if (w->corked != m) {
            sq_retain(&m->h.h);
            HttpMux *old = w->corked;
            w->corked = m;
            w->corked_at = http_now();
            pthread_mutex_unlock(&w->asks.lock);
            sq_handle_drop((SqHandle *)old);
        } else pthread_mutex_unlock(&w->asks.lock);
    }
    pthread_mutex_lock(&w->lock);
    w->serving = NULL;
    if (took > 2e-3) w->slow = w->slow + took;
    w->requests++;
}
/// Runs handlers for a while. False if nothing is left to do for this thread.
static bool mux_work(HttpWorker *w) {
    HttpServer *s = w->s;
    // Slow ones go to threads that have nothing to do, so that this one can go back to its connections.
    if (w->asks.first && s->usual >= MUX_QUICK) {
        int n = 0;
        pthread_mutex_lock(&w->asks.lock);
        for (HttpMux *m = w->asks.first; m && n < s->threads; m = m->next) n += m->asks;
        pthread_mutex_unlock(&w->asks.lock);
        if (mux_call(s, n) >= n) return false;
    }
    double until = sq_seconds() + 1e-3;
    HttpWorker *from = w;
    for (int k = 0; k < s->threads;) {
        // Quick ones are left to whom they came to, unless that one is stuck.
        HttpMux *m = from == w || s->usual >= MUX_QUICK || http_now() - from->asks.since > 5 ? mux_take(from) : NULL;
        if (m) {
            if (w->corked && w->corked != m) mux_uncork(w);
            mux_answer(w, m);
            sq_handle_drop(&m->h);
            if (sq_seconds() < until) continue;
            mux_uncork(w);
            return true;
        }
        // Its own list is empty. Is there somebody who does not get to it?
        if (++k < s->threads) from = s->workers + (w - s->workers + k) % s->threads;
    }
    mux_uncork(w);
    return false;
}
/// The accepting thread looks after what is stuck behind a handler that takes longer than anybody expected. True if there was
/// something.
static bool mux_look(HttpServer *s) {
    if (!s->muxes) return false;
    bool more = false;
    int64_t now = http_now();
    for (int i = 0; i < s->threads; i++) {
        HttpWorker *w = s->workers + i;
        int late = 0;
        bool corked = false;
        pthread_mutex_lock(&w->asks.lock);
        if (w->asks.first && now - w->asks.since > 5)
            for (HttpMux *m = w->asks.first; m && late < s->threads; m = m->next) late += m->asks;
        corked = w->corked && now - w->corked_at > 5;
        pthread_mutex_unlock(&w->asks.lock);
        if (late) mux_call(s, late);
        if (corked) mux_uncork(w);
        if (!w->serving || pthread_mutex_trylock(&w->lock)) continue;
        if (w->serving && now - w->woke > 20) {
            // It cannot see to its connections. The requests that come are for others, or have to wait, but the rest goes on.
            HttpEvent e[64];
            for (int k = 0, n = http_wait(w->queue, e, 64, 0); k < n; k++) {
                HttpConn *c = http_ready(&e[k]);
                if (c && c->mux && mux_step(w, c, true, false)) more = true;
            }
        }
        pthread_mutex_unlock(&w->lock);
    }
    return more;
}
static void mux_forget(HttpWorker *w) {
    for (HttpMux *m; (m = mux_take(w));) sq_handle_drop(&m->h);
    sq_handle_drop((SqHandle *)w->corked);
    sq_vec_drop(w->input, &sq_t_u8);
    sq_str_drop(w->date);
    pthread_mutex_destroy(&w->asks.lock);
}

// ---- answers that come in pieces, each from a thread of its own

static void mux_wait(HttpMux *m, int64_t ms) {
    m->writers++;
#ifdef __APPLE__
    pthread_cond_timedwait_relative_np(&m->changed, &m->lock, &(struct timespec){ms / 1000, ms % 1000 * 1000000});
#else
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    t.tv_nsec += ms % 1000 * 1000000;
    t.tv_sec += ms / 1000 + t.tv_nsec / 1000000000;
    t.tv_nsec %= 1000000000;
    pthread_cond_timedwait(&m->changed, &m->lock, &t);
#endif
    m->writers--;
}
/// True once the last piece has gone out, false if nobody wants it any more.
static bool mux_through(HttpStream *s) {
    HttpMux *m = s->mux;
    for (;;) {
        int64_t how = m->fd < 0 ? 2 : mux_write(m, s->id, NULL, false);
        if (how != 1) return how == 0;
        if (http_stopping(m->s) || sq_stopping()) return false;
        mux_wait(m, sq_slice(1000));
    }
}
static int mux_stream_write(HttpStream *s, SqVec *bytes) {
    HttpMux *m = s->mux;
    pthread_mutex_lock(&m->lock);
    bool good = !s->ended && !http_stopping(m->s) && mux_through(s);
    if (good && sq_vec_len(bytes)) {
        good = mux_write(m, s->id, bytes, false) == 0;
        mux_send(m);
        good = good && mux_through(s);
    }
    pthread_mutex_unlock(&m->lock);
    return good ? 0 : EPIPE;
}
static bool mux_stream_wait(HttpStream *s, int64_t until) {
    HttpMux *m = s->mux;
    bool alive;
    pthread_mutex_lock(&m->lock);
    for (;;) {
        alive = !s->ended && !http_stopping(m->s) && m->fd >= 0 && mux_write(m, s->id, NULL, false) != 2;
        int64_t left = until - http_now();
        if (!alive || left <= 0 || sq_stopping()) break;
        mux_wait(m, sq_slice(left < 1000 ? (int)left : 1000));
    }
    pthread_mutex_unlock(&m->lock);
    return alive;
}
static void mux_stream_wake(HttpStream *s) {
    pthread_mutex_lock(&s->mux->lock);
    pthread_cond_broadcast(&s->mux->changed);
    pthread_mutex_unlock(&s->mux->lock);
}
static void mux_stream_run(HttpStream *s) {
    HttpMux *m = s->mux;
    if (http_stopping(m->s)) s->ended = true;
    else ((void (*)(SqEnv *, SqHandle *))s->writer.fn)(s->writer.env, &s->h);
    pthread_mutex_lock(&s->write);
    pthread_mutex_lock(&m->lock);
    if (m->fd >= 0) {
        // No write was refused, so the reply is whole, even when the server is stopping.
        if (s->ended || mux_write(m, s->id, NULL, true) != 0) mux_abandon(m, s->id);
        mux_send(m);
    }
    s->ended = true;
    pthread_cond_broadcast(&m->changed);
    pthread_mutex_unlock(&m->lock);
    pthread_mutex_unlock(&s->write);
}
static void mux_writer(HttpMux *m, int64_t id, HttpTakeover *t) {
    HttpStream *s = t->ctx;
    s->mux = m;
    s->id = id;
    sq_retain(&m->h.h);
    if (!http_takeover_begin(m->s, t)) return;
    // No thread for it.
    pthread_mutex_lock(&m->lock);
    if (m->fd >= 0) {
        mux_abandon(m, id);
        mux_send(m);
    }
    pthread_mutex_unlock(&m->lock);
}

// ---- the rules for a request, the same as in HTTP/1

static bool sqx__h2__host(SqStr s) { return s.len && http_host(s.ptr, s.ptr + s.len); }
static bool sqx__h2__target(SqStr s) { return !s.len || http_target(s.ptr, s.ptr + s.len); }
static bool sqx__h2__token(SqStr s) { return http_token(s.ptr, (size_t)s.len); }
static bool sqx__h2__value(SqStr s) { return http_value(s.ptr, (size_t)s.len); }
