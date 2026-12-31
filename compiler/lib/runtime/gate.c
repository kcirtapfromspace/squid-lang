#include "squid.h"
// ---- the gate: a second, small process that the program starts before it gives anything up. docs/confinement.md
//
// It does for the program what the kernel no longer lets the program do itself, as far as the limits name it. It hands over
// what it made, and never more than that; what it is asked comes from code that nobody trusts.
#define SQ_GATE 1
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/wait.h>
#ifdef __APPLE__
#include <mach/mach.h>
extern char *sandbox_extension_issue_file_to_process(const char *kind, const char *path, uint32_t flags, audit_token_t to);
#endif

/// The program's end of the socket between the two.
static int sq_gate = -1;

/// Half of the limits hold and the rest cannot: nobody asked for that program.
SQ_UNUSED static _Noreturn void sq_gate_stop(const char *why) {
    fprintf(stderr, "error: the program stops, because it is held to a part of its limits only: %s\n", why);
    _exit(1);
}

/// A message is its length and then its bytes.
static bool sq_gate_all(int fd, void *p, size_t n, bool put) {
    for (char *at = p; n;) {
        const ssize_t k = put ? write(fd, at, n) : read(fd, at, n);
        if (k < 0 && errno == EINTR) continue;
        if (k <= 0) return false;
        at += k;
        n -= (size_t)k;
    }
    return true;
}
SQ_UNUSED static bool sq_gate_put(int fd, const char *text, size_t n) {
    uint32_t len = (uint32_t)n;
    return sq_gate_all(fd, &len, sizeof len, true) && sq_gate_all(fd, (void *)(uintptr_t)text, n, true);
}
/// With a zero after it, which is not counted.
SQ_UNUSED static char *sq_gate_get(int fd, size_t most, size_t *n) {
    uint32_t len;
    if (!sq_gate_all(fd, &len, sizeof len, false) || !len || len > most) return NULL;
    char *p = sq_alloc((size_t)len + 1);
    p[len] = 0;
    if (sq_gate_all(fd, p, len, false)) { *n = len; return p; }
    free(p);
    return NULL;
}

#ifdef __APPLE__
/// Extensions for these paths, which only the program can use.
static void sq_gate_files(int fd, const char *text, size_t n, audit_token_t program) {
    char *out = NULL;
    size_t len = 1;
    out = sq_alloc(1);
    *out = '=';
    for (const char *at = text; at < text + n; at += strlen(at) + 1) {
        char *real = realpath(at + 1, NULL);
        char *token = real ? sandbox_extension_issue_file_to_process(*at == 'r' ? "squid-read" : "squid-write", real, 0, program) : NULL;
        free(real);
        if (!token) {
            char wrong[1200];
            const int k = snprintf(wrong, sizeof wrong, "!%s: %.1000s: %s", *at == 'r' ? "read" : "write", at + 1, strerror(errno));
            sq_gate_put(fd, wrong, (size_t)k);
            free(out);
            return;
        }
        const size_t k = strlen(token) + 1;
        out = sq_realloc(out, len + k);
        memcpy(out + len, token, k);
        len += k;
        free(token);
    }
    sq_gate_put(fd, out, len);
    free(out);
}
#endif

/// Ends when the last end of the program's side is closed.
static void sq_gate_serve(int fd
#ifdef __APPLE__
                          , audit_token_t program
#endif
) {
    size_t n;
    for (char *text; (text = sq_gate_get(fd, 1 << 16, &n)); free(text)) {
#ifdef __APPLE__
        // Once: a second one would undo what the first gave up.
        static bool files;
        if (*text == 'F' && !files) { files = true; sq_gate_files(fd, text + 1, n - 1, program); continue; }
#endif
        static const char no[] = "!it was asked before, by other code in the program";
        sq_gate_put(fd, no, sizeof no - 1);
    }
}

/// Twice `fork`, so that the program has no child that it does not know.
SQ_UNUSED static bool sq_gate_start(void) {
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair)) return false;
    // Not where the program or somebody that it starts would look for its input.
    sq_gate = fcntl(pair[0], F_DUPFD_CLOEXEC, 100);
#ifdef __APPLE__
    audit_token_t program;
    mach_msg_type_number_t words = TASK_AUDIT_TOKEN_COUNT;
    if (task_info(mach_task_self(), TASK_AUDIT_TOKEN, (task_info_t)&program, &words)) return false;
#endif
    const pid_t child = sq_gate < 0 ? -1 : fork();
    if (!child) {
        if (fork()) _exit(0);
        setsid();
        // Nobody waits for an end of a pipe that the gate still holds.
        const int nothing = open("/dev/null", O_RDWR), channel = dup2(pair[1], 3 + (pair[1] == 3));
        for (int i = 0; i < 3; i++) dup2(nothing, i);
        for (int i = 3, end = (int)sysconf(_SC_OPEN_MAX); i < end && i < 65536; i++) if (i != channel) close(i);
        if (chdir("/")) _exit(1);
#ifdef __APPLE__
        sq_gate_serve(channel, program);
#else
        sq_gate_serve(channel);
#endif
        _exit(0);
    }
    close(pair[0]);
    close(pair[1]);
    int status = 1;
    while (child > 0 && waitpid(child, &status, 0) < 0 && errno == EINTR) {}
    return child > 0 && !status;
}
