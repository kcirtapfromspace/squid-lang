#include "squid.h"
// ---- confinement: the kernel holds the program to what `main` says. Why and how: docs/confinement.md
//
// The compiler writes `sq_may`. What is missing there is given up before the first line of the program runs, for good, by every
// thread, and for C code as well. No header of Linux is used: some systems with a C compiler do not have them.
#include <arpa/inet.h>
#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#ifdef __linux__
#include <sys/prctl.h>
#include <sys/syscall.h>
#endif

/// What the limits name, a line each: `r` a path to read, `w` to write, `l` a port to listen on, `c` a host and port to connect to.
#ifdef SQ_RUNNER
static uint32_t sq_may;
static const char *sq_limits = "";
#else
extern const uint32_t sq_may;
extern const char sq_limits[];
#endif
/// The next line, without its letter. Gives the letter, 0 at the end.
static char sq_limit_next(const char **at, char *out) {
    const char *p = *at, *end = p + strcspn(p, "\n");
    if (!*p) return 0;
    if (end == p) { *out = 0; *at = p + 1; return '\n'; }
    const size_t n = (size_t)(end - p) < SQ_LIMITS_ROOM ? (size_t)(end - p) : SQ_LIMITS_ROOM;
    memcpy(out, p + 1, n - 1);
    out[n - 1] = 0;
    *at = *end ? end + 1 : end;
    return *p;
}
static bool sq_limit_has(const char *limits, char kind, const char *what) {
    char x[SQ_LIMITS_ROOM], k;
    while ((k = sq_limit_next(&limits, x))) if (k == kind && !strcmp(x, what)) return true;
    return false;
}

/// How far it went: 0 nothing, 1 the calls, 2 the folders too.
static int sq_confined;
static const char *sq_confine_why = "this system has no way to do it";
/// Where a reason has a name in it.
static char sq_confine_said[SQ_LIMITS_ROOM + 100];
static const char *sq_limit_wrong(char kind, const char *what, const char *why) {
    snprintf(sq_confine_said, sizeof sq_confine_said, "%s: %s: %s", kind == 'r' ? "read" : kind == 'w' ? "write" : kind == 'l' ? "listen" : "connect", what, why);
    return sq_confine_said;
}

static const char *sq_confine_env(char **env, const char *name) {
    size_t n = strlen(name);
    for (; env && *env; env++) if (!strncmp(*env, name, n) && (*env)[n] == '=') return *env + n + 1;
    return NULL;
}
_Atomic int sq_net_turn;
/// With `!net`, what these name can be read: it is how people tell every program about their own authority.
static const char *const sq_certificates[] = {"SSL_CERT_FILE", "SSL_CERT_DIR", "CURL_CA_BUNDLE"};

/// The right to the graphics card, where it takes one. On Linux a card is a file, so that nothing depends on this there.
#ifdef __APPLE__
enum { SQ_CARD = SQ_MAY_GRAPHICS };
#else
enum { SQ_CARD = 0 };
#endif
static bool sq_has_limits(void) { return sq_may & (SQ_LIMIT_FILES | SQ_LIMIT_NET | SQ_NARROW_FILES | SQ_NARROW_NET | SQ_CARD); }

/// What the program is held to at its start. Whoever may start other programs is held to the limits alone, and so are those.
static uint32_t sq_held(void) {
    return sq_may & SQ_MAY_PROGRAMS ? sq_may | SQ_MAY_FILES | SQ_MAY_NET | SQ_MAY_LOCAL | SQ_MAY_SIGNAL : sq_may;
}
static bool sq_limits_files(uint32_t may) { return (may & (SQ_MAY_FILES | SQ_LIMIT_FILES)) == (SQ_MAY_FILES | SQ_LIMIT_FILES); }
static bool sq_limits_net(uint32_t may) { return (may & (SQ_MAY_NET | SQ_LIMIT_NET)) == (SQ_MAY_NET | SQ_LIMIT_NET); }
/// Its connections come from the gate.
static bool sq_through_gate(uint32_t may) { return may & SQ_MAY_NET && may & (SQ_LIMIT_NET | SQ_NARROW_NET); }

#if defined(SQ_UNCONFINED)
static void sq_confine_now(uint32_t may SQ_UNUSED, char **env SQ_UNUSED) { sq_confine_why = "it was built without"; }
#elif defined(__linux__) && (defined(__aarch64__) || (defined(__x86_64__) && defined(__LP64__)))

typedef struct { uint16_t code; uint8_t yes, no; uint32_t k; } SqFilterOp;
typedef struct { unsigned short len; const SqFilterOp *ops; } SqFilter;
enum { SQ_LOAD = 0x20, SQ_EQ = 0x15, SQ_OVER = 0x25, SQ_ANY = 0x45, SQ_AND = 0x54, SQ_ANSWER = 0x06, SQ_ALLOW = 0x7fff0000, SQ_KILL = (int)0x80000000 };
#define SQ_REFUSE(e) (0x00050000u | (e))
/// Calls up to this number were looked at when this was written. A newer one does not exist for the program, so libc takes the old way.
#define SQ_LAST_CALL 469
#ifdef __aarch64__
enum { SQ_ARCH = (int)0xc00000b7, SQ_USERFAULTFD = 282, SQ_RENAMEAT2 = 276, SQ_KEXEC_FILE = 294 };
#else
enum { SQ_ARCH = (int)0xc000003e, SQ_USERFAULTFD = 323, SQ_RENAMEAT2 = 316, SQ_KEXEC_FILE = 320 };
#endif

