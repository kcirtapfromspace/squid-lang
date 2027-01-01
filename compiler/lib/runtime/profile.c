#include "squid.h"
// Only in programs built by `squidc profile`. It writes what it sees into a file that it shares with
// squidc, so nothing is lost when the program is killed. compiler/profile.zig reads it.
#include <dlfcn.h>
#include <sys/mman.h>
#ifdef __APPLE__
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <mach/mach.h>
#include <pthread/qos.h>
#else
#include <link.h>
#include <sys/syscall.h>
#include <ucontext.h>
#ifndef sigev_notify_thread_id
#define sigev_notify_thread_id _sigev_un._tid
#endif
#endif

enum { SQ_P_CPU = 0, SQ_P_ALLOC = 1, SQ_P_COPY = 2, SQ_P_WAIT = 3, SQ_P_NAME = 4 };
/// Of a deeper stack, the outermost are kept too, with a 1 where the others would be.
#define SQ_P_FRAMES 128
#define SQ_P_OUTER 32
/// So far up it goes. A thread stands still for it, and beyond this the outer end is missing.
#define SQ_P_STEPS 20000
#define SQ_P_SIZE (INT64_C(256) << 20)
#define SQ_P_NAMES 4096
/// A sample for each millisecond of processor time, if the system is as exact.
#define SQ_P_TICK 1000000

typedef struct {
    char magic[8];
    _Atomic int64_t used;
    /// What to take off an address to find it in the file of the program.
    uint64_t slide;
    double start, end, cpu;
    _Atomic int64_t lost;
    _Atomic int64_t threads;
} SqPFile;
typedef struct {
    _Atomic uint32_t size;
    uint16_t kind;
    /// How many addresses follow. The second one is a guess: the caller, if the first is in a function that has not set up its frame.
    _Atomic uint16_t n;
    uint32_t thread;
    uint32_t count;
    int64_t weight;
    uint64_t at[];
} SqPRecord;
static SqPFile *sq_p_file;
static _Thread_local struct {
    uint32_t id;
    uintptr_t top;
#ifndef __APPLE__
    timer_t timer;
    bool timed;
#endif
    uint64_t rand;
    /// How much is left until the next sample, and from that one to the end of its stretch.
    struct {
        int64_t left, rest;
    } sum[4];
} sq_p_me;

