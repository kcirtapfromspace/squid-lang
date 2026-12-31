#include "squid.h"
// ---- confinement: the kernel holds the program to what `main` says. Why and how: docs/confinement.md
//
// The compiler writes `sq_may`. What is missing there is given up before the first line of the program runs, for good, by every
// thread, and for C code as well. No header of Linux is used: some systems with a C compiler do not have them.
#include <fcntl.h>
#include <sys/ioctl.h>
#ifdef __linux__
#include <sys/prctl.h>
#include <sys/syscall.h>
#endif

enum { SQ_MAY_FILES = 1, SQ_MAY_NET = 2, SQ_MAY_PROGRAMS = 4, SQ_MAY_LOCAL = 8, SQ_MAY_SIGNAL = 16, SQ_HAS_C = 32 };
extern const uint32_t sq_may;
/// How far it went: 0 nothing, 1 the calls, 2 the folders too.
static int sq_confined;
static const char *sq_confine_why = "this system has no way to do it";

static const char *sq_confine_env(char **env, const char *name) {
    size_t n = strlen(name);
    for (; env && *env; env++) if (!strncmp(*env, name, n) && (*env)[n] == '=') return *env + n + 1;
    return NULL;
}
/// With `!net`, what these name can be read: it is how people tell every program about their own authority.
static const char *const sq_certificates[] = {"SSL_CERT_FILE", "SSL_CERT_DIR", "CURL_CA_BUNDLE"};

#if defined(SQ_UNCONFINED)
static void sq_confine_now(char **env SQ_UNUSED) { sq_confine_why = "it was built without"; }
#elif defined(__linux__) && (defined(__aarch64__) || (defined(__x86_64__) && defined(__LP64__)))

typedef struct { uint16_t code; uint8_t yes, no; uint32_t k; } SqFilterOp;
typedef struct { unsigned short len; const SqFilterOp *ops; } SqFilter;
enum { SQ_LOAD = 0x20, SQ_EQ = 0x15, SQ_OVER = 0x25, SQ_ANY = 0x45, SQ_ANSWER = 0x06, SQ_ALLOW = 0x7fff0000, SQ_KILL = (int)0x80000000 };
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

typedef struct { uint64_t fs, net, scoped; } SqRuleset;
typedef struct __attribute__((packed)) { uint64_t allowed; int32_t fd; } SqBeneath;
enum { SQ_FS_EXECUTE = 1, SQ_FS_WRITE = 2, SQ_FS_READ = 4, SQ_FS_LIST = 8, SQ_FS_REFER = 1 << 13, SQ_FS_IOCTL = 1 << 15 };

