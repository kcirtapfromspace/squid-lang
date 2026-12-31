// The program's side of `squidc debug`. It holds threads at their next statement, says where they are, and copies memory for
// squidc, which knows what it means (self/src/debug.sq). Only there with SQ_DEBUG.
//
// One thread more, the service, does all the talking over a socket that squidc has opened. It uses neither `malloc` nor
// anything of the program's, so that it can answer wherever the others were stopped.
#ifdef SQ_DEBUG
#include <fcntl.h>
#include <poll.h>
#include <setjmp.h>
#include <sys/socket.h>
#ifdef __APPLE__
#include <mach/mach.h>
#include <mach/mach_vm.h>
#endif

enum { DB_BREAK = 1, DB_ARMED = 2, DB_LINE = 4 };
enum { DB_SET = 1, DB_CLEAR, DB_RESUME, DB_PAUSE, DB_THREADS, DB_FRAMES, DB_PEEK, DB_SHOW };
enum { DB_HELLO = 1, DB_STOPPED, DB_REPLY, DB_ENDED };
/// Why it stopped. WAITING: asked to, but the thread is not at a statement.
enum { DB_AT_START = 1, DB_AT_BREAK, DB_AT_STEP, DB_AT_PAUSE, DB_WAITING, DB_AT_TRAP, DB_AT_FAULT, DB_RETURNED };
enum { DB_GO, DB_STEP, DB_NEXT, DB_FINISH };
#define DB_TEXT 4096
#define DB_SHOWN 65536

typedef struct DbThread {
    struct DbThread *next;
    SqFrame *top;
    uint64_t serial; // of its frames
    int64_t number;
    bool parked, showing;
    SqFrame *before; // without what `show` has called, while it is `showing`
    const char *fault;
    sigjmp_buf back;
} DbThread;

static struct {
    pthread_mutex_t lock;
    pthread_cond_t wake, shown;
    pthread_key_t key;
    int fd, bell[2], pipe[2];
    SqFlag *at, *left; // `left`: a function that ends has to say so
    int64_t n;
    DbThread *threads;
    int64_t numbers;
    bool on, told; // `told`: squidc has heard of this halt
    _Atomic bool halted, pausing;
    // Who stopped, why, and what goes with it.
    DbThread *who;
    int64_t why, extra;
    char text[DB_TEXT];
    // Who moves on by how much. An older frame has a smaller `id`: what was called since has a greater one.
    DbThread *_Atomic stepper;
    int64_t mode;
    uint64_t from;
    // A fault can come anywhere, also with `lock` held.
    DbThread *_Atomic fault;
    // One value to be shown, and who does it.
    DbThread *shows;
    const SqType *type;
    const void *value;
    int64_t size; // -1 as long as it is not done, -2 if it failed
    _Atomic bool cancel;
    char out[DB_SHOWN];
} db;
static __thread DbThread *db_self;

// ---- in the program's threads

static void db_ring(char c) { if (write(db.bell[1], &c, 1) < 0) {} }

static void db_arm(int64_t first, int64_t count, int bit) {
    for (int64_t i = first; i < first + count; i++) atomic_fetch_or_explicit(&db.at[i], (uint8_t)bit, memory_order_relaxed);
}

static void db_disarm(int64_t first, int64_t count, int bit) {
    for (int64_t i = first; i < first + count; i++) atomic_fetch_and_explicit(&db.at[i], (uint8_t)~bit, memory_order_relaxed);
}

/// The stack may end anywhere, and would do so below in a function of the system's, with a lock held or half a stop told of. So it
/// ends here or not at all.
__attribute__((noinline)) static void db_room(void) {
    char room[48 << 10];
    // Without this an optimizer keeps no more of it than what is written to.
    __asm__ volatile("" : : "r"(room) : "memory");
    for (size_t i = sizeof room; i; i -= 1024) ((volatile char *)room)[i - 1024] = 0;
}

static void db_ended(void *p) {
    DbThread *t = p;
    pthread_mutex_lock(&db.lock);
    for (DbThread **at = &db.threads; *at; at = &(*at)->next) {
        if (*at != t) continue;
        *at = t->next;
        break;
    }
    if (db.stepper == t) db.stepper = 0;
    if (db.who == t) db.who = 0;
    pthread_mutex_unlock(&db.lock);
    db_self = 0;
    free(t);
}

