# Squid Effects

Squid effects remain explicit in user-written function signatures:

```squid
fn save(a: allocator, path: str, contents: str) !fs !alloc -> unit {
    let _ = write_file(a, path, contents)
}
```

Phase 17 adds effect polymorphism only for compiler-synthesized stdlib helper
callback parameters. There is no user-facing syntax for this marker.

For an effect-polymorphic stdlib helper call, the call site's effect set is:

```text
helper declared effects union callback effects
```

Examples:

```squid
vec_map(a, v, |x: i64| x + 1)
```

The callback is pure, so the call requires only `vec_map`'s declared `!alloc`.

```squid
vec_each(v, |x: i64| print(int_to_str(a, x)))
```

`vec_each` declares no static effects, so the call requires the callback's
`!alloc !io`.

User functions still declare concrete effect sets. A user-written higher-order
function that takes `fn(T) -> U` accepts exactly that function type's declared
effects; it is not effect-polymorphic in v0.
