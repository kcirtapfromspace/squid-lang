#include "squid.h"
#define SQ_ENTRY __attribute__((noinline))
/// A function of the program, not of the library. `run` and `test` keep each apart, so that a trap can name all callers.
#ifdef SQ_DEV
#define SQ_MINE __attribute__((noinline))
#else
#define SQ_MINE
#endif
/// A closure is called after the function that it is written in; a trap in it names just that.
#define SQ_CLOSURE "closure in "
// native trace
// Called only on the way out, possibly on a signal stack. No loader calls,
// allocation or shared scratch space. Keep names, not function pointers:
// taking their addresses would force even inlined functions into the binary.
#include <sys/uio.h>
#ifdef __APPLE__
#include <sys/ucontext.h>
#else
#include <ucontext.h>
#endif
#include <fcntl.h>

typedef struct { const char *symbol, *name; } SqTraceName;
extern const SqTraceName sq_trace_names[];

#if defined(__APPLE__)
#include <mach/mach.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
// From <mach-o/ldsyms.h>, which `zig cc` does not have for building a Mac program elsewhere.
extern const struct mach_header_64 _mh_execute_header;

// The main executable's header and __LINKEDIT are mapped read-only by dyld.
typedef struct {
    uintptr_t slide, end;
    const struct nlist_64 *symbols;
    const char *strings;
    uint32_t count, size;
} SqSymbols;

static bool sq_read_frame(SqSymbols *s SQ_UNUSED, uintptr_t fp, uintptr_t pair[2]) {
    vm_size_t n;
    return vm_read_overwrite(mach_task_self(), fp, 16, (uintptr_t)pair, &n) == KERN_SUCCESS && n == 16;
}

static bool sq_symbols(SqSymbols *s) {
    const struct mach_header_64 *h = &_mh_execute_header;
    const struct load_command *cmd = (const void *)(h + 1);
    const struct symtab_command *tab = NULL;
    const struct segment_command_64 *link = NULL;
    for (unsigned i = 0; i < h->ncmds; i++) {
        if (cmd->cmd == LC_SYMTAB) tab = (const void *)cmd;
        if (cmd->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const void *)cmd;
            if (!strcmp(seg->segname, "__TEXT")) {
                s->slide = (uintptr_t)h - seg->vmaddr;
                s->end = (uintptr_t)h + seg->vmsize;
            }
            if (!strcmp(seg->segname, "__LINKEDIT")) link = seg;
        }
        cmd = (const void *)((uintptr_t)cmd + cmd->cmdsize);
    }
    if (!link || !tab || tab->symoff < link->fileoff || tab->stroff < link->fileoff ||
        tab->symoff + sizeof(struct nlist_64) * tab->nsyms > link->fileoff + link->filesize ||
        (uint64_t)tab->stroff + tab->strsize > link->fileoff + link->filesize) return false;
    uintptr_t base = link->vmaddr + s->slide - link->fileoff;
    s->symbols = (const void *)(base + tab->symoff);
    s->strings = (const void *)(base + tab->stroff);
    s->count = tab->nsyms;
    s->size = tab->strsize;
    return true;
}

static const char *sq_symbol(SqSymbols *s, uintptr_t pc, char *buf SQ_UNUSED) {
    if (pc < (uintptr_t)&_mh_execute_header || pc >= s->end) return NULL;
    uintptr_t best = 0;
    const char *name = NULL;
    for (unsigned i = 0; i < s->count; i++) {
        const struct nlist_64 *n = s->symbols + i;
        if ((n->n_type & (N_STAB | N_TYPE)) != N_SECT || n->n_value > pc - s->slide || n->n_value <= best) continue;
        best = n->n_value;
        name = n->n_un.n_strx < s->size ? s->strings + n->n_un.n_strx : NULL;
    }
    return name && *name == '_' ? name + 1 : NULL;
}
#elif defined(__linux__) && defined(__LP64__)
#include <elf.h>
// Static functions are absent from .dynsym. Read .symtab in batches,
// without mapping a potentially truncated file into the faulting process.
extern const Elf64_Ehdr __ehdr_start;
typedef struct {
    int fd, pipe[2];
    uintptr_t slide;
    Elf64_Shdr symbols, strings;
} SqSymbols;

// Ask the kernel to copy the frame. A bad address gives EFAULT, and
// this also works under emulators that lack process_vm_readv. The pipe
// belongs to this one trace and cannot block, even in a signal handler.
static bool sq_read_frame(SqSymbols *s, uintptr_t fp, uintptr_t pair[2]) {
    return write(s->pipe[1], (const void *)fp, 16) == 16 && read(s->pipe[0], pair, 16) == 16;
}

static bool sq_symbols(SqSymbols *s) {
    const Elf64_Ehdr *h = &__ehdr_start;
    const Elf64_Phdr *ph = (const void *)((uintptr_t)h + h->e_phoff);
    for (unsigned i = 0; i < h->e_phnum; i++) {
        if (ph[i].p_type == PT_LOAD && !ph[i].p_offset) s->slide = (uintptr_t)h - ph[i].p_vaddr;
    }
    s->fd = open("/proc/self/exe", O_RDONLY | O_CLOEXEC);
    if (s->fd < 0 || pipe2(s->pipe, O_CLOEXEC | O_NONBLOCK)) return false;
    for (unsigned i = 0; i < h->e_shnum; i++) {
        Elf64_Shdr *t = &s->symbols;
        if (pread(s->fd, t, sizeof *t, h->e_shoff + i * sizeof *t) != sizeof *t) break;
        if (t->sh_type == SHT_SYMTAB && t->sh_link < h->e_shnum && t->sh_size <= (64u << 20))
            return pread(s->fd, &s->strings, sizeof *t, h->e_shoff + t->sh_link * sizeof *t) == sizeof *t;
    }
    return false;
}