static DbThread *db_join(void) {
    DbThread *t = calloc(1, sizeof *t);
    if (!t) abort();
    pthread_mutex_lock(&db.lock);
    t->number = ++db.numbers;
    DbThread **end = &db.threads;
    while (*end) end = &(*end)->next;
    *end = t;
    pthread_mutex_unlock(&db.lock);
    pthread_setspecific(db.key, t);
    return db_self = t;
}

/// Runs the program's own `show`, in a thread that is held. With the lock, but not while it runs. What `show` had when it is
/// left in the middle is lost.
static void db_show(DbThread *t) {
    int64_t size = -2;
    t->before = t->top;
    t->showing = true;
    pthread_mutex_unlock(&db.lock);
    if (!sigsetjmp(t->back, 1)) {
        SqStr s = db.type->show(db.value);
        size = s.len < DB_SHOWN ? s.len : DB_SHOWN;
        memcpy(db.out, s.ptr, (size_t)size);
        sq_str_drop(s);
    }
    pthread_mutex_lock(&db.lock);
    t->showing = false;
    t->top = t->before;
    db.shows = 0;
    db.size = size;
    pthread_cond_signal(&db.shown);
}

/// Until squidc lets it go on. With the lock.
static void db_park(DbThread *t) {
    t->parked = true;
    while (db.halted) {
        if (db.shows == t) db_show(t);
        else pthread_cond_wait(&db.wake, &db.lock);
    }
    t->parked = false;
}

/// This thread is the one that stopped. With the lock, and nobody else has.
static void db_halt(DbThread *t, int64_t why, int64_t extra) {
    db.halted = true;
    // From here on it changes nothing, though it has yet to say so.
    t->parked = true;
    db.told = false;
    db.pausing = false;
    db.stepper = 0;
    db.who = t;
    db.why = why;
    db.extra = extra;
    db_arm(0, db.n, DB_ARMED);
    pthread_mutex_unlock(&db.lock);
    // What it has printed comes before what we say. Not under the lock: somebody may be stuck in a `print`.
    if (!ftrylockfile(stdout)) {
        fflush(stdout);
        funlockfile(stdout);
    }
    db_ring('S');
    pthread_mutex_lock(&db.lock);
    db_park(t);
}

static void sqx_debug_enter(SqFrame *fr, void **vars, int64_t first, int64_t count) {
    DbThread *t = db_self;
    if (SQ_UNLIKELY(!t)) t = db_join();
    fr->up = t->top;
    fr->top = &t->top;
    fr->vars = vars;
    fr->id = ++t->serial;
    fr->first = first;
    fr->count = count;
    fr->at = first;
    t->top = fr;
}

static void sqx_debug_stop(SqFrame *fr) {
    DbThread *t = db_self;
    if (t->showing) {
        if (db.cancel) siglongjmp(t->back, 1);
        return;
    }
    int bits = db.at[fr->at];
    // While one thread steps, all others come by here at each statement.
    if (!(bits & DB_BREAK) && !db.halted && !db.pausing && db.stepper != t) return;
    db_room();
    pthread_mutex_lock(&db.lock);
    // Whoever only waited looks again: this may be a stop of its own.
    if (db.halted) db_park(t);
    bits = db.at[fr->at];
    bool mine = db.stepper == t && !(fr->id == db.from && (bits & DB_LINE)) &&
        (db.mode == DB_STEP || (db.mode == DB_NEXT && fr->id <= db.from));
    // squidc may not want this breakpoint now, but then it still wants the other thing.
    if (bits & DB_BREAK) db_halt(t, DB_AT_BREAK, mine || db.pausing);
    else if (mine) db_halt(t, DB_AT_STEP, 0);
    else if (db.pausing) db_halt(t, DB_AT_PAUSE, 0);
    pthread_mutex_unlock(&db.lock);
}

/// The function has ended, and its frame is gone from the list. `result` is where it has what it gives.
static void sqx_debug_leave(SqFrame *fr, const void *result) {
    DbThread *t = db_self;
    if (t->showing || (!db.halted && db.stepper != t)) return;
    db_room();
    pthread_mutex_lock(&db.lock);
    if (db.halted) db_park(t);
    if (db.stepper == t && db.mode == DB_FINISH && fr->id == db.from) {
        db.text[0] = 0;
        db_halt(t, DB_RETURNED, (int64_t)(uintptr_t)result);
    }
    pthread_mutex_unlock(&db.lock);
}

