// Development only. Runs trusted local machine code with full permissions.
// No confinement or authentication. Never ship or use for production.
#include "squid.h"
#include <sys/mman.h>

typedef struct { uintptr_t start, end; const char *name; } NativeName;
static NativeName *names;
static size_t name_count;

static const char *native_frame(void *, uintptr_t);

// trace.c has no hook. Redirect its call with second argument 'pc', leaving
// its definition (second argument 'uintptr_t pc') intact.
#define LOOKUP_pc ,native_frame,
#define PICK_FRAME(a,b,...) b
#define FRAME(...) PICK_FRAME(__VA_ARGS__,sq_frame_name,unused)
#define sq_frame_name(a,b) FRAME(LOOKUP_##b)(a,b)
#include "trace.c"
#undef sq_frame_name
#undef LOOKUP_pc
#undef PICK_FRAME
#undef FRAME

static const char *native_frame(void *symbols, uintptr_t pc) {
    size_t lo = 0, hi = name_count;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        NativeName n = names[mid];
        if (pc < n.start) hi = mid;
        else if (pc >= n.end) lo = mid + 1;
        else return *n.name ? n.name : NULL;
    }
    return sq_frame_name(symbols,pc);
}

const SqTraceName sq_trace_names[] = {{0,0}};
#include "squid.c"

