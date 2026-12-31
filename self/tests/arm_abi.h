// C side of the forced-native differential and calling convention tests.
#ifdef __APPLE__
#include <mach/mach_vm.h>
#endif
#undef NDEBUG
#include <assert.h>
typedef struct { uint64_t a,b; } Pair;
typedef struct { uint64_t a,b,c; } Big;

static void expect(uint64_t actual, uint64_t expected) {
    static int check;
    ++check;
    if (actual != expected) {
        fprintf(stderr,"check %d: got %llx, expected %llx\n",check,
                (unsigned long long)actual,(unsigned long long)expected);
        exit(91);
    }
}
static void oracle(uint64_t op,uint64_t x,uint64_t y,uint64_t got) {
    int64_t a=x,b=y;
    uint64_t v[] = {x+y,x-y,x*y,a/b,x/y,a%b,x%y,x&y,x|y,x^y,x<<(y&63),x>>(y&63),a>>(y&63),
                    x==y,x!=y,a<b,a<=b,a>b,a>=b,x<y,x<=y,x>y,x>=y};
    expect(got,v[op]);
}
static Pair swap_words(Pair p) { return (Pair){p.b,p.a}; }
static Big change(Big p) { p.a+=13; p.c+=7; return p; }
static double twice(double x) {return x*2;}
static int8_t negate(int8_t x) {return -x;}
static uint64_t plus_one(uint64_t x) {return x+1;}
static void check_value(uint64_t x) {expect(x,77);}
#define STACK_ARGS uint64_t a,uint64_t b,uint64_t c,uint64_t d,uint64_t e,uint64_t f,uint64_t g,uint64_t h,int8_t i,uint16_t j,int32_t k,Pair p,double r,double s,double t,double u,double v,double w,double x,double y,double z
static uint64_t stack_mix(STACK_ARGS) {
    expect(a+b+c+d+e+f+g+h,36);
    expect(i,-7); expect(j,65000); expect(k,-80000);
    expect(p.a,17); expect(p.b,19);
    assert(r+s+t+u+v+w+x+y+z==45);
    return 73;
}
static void callbacks(uint64_t (*one)(uint64_t), int8_t (*neg)(int8_t),
                      double (*dbl)(double), Pair (*swap)(Pair), Big (*big)(Big),
                      void (*check)(uint64_t), uint64_t (*mix)(STACK_ARGS)) {
    expect(one(41),42);
    expect(neg(17),-17);
    assert(dbl(1.25)==2.5);
    Pair p=swap((Pair){2,3});
    expect(p.a,3); expect(p.b,2);
    Big q=big((Big){5,11,17});
    expect(q.a,18); expect(q.b,11); expect(q.c,24);
    check(77);
    expect(mix(1,2,3,4,5,6,7,8,-7,65000,-80000,(Pair){17,19},1,2,3,4,5,6,7,8,9),73);
}
// On SysV the pair cannot straddle r9 and the stack. The final word
// must still get r9, even with an intervening stack aggregate.
static uint64_t rollback(uint64_t a, uint64_t b, uint64_t c, uint64_t d,
                         uint64_t e, Pair pair, Big big, uint64_t last) {
    expect(a+b+c+d+e, 15);
    expect(pair.a, 6);
    expect(pair.b, 7);
    expect(big.a, 8);
    expect(big.b, 9);
    expect(big.c, 10);
    return last;
}
static int64_t probe_policy(void) {
    assert(fcntl(atoi(sq_argv[-2]), F_GETFD) == -1 && errno == EBADF);
    assert(fcntl(atoi(sq_argv[-1]), F_GETFD) == -1 && errno == EBADF);
#ifdef __linux__
    // A program that may start others is not confined.
    if (!(sq_may & SQ_MAY_PROGRAMS)) {
    assert(prctl(PR_GET_NO_NEW_PRIVS,0,0,0,0) == 1);
    assert(mmap(NULL,4096,PROT_READ|PROT_EXEC,MAP_PRIVATE|MAP_ANON,-1,0) == MAP_FAILED);
    void *mem = mmap(NULL,4096,PROT_READ|PROT_WRITE,MAP_PRIVATE|MAP_ANON,-1,0);
    assert(mem != MAP_FAILED && mprotect(mem,4096,PROT_READ|PROT_EXEC) == -1);
    munmap(mem,4096);
    if (!(sq_may & SQ_MAY_NET)) assert(socket(AF_INET, SOCK_STREAM, 0) == -1);
    }
#endif
    char file[] = ".cache/native/probe-XXXXXX";
    int fd = mkstemp(file);
    if (fd < 0) return 0;
    close(fd);
    unlink(file);
    return 1;
}
#define TEST_ENTRIES ENTRY(probe_policy), ENTRY(rollback), ENTRY(mappings), ENTRY(expect), ENTRY(oracle), ENTRY(plus_one), ENTRY(negate), ENTRY(twice), ENTRY(swap_words), ENTRY(change), ENTRY(check_value), ENTRY(stack_mix), ENTRY(callbacks),

#ifdef __APPLE__
static void protection(uintptr_t ptr, vm_prot_t expected) {
    mach_vm_address_t addr=ptr;
    mach_vm_size_t length;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count=VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object;
    assert(mach_vm_region(mach_task_self(),&addr,&length,VM_REGION_BASIC_INFO_64,
                          (vm_region_info_t)&info,&count,&object)==KERN_SUCCESS);
    assert(ptr>=addr && ptr-addr<length && info.protection==expected);
    assert(info.max_protection == expected);
    if (object) mach_port_deallocate(mach_task_self(),object);
}
#else
#define VM_PROT_READ PROT_READ
#define VM_PROT_WRITE PROT_WRITE
#define VM_PROT_EXECUTE PROT_EXEC
static void protection(uintptr_t ptr, int expected) {
    FILE *maps = fopen("/proc/self/maps", "r");
    assert(maps);
    char line[1024], mode[5];
    uintptr_t lo, hi;
    while (fgets(line, sizeof line, maps)) {
        if (sscanf(line, "%" SCNxPTR "-%" SCNxPTR " %4s", &lo, &hi, mode) != 3 ||
            ptr < lo || ptr >= hi) continue;
        int got = (mode[0] == 'r' ? PROT_READ : 0) |
                  (mode[1] == 'w' ? PROT_WRITE : 0) |
                  (mode[2] == 'x' ? PROT_EXEC : 0);
        assert(got == expected);
        fclose(maps);
        return;
    }
    assert(0 && "mapping not found");
}
#endif
static void mappings(uintptr_t code, uintptr_t ro, uintptr_t rw) {
    protection(code,VM_PROT_READ|VM_PROT_EXECUTE);
    protection(ro,VM_PROT_READ);
    protection(rw,VM_PROT_READ|VM_PROT_WRITE);
}
