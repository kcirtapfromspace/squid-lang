#include "squid.h"

// ---- time limits

/// The moment `seconds` from now, for pthread's timed waits. More than a year counts as forever.
static struct timespec sq_task_until(double seconds) {
    struct timespec t;
    clock_gettime(CLOCK_REALTIME, &t);
    if (!(seconds < 3e7)) seconds = 3e7;
    t.tv_sec += (time_t)seconds;
    t.tv_nsec += (long)((seconds - floor(seconds)) * 1e9);
    if (t.tv_nsec >= 1000000000) {
        t.tv_sec++;
        t.tv_nsec -= 1000000000;
    }
    return t;
}

// ---- threads

typedef struct {
    SqHandle h;
    pthread_t thread;
    pthread_mutex_t lock;
    bool joined;
    int64_t id;
} SqTask;
typedef struct {
    SqFn f;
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
    free(p);
    void *stack = sq_guard_stack();
    ((void (*)(SqEnv *))f.fn)(f.env);
    sq_fn_drop(f);
    sq_unguard_stack(stack);
    return 0;
}
static SqHandle *sqx_task__spawn(SqFn f, const SqSite *site) {
    if (!sq_threads) sq_threads = true; // Once: other threads read it without a lock.
    SqTask *t = sq_handle_new(sizeof *t, sq_task_drop);
    pthread_mutex_init(&t->lock, 0);
    static _Atomic int64_t last;
    t->id = ++last;
    SqTaskStart *start = sq_alloc(sizeof *start);
    *start = (SqTaskStart){f, t->id};
    sq_retain((SqHdr *)f.env);
    pthread_attr_t a;
    pthread_attr_init(&a);
    pthread_attr_setstacksize(&a, 8 << 20);
    if (pthread_create(&t->thread, &a, sq_task_main, start)) sq_trap(site, "the system cannot start another thread");
    pthread_attr_destroy(&a);
    return &t->h;
}
static void sqx_task__join(SqHandle *h, const SqSite *site) {
    SqTask *t = (SqTask *)h;
    if (t->id == sq_task_id) sq_trap(site, "a thread cannot wait for itself");
    pthread_mutex_lock(&t->lock);
    if (!t->joined) pthread_join(t->thread, 0);
    t->joined = true;
    pthread_mutex_unlock(&t->lock);
}
static int64_t sqx_task_cores(void) {
    long n = sysconf(_SC_NPROCESSORS_ONLN);
    return n < 1 ? 1 : n;
}

// ---- Mutex

static void sq_mutex_drop(SqHandle *h) {
    SqMutex *m = (SqMutex *)h;
    sq_drop_as(m->type, m->value);
    pthread_mutex_destroy(&m->lock);
    free(m);
}
static SqHandle *sqx_task__mutex(void *x, const SqType *t) {
    SqMutex *m = sq_handle_new(sizeof *m + t->size, sq_mutex_drop);
    pthread_mutexattr_t a;
    pthread_mutexattr_init(&a);
    pthread_mutexattr_settype(&a, PTHREAD_MUTEX_ERRORCHECK);
    pthread_mutex_init(&m->lock, &a);
    pthread_mutexattr_destroy(&a);
    m->type = t;
    memcpy(m->value, x, t->size);
    return &m->h;
}
static void sqx_task__lock(SqHandle *h, const SqSite *site) {
    if (pthread_mutex_lock(&((SqMutex *)h)->lock)) sq_trap(site, "this thread holds the lock already");
}
static void sqx_task__unlock(SqHandle *h) { pthread_mutex_unlock(&((SqMutex *)h)->lock); }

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
    pthread_cond_init(&c->sent, 0);
    pthread_cond_init(&c->taken, 0);
    c->type = t;
    c->room = room;
    c->ring = sq_alloc((size_t)room * t->size);
    return &c->h;
}
static bool sqx_task__send(SqHandle *h, const void *x, const SqType *t) {
    SqChannel *c = (SqChannel *)h;
    pthread_mutex_lock(&c->lock);
    while (c->n == c->room && !c->closed) pthread_cond_wait(&c->taken, &c->lock);
    bool ok = !c->closed;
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
    struct timespec until = sq_task_until(seconds < 0 ? 0 : seconds);
    pthread_mutex_lock(&c->lock);
    while (c->n == 0 && !c->closed)
        if (seconds < 0) pthread_cond_wait(&c->sent, &c->lock);
        else if (pthread_cond_timedwait(&c->sent, &c->lock, &until) == ETIMEDOUT) break;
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

typedef struct {
    SqHandle h;
    pthread_mutex_t lock;
    pthread_cond_t happened;
    bool set;
} SqEvent;

static void sq_event_drop(SqHandle *h) {
    SqEvent *e = (SqEvent *)h;
    pthread_cond_destroy(&e->happened);
    pthread_mutex_destroy(&e->lock);
    free(e);
}
static SqHandle *sqx_task__event(void) {
    SqEvent *e = sq_handle_new(sizeof *e, sq_event_drop);
    pthread_mutex_init(&e->lock, 0);
    pthread_cond_init(&e->happened, 0);
    return &e->h;
}
static void sqx_task__set(SqHandle *h) {
    SqEvent *e = (SqEvent *)h;
    pthread_mutex_lock(&e->lock);
    e->set = true;
    pthread_cond_broadcast(&e->happened);
    pthread_mutex_unlock(&e->lock);
}
static bool sqx_task__wait(SqHandle *h, double seconds) {
    SqEvent *e = (SqEvent *)h;
    struct timespec until = sq_task_until(seconds > 0 ? seconds : 0);
    pthread_mutex_lock(&e->lock);
    while (!e->set && seconds > 0)
        if (pthread_cond_timedwait(&e->happened, &e->lock, &until) == ETIMEDOUT) break;
    bool set = e->set;
    pthread_mutex_unlock(&e->lock);
    return set;
}
