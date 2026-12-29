static double sq_time_clock(clockid_t clock) {
    struct timespec ts = {0};
    if (clock_gettime(clock, &ts)) return NAN;
    return (double)ts.tv_sec + ts.tv_nsec * 1e-9;
}

static double sqx_time_now(void) { return sq_time_clock(CLOCK_REALTIME); }
static double sqx_time_monotonic(void) { return sq_time_clock(CLOCK_MONOTONIC); }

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
    time_t whole = (time_t)seconds;
    struct timespec ts = {whole, (long)((seconds - whole) * 1e9)};
    while (nanosleep(&ts, &ts) && errno == EINTR) {}
}
