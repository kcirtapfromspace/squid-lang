#include <poll.h>
#include <fcntl.h>
#include <spawn.h>
#include <sys/wait.h>
#ifdef __APPLE__
#include <crt_externs.h>
#define SQ_PROC_ENV (*_NSGetEnviron())
#else
extern char **environ;
#define SQ_PROC_ENV environ
#endif

static int64_t sqx_proc_pid(void) { return getpid(); }
static _Noreturn void sqx_proc_exit(int64_t code) {
    sq_restore_terminal();
    int c = sq_flush((uint8_t)code);
    sq_profile_end();
    if (sq_threads) _exit(c); // As in `sq_finish`.
    exit(c);
}
static int32_t sqx_proc__replace(SqVec *argv) {
    int64_t n = sq_vec_len(argv);
    if (!n) return EINVAL;
    char **args = calloc(n + 1, sizeof(char *));
    int e = args ? 0 : ENOMEM;
    for (int64_t i = 0; !e && i < n; i++) if (!(args[i] = sq_cstr(((SqStr *)argv->data)[i]))) e = EINVAL;
    if (!e) {
        fflush(stdout);
        signal(SIGPIPE, SIG_DFL); // The runtime ignores it, and that would be inherited.
        execvp(args[0], args);
        e = errno;
        signal(SIGPIPE, SIG_IGN);
    }
    if (args) for (int64_t i = 0; i < n; i++) free(args[i]);
    free(args);
    return e;
}
static bool sqx_proc__timeout(int32_t e) { return e == ETIMEDOUT; }

static SqStr sqx_proc__reason(int32_t e) {
    char buf[256];
    const char *s = sq_errno_text(e, buf, sizeof buf);
    return sq_str_lossy(s, strlen(s));
}

static int sq_proc_ms(double seconds) {
    return seconds > 1000000 ? 1000000000 : seconds > 0 ? (int)ceil(seconds * 1000) : 0;
}

// macOS lacks pipe2. Serialize the short interval before FD_CLOEXEC with spawn.
static pthread_mutex_t sq_spawn_lock = PTHREAD_MUTEX_INITIALIZER;

static int sq_proc_pipe(int *p) {
    int r;
#ifdef __APPLE__
    do { r = pipe(p); } while (r && errno == EINTR);
#else
    do { r = pipe2(p, O_CLOEXEC); } while (r && errno == EINTR);
#endif
    if (r) return errno;
    for (int i = 0; i < 2; i++) {
        if (p[i] < 3) {
            int fd = fcntl(p[i], F_DUPFD_CLOEXEC, 3);
            if (fd < 0) return errno;
            close(p[i]);
            p[i] = fd;
        }
        if (fcntl(p[i], F_SETFD, FD_CLOEXEC)) return errno;
    }
    return 0;
}

static bool sq_attached;
static _Atomic int sq_stop_fd = -1;
static _Atomic int sq_stop_writer = -1;

static void sq_proc_stop(int sig) {
    (void)sig;
    int saved = errno;
    sq_stop_flag = true;
    while (write(sq_stop_writer, "!", 1) < 0 && errno == EINTR) {}
    errno = saved;
}

static bool sqx_proc_catch_stop(void) {
    pthread_mutex_lock(&sq_spawn_lock);
    if (sq_attached) { pthread_mutex_unlock(&sq_spawn_lock); return false; }
    if (sq_stop_fd < 0) {
        int p[2] = {-1, -1};
        if (sq_proc_pipe(p) || fcntl(p[1], F_SETFL, O_NONBLOCK)) {
            if (p[0] >= 0) close(p[0]);
            if (p[1] >= 0) close(p[1]);
            pthread_mutex_unlock(&sq_spawn_lock);
            return false;
        }
        sq_stop_writer = p[1];
        sq_stop_fd = p[0];
    }
    struct sigaction sa = {.sa_handler = sq_proc_stop, .sa_flags = SA_RESTART}, old;
    sigemptyset(&sa.sa_mask);
    bool ok = sigaction(SIGINT, &sa, &old) == 0;
    if (ok && sigaction(SIGTERM, &sa, NULL)) {
        sigaction(SIGINT, &old, NULL);
        ok = false;
    }
    pthread_mutex_unlock(&sq_spawn_lock);
    return ok;
}

static bool sqx_proc_stopping(void) { return sq_stop_flag; }

