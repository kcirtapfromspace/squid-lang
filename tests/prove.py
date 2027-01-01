#!/usr/bin/env python3
"""`squidc prove`: what it must prove, and what it must not."""
import json, os, pathlib, subprocess, tempfile
from prover import prover

SQUIDC = prover()
PRELUDE = """import "std/bytes"
import "std/env"
import "std/io"
trusted fn read_one() -> i64 { io.read(1)[0].to_i64() }
fn wrapper() -> i64 ensures result >= 0 {
    let f = read_one
    f()
}
fn around(b: bool) -> i64 ensures result >= 0 { if b { via() } else { read_one() } }
fn via() -> i64 ensures result >= 0 { around(false) }
struct P { x: i64 }
struct Box { ps: Vec(P) }
struct Tiny { x: u8 }
struct Node { next: [i64;2] }
struct Pair { xs: [i64;2] }
const END = 2
fn P.reset(mut self: P) { self.x = 0 }
fn change(mut x: i64) { x = 2 }
fn idle(mut x: i64) { }
fn climb(mut x: i64, n: i64) {
    x = 2
    if n > 0 { climb(mut x, n - 1) }
}
fn drain(mut xs: Vec(i64)) !alloc {
    if xs.is_empty() { return }
    let _ = xs.pop()
    drain(mut xs)
}
fn set_one(mut x: i64) -> i64 {
    x = 1
    x
}
fn identity<T>(x: T) -> T { x }
fn need(x: i64) requires x > 0 { }
fn down(n: i64) -> i64 { if n <= 0 { 0 } else { down(n - 1) } }
"""

