#include "squid.h"

// ---- Mutex

static void sq_mutex_drop(SqHandle *h) {
    SqMutex *m = (SqMutex *)h;
    sq_drop_as(m->type, m->value);
    sq_lock_end(&m->lock);
    free(m);
}
static SqHandle *sqx_task__mutex(void *x, const SqType *t) {
    SqMutex *m = sq_handle_new(sizeof *m + t->size, sq_mutex_drop);
    sq_lock_init(&m->lock);
    m->type = t;
    memcpy(m->value, x, t->size);
    return &m->h;
}
static void sqx_task__lock(SqHandle *h, const SqSite *site) {
    if (!sq_lock(&((SqMutex *)h)->lock)) sq_trap(site, "this thread holds the lock already");
}
static void sqx_task__unlock(SqHandle *h) { sq_unlock(&((SqMutex *)h)->lock); }

#ifdef __wasi__

// Single-threaded WebAssembly: no threads, but Mutex, Channel and Event work on one thread.
static void sq_task_sleep(double seconds) {
    if (!(seconds > 0)) return;
    if (seconds > 3e7) seconds = 3e7;
    sq_settle();
    time_t whole = (time_t)seconds;
    struct timespec ts = {whole, (long)((seconds - whole) * 1e9)};
    while (nanosleep(&ts, &ts) && errno == EINTR) {}
}
static SqHandle *sqx_task__spawn(SqFn f SQ_UNUSED, const SqSite *site) { sq_trap(site, "threads do not work in WebAssembly"); }
static void sqx_task__join(SqHandle *h SQ_UNUSED, const SqSite *site) { sq_trap(site, "threads do not work in WebAssembly"); }
static int64_t sqx_task_cores(void) { return 1; }
static bool sqx_task_stopping(void) { return false; }
static SqHandle *sqx_task__begin(bool limited SQ_UNUSED, double seconds SQ_UNUSED) { return NULL; }
static void sqx_task__finish(SqHandle *h SQ_UNUSED) {}
static void sqx_task__stop(SqHandle *h SQ_UNUSED) {}
static void sqx_task__current(SqHandle *h SQ_UNUSED, const SqSite *site SQ_UNUSED) {}

typedef struct {
    SqHandle h;
    const SqType *type;
    char *ring;
    int64_t room, first, n;
    bool closed;
} SqChannel;

static void sq_channel_drop(SqHandle *h) {
    SqChannel *c = (SqChannel *)h;
    for (int64_t i = 0; i < c->n; i++) sq_drop_as(c->type, c->ring + (c->first + i) % c->room * c->type->size);
    free(c->ring);
    free(c);
}
static SqHandle *sqx_task__channel(int64_t room, SqVec *shape SQ_UNUSED, const SqType *t) {
    if (room > 1 << 24) room = 1 << 24;
    SqChannel *c = sq_handle_new(sizeof *c, sq_channel_drop);
    c->type = t;
    c->room = room;
    c->ring = sq_alloc_n(room, t->size);
    return &c->h;
}
static bool sqx_task__send(SqHandle *h, const void *x, const SqType *t) {
    SqChannel *c = (SqChannel *)h;
    if (c->closed) return false;
    if (c->n == c->room) sq_trap(sq_site, "cannot send to a full channel without threads");
    memcpy(c->ring + (c->first + c->n++) % c->room * t->size, x, t->size);
    sq_retain_as(t, x);
    return true;
}
static bool sqx_task__receive(SqHandle *h, double seconds, SqVec **out, const SqType *t) {
    SqChannel *c = (SqChannel *)h;
    sq_vec_own(out, 1, t);
    if (c->n == 0) {
        if (c->closed || seconds == 0) return false;
        if (seconds < 0) sq_trap(sq_site, "cannot wait on an empty channel without threads");
        sq_task_sleep(seconds);
        return false;
    }
    memcpy((*out)->data + (*out)->len++ * t->size, c->ring + c->first * t->size, t->size);
    c->first = (c->first + 1) % c->room;
    c->n--;
    return true;
}
static void sqx_task__close(SqHandle *h) { ((SqChannel *)h)->closed = true; }

typedef struct {
    SqHandle h;
    bool set;
} SqEvent;

static void sq_event_drop(SqHandle *h) { free(h); }
static SqHandle *sqx_task__event(void) { return sq_handle_new(sizeof(SqEvent), sq_event_drop); }
static void sqx_task__set(SqHandle *h) { ((SqEvent *)h)->set = true; }
static bool sqx_task__wait(SqHandle *h, double seconds) {
    SqEvent *e = (SqEvent *)h;
    if (!e->set && seconds > 0) sq_task_sleep(seconds);
    return e->set;
}