static void sq_beneath(int rules, const char *path, uint64_t allowed) {
    if (!path || !*path) return;
    int fd = open(path, O_PATH | O_CLOEXEC);
    if (fd < 0) return;
    SqBeneath b = {allowed, fd};
    // A file cannot be listed: the kernel wants the rule without that.
    if (syscall(445, rules, 1, &b, 0)) { b.allowed &= ~(uint64_t)SQ_FS_LIST; syscall(445, rules, 1, &b, 0); }
    close(fd);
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

static bool sq_confine_folders(char **env) {
    const long abi = syscall(444, NULL, 0, 1);
    const bool files = sq_may & SQ_MAY_FILES;
    // The first version always refuses to move a file from one folder to another.
    if (abi < (files ? 2 : 1)) return false;
    SqRuleset r = {0};
    r.fs = files ? SQ_FS_EXECUTE | SQ_FS_REFER : 0x1fff | (abi >= 2 ? SQ_FS_REFER : 0) | (abi >= 3 ? 1 << 14 : 0) | (abi >= 5 ? SQ_FS_IOCTL : 0);
    if (abi >= 4 && !(sq_may & SQ_MAY_NET)) r.net = 3;
    // Sockets without a name in the file system, and signals to others.
    if (abi >= 6) r.scoped = (sq_may & SQ_MAY_LOCAL ? 0 : 1) | (sq_may & SQ_MAY_SIGNAL ? 0 : 2);
    const int rules = (int)syscall(444, &r, abi >= 6 ? 24 : abi >= 4 ? 16 : 8, 0);
    if (rules < 0) return false;
    if (files) sq_beneath(rules, "/", SQ_FS_REFER);
    else {
        for (size_t i = 0; i < sizeof sq_readable / sizeof *sq_readable; i++) sq_beneath(rules, sq_readable[i], SQ_FS_READ | SQ_FS_LIST);
        sq_beneath(rules, "/proc/self/exe", SQ_FS_READ);
        static const char *const both[] = {"/dev/null", "/dev/zero", "/dev/full", "/dev/tty"};
        for (int i = 0; i < 4; i++) sq_beneath(rules, both[i], SQ_FS_READ | SQ_FS_WRITE | (abi >= 5 ? SQ_FS_IOCTL : 0));
        for (int i = 0; i < 3; i++) if (sq_may & SQ_MAY_NET) sq_beneath(rules, sq_confine_env(env, sq_certificates[i]), SQ_FS_READ | SQ_FS_LIST);
    }
    const bool ok = !syscall(446, rules, 0);
    close(rules);
    return ok;
}

static void sq_confine_now(char **env) {
    if (sq_confined) return;
    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0)) { sq_confine_why = "the kernel refused"; return; }
    const bool folders = sq_confine_folders(env);
    sq_op(SQ_LOAD, 4, 0, 0);
    sq_op(SQ_EQ, (uint32_t)SQ_ARCH, 1, 0);
    sq_op(SQ_ANSWER, (uint32_t)SQ_KILL, 0, 0);
    sq_op(SQ_LOAD, 0, 0, 0);
    sq_op(SQ_OVER, SQ_LAST_CALL, 0, 1);
    sq_op(SQ_ANSWER, SQ_REFUSE(ENOSYS), 0, 0);
    // Another program, another process, a second way to do any call (io_uring), and what only an administrator needs.
    SQ_REFUSE_ALL(SYS_execve, SYS_execveat, SYS_ptrace, SYS_process_vm_readv, SYS_process_vm_writev, SYS_kcmp, 438 /* pidfd_getfd */,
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
    if (!(sq_may & SQ_MAY_NET)) sq_refuse(SYS_socket, EPERM);
    else {
        // The internet, and how libc asks for the addresses of this machine. A local socket may lead to a service that starts programs.
        sq_op(SQ_EQ, SYS_socket, 0, 7);
        sq_op(SQ_LOAD, 16, 0, 0);
        sq_op(SQ_EQ, 2, 4, 0);
        sq_op(SQ_EQ, 10, 3, 0);
        sq_op(SQ_EQ, 16, 2, 0);
        sq_op(SQ_EQ, sq_may & SQ_MAY_LOCAL ? 1 : 2, 1, 0);
        sq_op(SQ_ANSWER, SQ_REFUSE(EAFNOSUPPORT), 0, 0);
        sq_op(SQ_LOAD, 0, 0, 0);
    }
    if (!(sq_may & SQ_MAY_FILES)) {
        SQ_REFUSE_ALL(SYS_mkdirat, SYS_unlinkat, SYS_symlinkat, SYS_linkat, SQ_RENAMEAT2, SYS_mknodat, SYS_truncate,
            SYS_fchmodat, 452, SYS_fchownat, SYS_utimensat, SYS_setxattr, SYS_lsetxattr, SYS_removexattr, SYS_lremovexattr, 463, 466, 469);
#ifdef SYS_renameat
        sq_refuse(SYS_renameat, EPERM);
#endif
#ifdef __x86_64__
        SQ_REFUSE_ALL(SYS_mkdir, SYS_rmdir, SYS_unlink, SYS_symlink, SYS_link, SYS_rename, SYS_mknod, SYS_chmod, SYS_chown, SYS_lchown, SYS_utime,
            SYS_utimes, SYS_futimesat, SYS_creat, SYS_uselib);
#endif
        if (!folders) {
            // The second best: nothing is opened for writing. It can still read.
            const uint32_t write = O_WRONLY | O_RDWR | O_CREAT | O_TRUNC;
            sq_refuse(437 /* openat2 */, ENOSYS);
            sq_refuse_bits(SYS_openat, 2, write, EACCES);
#ifdef SYS_open
            sq_refuse_bits(SYS_open, 1, write, EACCES);
#endif
        }
    }
    sq_op(SQ_ANSWER, SQ_ALLOW, 0, 0);
    const SqFilter f = {sq_filter_n, sq_filter};
    // For all threads; and without the brake that old kernels put on programs with a filter.
    if (sq_filter_n >= 400 || (syscall(SYS_seccomp, 1, 1 | 4, &f) && syscall(SYS_seccomp, 1, 0, &f))) { sq_confine_why = "the kernel refused"; return; }
    sq_confined = folders ? 2 : 1;
    if (!folders) sq_confine_why = "the kernel has no Landlock, so the program can read files";
}