/// The program is about to say its last words. All of it is still there to be looked at.
static void sq_debug_trap(const SqSite *site, const char *kind, SqStr what) {
    if (!db.on) return;
    DbThread *t = db_self ? db_self : db_join();
    if (t->showing) siglongjmp(t->back, 1);
    db_room();
    pthread_mutex_lock(&db.lock);
    while (db.halted) db_park(t);
    int n = snprintf(db.text, sizeof db.text, "%s\n%s\n%s%.*s", site ? site->at : "", site ? site->fn : "", kind,
                     (int)(what.len < DB_TEXT ? what.len : DB_TEXT), what.ptr);
    if (n >= DB_TEXT) db.text[DB_TEXT - 1] = 0;
    db_halt(t, DB_AT_TRAP, 0);
    pthread_mutex_unlock(&db.lock);
}

/// The same from a signal handler, where nothing may be locked: the service does it all.
static void sq_debug_fault(const char *what) {
    DbThread *t = db_self, *none = 0;
    if (!db.on || !t) return;
    if (t->showing) siglongjmp(t->back, 1);
    t->fault = what;
    while (!atomic_compare_exchange_strong(&db.fault, &none, t)) {
        none = 0;
        poll(0, 0, 10);
    }
    db_ring('F');
    while (db.fault == t) poll(0, 0, 10);
}

// ---- the service

/// Copies without looking whether the address is any good: the kernel says so.
static bool db_copy(void *to, uint64_t from, size_t n) {
#ifdef __APPLE__
    vm_size_t got = 0;
    return vm_read_overwrite(mach_task_self(), from, n, (uintptr_t)to, &got) == KERN_SUCCESS && got == n;
#else
    // This much goes into a pipe whole or not at all.
    for (size_t part; n; n -= part, from += part, to = (char *)to + part) {
        part = n < 4096 - from % 4096 ? n : 4096 - from % 4096;
        ssize_t in = write(db.pipe[1], (const void *)from, part);
        if (in > 0 && read(db.pipe[0], to, (size_t)in) != in) return false;
        if (in != (ssize_t)part) return false;
    }
    return true;
#endif
}

/// squidc is not there any more, so the program and all that it has started go too: they are a group of their own.
_Noreturn static void db_gone(void) {
    kill(0, SIGKILL);
    _exit(137);
}

static void db_send(const void *p, size_t n) {
    for (const char *at = p; n;) {
        ssize_t k = write(db.fd, at, n);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) db_gone();
        at += k;
        n -= (size_t)k;
    }
}

static void db_message(int64_t kind, int64_t a, int64_t b, int64_t n) {
    int64_t head[4] = {kind, a, b, n};
    db_send(head, sizeof head);
}

static void db_recv(void *p, size_t n) {
    for (char *at = p; n;) {
        ssize_t k = read(db.fd, at, n);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) db_gone();
        at += k;
        n -= (size_t)k;
    }
}

static bool db_alive(uint64_t p) {
    for (DbThread *t = db.threads; t; t = t->next) if ((uint64_t)(uintptr_t)t == p) return true;
    return false;
}

static void db_tell(void) {
    if (!db.halted || db.told) return;
    db.told = true;
    bool words = db.why == DB_AT_TRAP || db.why == DB_AT_FAULT;
    int64_t n = words ? (int64_t)strlen(db.text) : 0;
    db_message(DB_STOPPED, db.why, db.who ? db.who->number : 0, 8 + n);
    db_send(&db.extra, 8);
    db_send(db.text, (size_t)n);
}

/// A thread is in the handler of a fault.
static void db_faulted(void) {
    DbThread *t = db.fault;
    if (!t || db.halted) return;
    db.halted = true;
    db.told = db.pausing = false;
    db.stepper = 0;
    db.who = t;
    db.why = DB_AT_FAULT;
    db.extra = 0;
    snprintf(db.text, sizeof db.text, "\n\n%s", t->fault);
    db_arm(0, db.n, DB_ARMED);
    db_tell();
}