static bool sqx_proc_wait_stop(double seconds) {
    double end = sq_seconds() + seconds;
    if (seconds > 0 && !sq_stop_flag) sq_settle();
    while (!sq_stop_flag && !sq_stopping()) {
        double left = end - sq_seconds();
        if (!(left > 0)) break;
        // Never drain the pipe. Readability broadcasts to every waiter.
        struct pollfd p = {sq_stop_fd, POLLIN, 0};
        if (poll(&p, 1, sq_slice(sq_proc_ms(left))) < 0 && errno != EINTR) break;
    }
    return sq_stop_flag;
}

static int sq_proc_spawn(pid_t *pid, int *pipes, char **args, char **env, char *dir, bool attach, bool filter) {
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attr;
    int e = posix_spawn_file_actions_init(&actions);
    if (e) return e;
    e = posix_spawnattr_init(&attr);
    if (e) { posix_spawn_file_actions_destroy(&actions); return e; }
    sigset_t def;
    sigemptyset(&def);
    sigaddset(&def, SIGPIPE);
    sigaddset(&def, SIGINT);
    sigaddset(&def, SIGTERM);
    if (attach) sigaddset(&def, SIGHUP);
    if (!e) e = posix_spawnattr_setsigdefault(&attr, &def);

    int flags = POSIX_SPAWN_SETSIGDEF;
    if (!attach) {
        if (!e) e = posix_spawnattr_setpgroup(&attr, 0);
        flags |= POSIX_SPAWN_SETPGROUP;
    }
#ifdef __APPLE__
    // Another thread may have a socket that is not marked FD_CLOEXEC yet: `accept` cannot do both at once.
    flags |= POSIX_SPAWN_CLOEXEC_DEFAULT;
#endif
    if (!e) e = posix_spawnattr_setflags(&attr, flags);
#if defined(__APPLE__) && __MAC_OS_X_VERSION_MIN_REQUIRED >= 260000
    if (!e && dir) e = posix_spawn_file_actions_addchdir(&actions, dir);
#else
    if (!e && dir) e = posix_spawn_file_actions_addchdir_np(&actions, dir);
#endif
    for (int i = 0; !e && i < 3; i++) {
        if (attach && (i != 2 || !filter)) {
#ifdef __APPLE__
            if (fcntl(i, F_GETFD) >= 0) e = posix_spawn_file_actions_addinherit_np(&actions, i);
#endif
            continue;
        }
        int *p = pipes + 2*i;
        e = sq_proc_pipe(p);
        if (!e && !attach && fcntl(p[i == 0], F_SETFL, O_NONBLOCK)) e = errno;
        if (!e) e = posix_spawn_file_actions_adddup2(&actions, p[i != 0], i);
    }
    if (!e) {
        do { e = posix_spawnp(pid, args[0], &actions, &attr, args, env); } while (e == EINTR);
    }
    posix_spawnattr_destroy(&attr);
    posix_spawn_file_actions_destroy(&actions);
    return e;
}

// While waiting for a line, disable POLLOUT. The callback can queue more
// input, ignore a notification or close stdin after the last response.
typedef struct {
    SqFn callback;
    SqStr pending;
    int64_t start;
} SqDialogue;