static SqPRecord *sq_p_record(int kind, uint32_t thread, int n) {
    int64_t size = (int64_t)sizeof(SqPRecord) + n * 8;
    int64_t at = sq_p_file->used;
    do {
        if (at + size > SQ_P_SIZE) {
            sq_p_file->lost++;
            return 0;
        }
    } while (!atomic_compare_exchange_weak(&sq_p_file->used, &at, at + size));
    SqPRecord *r = (SqPRecord *)((char *)sq_p_file + at);
    // The zero-filled file is visible as soon as used advances. Publish the header
    // with size, then the addresses with n once the caller has filled them in.
    r->kind = (uint16_t)kind;
    r->thread = thread;
    r->size = (uint32_t)size;
    return r;
}
#ifdef __APPLE__
// Mach thread_suspend keeps the sampled stack still until thread_resume. TSan
// cannot see that synchronization. Exclude only the raw saved-register reads.
__attribute__((no_sanitize("thread"), noinline))
static uint64_t sq_p_word(const uint64_t *p) { return *p; }
#else
#define sq_p_word(p) (*(p))
#endif
/// Follows the frame pointers up, not beyond the stack, whatever they are.
static int sq_p_walk(uint64_t *at, int n, uintptr_t fp, uintptr_t low, uintptr_t top) {
    const int inner = SQ_P_FRAMES - SQ_P_OUTER;
    while (n < SQ_P_STEPS && fp > low && fp + 16 <= top && fp % 8 == 0) {
        uint64_t *f = (uint64_t *)fp;
        uint64_t back = sq_p_word(f + 1);
#ifdef __arm64__
        back &= 0x0000FFFFFFFFFFFFULL;
#endif
        if (!back) break;
        at[n < SQ_P_FRAMES ? n : inner + (n - inner) % SQ_P_OUTER] = back;
        n++;
        low = fp;
        fp = sq_p_word(f);
    }
    if (n <= SQ_P_FRAMES) return n;
    // The last places were used in turn. Now the oldest comes first, and makes room for the mark.
    uint64_t outer[SQ_P_OUTER];
    for (int i = 0; i < SQ_P_OUTER; i++) outer[i] = at[inner + (n - inner + i) % SQ_P_OUTER];
    outer[0] = 1;
    memcpy(at + inner, outer, sizeof outer);
    return SQ_P_FRAMES;
}
static SqPRecord *sq_p_put(int kind, uint32_t thread, int64_t weight, uint32_t count, const uint64_t *at, int n) {
    SqPRecord *r = sq_p_record(kind, thread, n);
    if (!r) return 0;
    memcpy(r->at, at, (size_t)n * 8);
    r->weight = weight;
    r->count = count;
    r->n = (uint16_t)n;
    return r;
}
#ifdef SQ_EXACT_COPIES
// A loop that detaches a small buffer millions of times would fill the file in a moment.
// Reuse the record for the same stack. The stack stays immutable for the sampler. Only this
// thread updates its counts, which squidc reads after the program ends.
static void sq_p_copy(int64_t weight, const uint64_t *at, int n) {
    static _Thread_local SqPRecord *cache[16][4];
    uint64_t key = 0;
    for (int i = 0; i < n; i++) key = key * 33 + at[i];
    SqPRecord **set = cache[(key * 0x9E3779B97F4A7C15ULL) >> 60];
    int replace = 0;
    for (int i = 0; i < 4; i++) {
        SqPRecord *r = set[i];
        if (!r) {
            replace = i;
            break;
        }
        if (r->n == n && r->count < UINT32_MAX && r->weight <= INT64_MAX - weight &&
            !memcmp(r->at, at, (size_t)n * 8)) {
            r->count++;
            r->weight += weight;
            return;
        }
        if (r->count < set[replace]->count) replace = i;
    }
    set[replace] = sq_p_put(SQ_P_COPY, sq_p_me.id, weight, 1, at, n);
}
#endif
#ifdef __APPLE__
// The timers of a Mac look at the time only when a thread enters the system, so they would see nothing
// but system calls. Here a thread of our own stops each one that is running, looks, and lets it go on.
typedef struct {
    mach_port_t port;
    uint32_t id;
    uintptr_t top;
} SqPThread;
static pthread_mutex_t sq_p_lock = PTHREAD_MUTEX_INITIALIZER;
static SqPThread sq_p_thread[8192];
static int sq_p_threads;