static void db_resume(int64_t mode, uint64_t thread, uint64_t from) {
    if (!db.halted) return;
    // A `show` that takes longer than anybody waited reads what the others would change now.
    while (db.shows) pthread_cond_wait(&db.shown, &db.lock);
    db_disarm(0, db.n, DB_ARMED);
    db.stepper = 0;
    DbThread *t = mode == DB_GO || !db_alive(thread) ? 0 : (DbThread *)(uintptr_t)thread;
    if (t) {
        db.mode = mode;
        db.from = from;
        db.stepper = t;
        if (mode == DB_STEP) db_arm(0, db.n, DB_ARMED);
        SqFrame f;
        for (uint64_t p = (uintptr_t)t->top; p && mode == DB_NEXT && db_copy(&f, p, sizeof f); p = (uintptr_t)f.up) {
            if (f.id > from || f.first < 0 || f.count < 0 || f.first >= db.n || f.count > db.n - f.first) continue;
            // Once for each function.
            if (!(db.at[f.first] & DB_ARMED)) db_arm(f.first, f.count, DB_ARMED);
        }
    }
    *db.left = t && mode == DB_FINISH;
    bool faulted = db.why == DB_AT_FAULT;
    db.halted = false;
    if (faulted) db.fault = 0;
    else db_faulted();
    pthread_cond_broadcast(&db.wake);
}

/// The frames of a thread from `p` on, or from the top, `most` at a time.
static void db_frames(uint64_t thread, uint64_t p, int64_t most) {
    static int64_t out[256][6];
    int64_t n = 0;
    SqFrame f;
    if (db_alive(thread)) {
        DbThread *t = (DbThread *)(uintptr_t)thread;
        if (!p) p = (uintptr_t)(t->showing ? t->before : t->top);
        for (; p && n < most && n < 256 && db_copy(&f, p, sizeof f); p = (uintptr_t)f.up, n++) {
            int64_t one[6] = {(int64_t)p, f.at, (int64_t)f.id, (int64_t)(uintptr_t)f.vars, (int64_t)(uintptr_t)f.up, 0};
            memcpy(out[n], one, sizeof one);
        }
    }
    db_message(DB_REPLY, n, 0, n * (int64_t)sizeof out[0]);
    db_send(out, (size_t)n * sizeof out[0]);
}

static void db_threads(void) {
    static int64_t out[1024][4];
    int64_t n = 0;
    for (DbThread *t = db.threads; t && n < 1024; t = t->next, n++) {
        int64_t one[4] = {t->number, (int64_t)(uintptr_t)t, t->parked || db.fault == t, t == db.who};
        memcpy(out[n], one, sizeof one);
    }
    db_message(DB_REPLY, n, 0, n * (int64_t)sizeof out[0]);
    db_send(out, (size_t)n * sizeof out[0]);
}

static void db_shows(uint64_t type, uint64_t value) {
    int64_t size = -2;
    SqType t;
    DbThread *by = db.who && db.who->parked ? db.who : db.threads;
    while (by && !by->parked) by = by->next;
    if (db.halted && by && !db.shows && db_copy(&t, type, sizeof t) && t.show) {
        db.shows = by;
        db.type = (const SqType *)(uintptr_t)type;
        db.value = (const void *)(uintptr_t)value;
        db.size = -1;
        db.cancel = false;
        pthread_cond_broadcast(&db.wake);
        // It is the program's own code, which may never end. Then it is sent home at its next statement.
        for (int tries = 0; tries < 2 && db.size == -1; tries++) {
            struct timespec until;
            clock_gettime(CLOCK_REALTIME, &until);
            until.tv_sec += 2;
            while (db.size == -1 && !pthread_cond_timedwait(&db.shown, &db.lock, &until)) {}
            if (db.size == -1) db.cancel = true;
        }
        size = db.size;
    }
    db_message(DB_REPLY, size >= 0, 0, size > 0 ? size : 0);
    if (size > 0) db_send(db.out, (size_t)size);
}

static void db_peek(uint64_t from, int64_t n) {
    static char out[1 << 16];
    bool ok = n > 0 && n <= (int64_t)sizeof out && db_copy(out, from, (size_t)n);
    db_message(DB_REPLY, ok, 0, ok ? n : 0);
    if (ok) db_send(out, (size_t)n);
}

/// Ranges of stops, with a bit of each to be set or cleared.
static void db_mark(int64_t op, int64_t bit, int64_t n) {
    for (; n > 0; n--) {
        int64_t range[2];
        db_recv(range, sizeof range);
        if (range[0] < 0 || range[1] < 0 || range[0] > db.n || range[1] > db.n - range[0]) continue;
        if (op == DB_SET) db_arm(range[0], range[1], (int)bit);
        else db_disarm(range[0], range[1], (int)bit);
    }
}

