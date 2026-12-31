// Descriptor numbers are supplied by the compiler. No path or policy in the image.
#define SQ_RUNNER
#define SQ_TRACE_HOOK
#include "squid.h"
#include <sys/mman.h>
#ifdef __APPLE__
#include <mach/mach_vm.h>
#endif

typedef struct { uintptr_t start, end; const char *name; } NativeName;
static NativeName *names;
static size_t name_count;

#include "trace.c"

static const char *native_frame(uintptr_t pc) {
    size_t lo = 0, hi = name_count;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        NativeName n = names[mid];
        if (pc < n.start) hi = mid;
        else if (pc >= n.end) lo = mid + 1;
        else return *n.name ? n.name : NULL;
    }
    return NULL;
}

const SqTraceName sq_trace_names[] = {{0,0}};
#include "squid.c"
#include "dial.c"
#include "gate.c"
#include "confine.c"
#include "native_modules.inc"
#include "native_api.h"
#include "native_version.h"
_Static_assert(sizeof(SqStr)==24 && offsetof(SqStr,len)==16 && sizeof(SqHdr)==8 &&
    offsetof(SqVec,data)==32 && offsetof(SqMap,data)==64 && sizeof(SqFn)==16 &&
    sizeof(SqType)==104 && offsetof(SqType,fields)==64 && sizeof(SqField)==32 &&
    sizeof(SqSite)==16 && sizeof(SqTest)==32 && sizeof(SqHandle)==16 &&
    offsetof(SqMutex,type)==128 && offsetof(SqMutex,value)==144 &&
    offsetof(SqMap,stride)==44 && offsetof(SqVec,len)==16 && sizeof(SqEnv)==16 &&
    offsetof(SqType,defaults)==96 && offsetof(SqField,hollow)==24 &&
    sizeof(SqVariant)==24 && sizeof(SqLine)==144, "native layout mismatch");

#ifdef SQ_LEAKS
// The counting allocator replaces these with function-like macros.
#undef sq_block
#undef sq_block_grow
#define sq_block sq_alloc
#define sq_block_grow sq_realloc
#undef free
#define free sq_count_free
#endif
#define ENTRY(x) {#x, (uintptr_t)&x}
#ifdef SQ_RUNNER_TEST
#include SQ_RUNNER_TEST
#else
#define TEST_ENTRIES
#endif
static const struct { const char *name; uintptr_t addr; } symbols[] = {
    TEST_ENTRIES
#include "native_symbols.inc"
};

static FILE *input;
static _Noreturn void invalid(const char *reason) {
    fprintf(stderr, "native runner: %s\n", reason);
    exit(126);
}
static void read_exact(void *p, size_t n) {
    if (fread(p,1,n,input) != n) invalid("short image");
}
static uint64_t number(void) {
    uint64_t n;
    read_exact(&n,8);
    return n;
}
static char *string(void) {
    size_t n = number();
    if (n > 1<<20) invalid("name length");
    char *s = sq_alloc(n+1);
    read_exact(s,n);
    if (memchr(s,0,n)) invalid("embedded zero");
    s[n] = 0;
    return s;
}
static uintptr_t resolve(const char *name) {
    for (size_t i=0; i<sizeof symbols/sizeof *symbols; i++)
        if (!strcmp(symbols[i].name,name)) return symbols[i].addr;
    fprintf(stderr,"unknown import '%s'\n",name);
    invalid("cannot resolve import");
}
#if defined(__linux__) && defined(__aarch64__)
#define BOUNDARY 65536
#else
#define BOUNDARY 16384
#endif
static size_t padded(size_t n) { return (n+BOUNDARY-1) & ~(size_t)(BOUNDARY-1); }
static bool room(size_t at, size_t len) { return len >= 8 && at <= len-8; }

static int descriptor(const char *arg) {
    char *end;
    long fd = strtol(arg, &end, 10);
    if (*end || fd < 3 || fd > INT_MAX || fcntl((int)fd, F_GETFD) < 0) invalid("descriptor");
    return (int)fd;
}

