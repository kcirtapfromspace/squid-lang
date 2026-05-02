# Squid Collections

Phase 10 adds compiler-known opaque collection handles:

- `Vec(T)`
- `HashMap(K, V)`

They are stdlib builtin types, not source-defined enums. `Vec` and `HashMap`
are reserved names; user declarations with either name produce
`TYP_DECL_REDECLARED` with `reserved_by_stdlib=true`.

## Surface

Collections are constructed and operated on through generic builtins:

| Builtin | Effects | Notes |
|---|---|---|
| `vec_new<T>(a: allocator) -> Vec(T)` | `!alloc` | creates an empty vector |
| `vec_push<T>(v: Vec(T), x: T) -> unit` | `!alloc` | appends to `v` |
| `vec_get<T>(v: Vec(T), i: i64) -> Option(T)` | none | returns `Option.none` when out of bounds |
| `vec_len<T>(v: Vec(T)) -> i64` | none | current length |
| `vec_free<T>(v: Vec(T)) -> unit` | `!alloc` | frees the vector handle and backing storage |
| `hashmap_new<K, V>(a: allocator) -> HashMap(K, V)` | `!alloc` | creates an empty map |
| `hashmap_insert<K, V>(m: HashMap(K, V), k: K, v: V) -> unit` | `!alloc` | inserts or overwrites |
| `hashmap_get<K, V>(m: HashMap(K, V), k: K) -> Option(V)` | none | returns `Option.none` when absent |
| `hashmap_len<K, V>(m: HashMap(K, V)) -> i64` | none | number of occupied keys |
| `hashmap_free<K, V>(m: HashMap(K, V)) -> unit` | `!alloc` | frees the map handle and backing storage |

`HashMap` keys are restricted to `i64` and `str` in Phase 10. Unsupported
concrete keys produce `TYP_HASHMAP_UNSUPPORTED_KEY`. Generic key checks are
deferred until instantiation.

Equality on collection handles is not supported. `==` and `!=` reject
`Vec(_)`, `HashMap(_, _)`, and types that recursively contain collections with
`TYP_EQ_UNSUPPORTED_COLLECTION`.

`main` may not accept or return collection handles. This matches the v0 ABI rule
that `main` is `fn main() -> i64` plus optional effects.

## Handle Semantics

`Vec(T)` and `HashMap(K, V)` are single-word opaque heap handles. Copying a
handle aliases the same collection state:

```squid
let a: Vec(i64) = vec_new(c_allocator())
let b = a
vec_push(b, 1)
let n = vec_len(a) // 1
```

The type system does not track handle ownership. These operations are undefined
behavior in Phase 10:

- Freeing the same handle twice.
- Using a handle after `vec_free` or `hashmap_free`.
- Using one alias after freeing another alias to the same handle.

## Runtime ABI

Compiled code links with `runtime/squid_runtime.c`, which exports:

```c
void* squid_vec_new(SquidAllocator* a, int64_t elem_size, uint32_t start, uint32_t end);
void squid_vec_push(void* handle, const void* value_ptr, uint32_t span_start, uint32_t span_end);
int32_t squid_vec_get(void* handle, int64_t index, void* out_ptr);
int64_t squid_vec_len(void* handle);
void squid_vec_free(void* handle);

void* squid_hashmap_new(SquidAllocator* a, int64_t key_size, int64_t value_size,
                        int32_t key_kind, uint32_t start, uint32_t end);
void squid_hashmap_insert(void* handle, const void* key_ptr, const void* value_ptr,
                          uint32_t span_start, uint32_t span_end);
int32_t squid_hashmap_get(void* handle, const void* key_ptr, void* out_ptr);
int64_t squid_hashmap_len(void* handle);
void squid_hashmap_free(void* handle);
```

`squid_vec_push` and `squid_hashmap_insert` take span args so the runtime
can route alloc-failure traps through `squid_alloc_failed(start, end)` with
the originating Squid source position.

The LLVM backend passes byte sizes for concrete element/key/value payloads.
`squid_vec_get` and `squid_hashmap_get` return `1` on hit and `0` on miss; the
caller wraps that result as `Option.some` or `Option.none`.

## Hashing

`HashMap(i64, V)` uses the `i64` value as the hash seed.

`HashMap(str, V)` uses 64-bit FNV-1a over the exact byte slice:

- offset basis: `14695981039346656037` (`0xcbf29ce484222325`)
- prime: `1099511628211` (`0x100000001b3`)
- update: `hash = (hash ^ byte) * prime` modulo `2^64`

The runtime uses open addressing with linear probing and grows before crossing
a 75% load factor.

## Allocator Realloc

Phase 10 extends the C allocator ABI from Phase 6. `SquidAllocator` now has:

```c
void* (*alloc)(int64_t size);
void (*free)(void* ptr);
void* (*realloc)(void* ptr, int64_t old_size, int64_t new_size);
```

This is a breaking runtime ABI change for embedders that provide their own
allocator object. The bundled `c_allocator()` singleton wires `realloc` to
libc `realloc`.

## String Keys

Hash maps store the `SquidStr` descriptor (pointer + length) for `str` keys, NOT
a copy of the byte contents. Subsequent `hashmap_get` and probe operations
dereference the stored pointer to compare bytes (via `memcmp`). The map does not
own and does not free key string contents.

**Caller responsibility**: the bytes a `str` key references must outlive every
operation that may touch the map (including grows, gets, and inserts that probe
past the key). Freeing or overwriting a key's underlying buffer while the map
still holds the descriptor is undefined behavior — the next `hashmap_get` or
rehash will dereference freed or stale memory.

This matches Phase 6's `str_free` ownership stance: lifetimes are documented,
not type-system-enforced. A future phase that introduces ownership tracking can
revisit.

## Zero-Sized Types

`Vec(unit)` tracks `len` without allocating an element buffer.

`HashMap(K, unit)` stores keys and occupancy metadata, but skips value-buffer
allocation. `hashmap_get` still returns `Option(unit)`.

## Future Additions

Phase 10 keeps allocation failures fail-fast through `runtime error:
alloc_failed`. Result-returning variants are reserved as additive future API:

- `vec_try_push`
- `hashmap_try_insert`