#else

// ---- time limits

/// The moment `seconds` from now, by the clock that nobody sets. More than a year counts as forever.
static double sq_task_until(double seconds) {
    return sq_seconds() + (seconds > 3e7 ? 3e7 : seconds > 0 ? seconds : 0); // What is no number is no time.
}
static void sq_task_cond(pthread_cond_t *c) {
#ifdef __APPLE__
    pthread_cond_init(c, 0);
#else
    pthread_condattr_t a;
    pthread_condattr_init(&a);
    pthread_condattr_setclock(&a, CLOCK_MONOTONIC);
    pthread_cond_init(c, &a);
    pthread_condattr_destroy(&a);
#endif
}
static bool sq_task_wait(pthread_cond_t *c, pthread_mutex_t *lock, double until);
/// Whether something was printed that has not been sent. Then a wait with `lock` held begins with `sq_task_nap`,
/// and if that was not the end of it, with `sq_task_send`. Once for each wait, not for each time it wakes.
static inline bool sq_task_held(void) { return SQ_UNLIKELY(atomic_load_explicit(&sq_out.held, memory_order_relaxed)); }
/// Up to a millisecond of the wait. Most waits for a channel are over by then, and a thread that takes from one
/// all the time would else send each of its lines by itself.
static void sq_task_nap(pthread_cond_t *c, pthread_mutex_t *lock, double until) {
    double nap = sq_seconds() + 1e-3;
    sq_task_wait(c, lock, nap < until ? nap : until);
}
/// Sends it, without the lock: whoever reads may be slow. What is waited for must be looked at again.
static void sq_task_send(pthread_mutex_t *lock) {
    pthread_mutex_unlock(lock);
    sq_out_send();
    pthread_mutex_lock(lock);
}
/// False on stop or timeout. After a slice the caller checks its predicate again.
static bool sq_task_wait(pthread_cond_t *c, pthread_mutex_t *lock, double until) {
    bool sliced = false;
    if (sq_group) {
        if (sq_stopping()) return false;
        double next = sq_seconds() + SQ_SLICE_MS * .001;
        if (until > next) {
            until = next;
            sliced = true;
        }
    }
#ifdef __APPLE__
    double t = until - sq_seconds();
    if (t <= 0) return sliced;
#else
    double t = until;
#endif
    struct timespec ts = {(time_t)t, (long)((t - floor(t)) * 1e9)};
#ifdef __APPLE__
    return pthread_cond_timedwait_relative_np(c, lock, &ts) != ETIMEDOUT || sliced;
#else
    return pthread_cond_timedwait(c, lock, &ts) != ETIMEDOUT || sliced;
#endif
}

// ---- threads

typedef struct SqTask {
    SqHandle h;
    pthread_t thread;
    struct SqTask *next;
    pthread_mutex_t lock;
    bool joined;
    _Atomic bool over; // Known in a group only.
    int64_t id;
} SqTask;
typedef struct {
    SqFn f;
    SqGroup *group;
    SqTask *task; // In a group, which keeps it until the thread has ended.
    int64_t id;
} SqTaskStart;
/// Of the task this thread runs; 0 elsewhere. The system gives a `pthread_t` to a new thread as soon as
/// the old one is joined, so that says nothing about who is who.
static _Thread_local int64_t sq_task_id;