int main(int argc, char **argv) {
    if (argc < 4) invalid("expected policy and image descriptors");
    int policy = descriptor(argv[1]), image = descriptor(argv[2]);
    if (policy == image) invalid("same descriptor");
    FILE *p = fdopen(policy, "rb");
    uint64_t words[2];
    if (!p || fread(words, sizeof words, 1, p) != 1 || words[0] != 0x31594c4f505153ULL ||
        words[1] > 1023) invalid("policy");
    sq_may = (uint32_t)words[1];
    // The limits in squid.toml, if there are any.
    static char limits[SQ_LIMITS_ROOM];
    limits[fread(limits, 1, sizeof limits - 1, p)] = 0;
    if ((*limits && sq_may < SQ_LIMIT_FILES) || fgetc(p) != EOF || ferror(p) || fclose(p)) invalid("policy");
    sq_limits = limits;
    input = fdopen(image, "rb");
    if (!input) invalid("image descriptor");
    char magic[8];
    read_exact(magic,8);
#if defined(__x86_64__)
    const size_t instruction = 1;
    const char *version = "SQX64001";
#elif defined(__aarch64__)
    const size_t instruction = 4;
#ifdef __linux__
    const char *version = "SQLNX001";
#else
    const char *version = "SQARM001";
#endif
#else
#error Unsupported native machine
#endif
    if (memcmp(magic,version,8)) invalid("image version");
    size_t code = number(), ro = number(), rw = number();
    size_t ni = number(), nf = number(), nn = number();
    size_t init = number(), entry = number();
    if (!code || code%instruction || code > 1u<<30 || ro > 1u<<30 || rw > 1u<<30 ||
        ni > 1u<<20 || nf > 1u<<27 || nn > 1u<<22 || init >= code || entry >= code ||
        init%instruction || entry%instruction || BOUNDARY%getpagesize()) invalid("image header");
    size_t c = padded(code), d = c+padded(ro), len = d+padded(rw);
    unsigned char *base = mmap(NULL,len,PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANON,-1,0);
    if (base == MAP_FAILED) invalid("mmap");
    read_exact(base,code);
    read_exact(base+c,ro);
    read_exact(base+d,rw);
    uintptr_t *imports = sq_alloc((ni+1)*sizeof *imports);
    for (size_t i=0; i<ni; i++) {
        char *s = string();
        imports[i] = resolve(s);
        free(s);
    }
    for (size_t i=0; i<nf; i++) {
        size_t at = number(), outside = number(), plus = number();
        if (!room(at,code) && !room(at-c,ro) && !room(at-d,rw)) invalid("fix location");
        if (outside != SIZE_MAX && outside >= ni) invalid("fix import");
        uintptr_t addr = (outside == SIZE_MAX ? (uintptr_t)base : imports[outside]) + plus;
        memcpy(base+at,&addr,8);
    }
    free(imports);
    names = sq_alloc((nn+1)*sizeof *names);
    size_t prev = 0;
    for (size_t i=0; i<nn; i++) {
        size_t start = number(), end = number();
        if (start < prev || end <= start || end > code) invalid("function range");
        names[i] = (NativeName){(uintptr_t)base+start,(uintptr_t)base+end,string()};
        prev = end;
    }
    name_count = nn;
    if (number() != SQ_NATIVE_ABI) invalid("runtime ABI");
    if (fgetc(input) != EOF || ferror(input)) invalid("trailing data");
    if (fclose(input)) invalid("close image");
    if ((ro && mprotect(base+c,d-c,PROT_READ)) || mprotect(base,c,PROT_READ|PROT_EXEC))
        invalid("mprotect");
#ifdef __APPLE__
    // Lower the Mach maximum as well, so later protection changes cannot
    // add write to text, or execute to constants and data.
    if (mach_vm_protect(mach_task_self(),(uintptr_t)base,c,TRUE,VM_PROT_READ|VM_PROT_EXECUTE) ||
        (ro && mach_vm_protect(mach_task_self(),(uintptr_t)base+c,d-c,TRUE,VM_PROT_READ)) ||
        (rw && mach_vm_protect(mach_task_self(),(uintptr_t)base+d,len-d,TRUE,VM_PROT_READ|VM_PROT_WRITE)))
        invalid("maximum protection");
#endif
    __builtin___clear_cache((char *)base,(char *)base+code);
    sq_frame_hook = native_frame;
    sq_confine();
    sq_start(argc-3,argv+3);
    ((void (*)(void))(base+init))();
    sq_leaks_from_here();
    int64_t result = ((int64_t (*)(void))(base+entry))();
    if (sq_ran_tests) return (int)result; // As in C, `main` gives just what they say.
    return sq_finish(result >= 0 && result <= 255 ? (int)result : 255);
}