static SqFilterOp sq_filter[400];
static unsigned short sq_filter_n;
static void sq_op(uint16_t code, uint32_t k, uint8_t yes, uint8_t no) {
    if (sq_filter_n < 400) sq_filter[sq_filter_n++] = (SqFilterOp){code, yes, no, k};
}
static void sq_refuse(int nr, int e) {
    sq_op(SQ_EQ, (uint32_t)nr, 0, 1);
    sq_op(SQ_ANSWER, SQ_REFUSE((uint32_t)e), 0, 0);
}
static void sq_refuse_all(const int *nrs, size_t n) { for (size_t i = 0; i < n; i++) sq_refuse(nrs[i], EPERM); }
#define SQ_REFUSE_ALL(...) sq_refuse_all((const int[]){__VA_ARGS__}, sizeof (const int[]){__VA_ARGS__} / sizeof(int))
/// Refuses the call `nr` if one of `bits` is set in the low half of an argument.
static void sq_refuse_bits(int nr, int arg, uint32_t bits, int e) {
    sq_op(SQ_EQ, (uint32_t)nr, 0, 4);
    sq_op(SQ_LOAD, 16 + 8 * (uint32_t)arg, 0, 0);
    sq_op(SQ_ANY, bits, 0, 1);
    sq_op(SQ_ANSWER, SQ_REFUSE((uint32_t)e), 0, 0);
    sq_op(SQ_LOAD, 0, 0, 0);
}

/// Refuses the call `nr` for a kind of `ioctl`.
static void sq_refuse_ioctls(const uint32_t *kinds, int n) {
    sq_op(SQ_EQ, SYS_ioctl, 0, (uint8_t)(n + 4));
    sq_op(SQ_LOAD, 16 + 8, 0, 0);
    sq_op(SQ_AND, 0xff00, 0, 0);
    for (int i = 0; i < n; i++) sq_op(SQ_EQ, kinds[i], (uint8_t)(n - 1 - i), i == n - 1);
    sq_op(SQ_ANSWER, SQ_REFUSE(EPERM), 0, 0);
    sq_op(SQ_LOAD, 0, 0, 0);
}
static bool sq_filter_set(void) {
    sq_op(SQ_ANSWER, SQ_ALLOW, 0, 0);
    const SqFilter f = {sq_filter_n, sq_filter};
    // For all threads; and without the brake that old kernels put on programs with a filter.
    return sq_filter_n < 400 && (!syscall(SYS_seccomp, 1, 1 | 4, &f) || !syscall(SYS_seccomp, 1, 1, &f));
}
static void sq_filter_start(void) {
    sq_filter_n = 0;
    sq_op(SQ_LOAD, 4, 0, 0);
    sq_op(SQ_EQ, (uint32_t)SQ_ARCH, 1, 0);
    sq_op(SQ_ANSWER, (uint32_t)SQ_KILL, 0, 0);
    sq_op(SQ_LOAD, 0, 0, 0);
}
/// What Landlock cannot see: modes, owners, times and attributes of any file. The library lives without.
static void sq_refuse_changes(void) {
    SQ_REFUSE_ALL(SYS_fchmodat, 452, SYS_fchmod, SYS_fchownat, SYS_fchown, SYS_utimensat, SYS_setxattr, SYS_lsetxattr, SYS_fsetxattr,
        SYS_removexattr, SYS_lremovexattr, SYS_fremovexattr, 463, 466, 469);
#ifdef __x86_64__
    SQ_REFUSE_ALL(SYS_chmod, SYS_chown, SYS_lchown, SYS_utime, SYS_utimes, SYS_futimesat);
#endif
    // Marks on files, snapshots and the like, which need no more than a file open for reading.
    sq_refuse_ioctls((const uint32_t[]){'f' << 8, 'X' << 8, 0x9400}, 3);
}
/// Before its third version Landlock lets everybody cut a file off. Opening it to write is another matter.
static void sq_refuse_cutting(void) {
    sq_refuse(SYS_truncate, EPERM);
    sq_refuse(437 /* openat2 */, ENOSYS);
#ifdef SYS_open
    const struct { int nr; uint32_t flags; } opens[] = {{SYS_openat, 16 + 8 * 2}, {SYS_open, 16 + 8}};
#else
    const struct { int nr; uint32_t flags; } opens[] = {{SYS_openat, 16 + 8 * 2}};
#endif
    for (size_t i = 0; i < sizeof opens / sizeof *opens; i++) {
        sq_op(SQ_EQ, (uint32_t)opens[i].nr, 0, 6);
        sq_op(SQ_LOAD, opens[i].flags, 0, 0);
        sq_op(SQ_AND, O_TRUNC | 3, 0, 0);
        sq_op(SQ_EQ, O_TRUNC, 1, 0);
        sq_op(SQ_EQ, O_TRUNC | 3 /* neither to read nor to write */, 0, 1);
        sq_op(SQ_ANSWER, SQ_REFUSE(EPERM), 0, 0);
        sq_op(SQ_LOAD, 0, 0, 0);
    }
}

typedef struct { uint64_t fs, net, scoped; } SqRuleset;
typedef struct __attribute__((packed)) { uint64_t allowed; int32_t fd; } SqBeneath;
enum { SQ_FS_EXECUTE = 1, SQ_FS_WRITE = 2, SQ_FS_READ = 4, SQ_FS_LIST = 8, SQ_FS_REFER = 1 << 13, SQ_FS_CUT = 1 << 14, SQ_FS_IOCTL = 1 << 15, SQ_FS_SOCKET = 1 << 16,
    // To delete and to make anything but a device.
    SQ_FS_CHANGE = SQ_FS_WRITE | SQ_FS_CUT | SQ_FS_REFER | SQ_FS_IOCTL | SQ_FS_SOCKET | 0x10 | 0x20 | 0x80 | 0x100 | 0x200 | 0x400 | 0x1000,
    SQ_FS_OF_FILES = SQ_FS_EXECUTE | SQ_FS_WRITE | SQ_FS_READ | SQ_FS_CUT | SQ_FS_IOCTL | SQ_FS_SOCKET };