static int sq_proc_pump(pid_t pid, struct pollfd *p, SqStr input, double timeout,
                        int64_t *code, SqVec **out, SqVec **err, SqDialogue *talk) {
    double end = sq_seconds() + timeout;
    int status;
    for (;;) {
        sq_settle(); // The callback may have printed what the command is to answer.
        bool done = p[1].fd < 0 && p[2].fd < 0;
        // Keep the leader unreaped while descendants can still hold a pipe.
        if (done) {
            pid_t r = waitpid(pid, &status, timeout < 0 && p[0].fd < 0 ? 0 : WNOHANG);
            if (r == pid) {
                *code = WIFSIGNALED(status) ? 128 + WTERMSIG(status) : WEXITSTATUS(status);
                return 0;
            }
            if (r < 0 && errno != EINTR) return errno;
        }
        double left = end - sq_seconds();
        if (timeout >= 0 && (left <= 0 || sq_stopping())) return ETIMEDOUT;
        int ms = timeout < 0 ? -1 : sq_slice(sq_proc_ms(left));
        if (done && (ms < 0 || ms > 10)) ms = 10;
        if (poll(p, 3, ms) < 0) {
            if (errno == EINTR) continue;
            return errno;
        }
        for (int i = 0; i < 3; i++) {
            if (!p[i].revents) continue;
            int fd = p[i].fd;
            if (i == 0) {
                ssize_t n = write(fd, input.ptr, input.len > 16384 ? 16384 : (size_t)input.len);
                if (n < 0 && (errno == EAGAIN || errno == EINTR)) continue;
                if (n < 0 && errno != EPIPE) return errno;
                if (n > 0) {
                    input.ptr += n;
                    input.len -= n;
                    if (input.len) continue;
                    if (talk) { p[0].events = 0; continue; }
                }
            } else {
                char buf[16384];
                ssize_t n = read(fd, buf, sizeof buf);
                if (n < 0 && (errno == EAGAIN || errno == EINTR)) continue;
                if (n < 0) return errno;
                if (n) {
                    SqVec **v = i == 1 ? out : err;
                    sq_vec_own(v, n, &sq_t_u8);
                    memcpy((*v)->data + (*v)->len, buf, n);
                    (*v)->len += n;
                    if (talk && (*v)->len > 8388608) return EOVERFLOW;
                    if (talk && i == 1 && p[0].fd >= 0) {
                        for (int64_t j = (*v)->len - n; j < (*v)->len; ++j) {
                            if ((*v)->data[j] != '\n') continue;
                            SqStr line = sq_str_lossy((*v)->data + talk->start, j - talk->start);
                            talk->start = j + 1;
                            SqStr next = {0};
                            SqFn f = talk->callback;
                            bool keep = ((bool (*)(SqEnv *, SqStr, SqStr *))f.fn)(f.env, line, &next);
                            sq_str_drop(line);
                            if (!keep) {
                                sq_str_drop(next);
                                close(p[0].fd);
                                p[0].fd = -1;
                                break;
                            }
                            if (next.len) {
                                if (input.len) { sq_str_drop(next); return EBUSY; }
                                sq_str_drop(talk->pending);
                                input = talk->pending = next;
                                p[0].events = POLLOUT;
                            } else sq_str_drop(next);
                        }
                    }
                    continue;
                }
                if (talk && i == 1 && p[0].fd >= 0) { close(p[0].fd); p[0].fd = -1; }
            }
            close(fd);
            p[i].fd = -1;
        }
    }
}

static int sq_proc_start(SqVec *argv, SqVec *vars, bool change, SqStr cwd,
                         pid_t *pid, int *pipes, bool attach, bool filter) {
    char **parent = SQ_PROC_ENV;
    size_t n = 0, extra = sq_vec_len(vars);
    while (parent && parent[n]) n++;
    char **args = calloc(argv->len + 1, sizeof(char *));
    char **env = calloc(n + extra + 1, sizeof(char *));
    char *dir = change ? sq_cstr(cwd) : NULL;
    int e = !args || !env ? ENOMEM : change && !dir ? EINVAL : 0;
    for (int64_t i = 0; !e && i < argv->len; i++) {
        args[i] = sq_cstr(((SqStr *)argv->data)[i]);
        if (!args[i]) e = EINVAL;
    }
    for (size_t i = 0; !e && i < extra; i++) {
        env[i] = sq_cstr(((SqStr *)vars->data)[i]);
        if (!env[i]) e = EINVAL;
    }
    size_t used = extra;
    for (size_t i = 0; !e && i < n; i++) {
        size_t j = 0;
        for (; j < extra; j++) {
            size_t len = strcspn(env[j], "=") + 1;
            if (!strncmp(parent[i], env[j], len)) break;
        }
        if (j == extra) env[used++] = parent[i];
    }
    if (!e) {
        pthread_mutex_lock(&sq_spawn_lock);
        e = sq_proc_spawn(pid, pipes, args, env, dir, attach, filter);
        pthread_mutex_unlock(&sq_spawn_lock);
    }
    if (args) for (int64_t i = 0; i < argv->len; i++) free(args[i]);
    if (env) for (size_t i = 0; i < extra; i++) free(env[i]);
    free(args);
    free(env);
    free(dir);
    if (e) {
        for (int i = 0; i < 6; i++) if (pipes[i] >= 0) close(pipes[i]);
        return e;
    }
    return 0;
}

static int32_t sqx_proc__run(SqVec *argv, SqVec *vars, bool change, SqStr cwd, SqStr input,
                             double timeout, bool lines, SqFn callback, int64_t *code, SqVec **out, SqVec **err) {
    int pipes[6] = {-1,-1,-1,-1,-1,-1};
    pid_t pid = 0;
    sq_settle();
    int e = sq_proc_start(argv, vars, change, cwd, &pid, pipes, false, false);
    if (e) return e;
    close(pipes[0]);
    close(pipes[3]);
    close(pipes[5]);
    struct pollfd p[] = {{pipes[1], POLLOUT, 0}, {pipes[2], POLLIN, 0}, {pipes[4], POLLIN, 0}};
    if (!input.len) { close(p[0].fd); p[0].fd = -1; }
    SqDialogue talk = {.callback = callback};
    e = sq_proc_pump(pid, p, input, timeout, code, out, err, lines ? &talk : NULL);
    sq_str_drop(talk.pending);
    if (e && e != ECHILD) {
        kill(-pid, SIGKILL);
        kill(pid, SIGKILL);
        while (waitpid(pid, NULL, 0) < 0 && errno == EINTR) {}
    }
    for (int i = 0; i < 3; i++) if (p[i].fd >= 0) close(p[i].fd);
    return e;
}