# A fragment of the diagnostic, the arguments, why it fails, and the function.
POST = "ensures"
INDEX = "index"
KEY = "key"
OVER = "overflow"
CUT = "character"
BAD = [
    ("slice", "[1, 2, 3, 4], 0", "eight bytes with four asked for", "fn eight(a: Vec(u8), i: i64) -> u64 requires i >= 0 && i + 4 <= a.len() { bytes.u64_le(a, i) }"),
    ("slice", "3", "writes four bytes with three asked for", "fn four(i: i64) !alloc requires i >= 0 && i <= 3 { let a: Vec(u8) = [1, 2, 3, 4, 5, 6]; bytes.set_u32_le(mut a, i, 7) }"),
    (POST, "", "bytes written over are not as before", "fn written_over() !alloc -> i64 ensures result == 1 { let a: Vec(u8) = [1, 2, 3, 4]; bytes.set_u32_le(mut a, 0, 7); a[0].to_i64() }"),
    ("slice", "[1], 0", "compares from past the end", "fn past(a: Vec(u8), i: i64) -> i64 requires i >= 0 && i < a.len() { bytes.same(a, i, a, i + 2, 9) }"),
    (POST, "[1, 1]", "may compare fewer than asked", "fn fewer(a: Vec(u8)) -> i64 ensures result == 9 { bytes.same(a, 0, a, 0, 9) }"),
    (POST, "", "trusted callback", "fn different() -> bool ensures result { wrapper() == wrapper() }"),
    (POST, "", "cycle hides trusted call", "fn cycle() -> bool ensures result { let _ = around(false); via() == via() }"),
    (POST, "true", "right side changes state", "fn and_side(b: bool) -> i64 ensures result == 0 { let x = 0; let _ = b && { x = 1; true }; x }"),
    (POST, "true", "right side skipped", "fn or_side(b: bool) -> i64 ensures result == 1 { let x = 0; let _ = b || { x = 1; true }; x }"),
    (POST, "", "condition changes state", "fn condition() -> i64 ensures result == 0 { let x = 0; while { x = 1; false } { }; x }"),
    (POST, "1", "failed guard writes", "fn guard_write(y: i64) -> i64 ensures result == 0 { let x = 0; match y { 1 if { x = 1; false } => 2, _ => x } }"),
    (POST, "", "nested mut argument", "fn deep() !alloc -> i64 ensures result == 1 { let b = Box { ps: [P { x: 1 }] }; change(mut b.ps[0].x); b.ps[0].x }"),
    (INDEX, "", "rhs shrinks destination", "fn rhs() !alloc { let v = [1]; v[0] = { v.clear(); 2 }; let _ = v.len() }"),
    (POST, "", "old vector passed by value", "fn copied() !alloc -> i64 ensures result == 2 { let v = [1]; v.extend(v); v[0] }"),
    (POST, "-1", "signed mask can stay negative", "fn sign(x: i8) -> i8 ensures result >= 0 { x & -1 }"),
    (POST, "-2", "signed right shift", "fn signed(x: i8) -> i8 ensures result >= 0 { x >> 1 }"),
    (POST, "0.0", "floating point NaN", "fn floating(x: f64) -> f64 ensures result == result { x / x }"),
    (POST, "", "interpolation changes state", 'fn interpolate() !alloc -> i64 ensures result == 0 { let x = 0; let _ = "${set_one(mut x)}"; x }'),
    (INDEX, "", "removed last element", "fn shorter() !alloc { let v = [1]; let _ = v.remove(0); let _ = v[0] }"),
    (POST, "", "reverse changes element", "fn reversed() !alloc -> i64 ensures result == 1 { let v = [1, 2]; v.reverse(); v[0] }"),
    (POST, "", "sort changes element", "fn sorted() !alloc -> i64 ensures result == 2 { let v = [2, 1]; v.sort(); v[0] }"),
    (CUT, "", "trim preserves multibyte text", 'fn trimmed() -> str { " é ".trim()[..1] }'),
    (CUT, "", "joined text", 'fn concat() !alloc -> str { ("a" + "é")[..2] }'),
    (INDEX, "", "trim shortens text", 'fn stripped() -> u8 { " x".trim_start().byte(1) }'),
    (POST, "", "record pattern binds field", "fn destructure() -> i64 ensures result > 0 { let P { x } = P { x: 0 }; x }"),
    ("requires", "", "function reference", "fn indirect() { let f = need; f(0) }"),
    ("requires", "need", "unknown callback", "fn callback(f: fn(i64)) { f(0) }"),
    (POST, "0", "minimum coefficient", "fn coefficient(x: i64) -> i64 ensures result != 0 { x * -4611686018427387904 + x * -4611686018427387904 }"),
    (POST, "-1, false", "cast only on one path",
     "fn field_cast(x: i64, b: bool) -> i64 ensures result >= 0 { if b { let _ = Tiny { x: x.to_u8() }.x }; x }"),
    (POST, "256, false", "element aliases wider input",
     "fn item_cast(x: i64, b: bool) !alloc -> i64 ensures result < 256 { if b { let v = [x.to_u8()]; let _ = v[0] }; x }"),
    (POST, "-1, false", "payload on skipped path",
     "fn payload_cast(x: i64, b: bool) -> i64 ensures result >= 0 { if b { let v: Option(u8) = .some(x.to_u8()); if let .some(y) = v { let _ = y } }; x }"),
    (POST, "0", "early return", "fn early(x: i64) -> i64 ensures result > 0 { if x == 0 { return 0 }; 1 }"),
    (POST, ".none", "question mark returns none", "fn attempt(x: Option(i64)) -> Option(i64) ensures result.is_some() { .some(x?) }"),
    (POST, ".err(1)", "question mark propagates error", "fn error_path(x: Result(i64, i64)) -> Result(i64, i64) ensures result == .ok(1) { .ok(x?) }"),
    (POST, ".none", "coalescing fallback", "fn fallback(x: Option(i64)) -> i64 ensures result > 0 { x ?? 0 }"),
    (POST, "", "return value saved before defer", "fn deferred() -> i64 ensures result == 1 { let x = 0; defer { x = 1 }; return x }"),
    (INDEX, "", "defer on break", "fn on_break() !alloc { let v = [1]; while true { defer { let _ = v[0] }; v.clear(); break } }"),
    (INDEX, "", "defer on continue", "fn on_next() !alloc { let v = [1]; for i in 0..1 { defer { let _ = v[i] }; v.clear(); continue } }"),
    (INDEX, ".none", "defer on question mark", "fn on_none(x: Option(i64)) !alloc -> Option(i64) { let v = [1]; defer { let _ = v[0] }; v.clear(); .some(x?) }"),
    (INDEX, "", "last defer runs first", "fn lifo() !alloc { let v = [1]; defer { let _ = v[0] }; defer v.clear() }"),
    (POST, "", "break carries mutation", "fn stop_loop() -> i64 ensures result == 0 { let x = 0; while true { x = 1; break }; x }"),
    (INDEX, "", "second round", "fn next_loop() !alloc { let v = [1]; for i in 0..2 { if i == 0 { v.clear(); continue }; let _ = v[0] } }"),
    (INDEX, "", "negative range start", "fn range_index() !alloc { let v = [1]; for i in -1..1 { let _ = v[i] } }"),
    (POST, "", "empty descending range", "fn empty_range() -> i64 ensures result == 1 { let x = 0; for _ in 2..1 { x = 1 }; x }"),
    ("invariant", "", "last while test", "fn last_test() { let i = 0; while i < 1 invariant i == 0 { i += 1 } }"),
    ("invariant", "", "range second round", "fn round_test() { for i in 0..2 invariant i == 0 { } }"),
    (INDEX, "", "element is not index", "fn elements() !alloc { let v = [2]; for x in v { let _ = v[x] } }"),
    (INDEX, "", "iteration keeps old vector", "fn indexed() !alloc { let v = [2]; for i, x in v { v.clear(); let _ = v[i] + x } }"),
    (KEY, "", "map changed during iteration", "fn keys() !alloc { let m: HashMap(i64, i64) = HashMap.new(); m[1] = 3; for k in m { m.clear(); let _ = m[k] } }"),
    (KEY, "", "value differs from key", "fn entries() !alloc { let m: HashMap(i64, i64) = HashMap.new(); m[1] = 3; for k, v in m { let _ = m[v] + k } }"),
    (CUT, "", "byte index inside character", 'fn bytes_loop() !alloc { let s = "é"; for i, b in s.bytes() { if b > 0 { let _ = s[i..] } } }'),
    (POST, "", "closure captured old value", "fn capture() !alloc -> i64 ensures result == 1 { let x = 0; let f = || x; x = 1; f() }"),
    (INDEX, "", "closure body", "fn lambda_index() !alloc { let v = [1]; let f = |i: i64| v[i]; let _ = f(1) }"),
    (POST, "", "mut argument replaced", "fn changed() -> i64 ensures result == 1 { let x = 1; change(mut x); x }"),
    (POST, "", "mut argument of a function that calls itself", "fn climbed() -> i64 ensures result == 1 { let x = 1; climb(mut x, 1); x }"),
    (INDEX, "", "list emptied by a function that calls itself", "fn drained() !alloc -> i64 { let xs = [1, 2]; drain(mut xs); xs[0] }"),
    (POST, "", "method mutates receiver", "fn method() -> i64 ensures result == 1 { let p = P { x: 1 }; p.reset(); p.x }"),
    (POST, "", "field update", "fn update() -> i64 ensures result == 1 { let p = P { x: 1 }; p.x = 2; p.x }"),
    (POST, "", "nested write", "fn nested() !alloc -> i64 ensures result == 1 { let b = Box { ps: [P { x: 1 }] }; b.ps[0].x = 2; b.ps[0].x }"),
    (POST, "", "copy retains old element", "fn alias() !alloc -> i64 ensures result == 2 { let v = [1]; let w = v; v[0] = 2; w[0] }"),
    (POST, "", "inner name hides outer", "fn shadow() -> i64 ensures result == 2 { let x = 1; if true { let x = 2; let _ = x }; x }"),
    (INDEX, "", "constant past end", "fn constant() !alloc { let v = [1]; let _ = v[END] }"),
    (POST, "", "recursive base case", "fn recursive() -> i64 ensures result > 0 { down(2) }"),
    (POST, "1", "recursive contract", "fn recursive_post(n: i64) -> i64 ensures n == 0 || result == recursive_post(n - 1) { n }"),
    (POST, "", "generic identity", "fn generic() -> i64 ensures result == 2 { identity(1) }"),
    (POST, ".some(0)", "guard falls through", "fn guard(x: Option(i64)) -> i64 ensures result > 0 { match x { .some(y) if y > 0 => y, _ => 0 } }"),
    (POST, "[1, 0]", "suffix pattern", "fn tail(v: Vec(i64)) -> i64 ensures result != 0 { match v { [.., x] => x, _ => 1 } }"),
    (POST, "2", "alternative pattern", "fn either(x: i64) -> i64 ensures result == 1 { match x { 1 | 2 => x, _ => 1 } }"),
    ("requires", "", "callee needs positive", "fn pre() { need(0) }"),
    (OVER, "127", "signed byte", "fn inc(x: i8) -> i8 { x + 1 }"),
    ("below", "0", "unsigned subtraction", "fn dec(x: u8) -> u8 { x - 1 }"),
    (OVER, "-128", "minimum negated", "fn neg(x: i8) -> i8 { -x }"),
    (OVER, "65535", "narrow product", "fn product(x: u16) -> u16 { x * 2 }"),
    (OVER, "18446744073709551615", "unsigned maximum", "fn wide(x: u64) -> u64 { x + 1 }"),
    ("fit", "256", "checked conversion", "fn narrow(x: i64) -> u8 { x.to_u8() }"),
    ("fit", "256.0", "checked float wrap", "fn float_wrap(x: f64) -> u8 ensures result <= 255 { x.wrap_u8() }"),
    (POST, "256", "wrapped byte", "fn wrap(x: i64) -> u8 ensures result != 0 { x.wrap_u8() }"),
    (POST, "9223372036854775807", "wrapping addition", "fn wrapped(x: i64) -> i64 ensures result > 0 { x.wrapping_add(1) }"),
    ("shift", "8", "width shift", "fn left(x: u8) -> u8 { x << x }"),
    ("shift", "-1", "negative shift", "fn right(x: i64) -> i64 { x >> x }"),
    (POST, "128", "high bit discarded", "fn bits(x: u8) -> u8 ensures result > 0 { x << 1 }"),
    (POST, "-3", "truncation toward zero", "fn quotient(x: i64) -> i64 ensures result == -2 { x / 2 }"),
    (POST, "-3", "negative remainder", "fn remainder(x: i64) -> i64 ensures result >= 0 { x % 2 }"),
    (POST, "3", "negative divisor", "fn divisor(x: i64) -> i64 ensures result > 0 { x / -2 }"),
    (OVER, "-128", "minimum over minus one", "fn division(x: i8) -> i8 { x / -1 }"),
    ("zero", "0", "zero modulus", "fn modulus(x: i64) -> i64 { 1 % x }"),
    (CUT, "", "start inside rune", 'fn start() -> str { "é"[1..] }'),
    (CUT, "", "end inside rune", 'fn end() -> str { "é"[..1] }'),
    (CUT, "", "empty search inside rune", 'fn search() -> str { let s = "é"; s[(s.find_from("", 1) ?? 0)..] }'),
    (INDEX, "[1, 2, 3, 4], 4", "one past the end of an array", "fn over(a: [i64;4], i: i64) -> i64 requires 0 <= i && i <= a.len() { a[i] }"),
    (INDEX, "4", "a write past the end of an array", "fn into(i: i64) -> [i64;4] requires 0 <= i && i <= 4 { let a = [0;4]; a[i] = 1; a }"),
    (INDEX, "", "an array one shorter than the loop", "fn round() -> i64 { let a = [1;3]; let n = 0; for i in 0..4 { n += a[i] }; n }"),
    (POST, "[1, 2]", "a write into an array", "fn written(a: [i64;2]) -> i64 ensures result == a[0] { let b = a; b[0] = 9; b[0] }"),
    (POST, "0", "a write into an array somewhere", "fn somewhere(i: i64) -> i64 requires 0 <= i && i < 2 ensures result == 7 { let b = [7;2]; b[i] = 1; b[0] }"),
    (POST, "[1, 2]", "an array changed by a function", "fn emptied(a: [i64;2]) -> i64 ensures result == a[0] { let b = a; change(mut b[0]); b[0] }"),
    (POST, "", "an array of floats that equals itself", "fn floats() -> bool ensures result { let a = [0.0 / 0.0;1]; a == a }"),
    ("slice", "", "a slice of an array's list", "fn cut() !alloc -> Vec(i64) { [1;3].to_vec()[..4] }"),
    ("slice", "", "reversed bounds", 'fn backwards() -> str { "abc"[2..1] }'),
    (INDEX, "", "code point past end", 'fn code() -> u32 { "a".code_at(1) }'),
    (KEY, "", "missing field owner", "fn owner() !alloc { let m: HashMap(i64, P) = HashMap.new(); m[0].x = 1; let _ = m.len() }"),
    (KEY, "", "missing mut argument", "fn missing() !alloc { let m: HashMap(i64, i64) = HashMap.new(); change(mut m[0]); let _ = m.len() }"),
    (KEY, "", "compound assignment reads", "fn compound() !alloc { let m: HashMap(i64, i64) = HashMap.new(); m[0] += 1; let _ = m.len() }"),
    (KEY, "", "entry makes one key only", "fn other_key() !alloc { let m: HashMap(i64, i64) = HashMap.new(); m.entry(1, 0) += 1; let _ = m[2] }"),
    (POST, "HashMap.new()", "entry changes the length", "fn grown(m0: HashMap(i64, i64)) !alloc -> i64 requires m0.len() == 0 ensures result == 0 { let m = m0; m.entry(1, 0) += 1; m.len() }"),
    (POST, "HashMap.new()", "entry is made though nothing is written", "fn reserved(m0: HashMap(i64, Vec(i64))) !alloc -> i64 requires m0.len() == 0 ensures result == 0 { let m = m0; m.entry(1, []).reserve(1); m.len() }"),
    (POST, "HashMap.new()", "entry is made though the function leaves it alone", "fn lent(m0: HashMap(i64, i64)) !alloc -> i64 requires m0.len() == 0 ensures result == 0 { let m = m0; idle(mut m.entry(1, 0)); m.len() }"),
    (POST, "HashMap.new()", "entry is made by a read", "fn looked(m0: HashMap(i64, i64)) !alloc -> i64 requires m0.len() == 0 ensures result == 0 { let m = m0; let _ = m.entry(1, 0); m.len() }"),
    (POST, "HashMap.new()", "the right side sees the map before the entry", "fn before_entry(m0: HashMap(i64, i64)) !alloc -> i64 requires !m0.contains(1) ensures result == 1 { let m = m0; m.entry(1, 0) += if m.contains(1) { 1 } else { 100 }; m[1] }"),
    (POST, "", "entry gives what is there, not its start", "fn kept() !alloc -> i64 ensures result == 0 { let m: HashMap(i64, i64) = HashMap.new(); m[1] = 5; m.entry(1, 0) }"),
    (INDEX, "", "remove at length", "fn remove() !alloc { let v = [1]; let _ = v.remove(1) }"),
    (INDEX, "", "swap second index", "fn swap() !alloc { let v = [1]; v.swap(0, 1); let _ = v.len() }"),
    (INDEX, "", "insert beyond end", "fn insert() !alloc { let v = [1]; v.insert(2, 1); let _ = v.len() }"),
    (INDEX, "", "truncate shrinks", "fn truncate() !alloc { let v = [1]; v.truncate(-1); let _ = v[0] }"),
    ("negative", "", "negative size", "fn filled() !alloc { let _ = Vec.filled(-1, 0) }"),
]

