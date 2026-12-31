# Notes on the reader and the lowering

`python3 tests/native_read.py` runs everything (`NATIVE_STEP=ir` for the way through the IR, `k` is the tree alone).
SQUIDC names the compiler that makes the C.

- `native_read.sq`: K, a typed tree, and what reads the C of `codegen.sq` into it. `read(text)` from `// types` on.
- `native_print.sq`: K as C with nothing left to decide.
- `native_lower.sq`: `lower(unit)` gives an `ir.Module`, or the reason why not.
- `native_check.sq`: `check(module)` lists what breaks a rule; `text(module, may)` is the module as C.
- `native_protos.sq`: every function and variable of the runtime that a program can reach. `tools/native_protos.py` writes
  it from `squid.h`, `squid.c` and the modules. Run it after a change there. `--check` fails if the file is out of date, and
  so does the part `layouts` of the test. The tool also fails if the library names an `extern` that it found no declaration
  for. Types and their fields are still by hand in `native_read.sq` (`RUNTIME`); `layouts` compares them with cc.

## For the runner

- `Module.init` is `init_constants`. `Module.main` is what is left of C's `main` without `sq_confine`, `sq_start`,
  `init_constants`, `sq_leaks_from_here` and `sq_finish`: no parameters, a word as the exit code, already 0 to 255.
  A program of tests gives what `sq_run_tests` gives. C calls no `sq_finish` after that, though calling it does no harm
  when leaks are not counted.
- `sq_may` is not in the module. It is in `Unit.may`.
- Imports are the names below. `c:NAME` is a function in C that a package brings: the lowering makes a call of it, and no
  runner has it. Such a program has to go by way of C, so look for the prefix. The same is true for the optional modules
  (`sqx_http_`, `sqx_ws_`, `sqx_postgres_`, `sqx_sqlite_`, `sqx_gzip_`, `sqx_net__tls`), if the runner leaves them out.
- Two of them are in no runtime file. `sq_set_site(s)` does `sq_site = s`, as each thread has its own.
  `sq_main_error(text, len)` does `fprintf(stderr, "error: %.*s\n", (int)len, text)`, without flushing `stdout`: the
  module calls `sq_flush(0)` before.
- `sq_block` and `sq_block_free` are macros or inline, depending on `SQ_LEAKS`, and `sq_vec_drop` and its kind are static
  inline: the runner needs one body for each.
- An `SqLock` has 112 bytes here, which is right for a Mac. `Mutex` values lie behind it, so on another system the number has to
  change, or the runner has to make room.

## How the lowering uses the interface

- A struct of up to 16 bytes is one or two words, whatever is in it. C puts a struct of floats elsewhere, so none of the
  program's own structs may go to C. That is checked: the lowering refuses it. It never happened in 330 programs. C calls
  closures of the program in `http.c`, `proc.c`, `task.c` and `ws.c`, and hands over only its own types there (`SqStr`,
  pointers, numbers). Nothing checks this.
- `Pass.memory(_, _, true)` is given for something made for this call, and for a struct whose address nobody has if the
  callee never writes its parameters. Functions of the runtime always get a copy.
- A struct of more than 16 bytes that a function gives is often made in the caller's room. Then `give(memory(r, ..))` has the
  register of `Func.result`: a back end can leave out that copy.
- Struct copies in words may load and store 8 bytes at an address that is only aligned to 4. Both machines allow it.
- `sq_vec_len` in C also stops for more than 2^58 elements, which is there for the C compiler. That is left out.
- Every block is written, also those of a branch that nobody takes, and what cannot be reached from the first is left out at
  the end. To leave out such a branch at once is wrong if there is a label in it.
- A register that is written on every way on which it is read, but in a manner that only a flag of the program knows, starts
  with 0. So `check` can hold everyone to the rule that nothing is read before it is written.

## What is wrong or missing in `native_ir.sq`

1. `Take.memory` does not say how large the struct is. Nobody needs it for the call, but `check` cannot compare it with
   what the callee gives, and the C printer has to look at the slot.
2. It says nothing about who extends a narrow number that comes from C. Apple's arm64 extends to 32 bits only, others not at
   all. The back end does it now for every `small` in `params` and in `Take`; it should say so.
3. There is no call with an open list of arguments, so `fprintf` in `main` needs `sq_main_error`.
4. There is no address for a variable that each thread has for itself, so `sq_site = &S4` is a call. 330 programs have it
   6,159 times, the compiler 45 times.