static int sq_beneath(int rules, const char *path, uint64_t allowed) {
    if (!path || !*path) return ENOENT;
    int fd = open(path, O_PATH | O_CLOEXEC);
    if (fd < 0) return errno;
    struct stat st;
    if (!fstat(fd, &st) && !S_ISDIR(st.st_mode)) allowed &= SQ_FS_OF_FILES;
    const SqBeneath b = {allowed, fd};
    const int e = allowed && syscall(445, rules, 1, &b, 0) ? errno : 0;
    close(fd);
    return e;
}
/// What a program without `!fs` may still read: its own file, libraries, certificates, how names are looked up, and what the
/// kernel says about the machine.
static const char *const sq_readable[] = {
    "/usr", "/lib", "/lib64", "/lib32", "/nix/store", "/gnu/store", "/etc/ssl", "/etc/pki", "/etc/ca-certificates", "/etc/crypto-policies",
    "/etc/hosts", "/etc/resolv.conf", "/etc/nsswitch.conf", "/etc/host.conf", "/etc/gai.conf", "/etc/services", "/etc/protocols",
    "/etc/localtime", "/etc/ld.so.cache", "/run/systemd/resolve", "/run/NetworkManager", "/run/resolvconf",
    "/proc/self", "/proc/meminfo", "/proc/cpuinfo", "/proc/stat", "/proc/filesystems", "/proc/sys/vm", "/proc/sys/kernel", "/proc/sys/net",
    "/sys/devices/system/cpu", "/sys/fs/cgroup", "/dev/urandom", "/dev/random",
};

/// Sockets with a path or a name of this machine's own. A limited network has none: some service behind one may connect to anybody.
static bool sq_local(uint32_t may) { return may & SQ_MAY_LOCAL && !sq_through_gate(may); }
static long sq_landlock(void) { return syscall(444, NULL, 0, 1); }
/// Whether there is one thread. The kernel counts them among the links of this folder. `unsure`: the answer without `/proc`.
static bool sq_alone(bool unsure) {
    struct stat st;
    return stat("/proc/self/task", &st) ? unsure : st.st_nlink <= 3;
}
/// The rules for files and what else Landlock knows, for this thread and those it starts, or with `later` for all. NULL when they hold.
static const char *sq_confine_folders(uint32_t may, const char *limits, char **env, bool later) {
    const long abi = sq_landlock();
    const bool limited = sq_limits_files(may), files = may & SQ_MAY_FILES && !limited, programs = may & SQ_MAY_PROGRAMS;
    if (abi < 1) return "the kernel has no Landlock, so the program can read files";
    // The first version always refuses to move a file from one folder to another.
    if (files && abi < 2) return "the kernel's Landlock is too old";
    // With musl a library may have started one before `main`.
    const bool alone = sq_alone(!limited);
    if (!alone && abi < 8) return "this kernel can hold only the thread that asks, and there are others already";
    const uint64_t known = 0x1fff | (abi >= 2 ? SQ_FS_REFER : 0) | (abi >= 3 ? SQ_FS_CUT : 0) | (abi >= 5 ? SQ_FS_IOCTL : 0) | (abi >= 9 && limited ? SQ_FS_SOCKET : 0);
    SqRuleset r = {0};
    r.fs = files ? SQ_FS_EXECUTE | SQ_FS_REFER : known;
    if (abi >= 4 && (!(may & SQ_MAY_NET) || sq_limits_net(may))) r.net = 3;
    // Sockets without a name in the file system, and signals to others.
    if (abi >= 6) r.scoped = (sq_local(may) && !limited ? 0 : 1) | (may & SQ_MAY_SIGNAL || later ? 0 : 2);
    const int rules = (int)syscall(444, &r, abi >= 6 ? 24 : abi >= 4 ? 16 : 8, 0);
    if (rules < 0) return "the kernel refused";
    const char *wrong = NULL;
    if (files) sq_beneath(rules, "/", SQ_FS_REFER | (programs ? SQ_FS_EXECUTE : 0));
    else {
        for (size_t i = 0; i < sizeof sq_readable / sizeof *sq_readable; i++) sq_beneath(rules, sq_readable[i], SQ_FS_READ | SQ_FS_LIST);
        sq_beneath(rules, "/proc/self/exe", SQ_FS_READ);
        static const char *const both[] = {"/dev/null", "/dev/zero", "/dev/full", "/dev/tty"};
        for (int i = 0; i < 4; i++) sq_beneath(rules, both[i], (SQ_FS_READ | SQ_FS_WRITE | SQ_FS_IOCTL) & known);
        for (int i = 0; i < 3; i++) if (may & SQ_MAY_NET) sq_beneath(rules, sq_confine_env(env, sq_certificates[i]), SQ_FS_READ | SQ_FS_LIST);
        // To start a program is to read it: one that lies elsewhere has to be named.
        if (programs) {
            sq_beneath(rules, "/", SQ_FS_EXECUTE);
            sq_beneath(rules, "/bin", SQ_FS_READ | SQ_FS_LIST);
            sq_beneath(rules, "/sbin", SQ_FS_READ | SQ_FS_LIST);
        }
        char path[SQ_LIMITS_ROOM], kind;
        while (limited && !wrong && (kind = sq_limit_next(&limits, path))) {
            if (kind != 'r' && kind != 'w') continue;
            const int e = sq_beneath(rules, path, (kind == 'r' ? SQ_FS_READ | SQ_FS_LIST | SQ_FS_IOCTL : SQ_FS_CHANGE) & known);
            if (e) wrong = sq_limit_wrong(kind, path, strerror(e));
        }
    }
    if (!wrong && syscall(446, rules, alone ? 0 : 8)) wrong = "the kernel refused";
    close(rules);
    return wrong;
}

/// A socket gets nowhere, neither a new one nor one that the gate made: a connected one could be led elsewhere.
static void sq_refuse_wires(void) {
    SQ_REFUSE_ALL(SYS_connect, SYS_bind, SYS_listen);
    const struct { int nr, flags; } sends[] = {{SYS_sendto, 3}, {SYS_sendmsg, 2}, {SYS_sendmmsg, 3}};
    for (int i = 0; i < 3; i++) sq_refuse_bits(sends[i].nr, sends[i].flags, 0x20000000 /* MSG_FASTOPEN connects */, EPERM);
}

static void sq_confine_now(uint32_t may, char **env) {
    const bool limited = sq_limits_files(may);
    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0)) { sq_confine_why = "the kernel refused"; return; }
    const char *folders = sq_confine_folders(may, sq_limits, env, false);
    sq_filter_start();
    sq_op(SQ_OVER, SQ_LAST_CALL, 0, 1);
    sq_op(SQ_ANSWER, SQ_REFUSE(ENOSYS), 0, 0);