GOOD = [
    "fn common(a: Vec(u8), b: Vec(u8)) -> i64 ensures result >= 0 && result <= a.len() && result <= b.len() { bytes.same(a, 0, b, 0, 100) }",
    "fn word(a: Vec(u8), i: i64) -> u32 requires i >= 0 && i + 4 <= a.len() { bytes.u32_le(a, i) }",
    "fn halfword(a: Vec(u8), i: i64) -> u16 requires i >= 0 && i + 2 <= a.len() { bytes.u16_le(a, i) }",
    "fn write(mut a: Vec(u8), i: i64) !alloc requires i >= 0 && i + 8 <= a.len() ensures a.len() == old(a).len() { bytes.set_u64_le(mut a, i, 7); bytes.set_u32_le(mut a, i + 4, 7); bytes.set_u16_le(mut a, i + 6, 7) }",
    'fn at() -> u32 { "é".code_at(1) }',
    "fn inside(a: [i64;4], i: i64) -> i64 requires 0 <= i && i < 4 { a[i] }",
    "fn counted(a: [u8;300]) -> i64 ensures result >= 0 { let n = 0; for i in 0..a.len() { n += a[i].to_i64() & 1 }; n }",
    "fn masked(a: [i64;8], i: i64) -> i64 { a[i & 7] }",
    "fn five(mut a: [i64;4], i: i64) requires 0 <= i && i < 4 ensures a[i] == 5 { a[i] = 5 }",
    "fn sevens(i: i64) -> i64 requires 0 <= i && i < 100 ensures result == 7 { let a = [7;100]; a[i] }",
    "fn turned(a: [i64;2]) -> [i64;2] ensures result[0] == a[1] && result[1] == a[0] { let [x, y] = a; [y, x] }",
    "fn step(ns: Vec(Node), at: i64, right: bool) -> i64 requires 0 <= at && at < ns.len() { ns[at].next[if right { 1 } else { 0 }] }",
    "fn set(mut p: Pair, i: i64) requires 0 <= i && i < 2 ensures p.xs[i] == 1 { p.xs[i] = 1 }",
    "fn ends(a: [i64;5]) -> i64 ensures result == a[4] { let [.., last] = a; last }",
    "fn listed(a: [i64;3]) !alloc -> Vec(i64) ensures result.len() == 3 && result[1] == a[1] { a.to_vec() }",
    "fn alike(a: [i64;3], b: [i64;3]) requires a == b ensures a[2] == b[2] { }",
    "fn summed(a: [i64;3]) -> i64 ensures result >= 0 { let n = 0; for i, x in a { if x == i { n = i } }; n }",
    "fn indirect_ok() { let f = need; f(1) }",
    "fn plus(x: i64) -> i64 requires x < 99 ensures result > x { x + 1 }",
    "fn minus(x: u8) -> u8 requires x > 0 { x - 1 }",
    "fn double(x: u8) -> i64 { x.to_i64() * 2 }",
    "fn byte(x: i64) -> u8 requires 0 <= x && x <= 255 { x.to_u8() }",
    "fn maximum() -> u64 ensures result > 0 { 18446744073709551615 }",
    "fn mask(x: i64) -> i64 ensures 0 <= result && result <= 7 { x & 7 }",
    "fn shift(x: u8) -> u8 ensures result <= x { x >> 1 }",
    "fn single_bit() -> i64 ensures result == 8 { 1 << 3 }",
    "fn half(x: i64) -> i64 requires x >= 0 ensures result <= x { x / 2 }",
    "fn mod_bound(x: i64) -> i64 ensures -3 < result && result < 3 { x % 3 }",
    "fn negative() -> i64 ensures result == -1 { -3 % 2 }",
    "fn low() -> i64 { -9223372036854775808 % -1 }",
    "fn minimum(x: i64, y: i64) -> i64 ensures result <= x { if x < y { x } else { y } }",
    "fn absolute(x: i8) -> i64 ensures result >= 0 { if x < 0 { return -x.to_i64() }; x.to_i64() }",
    "fn positive(x: i64) requires x >= 1 { need(x) }",
    "fn optional(x: Option(i64)) -> i64 ensures result >= 0 { match x { .some(y) if y > 0 => y, _ => 0 } }",
    "fn some() -> Option(i64) ensures result == .some(1) { let x: Option(i64) = .some(1); .some(x?) }",
    "fn or_zero() -> i64 ensures result == 0 { let x: Option(i64) = .none; x ?? 0 }",
    "fn old_value(mut x: i64) ensures x == old(x) { let y = x; x = 1; x = y }",
    "fn at_exit(mut x: i64) ensures x == 2 { defer change(mut x) }",
    "fn reset() -> i64 ensures result == 0 { let p = P { x: 2 }; p.reset(); p.x }",
    "fn ident() -> i64 ensures result == 1 { identity(1) }",
    "fn captured() !alloc -> i64 ensures result == 1 { let x = 1; let f = || x; x = 2; f() }",
    "fn record() !alloc -> i64 ensures result == 2 { let b = Box { ps: [P { x: 1 }] }; b.ps[0].x = 2; b.ps[0].x }",
    "fn copy() !alloc -> i64 ensures result == 1 { let v = [1]; let w = v; v[0] = 2; w[0] }",
    "fn first(v: Vec(i64)) -> i64 requires v.len() > 0 { v[0] }",
    "fn pattern(v: Vec(i64)) -> i64 { let [x, ..] = v else { return 0 }; v[0] - x }",
    "fn indices(v: Vec(i64)) { for i in 0..v.len() { let _ = v[i] } }",
    "fn pairs(v: Vec(i64)) { for i, x in v { let _ = v[i] - x } }",
    "fn count() -> i64 ensures result == 3 { let n = 0; for _ in 0..3 { n += 1 }; n }",
    "fn loop_test() { let i = 0; while i < 3 invariant i <= 3 { i += 1 } }",
    "fn present(m: HashMap(i64, i64)) { for k in m { let _ = m[k] } }",
    "fn put() !alloc { let m: HashMap(i64, i64) = HashMap.new(); m[1] = 2; let _ = m[1] }",
    "fn checked(m: HashMap(i64, i64), k: i64) { if m.contains(k) { let _ = m[k] } }",
    "fn made() !alloc -> i64 { let m: HashMap(i64, P) = HashMap.new(); m.entry(1, P { x: 0 }).x = 2; m[1].x }",
    "fn made_for() !alloc { let m: HashMap(i64, i64) = HashMap.new(); change(mut m.entry(1, 0)); let _ = m[1] }",
    "fn made_read() !alloc { let m: HashMap(i64, i64) = HashMap.new(); let _ = m.entry(1, 0); let _ = m[1] }",
    "fn appended() !alloc -> i64 ensures result == 2 { let v = [1]; v.push(2); v[1] }",
    "fn joined() !alloc -> i64 ensures result == 2 { let v = [1]; v.extend([2]); v[1] }",
    "fn swapped() !alloc -> i64 ensures result == 2 { let v = [1, 2]; v.swap(0, 1); v[0] }",
    "fn repeated() !alloc -> i64 ensures result == 7 { Vec.filled(3, 7)[END] }",
    "fn sliced() !alloc -> i64 ensures result == 2 { let v = [1, 2]; v[1..][0] }",
    'fn whole() -> str ensures result == "é" { "é"[..] }',
    'fn prefix(s: str) -> str requires s.starts_with("é") { s[2..] }',
    'fn suffix(s: str) -> str requires s.ends_with("!") { s[..s.len() - 1] }',
    'fn ascii() -> str { "aé"[1..] }',
    'fn boundary(s: str, i: i64) -> str requires s.is_boundary(i) { s[..i] }',
    'fn text_bytes(s: str) !alloc { for i, b in s.bytes() { let _ = s.byte(i) - b } }',
]