static void sq_p_look(int64_t took) {
    pthread_mutex_lock(&sq_p_lock);
    for (int i = 0; i < sq_p_threads; i++) {
        SqPThread *t = &sq_p_thread[i];
        if (!t->port) continue;
        thread_basic_info_data_t x;
        mach_msg_type_number_t n = THREAD_BASIC_INFO_COUNT;
        if (thread_info(t->port, THREAD_BASIC_INFO, (thread_info_t)&x, &n) || x.run_state != TH_STATE_RUNNING) continue;
        if (thread_suspend(t->port)) continue;
        uint64_t at[SQ_P_FRAMES];
#ifdef __arm64__
        arm_thread_state64_t s;
        n = ARM_THREAD_STATE64_COUNT;
        bool ok = !thread_get_state(t->port, ARM_THREAD_STATE64, (thread_state_t)&s, &n);
        at[0] = arm_thread_state64_get_pc(s);
        at[1] = arm_thread_state64_get_lr(s) & 0x0000FFFFFFFFFFFFULL;
        uintptr_t fp = arm_thread_state64_get_fp(s), sp = arm_thread_state64_get_sp(s);
#else
        x86_thread_state64_t s;
        n = x86_THREAD_STATE64_COUNT;
        bool ok = !thread_get_state(t->port, x86_THREAD_STATE64, (thread_state_t)&s, &n);
        uintptr_t fp = s.__rbp, sp = s.__rsp;
        at[0] = s.__rip;
        at[1] = ok && sp + 8 <= t->top ? sq_p_word((uint64_t *)sp) : 0;
#endif
        int k = ok ? sq_p_walk(at, 2, fp, sp - 1, t->top) : 0;
        thread_resume(t->port);
        if (k) sq_p_put(SQ_P_CPU, t->id, took, 1, at, k);
    }
    pthread_mutex_unlock(&sq_p_lock);
}
#else
static void sq_p_on_tick(int sig SQ_UNUSED, siginfo_t *info SQ_UNUSED, void *ctx) {
    if (!sq_p_me.top) return;
    int e = errno;
    ucontext_t *u = ctx;
    uint64_t at[SQ_P_FRAMES];
#if defined(__aarch64__)
    uintptr_t fp = u->uc_mcontext.regs[29], sp = u->uc_mcontext.sp;
    at[0] = u->uc_mcontext.pc;
    at[1] = u->uc_mcontext.regs[30];
#elif defined(__x86_64__)
    uintptr_t fp = (uintptr_t)u->uc_mcontext.gregs[REG_RBP], sp = (uintptr_t)u->uc_mcontext.gregs[REG_RSP];
    at[0] = (uint64_t)u->uc_mcontext.gregs[REG_RIP];
    at[1] = sp + 8 <= sq_p_me.top ? sq_p_word((uint64_t *)sp) : 0;
#else
#error "squidc profile does not know this processor"
#endif
    sq_p_put(SQ_P_CPU, sq_p_me.id, SQ_P_TICK, 1, at, sq_p_walk(at, 2, fp, sp - 1, sq_p_me.top));
    errno = e;
}
#endif
static int64_t sq_p_random(int64_t below) {
    sq_p_me.rand = sq_p_me.rand * 6364136223846793005ULL + 1442695040888963407ULL;
    return (int64_t)((sq_p_me.rand >> 20) % (uint64_t)below);
}
/// Something of a certain size happened here. Large ones are all written down. Of the others, one place in each
/// stretch of `every` stands for all of it. As that is a random one, threads that end early count as they should.
__attribute__((noinline)) void sq_profile_note(int kind, int64_t weight, int64_t every) {
    if (!sq_p_me.top) return;
#ifdef SQ_EXACT_COPIES
    if (kind == SQ_P_COPY) every = 0;
#endif
    int64_t count = 1;
    if (weight < every) {
        int64_t *left = &sq_p_me.sum[kind].left, *rest = &sq_p_me.sum[kind].rest;
        if (!*left) {
            *left = 1 + sq_p_random(every);
            *rest = every - *left;
        }
        *left -= weight;
        if (*left > 0) return;
        int64_t times = 0;
        for (; *left <= 0; times++) {
            int64_t next = 1 + sq_p_random(every);
            *left += *rest + next;
            *rest = every - next;
        }
        count = (times * every + weight / 2) / weight;
        weight = times * every;
    }
    uint64_t at[SQ_P_FRAMES] = {(uint64_t)__builtin_return_address(0), 0};
    uintptr_t fp = (uintptr_t)__builtin_frame_address(0);
    int n = sq_p_walk(at, 2, fp, fp - 1, sq_p_me.top);
#ifdef SQ_EXACT_COPIES
    if (kind == SQ_P_COPY) {
        sq_p_copy(weight, at, n);
        return;
    }
#endif
    sq_p_put(kind, sq_p_me.id, weight, (uint32_t)count, at, n);
}