#ifdef SQ_RUNNER
    // The loader has finished all executable mappings. Another program needs its own.
    if (!(may & SQ_MAY_PROGRAMS)) {
        sq_refuse_bits(SYS_mmap, 2, PROT_EXEC, EPERM);
        sq_refuse_bits(SYS_mprotect, 2, PROT_EXEC, EPERM);
#ifdef SYS_pkey_mprotect
        sq_refuse_bits(SYS_pkey_mprotect, 2, PROT_EXEC, EPERM);
#endif
        sq_refuse_bits(SYS_shmat, 2, 0100000 /* SHM_EXEC */, EPERM);
    }
#endif
    if (!(may & SQ_MAY_PROGRAMS)) {
        SQ_REFUSE_ALL(SYS_execve, SYS_execveat);
        // A copy of the program would keep what the program gives up later. A thread is none.
        sq_op(SQ_EQ, SYS_clone, 0, 4);
        sq_op(SQ_LOAD, 16, 0, 0);
        sq_op(SQ_ANY, 0x10000 /* CLONE_THREAD */, 1, 0);
        sq_op(SQ_ANSWER, SQ_REFUSE(EPERM), 0, 0);
        sq_op(SQ_LOAD, 0, 0, 0);
#ifdef SYS_fork
        SQ_REFUSE_ALL(SYS_fork, SYS_vfork);
#endif
    }
    // Another process, a second way to do any call (io_uring), and what only an administrator needs.
    SQ_REFUSE_ALL(SYS_ptrace, SYS_process_vm_readv, SYS_process_vm_writev, SYS_kcmp, 438 /* pidfd_getfd */,
        425, 426, 427 /* io_uring */, SYS_bpf, SYS_perf_event_open, SQ_USERFAULTFD,
        SYS_mount, SYS_umount2, SYS_pivot_root, SYS_chroot, SYS_setns, SYS_unshare, SYS_open_by_handle_at,
        428, 429, 430, 431, 432, 433, 442, 467 /* the new calls for mounting */,
        SYS_kexec_load, SQ_KEXEC_FILE, SYS_init_module, SYS_finit_module, SYS_delete_module, SYS_swapon, SYS_swapoff, SYS_reboot, SYS_acct,
        SYS_add_key, SYS_request_key, SYS_keyctl);
    // `clone3` hides its flags in memory. libc then uses `clone`, which shows them; new namespaces are refused there.
    sq_refuse(435, ENOSYS);
    sq_refuse_bits(SYS_clone, 0, 0x7e020080, EPERM);
    // Typing into the terminal is starting a program in the shell behind it.
    sq_op(SQ_EQ, SYS_ioctl, 0, 5);
    sq_op(SQ_LOAD, 16 + 8, 0, 0);
    sq_op(SQ_EQ, 0x5412 /* TIOCSTI */, 1, 0);
    sq_op(SQ_EQ, 0x541c /* TIOCLINUX */, 0, 1);
    sq_op(SQ_ANSWER, SQ_REFUSE(EPERM), 0, 0);
    sq_op(SQ_LOAD, 0, 0, 0);
    // Before Landlock knows about sockets with a path, those outside of the folders would stay open.
    const bool local = sq_local(may) && !((limited || may & SQ_NARROW_FILES) && sq_landlock() < 9);
    // One end of such a pair can write to any socket with a path.
    if (!local) sq_refuse_bits(SYS_socketpair, 1, 2 /* SOCK_DGRAM */, EPERM);
    if (!(may & SQ_MAY_NET)) sq_refuse(SYS_socket, EPERM);
    else if (sq_through_gate(may)) {
        if (sq_limits_net(may)) sq_refuse_wires();
        // TCP alone: a socket of another kind could send to anybody later.
        sq_op(SQ_EQ, SYS_socket, 0, 11);
        sq_op(SQ_LOAD, 16, 0, 0);
        sq_op(SQ_EQ, 2, 1, 0);
        sq_op(SQ_EQ, 10, 0, 6);
        sq_op(SQ_LOAD, 16 + 8, 0, 0);
        sq_op(SQ_AND, 0xf, 0, 0);
        sq_op(SQ_EQ, 1 /* SOCK_STREAM */, 0, 3);
        sq_op(SQ_LOAD, 16 + 8 * 2, 0, 0);
        sq_op(SQ_EQ, 0, 2, 0);
        sq_op(SQ_EQ, 6 /* IPPROTO_TCP */, 1, 0);
        sq_op(SQ_ANSWER, SQ_REFUSE(EAFNOSUPPORT), 0, 0);
        sq_op(SQ_LOAD, 0, 0, 0);
    } else {
        // The internet, and how libc asks for the addresses of this machine. A local socket may lead to a service that starts programs.
        sq_op(SQ_EQ, SYS_socket, 0, 7);
        sq_op(SQ_LOAD, 16, 0, 0);
        sq_op(SQ_EQ, 2, 4, 0);
        sq_op(SQ_EQ, 10, 3, 0);
        sq_op(SQ_EQ, 16, 2, 0);
        sq_op(SQ_EQ, local ? 1 : 2, 1, 0);
        sq_op(SQ_ANSWER, SQ_REFUSE(EAFNOSUPPORT), 0, 0);
        sq_op(SQ_LOAD, 0, 0, 0);
    }
    if (!(may & SQ_MAY_FILES)) {
        SQ_REFUSE_ALL(SYS_mkdirat, SYS_unlinkat, SYS_symlinkat, SYS_linkat, SQ_RENAMEAT2, SYS_mknodat, SYS_truncate);
#ifdef SYS_renameat
        sq_refuse(SYS_renameat, EPERM);
#endif
#ifdef __x86_64__
        SQ_REFUSE_ALL(SYS_mkdir, SYS_rmdir, SYS_unlink, SYS_symlink, SYS_link, SYS_rename, SYS_mknod, SYS_creat, SYS_uselib);
#endif
        if (folders) {
            // The second best: nothing is opened for writing. It can still read.
            const uint32_t write = O_WRONLY | O_RDWR | O_CREAT | O_TRUNC;
            sq_refuse(437 /* openat2 */, ENOSYS);
            sq_refuse_bits(SYS_openat, 2, write, EACCES);
#ifdef SYS_open
            sq_refuse_bits(SYS_open, 1, write, EACCES);
#endif
        }
    }
    if (!(may & SQ_MAY_FILES) || (limited && !sq_limit_has(sq_limits, 'w', "/"))) {
        sq_refuse_changes();
        if (limited && sq_landlock() < 3) sq_refuse_cutting();
    }
    if (!sq_filter_set()) { sq_confine_why = "the kernel refused"; return; }
    sq_confined = folders ? 1 : 2;
    if (folders) sq_confine_why = folders;
}