// Signal dispositions belong to the whole process. Never hold the spawn lock
// across user code: a filter can itself run another command.
static _Atomic pid_t sq_child;
static _Atomic unsigned sq_pending;
static _Atomic bool sq_foreground;

static void sq_forward(int sig) {
    int saved = errno;
    if (sig != SIGINT || !sq_foreground) {
        unsigned bit = 1u << sig;
        atomic_fetch_or(&sq_pending, bit);
        pid_t pid = sq_child;
        if (pid && (atomic_fetch_and(&sq_pending, ~bit) & bit)) kill(pid, sig);
    }
    errno = saved;
}

static int sq_filter_error(int fd, SqFn f) {
    char buf[16384];
    int e = 0;
    for (;;) {
        ssize_t n = read(fd, buf, sizeof buf);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) return errno;
        SqVec *piece = NULL;
        if (n) {
            piece = sq_vec_with(n, &sq_t_u8);
            memcpy(piece->data, buf, n);
            piece->len = n;
        }
        SqVec *out = ((SqVec *(*)(SqEnv *, SqVec *))f.fn)(f.env, piece);
        sq_vec_drop(piece, &sq_t_u8);
        sq_settle(); // The filter may have printed, and both the write below and the next read can wait.
        // Drain even after a write failure so the child can finish.
        for (int64_t i = 0; !e && i < sq_vec_len(out);) {
            ssize_t k = write(2, out->data + i, out->len - i);
            if (k < 0 && errno == EINTR) continue;
            if (k <= 0) e = k ? errno : EIO;
            else i += k;
        }
        sq_vec_drop(out, &sq_t_u8);
        if (!n) return e;
    }
}

static int32_t sqx_proc__attach(SqVec *argv, SqVec *vars, bool change, SqStr cwd,
                                bool filter, SqFn f, int64_t *code, int64_t *sig) {
    int signals[] = {SIGINT, SIGTERM, SIGHUP};
    struct sigaction old[3], sa = {.sa_handler = sq_forward, .sa_flags = SA_RESTART};
    sigemptyset(&sa.sa_mask);
    int pipes[6] = {-1,-1,-1,-1,-1,-1};
    pid_t pid;
    fflush(stdout);
    pthread_mutex_lock(&sq_spawn_lock);
    if (sq_attached) { pthread_mutex_unlock(&sq_spawn_lock); return EBUSY; }
    sq_attached = true;
    sq_pending = 0;
    sq_foreground = false;
    for (int i = 0; i < 3; i++) if (tcgetpgrp(i) == getpgrp()) sq_foreground = true;
    int count = 0, e = 0;
    for (; count < 3; count++) {
        if (sigaction(signals[count], &sa, &old[count])) { e = errno; break; }
    }
    pthread_mutex_unlock(&sq_spawn_lock);
    if (!e) e = sq_proc_start(argv, vars, change, cwd, &pid, pipes, true, filter);
    if (!e) {
        sq_child = pid;
        unsigned pending = atomic_exchange(&sq_pending, 0);
        for (int i = 0; i < 3; i++) if (pending & (1u << signals[i])) kill(pid, signals[i]);
        if (filter) {
            close(pipes[5]);
            e = sq_filter_error(pipes[4], f);
            close(pipes[4]);
        }
        int status;
        pid_t r;
        // Wait without collecting it first: until it is collected its number
        // belongs to nobody else, so no signal can reach a stranger.
        siginfo_t info;
        sq_settle(); // Also what the filter printed last.
        while (waitid(P_PID, pid, &info, WEXITED | WNOWAIT) && errno == EINTR) {}
        sq_child = 0;
        do { r = waitpid(pid, &status, 0); } while (r < 0 && errno == EINTR);
        if (r < 0) e = errno;
        else {
            *sig = WIFSIGNALED(status) ? WTERMSIG(status) : 0;
            *code = *sig ? 128 + *sig : WEXITSTATUS(status);
        }
    }
    pthread_mutex_lock(&sq_spawn_lock);
    while (count) { count--; sigaction(signals[count], &old[count], NULL); }
    sq_attached = false;
    pthread_mutex_unlock(&sq_spawn_lock);
    return e;
}