void sq_profile_thread(void) {
    if (!sq_p_file || sq_p_me.top) return;
    pthread_t self = pthread_self();
    sq_p_me.id = (uint32_t)++sq_p_file->threads;
    sq_p_me.rand = sq_p_me.id * 0x9E3779B97F4A7C15ULL;
    uintptr_t top;
#ifdef __APPLE__
    top = (uintptr_t)pthread_get_stackaddr_np(self);
    pthread_mutex_lock(&sq_p_lock);
    int i = 0;
    while (i < sq_p_threads && sq_p_thread[i].port) i++;
    if (i < 8192) {
        sq_p_thread[i] = (SqPThread){pthread_mach_thread_np(self), sq_p_me.id, top};
        if (i == sq_p_threads) sq_p_threads++;
    } else sq_p_file->lost++;
    pthread_mutex_unlock(&sq_p_lock);
#else
    pthread_attr_t a;
    void *low = 0;
    size_t size = 0;
    if (!pthread_getattr_np(self, &a)) {
        pthread_attr_getstack(&a, &low, &size);
        pthread_attr_destroy(&a);
    }
    top = (uintptr_t)low + size;
    // A timer for the whole process would often stop the wrong thread.
    struct sigevent e = {.sigev_notify = SIGEV_THREAD_ID, .sigev_signo = SIGPROF};
    e.sigev_notify_thread_id = (pid_t)syscall(SYS_gettid);
    struct itimerspec every = {{0, SQ_P_TICK}, {0, SQ_P_TICK}};
    sq_p_me.timed = !timer_create(CLOCK_THREAD_CPUTIME_ID, &e, &sq_p_me.timer) && !timer_settime(sq_p_me.timer, 0, &every, 0);
#endif
    sq_p_me.top = top;
}
void sq_profile_thread_end(void) {
    if (!sq_p_file) return;
#ifdef __APPLE__
    pthread_mutex_lock(&sq_p_lock);
    for (int i = 0; i < sq_p_threads; i++)
        if (sq_p_thread[i].port && sq_p_thread[i].id == sq_p_me.id) sq_p_thread[i].port = 0;
    pthread_mutex_unlock(&sq_p_lock);
#else
    if (sq_p_me.timed) timer_delete(sq_p_me.timer);
    sq_p_me.timed = false;
#endif
    sq_p_me.top = 0;
}