#ifdef SQ_GATE
/// NULL when it holds. Until something was given up, it says why not; after that there is no way back, and the program stops.
static const char *sq_narrow_files_now(const char *limits) {
    extern char **environ;
    const char *wrong = sq_confine_folders(sq_held() | SQ_LIMIT_FILES, limits, environ, true);
    if (wrong || sq_limit_has(limits, 'w', "/")) return wrong;
    sq_filter_start();
    sq_refuse_changes();
    if (sq_landlock() < 3) sq_refuse_cutting();
    if (!sq_filter_set()) sq_gate_stop("the kernel refused");
    return NULL;
}
static bool sq_narrow_net_now(void) {
    sq_filter_start();
    sq_refuse_wires();
    return sq_filter_set();
}
#endif

#ifndef SQ_RUNNER
// Before `main`, and before the start code of any library that is linked. musl does not do that; there `main` begins with it.
static void sq_confine_early_on(char **env);
static void sq_confine_first(int argc SQ_UNUSED, char **argv SQ_UNUSED, char **env) { sq_confine_early_on(env); }
__attribute__((used, section(".preinit_array"))) static void (*const sq_confine_early)(int, char **, char **) = sq_confine_first;
#endif

#elif defined(__APPLE__)
extern int sandbox_init_with_parameters(const char *profile, uint64_t flags, const char *const *parameters, char **error);
extern int sandbox_check(pid_t pid, const char *operation, int type, ...);
extern char *sandbox_extension_issue_generic(const char *kind, uint32_t flags);
extern int64_t sandbox_extension_consume(const char *token);
extern int sandbox_extension_release(int64_t handle);

/// A profile, and the paths in it, which go beside it so that no character in them means anything.
typedef struct { char *text; size_t n, room; const char *named[2 * SQ_LIMITS_ROOM]; int count; } SqProfile;
static void sq_rule(SqProfile *p, const char *format, ...) {
    for (;;) {
        va_list args;
        va_start(args, format);
        const int n = vsnprintf(p->text + p->n, p->room - p->n, format, args);
        va_end(args);
        if (n >= 0 && p->n + (size_t)n < p->room) { p->n += (size_t)n; return; }
        p->text = sq_realloc(p->text, p->room = 2 * p->room + 4096);
    }
}
/// `(subpath (param "P7"))` for a path that is there, or `literal`.
static const char *sq_rule_path(SqProfile *p, const char *kind, const char *path) {
    char *real = realpath(path, NULL), *name = sq_alloc(16);
    if (!real) return strerror(errno);
    snprintf(name, 16, "P%d", p->count / 2);
    p->named[p->count++] = name;
    p->named[p->count++] = real;
    sq_rule(p, "(%s (param \"%s\"))", kind, name);
    return NULL;
}
#ifdef SQ_GATE
/// What `std/limits` gives up when it is called: extensions that nobody can make again.
static int64_t sq_wide_files, sq_wide_net;
static int64_t sq_wide(const char *kind) {
    char *token = sandbox_extension_issue_generic(kind, 0);
    if (!token) return -1;
    return (int64_t)(uintptr_t)token;
}
static int64_t sq_wide_take(int64_t issued) {
    char *token = (char *)(uintptr_t)issued;
    const int64_t handle = sandbox_extension_consume(token);
    // Whoever finds the text could use it again.
    memset_s(token, strlen(token), 0, strlen(token));
    free(token);
    return handle;
}

/// The gate makes the narrow extensions, once. Whoever asked before has spoiled it, and that is seen here.
static const char *sq_narrow_files_now(const char *limits) {
    char text[1 << 16], here[PATH_MAX], path[SQ_LIMITS_ROOM], kind;
    size_t n = 0;
    if (!getcwd(here, sizeof here)) return "it cannot be found out in which folder the program is now";
    int count = 0;
    while ((kind = sq_limit_next(&limits, path))) {
        // The gate finds out what it is in truth: under the limits in squid.toml, the program may not be able to.
        n += (size_t)snprintf(text + n, sizeof text - n, "%c%s/%s", kind, *path == '/' ? "" : here, path) + 1;
        if (n >= sizeof text) return "the paths are too long";
        count++;
    }
    size_t len = 0;
    char *tokens = sq_gate_put(sq_gate_files, text, n) ? sq_gate_get(sq_gate_files, 1 << 20, &len) : NULL, *at = tokens;
    if (!tokens) return "it was asked before, by other code in the program";
    if (*tokens != '=') { snprintf(sq_confine_said, sizeof sq_confine_said, "%s", tokens + 1); free(tokens); return sq_confine_said; }
    for (at++; count; count--, at += strlen(at) + 1) if (at >= tokens + len || sandbox_extension_consume(at) <= 0) { free(tokens); return "the system refused"; }
    free(tokens);
    if (sandbox_extension_release(sq_wide_files)) sq_gate_stop("the system does not take the right to all files back");
    return NULL;
}
static bool sq_narrow_net_now(void) { return sq_limits_net(sq_held()) || !sandbox_extension_release(sq_wide_net); }
#endif