def name(fn):
    return fn.split("(")[0][3:]


def program():
    # "; " is a new line here, so the length of an array follows its `;` at once.
    functions = GOOD + [fn for _, _, _, fn in BAD]
    arms = [f'"{i}" => {{ let _ = {name(fn)}({args}) }}'
            for i, (_, args, _, fn) in enumerate(BAD)]
    return (PRELUDE + "\n".join(functions).replace("; ", "\n")
            + "\nfn main() !alloc !env { match env.args()[0] {\n"
            + "\n".join(arms) + "\n_ => {} } }\n")


def reports(path):
    out = subprocess.check_output([SQUIDC, "prove", path, "--json"], text=True)
    result = {}
    for line in out.splitlines():
        check = json.loads(line)
        result.setdefault(check["function"], []).append(check)
    return result


def main():
    with tempfile.TemporaryDirectory() as tmp:
        path = pathlib.Path(tmp) / "cases.sq"
        exe = path.with_suffix("")
        path.write_text(program())
        checks = reports(path)
        for fn in GOOD:
            items = checks.get(name(fn))
            assert items and all(c["proved"] for c in items), (fn, items)
        subprocess.check_call([SQUIDC, "build", path, "-o", exe])
        for i, (what, _, reason, fn) in enumerate(BAD):
            items = checks.get(name(fn), [])
            assert any(what in c["what"] and not c["proved"] for c in items), (reason, fn, items)
            r = subprocess.run([exe, str(i)], input="abc", capture_output=True, text=True)
            trap = "overflow" if what == "below" else what
            assert r.returncode and "trap:" in r.stderr and trap in r.stderr, (reason, fn, r.stderr)

        # A failing initializer would stop every other example before main.
        path.write_text("const BAD = 1 / 0\nfn main() { let _ = BAD }\n")
        items = reports(path).get("BAD", [])
        assert any("zero" in c["what"] and not c["proved"] for c in items), items
        r = subprocess.run([SQUIDC, "run", path], capture_output=True, text=True)
        assert r.returncode and "division by zero" in r.stderr, r.stderr
        path.write_text("fn main() requires false {}\n")
        items = reports(path).get("main", [])
        assert any("requires" in c["what"] and not c["proved"] for c in items), items
        r = subprocess.run([SQUIDC, "run", path], capture_output=True, text=True)
        assert r.returncode and "requires" in r.stderr, r.stderr
    print(f"prove: {len(GOOD)} proved, {len(BAD) + 2} traps left open")


if __name__ == "__main__":
    main()