// Before `main`, and before the start code of any library that is linked. musl does not do that; there `main` begins with it.
static void sq_confine_first(int argc SQ_UNUSED, char **argv SQ_UNUSED, char **env) { if (!(sq_may & SQ_MAY_PROGRAMS)) sq_confine_now(env); }
__attribute__((used, section(".preinit_array"))) static void (*const sq_confine_early)(int, char **, char **) = sq_confine_first;

#elif defined(__APPLE__)
extern int sandbox_init(const char *profile, uint64_t flags, char **error);

/// Refused whatever `main` says. The profile begins with "everything", so what is missing here is allowed: to type into the terminal,
/// which is starting a program in the shell behind it (TIOCSTI); to mount, where the kernel opens the connection by itself; to press keys
/// and reach other devices; to open something with another program; to go through the names on a whole disk. Older systems lack some.
#define SQ_NEVER(x) "(if (defined? '" x ") (deny " x "))"
static const char sq_never[] = "(if (defined? 'ioctl-command) (deny file-ioctl (ioctl-command #x80017472)) (deny file-ioctl))"
    SQ_NEVER("file-mount") SQ_NEVER("file-mount-update") SQ_NEVER("file-unmount") SQ_NEVER("fs-snapshot*") SQ_NEVER("file-search")
    SQ_NEVER("iokit-open*") SQ_NEVER("iokit-set-properties") SQ_NEVER("hid-control") SQ_NEVER("lsopen");
#undef SQ_NEVER