/// `what` (`file-read-data`, `file-write*`) for the paths of one kind. Without a limit in squid.toml that is all of them until the program gives them up.
static const char *sq_rule_files(SqProfile *p, uint32_t may, const char *limits, char kind, const char *what, const char *more) {
    const bool limited = sq_limits_files(may), narrows = may & SQ_NARROW_FILES;
    const char *wrong = NULL;
    if (!(may & SQ_MAY_FILES)) return NULL;
    char path[SQ_LIMITS_ROOM], k;
    int n = 0;
    for (const char *at = limits; limited && (k = sq_limit_next(&at, path));) n += k == kind;
    if (limited && !n) return NULL;
    sq_rule(p, "(allow %s (require-all %s", what, more);
    if (limited) {
        sq_rule(p, "(require-any ");
        while (!wrong && (k = sq_limit_next(&limits, path))) if (k == kind && (wrong = sq_rule_path(p, "subpath", path))) wrong = sq_limit_wrong(kind, path, wrong);
        sq_rule(p, ")");
    }
    if (narrows) sq_rule(p, "(require-any (extension \"squid-files\") (extension \"squid-%s\"))", kind == 'r' ? "read" : "write");
    sq_rule(p, "))");
    return wrong;
}

/// Refused whatever `main` says. The profile begins with "everything", so what is missing here is allowed: to type into the terminal,
/// which is starting a program in the shell behind it (TIOCSTI); to mount, where the kernel opens the connection by itself; to press keys
/// and reach other devices; to open something with another program; to go through the names on a whole disk. Older systems lack some.
#define SQ_NEVER(x) "(if (defined? '" x ") (deny " x "))"
static const char sq_never[] = "(if (defined? 'ioctl-command) (deny file-ioctl (ioctl-command #x80017472)) (deny file-ioctl))"
    SQ_NEVER("file-mount") SQ_NEVER("file-mount-update") SQ_NEVER("file-unmount") SQ_NEVER("fs-snapshot*") SQ_NEVER("file-search")
    SQ_NEVER("iokit-open*") SQ_NEVER("iokit-set-properties") SQ_NEVER("hid-control") SQ_NEVER("lsopen");
#undef SQ_NEVER

static void sq_confine_now(uint32_t may, char **env) {
    const bool limited = sq_limits_files(may), programs = may & SQ_MAY_PROGRAMS;
#if !defined(SQ_CONFINED) && !defined(SQ_RUNNER)
    // It takes about 3.5 ms here, twice as long as starting an empty program. Where all of the code is Squid, the compiler has checked it.
    if (!(may & SQ_HAS_C) && may < SQ_LIMIT_FILES) { sq_confine_why = "all of it is Squid, which the compiler has checked"; return; }
#endif
    static SqProfile p;
    const char *wrong = NULL;
    sq_rule(&p, "(version 1)(allow default)(deny appleevent-send)(deny job-creation)(deny mach-priv*)(deny process-info* (target others))"
        "(deny file-issue-extension*)(deny generic-issue-extension)(deny mach-issue-extension)%s%s%s", sq_never,
        programs ? "" : "(deny process-exec*)(deny process-fork)", may & SQ_MAY_SIGNAL ? "" : "(deny signal)(allow signal (target self))");
    // A service of the system can start a program or open a connection for whoever asks. These do neither.
    sq_rule(&p, "(deny mach-lookup)(allow mach-lookup (global-name \"com.apple.logd\") (global-name \"com.apple.system.logger\")"
        "(global-name \"com.apple.system.notification_center\") (global-name \"com.apple.system.opendirectoryd.libinfo\") (global-name \"com.apple.system.opendirectoryd.membership\")"
        "(global-name \"com.apple.SecurityServer\") (global-name \"com.apple.securityd.xpc\") (global-name \"com.apple.cfprefsd.daemon\") (global-name \"com.apple.cfprefsd.agent\"))");
    // Metal on Apple's own chips (bare metal or virtualised): the card, the memory that its pictures lie in, and the process that compiles shaders. No other device.
    if (may & SQ_MAY_GRAPHICS)
        sq_rule(&p, "(allow iokit-open-user-client (iokit-user-client-class \"AGXDeviceUserClient\") (iokit-user-client-class \"AppleParavirtDeviceUserClient\") (iokit-user-client-class \"IOSurfaceRootUserClient\"))"
            "(allow mach-lookup (xpc-service-name \"com.apple.MTLCompilerService\"))");
    // `trustd` fetches what a certificate names.
    static const char services[] = "(global-name \"com.apple.trustd\") (global-name \"com.apple.trustd.agent\") (global-name \"com.apple.dnssd.service\") (global-name \"com.apple.SystemConfiguration.configd\")"
        "(global-name \"com.apple.SystemConfiguration.DNSConfiguration\") (global-name \"com.apple.networkd\") (global-name \"com.apple.nehelper\")";
    if (!(may & SQ_MAY_NET) || sq_limits_net(may)) {
        sq_rule(&p, "(deny network*)(deny system-socket)");
        // The one host that the sandbox knows by name. libpq, which cannot be given a socket, gets there by itself. It cannot be taken back,
        // so a program that calls `limits.network` does without.
        char x[SQ_LIMITS_ROOM], k;
        for (const char *at = sq_limits; sq_limits_net(may) && !(may & SQ_NARROW_NET) && (k = sq_limit_next(&at, x));)
            if (k == 'c' && !strncasecmp(x, "localhost:", 10)) sq_rule(&p, "(allow network-outbound (remote tcp \"localhost:%d\"))", atoi(x + 10));
    }
    else if (may & SQ_NARROW_NET)
        sq_rule(&p, "(deny network*)(deny system-socket)(allow mach-lookup (require-all (extension \"squid-net\") (require-any %s)))"
            "(allow network-outbound (require-all (extension \"squid-net\") (require-any (remote tcp \"*:*\") (literal \"/private/var/run/mDNSResponder\"))))"
            "(allow network-bind network-inbound (require-all (extension \"squid-net\") (local tcp \"*:*\")))", services);
    else {
        sq_rule(&p, "(allow mach-lookup %s)", services);
        if (!(may & SQ_MAY_LOCAL) || limited || may & SQ_NARROW_FILES) {
            sq_rule(&p, "(deny network-outbound (remote unix-socket))(allow network-outbound (literal \"/private/var/run/mDNSResponder\"))");
            // A socket with a path is a file to write.
            if (may & SQ_MAY_LOCAL) wrong = sq_rule_files(&p, may, sq_limits, 'w', "network-outbound", "(remote unix-socket)");
        }
    }
    if (!(may & SQ_MAY_FILES) || limited || may & SQ_NARROW_FILES) {
        sq_rule(&p, "(deny user-preference-read)(deny user-preference-write)(deny file-mknod)"
            "(deny file-write*)(allow file-write* (literal \"/dev/null\") (literal \"/dev/zero\") (literal \"/dev/tty\") (literal \"/dev/dtracehelper\"))"
            "(deny file-read-data)(allow file-read-data (literal \"/\") (subpath \"/usr\") (subpath \"/System\") (subpath \"/Library\") (subpath \"/opt/homebrew\") (subpath \"/nix/store\")"
            "(subpath \"/private/etc/ssl\") (subpath \"/private/var/db/timezone\") (subpath \"/private/var/db/dyld\") (literal \"/private/etc/hosts\") (literal \"/private/etc/resolv.conf\") (literal \"/private/var/run/resolv.conf\") (literal \"/private/etc/services\") (literal \"/private/etc/localtime\")"
            "(literal \"/dev/null\") (literal \"/dev/zero\") (literal \"/dev/tty\") (literal \"/dev/random\") (literal \"/dev/urandom\"))");
        // What starts other programs may start those in `/bin` too.
        if (programs) sq_rule(&p, "(allow file-read-data (subpath \"/bin\") (subpath \"/sbin\"))");
        for (int i = 0; i < 3 && may & SQ_MAY_NET; i++) {
            const char *named = sq_confine_env(env, sq_certificates[i]);
            if (!named || !*named || access(named, F_OK)) continue;
            sq_rule(&p, "(allow file-read-data ");
            sq_rule_path(&p, "subpath", named);
            sq_rule(&p, ")");
        }
        // `getcwd` opens the working folder, and SQLite needs that. So the names in it can be seen.
        if (may & SQ_MAY_FILES) {
            sq_rule(&p, "(allow file-read-data ");
            sq_rule_path(&p, "literal", ".");
            sq_rule(&p, ")");
        }
        if (!wrong) wrong = sq_rule_files(&p, may, sq_limits, 'r', "file-read-data", "");
        if (!wrong) wrong = sq_rule_files(&p, may, sq_limits, 'w', "file-write*", "");
    }
    if (wrong) { sq_confine_why = wrong; return; }
#ifdef SQ_GATE
    if (may & SQ_NARROW_FILES) sq_wide_files = sq_wide("squid-files");
    if (may & SQ_NARROW_NET) sq_wide_net = sq_wide("squid-net");
    if (sq_wide_files == -1 || sq_wide_net == -1 || (may & SQ_NARROW_FILES && !sq_gate_start(sq_gate_serve_files, &sq_gate_files))) { sq_confine_why = "it cannot start its gate"; return; }
#endif
    char *error = NULL;
    // Asked first, since `sandbox_init` writes to stderr when it fails.
    if (sandbox_check(getpid(), NULL, 0) || sandbox_init_with_parameters(p.text, 0, p.named, &error)) { sq_confine_why = "it already runs inside a sandbox"; return; }
#ifdef SQ_GATE
    if (may & SQ_NARROW_FILES) sq_wide_files = sq_wide_take(sq_wide_files);
    if (may & SQ_NARROW_NET) sq_wide_net = sq_wide_take(sq_wide_net);
#endif
    free(p.text);
    sq_confined = 2;
}
#else
static void sq_confine_now(uint32_t may SQ_UNUSED, char **env SQ_UNUSED) {}
#ifdef SQ_GATE
static const char *sq_narrow_files_now(const char *limits SQ_UNUSED) { return sq_confine_why; }
static bool sq_narrow_net_now(void) { return false; }
#endif
#endif