static void sq_task_drop(SqHandle *h) {
    SqTask *t = (SqTask *)h;
    if (!t->joined) pthread_detach(t->thread);
    pthread_mutex_destroy(&t->lock);
    free(t);
}
static void *sq_task_main(void *p) {
    SqFn f = ((SqTaskStart *)p)->f;
    sq_task_id = ((SqTaskStart *)p)->id;
    sq_group = ((SqTaskStart *)p)->group;
    SqTask *t = ((SqTaskStart *)p)->task;
    free(p);
    void *stack = sq_guard_stack();
    ((void (*)(SqEnv *))f.fn)(f.env);
    sq_fn_drop(f);
    sq_settle(); // Everybody else may be waiting, and this thread prints no more.
    sq_unguard_stack(stack);
    sq_tasks--;
    if (t) t->over = true;
    return 0;
}
static void sqx_task__join(SqHandle *h, const SqSite *site);
/// Takes a task into the group. A server can go through millions of them, so the ones that have ended leave now and then.
static void sq_group_add(SqGroup *g, SqTask *t, const SqSite *site) {
    SqTask *over = NULL;
    sq_retain(&t->h.h);
    pthread_mutex_lock(&g->lock);
    t->next = g->first;
    g->first = t;
    if (++g->tasks >= g->look_at) {
        for (SqTask **at = &g->first, *x; (x = *at);) {
            if (!x->over) {
                at = &x->next;
                continue;
            }
            *at = x->next;
            x->next = over;
            over = x;
            g->tasks--;
        }
        g->look_at = g->tasks < 32 ? 64 : g->tasks * 2;
    }
    pthread_mutex_unlock(&g->lock);
    for (SqTask *x; (x = over);) {
        over = x->next;
        sqx_task__join(&x->h, site);
        sq_handle_drop(&x->h);
    }
}
static SqHandle *sqx_task__spawn(SqFn f, const SqSite *site) {
    if (!sq_threads) sq_threads = true; // Once: other threads read it without a lock.
    SqTask *t = sq_handle_new(sizeof *t, sq_task_drop);
    pthread_mutex_init(&t->lock, 0);
    static _Atomic int64_t last;
    t->id = ++last;
    SqTaskStart *start = sq_alloc(sizeof *start);
    *start = (SqTaskStart){f, sq_group, sq_group ? t : NULL, t->id};
    sq_retain((SqHdr *)f.env);
    sq_tasks++;
    pthread_attr_t a;
    pthread_attr_init(&a);
    pthread_attr_setstacksize(&a, 8 << 20);
    if (pthread_create(&t->thread, &a, sq_task_main, start)) sq_trap(site, "the system cannot start another thread");
    pthread_attr_destroy(&a);
    if (sq_group) sq_group_add(sq_group, t, site);
    return &t->h;
}
static void sqx_task__join(SqHandle *h, const SqSite *site) {
    SqTask *t = (SqTask *)h;
    if (t->id == sq_task_id) sq_trap(site, "a thread cannot wait for itself");
    sq_settle();
    pthread_mutex_lock(&t->lock);
    if (!t->joined) pthread_join(t->thread, 0);
    t->joined = true;
    pthread_mutex_unlock(&t->lock);
}
static int64_t sqx_task_cores(void) {
    long n = sysconf(_SC_NPROCESSORS_ONLN);
    return n < 1 ? 1 : n;
}

// ---- Groups

static bool sqx_task_stopping(void) { return sq_stopping(); }
static void sq_group_drop(SqHandle *h) {
    pthread_mutex_destroy(&((SqGroup *)h)->lock);
    free(h);
}
static SqHandle *sqx_task__begin(bool limited, double seconds) {
    SqGroup *g = sq_handle_new(sizeof *g, sq_group_drop);
    pthread_mutex_init(&g->lock, NULL);
    g->parent = sq_group;
    if (limited) {
        if (seconds > 0) g->until = sq_task_until(seconds);
        else g->stop = true;
    }
    sq_group = g;
    return &g->h;
}
static void sqx_task__current(SqHandle *h, const SqSite *site) {
    if ((SqGroup *)h != sq_group) sq_trap(site, "spawn outside the current group");
}
static void sqx_task__stop(SqHandle *h) { ((SqGroup *)h)->stop = true; }
static void sqx_task__finish(SqHandle *h) {
    SqGroup *g = (SqGroup *)h;
    g->stop = true;
    // A child may add another child while we join it. Only members can append.
    for (;;) {
        pthread_mutex_lock(&g->lock);
        SqTask *t = g->first;
        if (t) g->first = t->next;
        pthread_mutex_unlock(&g->lock);
        if (!t) break;
        sqx_task__join(&t->h, sq_site);
        sq_handle_drop(&t->h);
    }
    sq_group = g->parent;
}

// ---- Channel

typedef struct {
    SqHandle h;
    pthread_mutex_t lock;
    pthread_cond_t sent, taken;
    const SqType *type;
    char *ring;
    int64_t room, first, n;
    bool closed;
} SqChannel;