static void db_answer(void) {
    int64_t q[4];
    db_recv(q, sizeof q);
    if (q[0] == DB_SET || q[0] == DB_CLEAR) return db_mark(q[0], q[1], q[2]);
    pthread_mutex_lock(&db.lock);
    switch (q[0]) {
    case DB_RESUME: db_resume(q[1], (uint64_t)q[2], (uint64_t)q[3]); break;
    case DB_PAUSE:
        if (db.halted) break;
        db.pausing = true;
        db_arm(0, db.n, DB_ARMED);
        break;
    case DB_THREADS: db_threads(); break;
    case DB_FRAMES: db_frames((uint64_t)q[1], (uint64_t)q[2], q[3]); break;
    case DB_PEEK: db_peek((uint64_t)q[1], q[2]); break;
    case DB_SHOW: db_shows((uint64_t)q[1], (uint64_t)q[2]); break;
    }
    pthread_mutex_unlock(&db.lock);
}

static void *db_service(void *unused) {
    (void)unused;
    struct pollfd both[2] = {{.fd = db.fd, .events = POLLIN}, {.fd = db.bell[0], .events = POLLIN}};
    for (;;) {
        // Long enough for a thread that runs. Whoever has not come by then is waiting for something.
        int n = poll(both, 2, db.pausing ? 150 : -1);
        if (n < 0) continue;
        if (!n) {
            pthread_mutex_lock(&db.lock);
            if (db.pausing && !db.halted) {
                db.halted = true;
                db.told = db.pausing = false;
                db.who = db.threads;
                db.why = DB_WAITING;
                db.extra = 0;
                db_tell();
            }
            pthread_mutex_unlock(&db.lock);
        }
        if (n > 0 && both[1].revents) {
            char c;
            if (read(db.bell[0], &c, 1) < 0) continue;
            // `db_room` sees to it that nobody has the lock and a fault.
            pthread_mutex_lock(&db.lock);
            if (c == 'F') db_faulted();
            else db_tell();
            pthread_mutex_unlock(&db.lock);
        }
        if (n > 0 && both[0].revents) db_answer();
    }
}

/// Comes first in the program, even before its constants, and holds it until squidc has set its breakpoints.
static void sqx_debug_start(SqFlag *at, SqFlag *left, int64_t n, const SqType *const *types) {
    const char *name = getenv("SQUID_DEBUG_FD");
    if (!name) return;
    char *end;
    long fd = strtol(name, &end, 10);
    int kind;
    socklen_t len = sizeof kind;
    if (*end || fd < 3 || fd > INT_MAX || getsockopt((int)fd, SOL_SOCKET, SO_TYPE, &kind, &len) || kind != SOCK_STREAM) return;
    unsetenv("SQUID_DEBUG_FD");
    db.fd = (int)fd;
    fcntl(db.fd, F_SETFD, FD_CLOEXEC);
    if (pipe(db.bell) || pipe(db.pipe) || pthread_key_create(&db.key, db_ended)) abort();
    for (int i = 0; i < 2; i++) {
        fcntl(db.bell[i], F_SETFD, FD_CLOEXEC);
        fcntl(db.pipe[i], F_SETFD, FD_CLOEXEC);
        fcntl(db.pipe[i], F_SETFL, O_NONBLOCK);
    }
    pthread_mutex_init(&db.lock, 0);
    pthread_cond_init(&db.wake, 0);
    pthread_cond_init(&db.shown, 0);
    db.at = at;
    db.left = left;
    db.n = n;
    // Whoever watches wants to see a line when it is printed.
    if (!isatty(1)) setvbuf(stdout, 0, _IOLBF, 1 << 16);
    DbThread *t = db_join();
    db.halted = db.told = true;
    db.who = t;
    db.why = DB_AT_START;
    sigset_t all, before;
    sigfillset(&all);
    pthread_sigmask(SIG_SETMASK, &all, &before);
    pthread_t service;
    if (pthread_create(&service, 0, db_service, 0)) abort();
    pthread_detach(service);
    pthread_sigmask(SIG_SETMASK, &before, 0);
    db.on = true;
    // Where a `Mutex` has the type of its value and the value depends on this system's locks.
    int64_t mutex[2] = {offsetof(SqMutex, type), offsetof(SqMutex, value)};
    db_message(DB_HELLO, n, (int64_t)(uintptr_t)types, sizeof mutex);
    db_send(mutex, sizeof mutex);
    pthread_mutex_lock(&db.lock);
    db_park(t);
    pthread_mutex_unlock(&db.lock);
}
#endif