/// Limits that somebody wrote down are held, or the program does not run.
static void sq_confine_or_stop(char **env) {
    const uint32_t may = sq_held();
#if defined(SQ_GATE) && !defined(SQ_UNCONFINED)
    // First the gate: it needs what the program gives up. Whoever may open nothing at all has none.
    if (sq_through_gate(may)) {
        sq_gate_lists[0] = sq_limits_net(may) ? sq_limits : "c*\nl*\n";
        sq_gate_count = 1;
        const bool some = !sq_limits_net(may) || *sq_limits == 'c' || *sq_limits == 'l' || strstr(sq_limits, "\nc") || strstr(sq_limits, "\nl");
        if (some && !sq_gate_start(sq_gate_serve_net, &sq_gate_net)) sq_confine_why = "it cannot start its gate";
        else sq_confine_now(may, env);
    } else
#endif
        sq_confine_now(may, env);
#ifndef SQ_UNCONFINED
    // What Landlock holds is the files. The rest is held without it.
    if (sq_confined == 2 || !(sq_may & (SQ_LIMIT_FILES | SQ_LIMIT_NET | SQ_CARD)) || (sq_confined && !sq_limits_files(may))) return;
    fprintf(stderr, "error: the program does not start, because it cannot be held to the limits in its squid.toml: %s\n", sq_confine_why);
    _exit(1);
#endif
}
#if defined(__linux__) && !defined(SQ_RUNNER) && !defined(SQ_UNCONFINED)
__attribute__((unused)) static void sq_confine_early_on(char **env) {
    if (!(sq_may & SQ_MAY_PROGRAMS) || sq_has_limits()) sq_confine_or_stop(env);
}
#endif

/// `, read data, write data/out`
static void sq_confine_tell(FILE *to, char first, char second) {
    char x[SQ_LIMITS_ROOM], k;
    const char *at = sq_limits, *between = ": ";
    while ((k = sq_limit_next(&at, x))) if (k == first || k == second) {
        fprintf(to, "%s%s %s", between, k == 'r' ? "read" : k == 'w' ? "write" : k == 'l' ? "listen" : "connect", x);
        between = ", ";
    }
    if (*between == ':') fprintf(to, ": none");
}

