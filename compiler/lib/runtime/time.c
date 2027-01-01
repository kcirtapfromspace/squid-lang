static double sq_time_clock(clockid_t clock) {
    struct timespec ts = {0};
    if (clock_gettime(clock, &ts)) return NAN;
    return (double)ts.tv_sec + ts.tv_nsec * 1e-9;
}

// retry.run uses this clock for its budget, including after a shortened sleep.
static double sqx_retry__now(void) {
#ifndef __wasi__
    if (sq_stopping()) return INFINITY;
#endif
    return sq_seconds();
}

static double sqx_time_now(void) { return sq_time_clock(CLOCK_REALTIME); }
static double sqx_time_monotonic(void) { return sq_seconds(); }

static int64_t sqx_time_now_ms(void) {
    struct timespec ts;
    int64_t ms;
    if (clock_gettime(CLOCK_REALTIME, &ts) ||
        __builtin_mul_overflow(ts.tv_sec, 1000, &ms) ||
        __builtin_add_overflow(ms, ts.tv_nsec / 1000000, &ms)) return 0;
    return ms;
}

static void sqx_time_sleep(double seconds) {
    if (!(seconds > 0)) return;
    if (seconds > 1e9) seconds = 1e9; // 30 years, for "forever"
    sq_settle();
#ifndef __wasi__
    if (sq_group) {
        double end = sq_seconds() + seconds;
        while (!sq_stopping()) {
            double left = end - sq_seconds();
            if (left <= 0) break;
            struct timespec slice = {0, (long)(fmin(left, SQ_SLICE_MS * .001) * 1e9)};
            nanosleep(&slice, NULL);
        }
        return;
    }
#endif
    time_t whole = (time_t)seconds;
    struct timespec ts = {whole, (long)((seconds - whole) * 1e9)};
    while (nanosleep(&ts, &ts) && errno == EINTR) {}
}