5. `Module` has no `may`, and does not say what `init` and `main` are to do.
6. `Func` cannot say that it must keep a frame for traces (`SQ_MINE`). A back end that does not inline does not need it.
7. There is no choice between two registers without a jump. `sq_vec_len`, minimum and maximum would use it.

## Proposals for the C of `codegen.sq`

None of them is needed. Each would take a special case out of the reader.

1. `sq_set_site(&S4)` in place of `sq_site = &S4`.
2. A function `sq_main_error(SqStr)` in the runtime in place of `fflush` and `fprintf` in `main`.
3. `sq_vec_put(&v, &x, t, sizeof x)` in place of the macro `sqx_Vec_push`.
4. Variables that are written behind a flag (`int64_t t2; bool t3 = false; ...`) could start with 0. C compilers drop what
   is not needed.
5. The order in which C works out both sides of `*place = value` and the arguments of a call is open. The tree goes from left to
   right. No program was found where it matters.

## What is refused

Nothing in the programs of `tests/run`, the library, the guide, the random ones and the compiler. What can still be:

`_Generic`, statement expressions, `volatile`, atomics, `memcpy`, `float`, assembly, commas and assignments inside of
expressions, cases that fall through, a choice between structs, names and signatures that it does not know. The part `rows` of the
test has one program for each. The lowering refuses a struct of the program for a function in C, a variable for each thread other
than `sq_site`, `fprintf` in another form than that of `main`, and functions without a body.

## Imports

All that 330 programs need, 17 variables and 273 functions. The names of the parameters are those of the runtime.