static const char *sq_symbol(SqSymbols *s, uintptr_t pc, char *buf) {
    Elf64_Sym batch[128];
    pc -= s->slide;
    for (uint64_t off = 0; off < s->symbols.sh_size; off += sizeof batch) {
        size_t bytes = s->symbols.sh_size - off;
        if (bytes > sizeof batch) bytes = sizeof batch;
        if (pread(s->fd, batch, bytes, s->symbols.sh_offset + off) != (ssize_t)bytes) break;
        for (unsigned i = 0; i < bytes / sizeof *batch; i++) {
            Elf64_Sym *n = batch + i;
            if (ELF64_ST_TYPE(n->st_info) != STT_FUNC || pc - n->st_value >= n->st_size ||
                n->st_name >= s->strings.sh_size) continue;
            ssize_t len = pread(s->fd, buf, 255, s->strings.sh_offset + n->st_name);
            if (len <= 0) return NULL;
            buf[len] = 0;
            return buf;
        }
    }
    return NULL;
}
#endif

#if defined(__APPLE__) || (defined(__linux__) && defined(__LP64__))
#ifdef SQ_TRACE_HOOK
// Install before starting threads. The callback must be signal-safe.
const char *(*sq_frame_hook)(uintptr_t) = NULL;
#endif
static const char *sq_frame_name(SqSymbols *s, uintptr_t pc) {
#ifdef SQ_TRACE_HOOK
    if (sq_frame_hook) {
        const char *name = sq_frame_hook(pc);
        if (name) return name;
    }
#endif
    char buf[256];
    const char *sym = sq_symbol(s, pc, buf);
    if (!sym) return NULL;
    // GCC may add .isra.N, .constprop.N or .cold.
    size_t n = 0;
    while (sym[n] && sym[n] != '.') n++;
    for (const SqTraceName *t = sq_trace_names; t->symbol; t++)
        if (!strncmp(t->symbol, sym, n) && !t->symbol[n]) return t->name;
    return NULL;
}
#endif

enum { SQ_TRACE_BYTES = 4096 };
static size_t sq_trace(char *out, const char *in, void *context) {
    size_t len = 0;
#if (defined(__APPLE__) || defined(__linux__)) && defined(__LP64__) && (defined(__aarch64__) || defined(__x86_64__))
    uintptr_t fp = (uintptr_t)__builtin_frame_address(0);
    if (context) {
        ucontext_t *u = context;
#if defined(__APPLE__) && defined(__aarch64__)
        fp = u->uc_mcontext->__ss.__fp;
#elif defined(__APPLE__)
        fp = u->uc_mcontext->__ss.__rbp;
#elif defined(__aarch64__)
        fp = u->uc_mcontext.regs[29];
#else
        fp = u->uc_mcontext.gregs[REG_RBP];
#endif
    }
    SqSymbols s = {0};
    if (!sq_symbols(&s)) return 0;
    // Keep the first 14 and the last 5 runs, even on very deep stacks.
    struct { const char *name; unsigned count; } runs[19];
    struct { uintptr_t pc; const char *name; } cache[32] = {0};
    bool omitted = false;
    unsigned used = 0;
    // A 16 MiB stack can hold just over a million arm64 frames. Bound
    // the work even if a damaged chain leads out into other mappings.
    for (unsigned step = 0; fp && step < (8u << 20); step++) {
        uintptr_t pair[2];
        if (fp % 8 || !sq_read_frame(&s, fp, pair) || !pair[1]) break;
#if defined(__APPLE__) && defined(__aarch64__)
        pair[1] &= 0x0000FFFFFFFFFFFFULL; // discard pointer authentication bits
#endif
        uintptr_t pc = pair[1] - 1; // inside the call, even for a noreturn function
        unsigned k = (pc >> 2) % 32;
        if (cache[k].pc != pc) {
            cache[k].pc = pc;
            cache[k].name = sq_frame_name(&s, pc);
        }
        const char *name = cache[k].name;
        // The trap already named the innermost frame unless it was inlined.
        const char *plain = name && !strncmp(name, SQ_CLOSURE, sizeof SQ_CLOSURE - 1) ? name + sizeof SQ_CLOSURE - 1 : name;
        if (name && (!in || strcmp(in, plain))) {
            if (used && !strcmp(runs[used - 1].name, name)) {
                runs[used - 1].count++;
            } else {
                if (used == 19) {
                    omitted = true;
                    memmove(runs + 14, runs + 15, 4 * sizeof *runs);
                    used--;
                }
                runs[used].name = name;
                runs[used++].count = 1;
            }
        }
        if (name) in = NULL;
        if (pair[0] <= fp) break;
        fp = pair[0];
    }
    for (unsigned i = 0; i < used; i++) {
        const char *name = runs[i].name;
        size_t n = strlen(name);
        if (len + n + 40 >= SQ_TRACE_BYTES) break;
        if (i == 14 && omitted) { memcpy(out + len, "  ...\n", 6); len += 6; }
        memcpy(out + len, "  from ", 7); len += 7;
        memcpy(out + len, name, n); len += n;
        unsigned count = runs[i].count;
        if (count > 1) {
            char digits[16];
            unsigned d = 0;
            do {
                if (d % 4 == 3) digits[d++] = ',';
                digits[d++] = '0' + count % 10;
            } while ((count /= 10));
            out[len++] = ' ';
            out[len++] = '(';
            while (d) out[len++] = digits[--d];
            memcpy(out + len, " times)", 7); len += 7;
        }
        out[len++] = '\n';
    }
#endif
    return len;
}
