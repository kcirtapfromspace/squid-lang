#include "squid.h"
#ifdef __wasi__
// A browser and WASI have no terminal to set up. Tables, widths and the screens of std/tui need none.
static bool sqx_term_full_screen(void) { return false; }
static bool sqx_term__begin(void) { return false; }
static bool sqx_term__end(void) { return false; }
static bool sqx_term__size(int64_t *w, int64_t *h) { (void)w, (void)h; return false; }
static bool sqx_term_resized(void) { return false; }
static bool sqx_term__read(int64_t ms, SqVec **out) { (void)ms, (void)out; return false; }
#else
#include <termios.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <time.h>

// Only the owner may read. No mutex is taken by a signal or trap.
static _Atomic bool term_busy, term_active, term_changed;
static _Thread_local bool term_owner;
static struct termios term_saved, term_raw;
static const int term_signals[] = {SIGINT, SIGTERM, SIGHUP, SIGTSTP, SIGCONT, SIGWINCH};
static struct sigaction term_old[6];

static int term_set(const struct termios *mode) {
    int r;
    int how = TCSANOW;
#ifdef __APPLE__
    // Darwin sets PENDIN when restoring canonical mode without flushing.
    if (mode == &term_saved) how = TCSAFLUSH;
#endif
    do r = tcsetattr(0, how, mode); while (r && errno == EINTR);
    return r;
}
static _Atomic bool term_screen;
static bool term_display(bool enter) {
    static const char on[] = "\033[?1049h\033[?1000h\033[?1006h\033[?2004h\033[?25l";
    static const char off[] = "\033[?25h\033[?2004l\033[?1006l\033[?1000l\033[?1049l";
    return write(1, enter ? on : off, sizeof on - 1) == sizeof on - 1;
}
static bool sqx_term_full_screen(void) {
    if (!term_owner || !isatty(1)) return false;
    term_screen = true;
    return term_display(true);
}
static void term_restore(void) {
    if (atomic_exchange(&term_active, false)) {
        term_set(&term_saved);
        if (term_screen) term_display(false);
    }
}
static void term_signal(int sig) {
    int saved = errno;
    if (sig == SIGWINCH) term_changed = true;
    else if (sig == SIGCONT) {
        if (term_active) { term_set(&term_raw); if (term_screen) term_display(true); }
        term_changed = true;
    } else if (sig == SIGTSTP) {
        if (term_active) { term_set(&term_saved); if (term_screen) term_display(false); }
        kill(getpid(), SIGSTOP);
    } else {
        term_restore();
        // SA_RESETHAND has already reinstated the default action.
        kill(getpid(), sig);
    }
    errno = saved;
}
static void term_release(int count) {
    sq_terminal_cleanup = NULL;
    while (count) {
        --count;
        sigaction(term_signals[count], &term_old[count], NULL);
    }
    term_owner = term_busy = false;
}
static bool sqx_term__begin(void) {
    if (atomic_exchange(&term_busy, true)) return false;
    if (tcgetattr(0, &term_saved)) { term_busy = false; return false; }
    term_raw = term_saved;
    cfmakeraw(&term_raw);
    term_raw.c_cc[VMIN] = 0;
    term_raw.c_cc[VTIME] = 0;
    term_changed = false;
    struct sigaction a = {0};
    sigfillset(&a.sa_mask);
    a.sa_handler = term_signal;
    for (int i = 0; i < 6; ++i) {
        a.sa_flags = i < 3 ? SA_RESETHAND : 0;
        if (sigaction(term_signals[i], &a, &term_old[i])) { term_release(i); return false; }
    }
    sq_terminal_cleanup = term_restore;
    term_active = true;
    if (term_set(&term_raw)) { term_restore(); term_release(6); return false; }
    term_owner = true;
    return true;
}
static bool sqx_term__end(void) {
    sq_settle(); // The settings take effect when the terminal has shown everything, and that can be slow.
    int r = term_set(&term_saved);
    term_active = false;
    if (atomic_exchange(&term_screen, false) && !term_display(false)) r = -1;
    term_release(6);
    return !r;
}
static bool sqx_term__size(int64_t *w, int64_t *h) {
    struct winsize s;
    if (ioctl(0, TIOCGWINSZ, &s) || !s.ws_col || !s.ws_row) return false;
    *w = s.ws_col;
    *h = s.ws_row;
    return true;
}
static bool sqx_term_resized(void) { return atomic_exchange(&term_changed, false); }
static int64_t term_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}
static bool sqx_term__read(int64_t ms, SqVec **out) {
    if (!term_owner || ms < 0 || ms > INT_MAX) return false;
    struct pollfd p = {0, POLLIN, 0};
    int64_t end = term_ms() + ms;
    if (ms) sq_settle();
    do {
        if (sq_stopping()) return true;
        int r = poll(&p, 1, sq_slice((int)ms));
        if (!r) {
            ms = end - term_ms();
            continue;
        }
        if (r > 0) {
            if (p.revents & (POLLERR | POLLHUP | POLLNVAL)) return false;
            unsigned char buf[4096];
            ssize_t n = read(0, buf, sizeof buf);
            if (n > 0) {
                sq_vec_own(out, n, &sq_t_u8);
                memcpy((*out)->data, buf, n);
                (*out)->len = n;
                return true;
            }
            if (!n) return false;
        }
        if (errno != EINTR && errno != EAGAIN) return false;
        if (term_changed) return true;
        ms = end - term_ms();
    } while (ms > 0);
    return true;
}
#endif
