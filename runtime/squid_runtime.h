#ifndef SQUID_RUNTIME_H
#define SQUID_RUNTIME_H

#include <stdint.h>

extern int64_t sq_main(void);

typedef struct {
    const char* ptr;
    int64_t len;
} SquidStr;

typedef struct SquidAllocator {
    void* (*alloc)(int64_t size);
    void (*free)(void* ptr);
    void* (*realloc)(void* ptr, int64_t old_size, int64_t new_size);
} SquidAllocator;

typedef struct {
    void (*fn_ptr)();
    void* env_ptr;
} SquidClosure;

typedef struct {
    void* data;
    int64_t len;
    int64_t cap;
    SquidAllocator* a;
    int64_t elem_size;
} SquidVecHeader;

typedef struct {
    void* keys;
    void* values;
    int8_t* states;
    int64_t cap;
    int64_t len;
    SquidAllocator* a;
    int64_t key_size;
    int64_t value_size;
    int32_t key_kind;
} SquidHashMapHeader;

SquidAllocator* squid_c_allocator(void);

void squid_str_oob_at(uint32_t span_start, uint32_t span_end, int64_t i, int64_t n);
void squid_str_oob_slice(uint32_t span_start, uint32_t span_end, int64_t s, int64_t e, int64_t n);
void squid_alloc_failed(uint32_t span_start, uint32_t span_end);
void squid_integer_overflow(uint32_t start, uint32_t end);
void squid_divide_by_zero(uint32_t span_start, uint32_t span_end);
void squid_division_overflow(uint32_t span_start, uint32_t span_end);
void squid_shift_out_of_range(uint32_t span_start, uint32_t span_end);
void squid_str_split_empty_sep(uint32_t span_start, uint32_t span_end);
void squid_spawn_process_empty_argv(uint32_t span_start, uint32_t span_end);
void squid_spawn_process_failed(uint32_t span_start, uint32_t span_end);
void squid_contract_violation(int32_t kind, uint32_t start, uint32_t end);

void squid_print(const char* ptr, int64_t len);
void squid_print_i64(int64_t n);
int64_t squid_now(void);
int32_t squid_str_eq(const char* a, int64_t alen, const char* b, int64_t blen);
int64_t squid_str_len(const char* ptr, int64_t len);
int64_t squid_str_at(const char* ptr, int64_t len, int64_t i, uint32_t span_start, uint32_t span_end);
SquidStr squid_int_to_str(SquidAllocator* a, int64_t n, uint32_t span_start, uint32_t span_end);
SquidStr squid_str_concat(
    SquidAllocator* a,
    const char* x,
    int64_t xlen,
    const char* y,
    int64_t ylen,
    uint32_t span_start,
    uint32_t span_end
);
SquidStr squid_str_slice(
    SquidAllocator* a,
    const char* s,
    int64_t len,
    int64_t start,
    int64_t end,
    uint32_t span_start,
    uint32_t span_end
);
void squid_str_free(SquidAllocator* a, const char* s, int64_t len);
int32_t squid_str_starts_with(const char* s_ptr, int64_t s_len, const char* p_ptr, int64_t p_len);
int32_t squid_str_ends_with(const char* s_ptr, int64_t s_len, const char* p_ptr, int64_t p_len);
int64_t squid_str_index_of(const char* s_ptr, int64_t s_len, const char* n_ptr, int64_t n_len);
int64_t squid_str_hash(const char* s_ptr, int64_t s_len);
int64_t squid_str_to_int(const char* s_ptr, int64_t s_len, int32_t* out_tag);
double squid_str_to_float(const char* s_ptr, int64_t s_len, int32_t* out_tag);
double squid_float_inf(void);
double squid_float_neg_inf(void);
double squid_float_nan(void);
int64_t squid_str_codepoint_at(const char* s_ptr, int64_t s_len, int64_t byte_idx, int32_t* out_present);
int64_t squid_str_codepoint_byte_count(const char* s_ptr, int64_t s_len, int64_t byte_idx);
int32_t squid_str_is_valid_utf8(const char* s_ptr, int64_t s_len);
int64_t squid_str_codepoint_count(const char* s_ptr, int64_t s_len);
SquidVecHeader* squid_str_split(
    SquidAllocator* a,
    const char* src_ptr,
    int64_t src_len,
    const char* sep_ptr,
    int64_t sep_len,
    uint32_t span_start,
    uint32_t span_end
);
SquidStr squid_read_file(
    SquidAllocator* a,
    const char* path,
    int64_t pathlen,
    int32_t* out_fs_tag,
    uint32_t span_start,
    uint32_t span_end
);
void squid_write_file(
    SquidAllocator* a,
    const char* path,
    int64_t pathlen,
    const char* contents,
    int64_t contents_len,
    int32_t* out_fs_tag,
    uint32_t span_start,
    uint32_t span_end
);
int64_t squid_spawn_process(
    SquidAllocator* a,
    SquidVecHeader* argv_vec,
    uint32_t span_start,
    uint32_t span_end
);

SquidVecHeader* squid_vec_new(SquidAllocator* a, int64_t elem_size, uint32_t span_start, uint32_t span_end);
void squid_vec_push(SquidVecHeader* h, const void* elem_in, uint32_t span_start, uint32_t span_end);
int32_t squid_vec_get(SquidVecHeader* h, int64_t i, void* out_buf);
int64_t squid_vec_len(SquidVecHeader* h);
void squid_vec_free(SquidVecHeader* h);

SquidHashMapHeader* squid_hashmap_new(
    SquidAllocator* a,
    int64_t key_size,
    int64_t value_size,
    int32_t key_kind,
    uint32_t span_start,
    uint32_t span_end
);
void squid_hashmap_insert(
    SquidHashMapHeader* h,
    const void* key_in,
    const void* value_in,
    uint32_t span_start,
    uint32_t span_end
);
int32_t squid_hashmap_get(SquidHashMapHeader* h, const void* key_in, void* out_buf);
int64_t squid_hashmap_len(SquidHashMapHeader* h);
void squid_hashmap_free(SquidHashMapHeader* h);

#endif