```c
bool sq_rejected;
bool sq_threads;
const SqSite *sq_failed_at;
const SqType sq_t_bool;
const SqType sq_t_f64;
const SqType sq_t_fn;
const SqType sq_t_handle;
const SqType sq_t_i16;
const SqType sq_t_i32;
const SqType sq_t_i64;
const SqType sq_t_i8;
const SqType sq_t_str;
const SqType sq_t_u16;
const SqType sq_t_u32;
const SqType sq_t_u64;
const SqType sq_t_u8;
const SqType sq_t_unit;

void *sq_block(size_t n);
void sq_block_free(void *block, size_t n);
bool sq_bytes_eq(const char *a, const char *b, size_t n);
void sq_draw(void *p, const SqType *t, int depth);
int sq_flush(int code);
void sq_fn_drop(SqFn f);
void sq_free_deep(void *block, void (*free_block)(void *, const SqType *), const SqType *t);
void sq_handle_drop(SqHandle *p);
uint64_t sq_hash_bytes(const void *p, size_t n, uint64_t seed);
uint64_t sq_hash_u64(uint64_t x, uint64_t h);
void sq_input(const char *name, const void *p, const SqType *t);
void sq_main_error(const char *text, int64_t len);
void *sq_map_at(const SqMap *m, const void *key, const SqType *k, const SqSite *site);
void sq_map_drop(SqMap *m, const SqType *k, const SqType *v);
bool sq_map_eq(const SqMap *a, const SqMap *b, const SqType *k, const SqType *v);
int64_t sq_map_find(const SqMap *m, const void *key, const SqType *k);
void *sq_map_mut(SqMap **m, const void *key, const SqType *k, const SqType *v, const SqSite *site);
void sq_map_set(SqMap **m, int64_t i, void *value, const SqType *k, const SqType *v);
bool sq_next_char(SqStr s, int64_t *at, SqStr *out);
bool sq_next_line(SqStr s, int64_t *at, SqStr *out);
bool sq_next_part(SqStr s, SqStr separator, int64_t *at, SqStr *out);
bool sq_next_word(SqStr s, int64_t *at, SqStr *out);
void sq_record(void);
bool sq_release(SqHdr *h);
void sq_retain(SqHdr *h);
int sq_run_tests(const SqTest *tests, int n);
void sq_set_site(const SqSite *s);
void sq_show(SqStr *b, const void *p, const SqType *t, bool inner);
void sq_show_f64(SqStr *b, double x);
void sq_show_i64(SqStr *b, int64_t n);
void sq_show_u64(SqStr *b, uint64_t n);
void sq_str_append(SqStr *s, SqStr t);
int sq_str_cmp(SqStr a, SqStr b);
SqStr sq_str_concat(SqStr a, SqStr b);
SqStr sq_str_concat_all(int n, const SqStr *parts);
void sq_str_drop(SqStr s);
SqStr sq_str_room(int64_t n);
void sq_test_fail(SqStr msg);
_Noreturn void sq_trap(const SqSite *site, const char *what);
_Noreturn void sq_trap_convert(const SqSite *site, const char *to);
_Noreturn void sq_trap_index(const SqSite *site, int64_t i, int64_t len);
bool sq_unique(const SqHdr *h);
void sq_vec_drop(SqVec *v, const SqType *t);
bool sq_vec_eq(const SqVec *a, const SqVec *b, const SqType *t);
void sq_vec_extend_part(SqVec **v, const SqVec *more, int64_t from, int64_t to, const SqType *t, const SqSite *site);
uint64_t sq_vec_hash(const SqVec *v, const SqType *t, uint64_t h);
void sq_vec_make(SqVec **v, int64_t extra, const SqType *t);
SqVec *sq_vec_with(int64_t cap, const SqType *t);
int64_t sqx_HashMap__slot(SqMap *m, const void *key, const SqType *k, const SqType *v);
void sqx_HashMap__take(void *out, SqMap **mp, int64_t s, const SqType *k, const SqType *v);
void sqx_HashMap__value(void *out, SqMap *m, int64_t s, const SqType *k, const SqType *v);
void sqx_HashMap_clear(SqMap **m, const SqType *k, const SqType *v);
bool sqx_HashMap_contains(SqMap *m, const void *key, const SqType *k, const SqType *v);
void sqx_HashMap_insert(SqMap **m, void *key, void *value, const SqType *k, const SqType *v);
SqMap *sqx_HashMap_new(const SqType *k, const SqType *v);
void sqx_Vec__reorder(SqVec **v, SqVec *order, const SqType *t);
void sqx_Vec_clear(SqVec **v, const SqType *t);
void sqx_Vec_extend(SqVec **v, SqVec *more, const SqType *t);
SqVec *sqx_Vec_filled(int64_t n, const void *x, const SqType *t, const SqSite *site);
void sqx_Vec_insert(SqVec **v, int64_t i, void *x, const SqType *t, const SqSite *site);
void sqx_Vec_remove(void *out, SqVec **v, int64_t i, const SqType *t, const SqSite *site);
void sqx_Vec_reserve(SqVec **v, int64_t n, const SqType *t, const SqSite *site);
void sqx_Vec_reverse(SqVec **v, const SqType *t);
SqVec *sqx_Vec_slice(SqVec *v, int64_t from, int64_t to, const SqType *t, const SqSite *site);
void sqx_Vec_sort(SqVec **v, const SqType *t);
void sqx_Vec_swap(SqVec **v, int64_t i, int64_t j, const SqType *t, const SqSite *site);
void sqx_Vec_truncate(SqVec **v, int64_t n, const SqType *t);
void sqx__exchange(SqVec **a, SqVec **b, const SqType *t);
SqStr sqx__from_bytes(SqVec *v);
SqVec *sqx__order_by(SqVec *keys, const SqType *t);
bool sqx__plain(SqVec *all, const SqType *t);
int64_t sqx__search_filter(SqStr s, int64_t i, SqVec *sets, const SqSite *site);
bool sqx__search_parallel(void);
void sqx__search_reserve(SqStr *out, int64_t n);
int64_t sqx__search_scan(SqStr s, int64_t i, SqVec *first, const SqSite *site);
bool sqx__utf8_ok(SqVec *v);
int64_t sqx_bytes_same(const SqVec *a, int64_t i, const SqVec *b, int64_t j, int64_t max, const SqSite *site);
uint32_t sqx_bytes_u32_le(const SqVec *v, int64_t at, const SqSite *site);
uint64_t sqx_bytes_u64_le(const SqVec *v, int64_t at, const SqSite *site);
SqStr sqx_env__cwd(void);
bool sqx_env__get(SqStr name, SqStr *out);
SqMap *sqx_env_all(void);
SqVec *sqx_env_args(void);
SqStr sqx_env_program(void);
void sqx_eprint(const void *x, const SqType *t);
double sqx_f64_abs(double x);
double sqx_f64_acos(double x);
double sqx_f64_asin(double x);
double sqx_f64_atan(double x);
double sqx_f64_atan2(double y, double x);
double sqx_f64_ceil(double x);
double sqx_f64_cos(double x);
double sqx_f64_exp(double x);
double sqx_f64_floor(double x);
bool sqx_f64_is_finite(double x);
double sqx_f64_ln(double x);
double sqx_f64_log10(double x);
double sqx_f64_log2(double x);
double sqx_f64_pow(double x, double y);
double sqx_f64_rem(double x, double y);
double sqx_f64_round(double x);
double sqx_f64_sin(double x);
double sqx_f64_sqrt(double x);
double sqx_f64_tan(double x);
SqStr sqx_f64_to_fixed(double x, int64_t digits);
double sqx_f64_trunc(double x);
int32_t sqx_fs__atomic(SqStr path, SqVec *v);
SqHandle *sqx_fs__file(SqStr path, int64_t mode, int32_t *e);
int64_t sqx_fs__kind(int32_t e);
int32_t sqx_fs__path(SqStr path, SqStr other, int64_t op, SqStr *out);
int32_t sqx_fs__read(SqHandle *h, int64_t limit, bool line, SqVec **out);
SqStr sqx_fs__reason(int32_t e);
int32_t sqx_fs__seek(SqHandle *h, int64_t to);
int32_t sqx_fs__stat(SqStr path, int64_t *size, double *time, int64_t *kind);
int32_t sqx_fs__store(SqStr path, SqVec *v, bool append);
int32_t sqx_fs__sync(SqHandle *h);
int32_t sqx_fs__tree(SqStr path, int64_t mode, SqVec **out);
int32_t sqx_fs__write(SqHandle *h, SqVec *v);
bool sqx_fs_is_executable(SqStr path);
int64_t sqx_gzip__unpack(SqVec *data, int64_t limit, SqVec **result);
SqVec *sqx_gzip_compress(SqVec *data);
bool sqx_hash_constant_time_eq(SqVec *a, SqVec *b);
SqVec *sqx_hash_sha1(SqVec *data);
SqVec *sqx_hash_sha256(SqVec *data);
SqHandle *sqx_http__listen(SqStr host, int64_t *port, int64_t threads, int64_t limit, double idle, int64_t *code);
SqStr sqx_http__message(int64_t e);
SqHandle *sqx_http__reply(int64_t status, SqVec *fields, SqVec *body, const SqType *t);
SqHandle *sqx_http__reply_takeover(int64_t status, SqVec *fields, SqHandle *takeover, const SqType *t);
int64_t sqx_http__run(SqHandle *h, SqVec *fields, SqFn handler, const SqType *t);
int64_t sqx_http__send(SqStr url, SqStr method, SqVec *headers, SqVec *body, double timeout, bool follow, int64_t limit, SqVec **fields, SqVec **data, SqStr *message, const SqType *t);
void sqx_http__stop(SqHandle *h);
SqHandle *sqx_http__stream(SqFn fn);
bool sqx_http__stream_wait(SqHandle *h, double seconds);
int64_t sqx_http__stream_write(SqHandle *h, SqVec *bytes);
int64_t sqx_i64_wrapping_add(int64_t a, int64_t b);
int64_t sqx_i64_wrapping_mul(int64_t a, int64_t b);
int64_t sqx_i64_wrapping_sub(int64_t a, int64_t b);
bool sqx_io__read(bool line, int64_t max, SqVec **out);
bool sqx_io_flush(void);
bool sqx_io_is_ready(void);
bool sqx_io_is_terminal(void);
bool sqx_io_write_bytes(SqVec *v);
bool sqx_io_write_error(SqVec *v);
bool sqx_io_write_pipe(SqVec *v);
int64_t sqx_json__decode(SqStr text, SqVec **out, SqStr *msg, SqStr *path, const SqType *t);
SqStr sqx_json__encode(const void *p, bool pretty, const SqType *t);
void sqx_line_bool(SqLine *b, bool x);
void sqx_line_end(SqLine *b);
void sqx_line_f64(SqLine *b, double x);
void sqx_line_i64(SqLine *b, int64_t n);
void sqx_line_str(SqLine *b, SqStr s);
void sqx_line_u64(SqLine *b, uint64_t n);
SqStr sqx_native_compile(SqStr dir, SqStr code, SqVec *flags, SqVec *libs);
SqHandle *sqx_net__accept(SqHandle *h, int64_t *code, SqStr *peer);
int64_t sqx_net__close(SqHandle *h);
int64_t sqx_net__line(SqHandle *h, int64_t limit, SqStr *line);
SqStr sqx_net__message(int64_t);
SqHandle *sqx_net__open(SqStr host, int64_t *port, double timeout, bool server, int64_t *code, SqStr *peer);
int64_t sqx_net__read(SqHandle *h, int64_t limit, SqVec **data);
int64_t sqx_net__timeout(SqHandle *h, double seconds);
SqHandle *sqx_net__tls(SqStr host, int64_t port, double timeout, SqStr ca, SqStr server, int64_t *code, SqStr *peer, SqStr *error);
int64_t sqx_net__write(SqHandle *h, SqVec *data);
_Noreturn void sqx_panic(SqStr s, const SqSite *site);
_Noreturn void sqx_panic_above(SqStr s);
SqHandle *sqx_postgres__open(SqStr url, int64_t connections, double wait, double timeout, bool prepared, SqStr *code, SqStr *msg);
bool sqx_postgres__run(SqHandle *h, SqStr sql, SqVec *params, int64_t mode, SqVec **rows, int64_t *changed, SqStr *code, SqStr *msg, const SqType *param_t, const SqType *row_t);
int64_t sqx_postgres__tx_begin(SqHandle *h, SqStr *sql_out, SqStr *code, SqStr *msg);
bool sqx_postgres__tx_commit(SqHandle *h, int64_t depth, SqStr *code, SqStr *msg);
void sqx_postgres__tx_rollback(SqHandle *h, int64_t depth);
void sqx_print(const void *x, const SqType *t);
int32_t sqx_proc__attach(SqVec *argv, SqVec *vars, bool change, SqStr cwd, bool filter, SqFn f, int64_t *code, int64_t *sig);
SqStr sqx_proc__reason(int32_t e);
int32_t sqx_proc__replace(SqVec *argv);
int32_t sqx_proc__run(SqVec *argv, SqVec *vars, bool change, SqStr cwd, SqStr input, double timeout, bool lines, SqFn callback, int64_t *code, SqVec **out, SqVec **err);
bool sqx_proc__timeout(int32_t e);
bool sqx_proc_catch_stop(void);
_Noreturn void sqx_proc_exit(int64_t code);
int64_t sqx_proc_pid(void);
bool sqx_proc_stopping(void);
bool sqx_proc_wait_stop(double seconds);
bool sqx_rand__word(uint64_t *seed);
SqVec *sqx_rand_bytes(int64_t n);
int64_t sqx_sqlite__id(SqHandle *h);
void sqx_sqlite__lock(SqHandle *h);
SqHandle *sqx_sqlite__open(SqStr path, int64_t *code, SqStr *msg);
int64_t sqx_sqlite__run(SqHandle *h, SqStr sql, SqVec *params, int64_t mode, SqVec **rows, int64_t *changed, SqStr *msg, const SqType *param, const SqType *t);
void sqx_sqlite__unlock(SqHandle *h);
int64_t sqx_str__char_len(SqStr s, int64_t i);
int64_t sqx_str__find(SqStr s, SqStr p, int64_t from);
int64_t sqx_str__find_last(SqStr s, SqStr p);
double sqx_str__float(SqStr s);
bool sqx_str__is_float(SqStr s);
bool sqx_str__is_uint(SqStr s);
bool sqx_str__parse_int(SqStr s, int64_t *out);
uint64_t sqx_str__uint(SqStr s);
SqVec *sqx_str_bytes(SqStr s);
uint32_t sqx_str_code_at(SqStr s, int64_t i, const SqSite *site);
int64_t sqx_str_count_chars(SqStr s);
bool sqx_str_ends_with(SqStr s, SqStr p);
SqStr sqx_str_from_code(uint32_t c);
SqStr sqx_str_from_utf8_lossy(SqVec *v);
SqVec *sqx_str_lines(SqStr s);
SqStr sqx_str_lower(SqStr s);
SqStr sqx_str_part(SqStr s, int64_t from, int64_t to, const SqSite *site);
SqStr sqx_str_repeat(SqStr s, int64_t times, const SqSite *site);
SqStr sqx_str_replace(SqStr s, SqStr p, SqStr with);
SqStr sqx_str_slice(SqStr s, int64_t from, int64_t to, const SqSite *site);
bool sqx_str_starts_with(SqStr s, SqStr p);
SqStr sqx_str_trim(SqStr s);
SqStr sqx_str_trim_end(SqStr s);
SqStr sqx_str_trim_start(SqStr s);
SqStr sqx_str_upper(SqStr s);
SqVec *sqx_str_words(SqStr s);
SqHandle *sqx_task__channel(int64_t room, SqVec *shape, const SqType *t);
void sqx_task__close(SqHandle *h);
SqHandle *sqx_task__event(void);
void sqx_task__join(SqHandle *h, const SqSite *site);
void sqx_task__lock(SqHandle *h, const SqSite *site);
SqHandle *sqx_task__mutex(void *x, const SqType *t);
bool sqx_task__receive(SqHandle *h, double seconds, SqVec **out, const SqType *t);
bool sqx_task__send(SqHandle *h, const void *x, const SqType *t);
void sqx_task__set(SqHandle *h);
SqHandle *sqx_task__spawn(SqFn f, const SqSite *site);
void sqx_task__unlock(SqHandle *h);
bool sqx_task__wait(SqHandle *h, double seconds);
int64_t sqx_task_cores(void);
bool sqx_term__begin(void);
bool sqx_term__end(void);
bool sqx_term__read(int64_t ms, SqVec **out);
bool sqx_term__size(int64_t *w, int64_t *h);
bool sqx_term_full_screen(void);
bool sqx_term_resized(void);
double sqx_time_monotonic(void);
double sqx_time_now(void);
int64_t sqx_time_now_ms(void);
void sqx_time_sleep(double seconds);
uint32_t sqx_u32_wrapping_add(uint32_t a, uint32_t b);
uint32_t sqx_u32_wrapping_mul(uint32_t a, uint32_t b);
uint32_t sqx_u32_wrapping_sub(uint32_t a, uint32_t b);
int64_t sqx_u64_count_ones(uint64_t a);
int64_t sqx_u64_leading_zeros(uint64_t a);
SqStr sqx_u64_to_hex(uint64_t n);
int64_t sqx_u64_trailing_zeros(uint64_t a);
uint64_t sqx_u64_wrapping_add(uint64_t a, uint64_t b);
uint64_t sqx_u64_wrapping_mul(uint64_t a, uint64_t b);
uint64_t sqx_u64_wrapping_sub(uint64_t a, uint64_t b);
void sqx_ws__append_masked(SqVec **out, SqVec *payload, SqVec *mask);
int64_t sqx_ws__buf_available(SqHandle *h);
int64_t sqx_ws__buf_find_head(SqHandle *h, int64_t limit);
bool sqx_ws__buf_take(SqHandle *h, int64_t n, SqVec **out);
SqHandle *sqx_ws__connect_tcp(SqStr host, int64_t port, double timeout, SqStr *err);
SqHandle *sqx_ws__connect_tls(SqStr url, double timeout, SqStr ca, SqStr *err);
void sqx_ws__connected(SqHandle *h);
void sqx_ws__drop_rest(SqHandle *h);
int64_t sqx_ws__flags(SqHandle *h);
void sqx_ws__in_message(SqHandle *h, bool yes);
bool sqx_ws__late(SqHandle *h);
void sqx_ws__linger(SqHandle *h, bool reading);
void sqx_ws__mark_close_received(SqHandle *h);
void sqx_ws__mark_failed(SqHandle *h);
void sqx_ws__mask_in_place(SqVec **data, SqVec *mask);
void sqx_ws__pong(SqHandle *h, SqVec *frame);
SqVec *sqx_ws__random(int64_t n);
int64_t sqx_ws__raw_fill(SqHandle *h, SqStr *err);
bool sqx_ws__raw_write(SqHandle *h, SqVec *data, SqStr *err);
void sqx_ws__read_begin(SqHandle *h);
void sqx_ws__read_lock(SqHandle *h);
void sqx_ws__read_unlock(SqHandle *h);
bool sqx_ws__send_close(SqHandle *h, SqVec *frame, SqStr *err);
void sqx_ws__shutdown(SqHandle *h);
SqHandle *sqx_ws__takeover(double ping_every, double ping_timeout, SqFn fn);
void sqx_ws__write_lock(SqHandle *h);
void sqx_ws__write_unlock(SqHandle *h);
```