#define ENTRY(x) {#x, (uintptr_t)&x}
#ifdef SQ_RUNNER_TEST
#include SQ_RUNNER_TEST
#else
#define TEST_ENTRIES
#endif
static const struct { const char *name; uintptr_t addr; } symbols[] = {
    TEST_ENTRIES
    ENTRY(sq_t_i8), ENTRY(sq_t_i16), ENTRY(sq_t_i32), ENTRY(sq_t_i64),
    ENTRY(sq_t_u8), ENTRY(sq_t_u16), ENTRY(sq_t_u32), ENTRY(sq_t_u64),
    ENTRY(sq_t_bool), ENTRY(sq_t_f64), ENTRY(sq_t_str), ENTRY(sq_t_unit),
    ENTRY(sq_t_ptr), ENTRY(sq_t_handle), ENTRY(sq_t_fn),
    ENTRY(sq_draw), ENTRY(sq_input), ENTRY(sq_record),
    ENTRY(sq_vec_eq), ENTRY(sq_vec_hash), ENTRY(sq_map_eq),
    ENTRY(sq_bytes_new), ENTRY(sq_utf8_ok), ENTRY(sq_str_lossy),
    ENTRY(sq_parse_u), ENTRY(sq_parse_i), ENTRY(sq_parse_f),
    ENTRY(sq_seconds), ENTRY(sq_flush), ENTRY(sq_guard_stack), ENTRY(sq_unguard_stack),
    ENTRY(sq_threads), ENTRY(sq_argc), ENTRY(sq_argv),
    ENTRY(sq_trap), ENTRY(sq_trap_index), ENTRY(sq_trap_convert), ENTRY(sq_trap_key),
    ENTRY(sq_alloc), ENTRY(sq_alloc_n), ENTRY(sq_realloc), ENTRY(sq_realloc_n),
    ENTRY(sq_block), ENTRY(sq_block_free), ENTRY(sq_retain), ENTRY(sq_release),
    ENTRY(sq_free_deep), ENTRY(sq_fn_drop), ENTRY(sq_handle_drop),
    ENTRY(sq_str_drop), ENTRY(sq_str_retain), ENTRY(sq_str_eq), ENTRY(sq_str_cmp),
    ENTRY(sq_str_concat), ENTRY(sq_str_concat_all), ENTRY(sq_str_append),
    ENTRY(sq_str_new), ENTRY(sq_str_z), ENTRY(sq_bytes_eq),
    ENTRY(sq_vec_drop), ENTRY(sq_vec_own), ENTRY(sq_vec_len), ENTRY(sq_vec_with),
    ENTRY(sq_vec_make), ENTRY(sq_vec_put), ENTRY(sq_map_drop),
    ENTRY(sqx_print), ENTRY(sqx_eprint), ENTRY(sq_run_tests),
    ENTRY(sq_map_find), ENTRY(sq_map_at), ENTRY(sq_map_mut),
    ENTRY(sq_map_own), ENTRY(sq_map_insert), ENTRY(sq_map_set),
    ENTRY(sq_map_value), ENTRY(sq_map_len), ENTRY(sq_map_key),
    ENTRY(sq_map_get_or_zero), ENTRY(sq_map_slot_str), ENTRY(sq_map_slot_64),
    ENTRY(sq_map_slot_any), ENTRY(sq_map_entry), ENTRY(sq_unique),
    ENTRY(sq_str_room), ENTRY(sq_str_grow), ENTRY(sq_show_i64),
    ENTRY(sq_show_u64), ENTRY(sq_show_f64), ENTRY(sq_hash_bytes),
    ENTRY(sq_test_fail), ENTRY(sq_retain_as), ENTRY(sq_drop_as),
    ENTRY(sq_vec_free), ENTRY(sq_map_free), ENTRY(sq_str_data),
    ENTRY(sq_vec_copy), ENTRY(sq_handle_free), ENTRY(sq_block_grow),
    ENTRY(sqx_HashMap__slot), ENTRY(sqx_HashMap__take), ENTRY(sqx_HashMap__value),
    ENTRY(sqx_HashMap_clear), ENTRY(sqx_HashMap_contains), ENTRY(sqx_HashMap_insert),
    ENTRY(sqx_HashMap_len), ENTRY(sqx_HashMap_new), ENTRY(sqx_Vec__reorder),
    ENTRY(sqx_Vec_clear), ENTRY(sqx_Vec_extend), ENTRY(sqx_Vec_filled),
    ENTRY(sqx_Vec_insert), ENTRY(sqx_Vec_len), ENTRY(sqx_Vec_remove),
    ENTRY(sqx_Vec_reserve), ENTRY(sqx_Vec_reverse), ENTRY(sqx_Vec_slice),
    ENTRY(sqx_Vec_sort), ENTRY(sqx_Vec_swap), ENTRY(sqx_Vec_truncate),
    ENTRY(sqx__exchange), ENTRY(sqx__from_bytes), ENTRY(sqx__order_by),
    ENTRY(sqx__plain), ENTRY(sqx__utf8_ok), ENTRY(sqx_f64_atan2),
    ENTRY(sqx_f64_from_bits), ENTRY(sqx_f64_is_finite), ENTRY(sqx_f64_pow),
    ENTRY(sqx_f64_rem), ENTRY(sqx_f64_to_bits), ENTRY(sqx_f64_to_fixed),
    ENTRY(sqx_i64_wrapping_add), ENTRY(sqx_i64_wrapping_mul), ENTRY(sqx_i64_wrapping_sub),
    ENTRY(sqx_line_bool), ENTRY(sqx_line_end), ENTRY(sqx_line_f64),
    ENTRY(sqx_line_i64), ENTRY(sqx_line_str), ENTRY(sqx_line_u64),
    ENTRY(sqx_panic), ENTRY(sqx_panic_above), ENTRY(sqx_str__char_len),
    ENTRY(sqx_str__find), ENTRY(sqx_str__find_last), ENTRY(sqx_str__float),
    ENTRY(sqx_str__is_float), ENTRY(sqx_str__is_uint), ENTRY(sqx_str__parse_int),
    ENTRY(sqx_str__uint), ENTRY(sqx_str_byte), ENTRY(sqx_str_bytes),
    ENTRY(sqx_str_code_at), ENTRY(sqx_str_count_chars), ENTRY(sqx_str_ends_with),
    ENTRY(sqx_str_from_code), ENTRY(sqx_str_from_utf8_lossy), ENTRY(sqx_str_len),
    ENTRY(sqx_str_lines), ENTRY(sqx_str_lower), ENTRY(sqx_str_part),
    ENTRY(sqx_str_repeat), ENTRY(sqx_str_replace), ENTRY(sqx_str_slice),
    ENTRY(sqx_str_starts_with), ENTRY(sqx_str_trim), ENTRY(sqx_str_trim_end),
    ENTRY(sqx_str_trim_start), ENTRY(sqx_str_upper), ENTRY(sqx_str_words),
    ENTRY(sqx_u32_wrapping_add), ENTRY(sqx_u32_wrapping_mul), ENTRY(sqx_u32_wrapping_sub),
    ENTRY(sqx_u64_count_ones), ENTRY(sqx_u64_leading_zeros), ENTRY(sqx_u64_to_hex),
    ENTRY(sqx_u64_trailing_zeros), ENTRY(sqx_u64_wrapping_add), ENTRY(sqx_u64_wrapping_mul),
    ENTRY(sqx_u64_wrapping_sub), ENTRY(sqx_write),
    ENTRY(memcpy), ENTRY(memset), ENTRY(memcmp), ENTRY(free), ENTRY(puts)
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
static size_t padded(size_t n) { return (n+16383) & ~(size_t)16383; }
static bool room(size_t at, size_t len) { return len >= 8 && at <= len-8; }

int main(int argc, char **argv) {
    if (argc < 2 || !(input = fopen(argv[1],"rb"))) invalid("expected an image path");
    char magic[8];
    read_exact(magic,8);
    if (memcmp(magic,"SQARM001",8)) invalid("image version");
    size_t code = number(), ro = number(), rw = number();
    size_t ni = number(), nf = number(), nn = number();
    size_t init = number(), entry = number();
    if (!code || code%4 || code > 1u<<30 || ro > 1u<<30 || rw > 1u<<30 ||
        ni > 1u<<20 || nf > 1u<<27 || nn > 1u<<22 || init >= code || entry >= code ||
        init%4 || entry%4 || 16384%getpagesize()) invalid("image header");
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
    if (fgetc(input) != EOF || ferror(input)) invalid("trailing data");
    fclose(input);
    if ((ro && mprotect(base+c,d-c,PROT_READ)) || mprotect(base,c,PROT_READ|PROT_EXEC))
        invalid("mprotect");
    __builtin___clear_cache((char *)base,(char *)base+code);
    sq_start(argc-1,argv+1);
    ((void (*)(void))(base+init))();
    sq_leaks_from_here();
    int64_t result = ((int64_t (*)(void))(base+entry))();
    return sq_finish(result >= 0 && result <= 255 ? (int)result : 255);
}