static void sq_channel_drop(SqHandle *h) {
    SqChannel *c = (SqChannel *)h;
    for (int64_t i = 0; i < c->n; i++) sq_drop_as(c->type, c->ring + (c->first + i) % c->room * c->type->size);
    free(c->ring);
    pthread_cond_destroy(&c->sent);
    pthread_cond_destroy(&c->taken);
    pthread_mutex_destroy(&c->lock);
    free(c);
}
static SqHandle *sqx_task__channel(int64_t room, SqVec *shape SQ_UNUSED, const SqType *t) {
    if (room > 1 << 24) room = 1 << 24;
    SqChannel *c = sq_handle_new(sizeof *c, sq_channel_drop);
    pthread_mutex_init(&c->lock, 0);
    sq_task_cond(&c->sent);
    sq_task_cond(&c->taken);
    c->type = t;
    c->room = room;
    c->ring = sq_alloc_n(room, t->size);
    return &c->h;
}
static bool sqx_task__send(SqHandle *h, const void *x, const SqType *t) {
    SqChannel *c = (SqChannel *)h;
    pthread_mutex_lock(&c->lock);
    if (c->n == c->room && !c->closed && sq_task_held()) {
        sq_task_nap(&c->taken, &c->lock, INFINITY);
        if (c->n == c->room && !c->closed) sq_task_send(&c->lock);
    }
    while (c->n == c->room && !c->closed) {
        if (!sq_group) pthread_cond_wait(&c->taken, &c->lock);
        else if (!sq_task_wait(&c->taken, &c->lock, INFINITY)) break;
    }
    bool ok = !c->closed && c->n < c->room;
    if (ok) {
        memcpy(c->ring + (c->first + c->n++) % c->room * t->size, x, t->size);
        sq_retain_as(t, x);
        pthread_cond_signal(&c->sent);
    }
    pthread_mutex_unlock(&c->lock);
    return ok;
}
static bool sqx_task__receive(SqHandle *h, double seconds, SqVec **out, const SqType *t) {
    SqChannel *c = (SqChannel *)h;
    sq_vec_own(out, 1, t);
    double until = sq_task_until(seconds);
    pthread_mutex_lock(&c->lock);
    if (c->n == 0 && !c->closed && seconds != 0 && sq_task_held()) {
        sq_task_nap(&c->sent, &c->lock, seconds < 0 ? INFINITY : until);
        if (c->n == 0 && !c->closed) sq_task_send(&c->lock);
    }
    while (c->n == 0 && !c->closed)
        if (seconds < 0 && !sq_group) pthread_cond_wait(&c->sent, &c->lock);
        else if (!sq_task_wait(&c->sent, &c->lock, seconds < 0 ? INFINITY : until)) break;
    bool ok = c->n > 0;
    if (ok) {
        memcpy((*out)->data + (*out)->len++ * t->size, c->ring + c->first * t->size, t->size);
        c->first = (c->first + 1) % c->room;
        c->n--;
        pthread_cond_signal(&c->taken);
    }
    pthread_mutex_unlock(&c->lock);
    return ok;
}
static void sqx_task__close(SqHandle *h) {
    SqChannel *c = (SqChannel *)h;
    pthread_mutex_lock(&c->lock);
    c->closed = true;
    pthread_cond_broadcast(&c->sent);
    pthread_cond_broadcast(&c->taken);
    pthread_mutex_unlock(&c->lock);
}

// ---- Event

/// Each thread has a condition of its own to wait with. With one for all, or with several at places that look
/// alike to the system, each wait of thousands of threads makes it go through the list of all others.
typedef struct SqEventWait {
    pthread_cond_t happened;
    struct SqEventWait *next, **here;
} SqEventWait;
typedef struct {
    SqHandle h;
    pthread_mutex_t lock;
    SqEventWait *first;
    bool set;
} SqEvent;

static void sq_event_drop(SqHandle *h) {
    pthread_mutex_destroy(&((SqEvent *)h)->lock);
    free(h);
}
static SqHandle *sqx_task__event(void) {
    SqEvent *e = sq_handle_new(sizeof *e, sq_event_drop);
    pthread_mutex_init(&e->lock, 0);
    return &e->h;
}
static void sqx_task__set(SqHandle *h) {
    SqEvent *e = (SqEvent *)h;
    pthread_mutex_lock(&e->lock);
    e->set = true;
    for (SqEventWait *w = e->first; w; w = w->next) pthread_cond_signal(&w->happened);
    pthread_mutex_unlock(&e->lock);
}
static bool sqx_task__wait(SqHandle *h, double seconds) {
    SqEvent *e = (SqEvent *)h;
    pthread_mutex_lock(&e->lock);
    if (!e->set && seconds > 0) {
        double until = sq_task_until(seconds);
        static _Thread_local SqEventWait mine;
        static _Thread_local bool ready;
        if (!ready) sq_task_cond(&mine.happened);
        ready = true;
        SqEventWait *w = &mine;
        w->next = e->first;
        w->here = &e->first;
        if (w->next) w->next->here = &w->next;
        e->first = w;
        if (sq_task_held()) {
            sq_task_nap(&w->happened, &e->lock, until);
            if (!e->set) sq_task_send(&e->lock);
        }
        while (!e->set && sq_task_wait(&w->happened, &e->lock, until)) {}
        *w->here = w->next;
        if (w->next) w->next->here = w->here;
    }
    bool set = e->set;
    pthread_mutex_unlock(&e->lock);
    return set;
}
#endif