static void sq_confine_now(char **env) {
#ifndef SQ_CONFINED
    // It takes about 3.5 ms here, twice as long as starting an empty program. Where all of the code is Squid, the compiler has checked it.
    if (!(sq_may & SQ_HAS_C)) { sq_confine_why = "all of it is Squid, which the compiler has checked"; return; }
#endif
    char p[16384];
    int n = snprintf(p, sizeof p, "(version 1)(allow default)%s(deny process-exec*)(deny process-fork)(deny appleevent-send)(deny job-creation)"
        "(deny mach-priv*)(deny process-info* (target others))%s", sq_never, sq_may & SQ_MAY_SIGNAL ? "" : "(deny signal)(allow signal (target self))");
    // A service of the system can start a program or open a connection for whoever asks. These do neither.
    n += snprintf(p + n, sizeof p - (size_t)n, "(deny mach-lookup)(allow mach-lookup (global-name \"com.apple.logd\") (global-name \"com.apple.system.logger\")"
        "(global-name \"com.apple.system.notification_center\") (global-name \"com.apple.system.opendirectoryd.libinfo\") (global-name \"com.apple.system.opendirectoryd.membership\")"
        "(global-name \"com.apple.SecurityServer\") (global-name \"com.apple.securityd.xpc\")"
        "(global-name \"com.apple.cfprefsd.daemon\") (global-name \"com.apple.cfprefsd.agent\")%s)",
        sq_may & SQ_MAY_NET ? "(global-name \"com.apple.trustd\") (global-name \"com.apple.trustd.agent\") (global-name \"com.apple.dnssd.service\") (global-name \"com.apple.SystemConfiguration.configd\") (global-name \"com.apple.SystemConfiguration.DNSConfiguration\") (global-name \"com.apple.networkd\") (global-name \"com.apple.nehelper\")" : "");
    if (!(sq_may & SQ_MAY_NET)) n += snprintf(p + n, sizeof p - (size_t)n, "(deny network*)(deny system-socket)");
    else if (!(sq_may & SQ_MAY_LOCAL)) n += snprintf(p + n, sizeof p - (size_t)n, "(deny network-outbound (remote unix-socket))(allow network-outbound (literal \"/private/var/run/mDNSResponder\"))");
    if (!(sq_may & SQ_MAY_FILES)) n += snprintf(p + n, sizeof p - (size_t)n, "(deny user-preference-read)(deny user-preference-write)(deny file-mknod)(deny file-write*)(allow file-write* (literal \"/dev/null\") (literal \"/dev/zero\") (literal \"/dev/tty\") (literal \"/dev/dtracehelper\"))"
        "(deny file-read-data)(allow file-read-data (literal \"/\") (subpath \"/usr\") (subpath \"/System\") (subpath \"/Library\") (subpath \"/opt/homebrew\") (subpath \"/nix/store\")"
        "(subpath \"/private/etc/ssl\") (subpath \"/private/var/db/timezone\") (subpath \"/private/var/db/dyld\") (literal \"/private/etc/hosts\") (literal \"/private/etc/resolv.conf\") (literal \"/private/var/run/resolv.conf\") (literal \"/private/etc/services\") (literal \"/private/etc/localtime\")"
        "(literal \"/dev/null\") (literal \"/dev/zero\") (literal \"/dev/tty\") (literal \"/dev/random\") (literal \"/dev/urandom\"))");
    for (int i = 0; i < 3 && (sq_may & (SQ_MAY_NET | SQ_MAY_FILES)) == SQ_MAY_NET && n > 0 && (size_t)n < sizeof p; i++) {
        const char *named = sq_confine_env(env, sq_certificates[i]);
        char *real = named && *named ? realpath(named, NULL) : NULL;
        if (real && !strpbrk(real, "\"\\")) n += snprintf(p + n, sizeof p - (size_t)n, "(allow file-read-data (subpath \"%s\"))", real);
        free(real);
    }
    if (n < 0 || (size_t)n >= sizeof p) { sq_confine_why = "the profile is too long"; return; }
    char *error = NULL;
    if (sandbox_init(p, 0, &error)) { sq_confine_why = "it already runs inside a sandbox"; return; }
    sq_confined = 2;
}
#else
static void sq_confine_now(char **env SQ_UNUSED) {}
#endif

/// The first thing in `main`: does what is still to do, and says how it went to those who ask.
// Not inline: if it always stops, `main` would be the same code, and Apple's linker makes one of the two and forgets where the program starts.
__attribute__((noinline)) void sq_confine(void) {
    extern char **environ;
    const bool programs = sq_may & SQ_MAY_PROGRAMS;
    if (programs) sq_confine_why = "it may start other programs";
    else sq_confine_now(environ);
#ifdef SQ_CONFINED
    if (sq_confined < 2) { fprintf(stderr, "error: this program was built to run confined only, and it cannot be: %s\n", sq_confine_why); _exit(1); }
#endif
    const char *ask = getenv("SQUID_CONFINED");
    if (!ask || !*ask) return;
    if (!sq_confined) { fprintf(stderr, "not confined: %s\n", sq_confine_why); return; }
    fprintf(stderr, "confined: no other programs; %s; %s\n", sq_may & SQ_MAY_NET ? "network" : "no network",
        sq_may & SQ_MAY_FILES ? "files" : sq_confined == 2 ? "no files" : "no files to write, but it can read: the kernel has no Landlock");
}