/// The first thing in `main`: does what is still to do, and says how it went to those who ask.
// Not inline: if it always stops, `main` would be the same code, and Apple's linker makes one of the two and forgets where the program starts.
__attribute__((noinline)) void sq_confine(void) {
    extern char **environ;
    const bool programs = sq_may & SQ_MAY_PROGRAMS;
    if (!programs || sq_has_limits()) { if (!sq_confined) sq_confine_or_stop(environ); }
#ifdef SQ_CONFINED
    if (sq_confined < 2 || programs) {
        fprintf(stderr, "error: this program was built to run confined only, and it cannot be: %s\n", programs ? "it may start other programs" : sq_confine_why);
        _exit(1);
    }
#endif
    const char *ask = getenv("SQUID_CONFINED");
    if (!ask || !*ask) return;
    if (!sq_confined) { fprintf(stderr, "not confined: %s\n", programs && !sq_has_limits() ? "it may start other programs" : sq_confine_why); return; }
    const uint32_t may = sq_held();
    fprintf(stderr, "confined: %s; %s", programs ? "other programs, held to the same" : "no other programs", may & SQ_MAY_NET ? "network" : "no network");
    if (sq_limits_net(may)) sq_confine_tell(stderr, 'l', 'c');
    fprintf(stderr, "; %s", may & SQ_MAY_FILES ? "files" : sq_confined == 2 ? "no files" : "no files to write, but it can read: the kernel has no Landlock");
    if (sq_limits_files(may)) sq_confine_tell(stderr, 'r', 'w');
    if (may & SQ_CARD) fprintf(stderr, "; the graphics card");
    fprintf(stderr, "\n");
}

/// `std/limits`: from here on only these files, for every thread. NULL when it holds.
const char *sq_narrow_files(const char *limits) {
    char path[SQ_LIMITS_ROOM], kind;
    for (const char *at = limits; (kind = sq_limit_next(&at, path));) if (access(path, F_OK)) return sq_limit_wrong(kind, path, strerror(errno));
#if defined(SQ_GATE) && !defined(SQ_UNCONFINED)
    // Tests are held to nothing.
    static bool done;
    if (!(sq_may & SQ_NARROW_FILES)) return NULL;
    if (sq_confined < 2) return sq_confine_why;
    if (done) return "it was called before, and holds";
    const char *why = sq_narrow_files_now(limits);
    done = !why;
    return why;
#else
    return NULL;
#endif
}

/// `127.0.0.1`, and not `127.000.000.001`, which some read in another way.
static bool sq_limit_four(const char *x) {
    unsigned char number[4];
    char again[16];
    return inet_pton(AF_INET, x, number) == 1 && inet_ntop(AF_INET, number, again, sizeof again) && !strcmp(x, again);
}
static bool sq_limit_six(const char *x) {
    unsigned char number[16];
    for (const char *p = x; *p; p += *p == ':') {
        const size_t n = strcspn(p, ":");
        if (memchr(p, '.', n) ? !sq_limit_four(p) : n > 4) return false;
        p += n;
    }
    return inet_pton(AF_INET6, x, number) == 1;
}
/// `host:port`, as compiler/manifest.zig takes it.
static bool sq_limit_place(const char *x) {
    const char *colon = strrchr(x, ':'), *of = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.";
    const size_t n = colon ? (size_t)(colon - x) : 0;
    if (!n || n > 255 || strspn(colon + 1, "0123456789") != strlen(colon + 1) || strlen(colon) > 6 || atoi(colon + 1) < 1 || atoi(colon + 1) > 65535) return false;
    char host[256];
    snprintf(host, sizeof host, "%.*s", (int)(*x == '[' ? n - 2 : n), x + (*x == '['));
    if (*x == '[') return n > 2 && x[n - 1] == ']' && sq_limit_six(host);
    if (n == 1 && *x == '*') return true;
    // What ends in a number is an address, or nothing.
    if (host[n - 1] == '.') host[n - 1] = 0;
    const char *dot = strrchr(host, '.'), *last = dot ? dot + 1 : host;
    return strspn(x, of) == n && (strspn(last, "0123456789") != strlen(last) || sq_limit_four(host));
}
/// The same for the network. Connections and sockets that listen stay open.
const char *sq_narrow_net(const char *limits) {
    char x[SQ_LIMITS_ROOM], kind;
    for (const char *at = limits; (kind = sq_limit_next(&at, x));) {
        if (kind == 'c' && strcmp(x, "*") && !sq_limit_place(x)) return sq_limit_wrong(kind, x, "this is no host with its port, as in \"example.com:443\"");
        if (kind == 'l' && (*x == '-' || strlen(x) > 5 || atoi(x) > 65535)) return sq_limit_wrong(kind, x, "a port is a number from 0 to 65535");
    }
#if defined(SQ_GATE) && !defined(SQ_UNCONFINED)
    static bool done;
    if (!(sq_may & SQ_NARROW_NET)) return NULL;
    if (!sq_confined) return sq_confine_why;
    if (done) return "it was called before, and holds";
    SqGateAsk ask = {.wish = SQ_ASK_LESS};
    SqGateAnswer answer;
    int none = -1;
    const int e = sq_gate_net < 0 ? 0 : sq_gate_ask(&ask, limits, -1, &answer, &none);
    if (e) return e == EPERM ? "it was asked before, by other code in the program" : "the gate does not answer";
    done = true;
    if (!sq_narrow_net_now()) sq_gate_stop("the system does not take the right to the whole network back");
    sq_net_turn++;
#endif
    return NULL;
}
bool sq_gated(void) {
#if defined(SQ_GATE) && !defined(SQ_UNCONFINED)
    return sq_confined && sq_through_gate(sq_held());
#else
    return false;
#endif
}
#ifdef SQ_DIAL
int sq_dial(const char *host, int *port, int ms, bool all SQ_UNUSED, bool server, int *out) {
#ifdef SQ_GATE
    if (sq_gated()) return sq_gate_open(host, port, ms, all, server, out);
#endif
    return sq_dial_here(host, port, ms, server, out);
}
#endif