/// Writes down which function of which library an address is in; squidc cannot find out later.
static void sq_p_name(uint64_t at, uint64_t low, uint64_t high) {
    static uint64_t seen[SQ_P_NAMES];
    if (at < 2 || (at >= low && at < high)) return;
    size_t i = (size_t)((at * 0x9E3779B97F4A7C15ULL) >> 52), k = 0;
    for (; seen[i] && k < SQ_P_NAMES / 2; i = (i + 1) % SQ_P_NAMES, k++)
        if (seen[i] == at) return;
    if (seen[i]) return;
    seen[i] = at;
    Dl_info d;
    if (!dladdr((void *)(uintptr_t)at, &d) || !d.dli_fname) return;
    const char *file = strrchr(d.dli_fname, '/') ? strrchr(d.dli_fname, '/') + 1 : d.dli_fname;
    char text[256];
    int n = snprintf(text, sizeof text, "%s\n%s", file, d.dli_sname ? d.dli_sname : "");
    if (n >= (int)sizeof text) n = sizeof text - 1;
    SqPRecord *r = sq_p_record(SQ_P_NAME, 0, 1 + (n + 8) / 8);
    if (!r) return;
    r->at[0] = at;
    memset(&r->at[1], 0, (size_t)(n + 8) / 8 * 8);
    memcpy(&r->at[1], text, (size_t)n);
    r->n = 1;
}
static uint64_t sq_p_low, sq_p_high;
static double sq_p_seconds(clockid_t clock) {
    struct timespec t;
    clock_gettime(clock, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}
/// Processor time before the program began.
static double sq_p_before;
/// Brings the times up to date, and the names of what has been seen. After the last time, nothing more is done.
static void sq_p_pass(bool all) {
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    static int64_t read = sizeof(SqPFile);
    static double own;
    static int tick;
    // The one that ends the program does not wait for a sampler that may stand still by now.
    for (int i = 0; pthread_mutex_trylock(&lock); i++) {
        if (i == 20) return;
        nanosleep(&(struct timespec){0, SQ_P_TICK}, 0);
    }
    // The sampler's own work is not the program's.
    if (!all) own = sq_p_seconds(CLOCK_THREAD_CPUTIME_ID);
    sq_p_file->cpu = sq_p_seconds(CLOCK_PROCESS_CPUTIME_ID) - own - sq_p_before;
    sq_p_file->end = sq_seconds();
    tick++;
    while (read < sq_p_file->used) {
        SqPRecord *r = (SqPRecord *)((char *)sq_p_file + read);
        // One that is still being written gets another chance.
        uint32_t size = r->size;
        if (!size) break;
        uint16_t n = r->n;
        if (!n && tick % 32) break;
        if (r->kind != SQ_P_NAME)
            for (int i = 0; i < n; i++) sq_p_name(r->at[i], sq_p_low, sq_p_high);
        read += size;
    }
    if (!all) pthread_mutex_unlock(&lock);
}
/// Another process that this one has started with `fork` writes nothing.
static void sq_p_forked(void) {
    sq_p_file = 0;
    sq_p_me.top = 0;
}
/// Before the program ends. If it ends in another way, the last hundredth of a second is missing.
void sq_profile_end(void) {
    static atomic_bool over;
    if (sq_p_file && !atomic_exchange(&over, true)) sq_p_pass(true);
}
static void *sq_p_main(void *p SQ_UNUSED) {
#ifdef __APPLE__
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
#endif
#ifdef __APPLE__
    double last = sq_seconds();
    int64_t pause = SQ_P_TICK;
#endif
    for (;;) {
#ifdef __APPLE__
        for (int i = 0; i < 10; i++) {
            nanosleep(&(struct timespec){0, pause}, 0);
            double now = sq_seconds();
            sq_p_look((int64_t)((now - last) * 1e9));
            last = now;
            // With thousands of threads a look takes long. It must not become most of what the program does.
            pause = (int64_t)((sq_seconds() - now) * 4e9);
            if (pause < SQ_P_TICK) pause = SQ_P_TICK;
            if (pause > 100000000) pause = 100000000;
        }
#else
        nanosleep(&(struct timespec){0, 10000000}, 0);
#endif
        sq_p_pass(false);
    }
    return 0;
}
#ifndef __APPLE__
/// How far the program is from where its file says. The first one is the program itself.
static int sq_p_slide(struct dl_phdr_info *info, size_t size SQ_UNUSED, void *to) {
    *(uint64_t *)to = (uint64_t)info->dlpi_addr;
    return 1;
}
#endif
static void sq_profile_start(void) {
    const char *path = getenv("SQUID_PROFILE_FILE");
    int fd = path ? open(path, O_RDWR | O_CLOEXEC) : -1;
    if (fd < 0 || ftruncate(fd, SQ_P_SIZE)) return;
    unsetenv("SQUID_PROFILE_FILE");
    SqPFile *f = mmap(0, (size_t)SQ_P_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (f == MAP_FAILED) return;
    f->used = sizeof *f;
    f->start = f->end = sq_seconds();
    sq_p_before = sq_p_seconds(CLOCK_PROCESS_CPUTIME_ID);
    pthread_atfork(0, 0, sq_p_forked);
#ifdef __APPLE__
    f->slide = (uint64_t)_dyld_get_image_vmaddr_slide(0);
    unsigned long size = 0;
    sq_p_low = (uint64_t)getsegmentdata((const struct mach_header_64 *)_dyld_get_image_header(0), "__TEXT", &size);
    sq_p_high = sq_p_low + size;
#else
    extern const char __executable_start[], etext[];
    sq_p_low = (uint64_t)(uintptr_t)__executable_start;
    sq_p_high = (uint64_t)(uintptr_t)etext;
    dl_iterate_phdr(sq_p_slide, &f->slide);
#endif
    memcpy(f->magic, "squidp1", 8);
    sq_p_file = f;
#ifndef __APPLE__
    struct sigaction sa = {.sa_sigaction = sq_p_on_tick, .sa_flags = SA_RESTART | SA_SIGINFO};
    sigfillset(&sa.sa_mask);
    sigaction(SIGPROF, &sa, 0);
#endif
    sq_profile_thread();
    pthread_t t;
    // The sampler itself takes no signals that are meant for the program.
    sigset_t all, old;
    sigfillset(&all);
    pthread_sigmask(SIG_SETMASK, &all, &old);
    if (!pthread_create(&t, 0, sq_p_main, 0)) pthread_detach(t);
    pthread_sigmask(SIG_SETMASK, &old, 0);
}
