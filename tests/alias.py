#!/usr/bin/env python3
"""What a call reads from a variable stays there while the same call changes that variable.

Every place that can hold a list, every way to get at it, and every way to take it away in the meantime, in one program,
under the sanitizer and in machine code of our own.
"""
import os, subprocess, sys, tempfile
from pathlib import Path

SQUIDC = os.environ.get("SQUIDC", "zig-out/bin/squidc")
LIST = "[n, n + 1, n + 2]"
# name: type, value, what `x?` works on (or nothing), what gives the list itself, or nothing
PLACES = {
    "option": ("Option(Vec(i64))", f".some({LIST})", "x", None),
    "field": ("Box", f"Box {{ v: .some({LIST}) }}", "x.v", None),
    "deep": ("Outer", f"Outer {{ b: Box {{ v: .some({LIST}) }} }}", "x.b.v", None),
    "list": ("Vec(Vec(i64))", f"[{LIST}]", "x.first()", "x[0]"),
    "options": ("Vec(Option(Vec(i64)))", f"[.some({LIST})]", "x[0]", None),
    "array": ("[Vec(i64); 2]", f"[{LIST}, []]", None, "x[0]"),
    "arrays": ("[Option(Vec(i64)); 2]", f"[.some({LIST}), .none]", "x[0]", None),
    "map": ("HashMap(str, Vec(i64))", f"keyed({LIST})", 'x.get("k")', 'x["k"]'),
    "plain": ("Vec(i64)", LIST, None, "x"),
}
# from `?` or from the list itself
READS = {
    "direct": "{}", "block": "{{ {} }}", "named": "{{ let q = {}\n        q }}", "through": "same({})",
    "branch": "if n > 0 {{ {} }} else {{ [] }}", "field": "hold({}).v",
    "again": "same(if n > 0 {{ same({}) }} else {{ [] }})",
}
OPTION = {
    "try": "{}?", "or": "({} ?? [])", "match": "match {} {{ .some(v) => v\n        .none => [] }}",
}
EMPTY = {"option": ".none", "field": "Box {}", "deep": "Outer {}", "list": "[]", "options": "[]", "array": "[[], []]",
         "arrays": "[.none, .none]", "map": "HashMap.new()", "plain": "[]"}
HEAD = """
struct Box { v: Option(Vec(i64)) = .none }
struct Outer { b: Box = Box {} }
struct Hold { v: Vec(i64) }
struct TextBox { s: str = "" }
struct MutFn { f: fn(mut Vec(Vec(i64))) !alloc -> i64 }
enum WrapErr { text(str), nums(Vec(i64)), words(Vec(str)) }
fn same(v: Vec(i64)) -> Vec(i64) { v }
fn keyed(v: Vec(i64)) !alloc -> HashMap(str, Vec(i64)) {
    let m: HashMap(str, Vec(i64)) = HashMap.new()
    m["k"] = v
    m
}
fn hold(v: Vec(i64)) -> Hold { Hold { v } }
fn seen(v: Vec(i64)) !alloc -> i64 {
    // Takes the memory that is free now, so that a mistake is seen without a sanitizer, too.
    let other: Vec(Vec(i64)) = []
    for i in 0..8 { other.push([i - 9, i - 9, i - 9]) }
    v[0] + v.len() + other.len() - 8
}
fn seen_str(s: str, want: str) !alloc -> bool {
    let clobber: Vec(str) = []
    for i in 0..16 { clobber.push("clobber_heap_" + "${i}_xxxxxxxxxxxx") }
    s == want && clobber.len() == 16
}
fn first_seen(v: Vec(i64), ignored: i64) !alloc -> i64 { seen(v) + ignored }
fn take_str(mut x: str, sub: str) !alloc -> bool {
    x = ""
    seen_str(sub, "efix_pay")
}
fn last_str(sub: str, mut x: str) !alloc -> bool {
    x = ""
    seen_str(sub, "efix_pay")
}
fn take_tbox(mut x: TextBox, sub: str) !alloc -> bool {
    x = TextBox {}
    seen_str(sub, "efix_pay")
}
fn last_tbox(sub: str, mut x: TextBox) !alloc -> bool {
    x = TextBox {}
    seen_str(sub, "efix_pay")
}
fn take_svec(mut x: Vec(str), sub: str) !alloc -> bool {
    x.clear()
    seen_str(sub, "efix_pay")
}
fn last_svec(sub: str, mut x: Vec(str)) !alloc -> bool {
    x.clear()
    seen_str(sub, "efix_pay")
}
fn clear_opt(mut o: Option(Vec(i64))) !alloc -> bool {
    o = .none
    let clobber: Vec(Vec(i64)) = []
    for i in 0..8 { clobber.push([-1, -2, -3]) }
    clobber.len() == 8
}
fn clear_sopt(mut o: Option(str)) !alloc -> bool {
    o = .none
    let clobber: Vec(str) = []
    for i in 0..16 { clobber.push("clobber_opt_" + "${i}_xxxxxxxx") }
    clobber.len() == 16
}
fn pop_opt(mut o: Option(Vec(i64))) -> Option(i64) {
    o = .none
    .some(10)
}
fn fail_str(n: i64) !alloc -> Result(i64, str) { .err("wrap_" + "err_${n}") }
fn fail_nums(n: i64) !alloc -> Result(i64, Vec(i64)) { .err([n, n + 1, n + 2]) }
fn fail_words(n: i64) !alloc -> Result(i64, Vec(str)) { .err(["w1_" + "${n}", "w2_" + "${n}"]) }
fn wrap_str_temp(n: i64) !alloc -> Result(i64, WrapErr) { .ok(fail_str(n)?) }
fn wrap_str_local(n: i64) !alloc -> Result(i64, WrapErr) {
    let r = fail_str(n)
    .ok(r?)
}
fn wrap_nums_temp(n: i64) !alloc -> Result(i64, WrapErr) { .ok(fail_nums(n)?) }
fn wrap_nums_local(n: i64) !alloc -> Result(i64, WrapErr) {
    let r = fail_nums(n)
    .ok(r?)
}
fn wrap_words_local(n: i64) !alloc -> Result(i64, WrapErr) {
    let r = fail_words(n)
    .ok(r?)
}
fn dirty_stack(seed: i64) -> i64 {
    let a: [i64; 32] = [seed; 32]
    let sum = 0
    for i in 0..32 {
        a[i] = seed ^ i
        sum = sum ^ a[i]
    }
    sum ^ a[0]
}
fn arr_try_vec(ok: bool, n: i64) !alloc -> Option([Vec(i64); 3]) {
    let opt: Option(Vec(i64)) = if ok { .some([n]) } else { .none }
    let arr: [Vec(i64); 3] = [[n, n + 1], opt?, [n + 2, n + 3]]
    .some(arr)
}
fn arr_try_str(ok: bool, n: i64) !alloc -> Option([str; 3]) {
    let opt: Option(str) = if ok { .some("ok_" + "${n}") } else { .none }
    let arr: [str; 3] = ["aa_" + "${n}", opt?, "cc_" + "${n}"]
    .some(arr)
}
fn arr_return_vec(leave: bool, n: i64) !alloc -> Option([Vec(i64); 3]) {
    let arr: [Vec(i64); 3] = [
        [n, n + 1],
        if leave { return .none } else { [n + 2] },
        [n + 3, n + 4],
    ]
    .some(arr)
}
"""

EXTRA = """
fn extra_str_slice_mut(n: i64) !alloc -> Option(i64) {
    let s1 = "prefix_" + "payload_${n}"
    if !take_str(mut s1, s1[2..10]) { return .none }
    let s2 = "prefix_" + "payload_${n}"
    if !last_str(s2[2..10], mut s2) { return .none }
    let s3 = "prefix_" + "payload_${n}"
    if !take_str(mut s3, s3[1..12][1..9]) { return .none }
    let b1 = TextBox { s: "prefix_" + "payload_${n}" }
    if !take_tbox(mut b1, b1.s[2..10]) { return .none }
    let b2 = TextBox { s: "prefix_" + "payload_${n}" }
    if !last_tbox(b2.s[2..10], mut b2) { return .none }
    let v1 = ["prefix_" + "payload_${n}"]
    if !take_svec(mut v1, v1[0][2..10]) { return .none }
    let v2 = ["prefix_" + "payload_${n}"]
    if !last_svec(v2[0][2..10], mut v2) { return .none }
    .some(43)
}

fn extra_fn_value_mut(n: i64) !alloc -> Option(i64) {
    let clear_vv: fn(mut Vec(Vec(i64))) !alloc -> i64 = |mut v| {
        v.clear()
        for i in 0..8 { v.push([-i - 1, -i - 2, -i - 3]) }
        0
    }
    let xs: Vec(Vec(i64)) = [[n, n + 1, n + 2]]
    if first_seen(xs[0], clear_vv(mut xs)) != 43 { return .none }

    let mf = MutFn { f: clear_vv }
    let xs2: Vec(Vec(i64)) = [[n, n + 1, n + 2]]
    if first_seen(xs2[0], (mf.f)(mut xs2)) != 43 { return .none }

    let clear_vs: fn(mut Vec(str)) !alloc -> str = |mut v| {
        v.clear()
        for i in 0..16 { v.push("clobber_" + "${i}_long_heap_string") }
        "done"
    }
    let ys = ["alpha_" + "beta_${n}", "gamma_" + "delta_${n}"]
    if "${ys[0]}:${clear_vs(mut ys)}" != "alpha_beta_${n}:done" { return .none }

    let fn_clear: fn(mut Option(Vec(i64))) !alloc -> bool = clear_opt
    let o: Option(Vec(i64)) = .some([n, n + 1, n + 2])
    let r_if = if let .some(v) = o {
        let _ = fn_clear(mut o)
        seen(v)
    } else { 0 }
    if r_if != 43 { return .none }

    let xs3: Vec(Vec(i64)) = [[n, n + 1, n + 2]]
    let sum = 0
    for v in xs3 {
        let _ = clear_vv(mut xs3)
        sum += seen(v)
    }
    if sum != 43 { return .none }

    let clear_ret: fn(mut Vec(Vec(i64))) !alloc -> Vec(i64) = |mut v| {
        v.clear()
        for i in 0..8 { v.push([-i - 1, -i - 2, -i - 3]) }
        [1, 2]
    }
    let xs4: Vec(Vec(i64)) = [[n, n + 1, n + 2]]
    let both: Vec(Vec(i64)) = [xs4[0], clear_ret(mut xs4)]
    if seen(both[0]) != 43 || both[1].len() != 2 { return .none }
    .some(43)
}

fn extra_try_wrap_err(n: i64) !alloc -> Option(i64) {
    match wrap_str_temp(n) {
        .err(.text(s)) => if !seen_str(s, "wrap_err_${n}") { return .none }
        _ => return .none
    }
    match wrap_str_local(n) {
        .err(.text(s)) => if !seen_str(s, "wrap_err_${n}") { return .none }
        _ => return .none
    }
    match wrap_nums_temp(n) {
        .err(.nums(v)) => if seen(v) != 43 { return .none }
        _ => return .none
    }
    match wrap_nums_local(n) {
        .err(.nums(v)) => if seen(v) != 43 { return .none }
        _ => return .none
    }
    match wrap_words_local(n) {
        .err(.words(ws)) => if ws.len() != 2 || !seen_str(ws[0], "w1_${n}") || !seen_str(ws[1], "w2_${n}") { return .none }
        _ => return .none
    }
    .some(43)
}

fn extra_if_let_later_cond(n: i64) !alloc -> Option(i64) {
    let o1: Option(Vec(i64)) = .some([n, n + 1, n + 2])
    let r1 = if let .some(v) = o1 && clear_opt(mut o1) { seen(v) } else { 0 }
    if r1 != 43 { return .none }

    let os: Option(str) = .some("orig_" + "heap_${n}")
    let r2 = if let .some(s) = os && clear_sopt(mut os) { seen_str(s, "orig_heap_${n}") } else { false }
    if !r2 { return .none }

    let o3: Option(Vec(i64)) = .some([n, n + 1, n + 2])
    let r3 = if let .some(v) = o3 && {
        o3 = .none
        true
    } { seen(v) } else { 0 }
    if r3 != 43 { return .none }

    let b = Box { v: .some([n, n + 1, n + 2]) }
    let r4 = if let .some(v) = b.v && {
        b = Box {}
        true
    } { seen(v) } else { 0 }
    if r4 != 43 { return .none }

    let o5: Option(Vec(i64)) = .some([n, n + 1, n + 2])
    let r5 = if let .some(v) = o5 && let .some(w) = pop_opt(mut o5) { seen(v) + w } else { 0 }
    if r5 != 53 { return .none }

    let fn_clear: fn(mut Option(Vec(i64))) !alloc -> bool = clear_opt
    let o6: Option(Vec(i64)) = .some([n, n + 1, n + 2])
    let r6 = if let .some(v) = o6 && fn_clear(mut o6) { seen(v) } else { 0 }
    if r6 != 43 { return .none }
    .some(43)
}

fn extra_loop_closure_capture(n: i64) !alloc -> Option(i64) {
    let xs = [n, n + 1, n + 2]
    let snap: fn() -> i64 = || 0
    for i in 0..xs.len() {
        xs[i] = i + 100
        if i == 0 { snap = || xs[0] + xs[1] + xs[2] }
    }
    // At i == 0, xs was [100, n + 1, n + 2] = [100, 41, 42] -> 183
    if snap() != 100 + (n + 1) + (n + 2) { return .none }

    let xsv: Vec(Vec(i64)) = [[n], [n + 1], [n + 2]]
    let snaps: Vec(fn() -> i64) = []
    for i in 0..xsv.len() {
        xsv[i] = [i + 50]
        snaps.push(|| xsv[0][0] + xsv[1][0] + xsv[2][0])
    }
    let want = (50 + n + 1 + n + 2) + (50 + 51 + n + 2) + (50 + 51 + 52)
    if snaps[0]() + snaps[1]() + snaps[2]() != want { return .none }
    .some(43)
}

fn extra_array_partial_unwind(n: i64) !alloc -> Option(i64) {
    let d1 = dirty_stack(6148914691236517205)
    if d1 == 0 { return .none }
    if arr_try_vec(false, n).is_some() { return .none }
    let d2 = dirty_stack(6148914691236517205)
    if d2 == 0 { return .none }
    if arr_try_str(false, n).is_some() { return .none }
    let d3 = dirty_stack(6148914691236517205)
    if d3 == 0 { return .none }
    if arr_return_vec(true, n).is_some() { return .none }
    let ok1 = arr_try_vec(true, n)?
    let ok2 = arr_try_str(true, n)?
    let ok3 = arr_return_vec(false, n)?
    if ok1[1][0] != n || ok2[1] != "ok_${n}" || ok3[1][0] != n + 2 { return .none }
    .some(43)
}

fn extra_slice_grow_in_place(n: i64) !alloc -> Option(i64) {
    // cap == 32 from concat, slice at offset 20 (len 12), append 16 -> want=28 <= 32, offset+want=48 > 32
    let s = "0123456789abcdef" + "0123456789abcdef"
    s = s[20..]
    s += "ABCDEFGHIJKLMNOP"
    if s != "456789abcdefABCDEFGHIJKLMNOP" { return .none }

    // Small concat buffer: cap == 10, offset == 6, len == 4, append 6 -> want=10 <= 10, offset+want=16 > 10
    let u = "abcde" + "fghij"
    u = u[6..]
    u += "123456"
    if u != "ghij123456" { return .none }

    // Loop advancing slice offset past grown buffer capacity
    let t = "init_" + "${n}"
    for _ in 0..6 {
        if t.len() >= 6 { t = t[t.len() / 2..] }
        t += "abcdefg"
    }
    if !t.ends_with("abcdefg") { return .none }
    .some(43)
}
"""
EXTRA_CALLS = [
    "extra_str_slice_mut",
    "extra_fn_value_mut",
    "extra_try_wrap_err",
    "extra_if_let_later_cond",
    "extra_loop_closure_capture",
    "extra_array_partial_unwind",
    "extra_slice_grow_in_place",
]


def program():
    out, calls = [HEAD], []
    for place, (kind, value, option, plain) in PLACES.items():
        empty = EMPTY[place]
        out.append(f"fn take_{place}(mut x: {kind}, v: Vec(i64)) !alloc -> i64 {{\n    x = {empty}\n    seen(v)\n}}")
        out.append(f"fn last_{place}(v: Vec(i64), mut x: {kind}) !alloc -> i64 {{\n    x = {empty}\n    seen(v)\n}}")
        ways = [(k, w.format(option)) for k, w in OPTION.items()] if option else []
        ways += [("plain", plain)] if plain else []
        for way, get in ways:
            for read, form in READS.items():
                got = form.format(get)
                for change, call in ("first", f"take_{place}(mut x, {got})"), ("last", f"last_{place}({got}, mut x)"):
                    name = f"{place}_{way}_{read}_{change}"
                    out.append(f"fn {name}(n: i64) !alloc -> Option(i64) {{\n    let x: {kind} = {value}\n"
                               f"    let r = {call}\n    .some(r)\n}}")
                    calls.append(name)
    out.append(EXTRA)
    calls.extend(EXTRA_CALLS)
    out.append("fn main() !io !alloc {")
    out += [f'    if {c}(40) != .some(43) {{ print("{c}: ${{{c}(40)}}") }}' for c in calls]
    out.append(f'    print("{len(calls)} ways")\n}}\n')
    return "\n".join(out), len(calls)


def main():
    text, count = program()
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp, "alias.sq")
        src.write_text(text)
        for how, args, env in (("sanitizer", ["--sanitize"], {"SQUID_NATIVE": "no"}), ("machine code", [], {"SQUID_NATIVE": "only"})):
            r = subprocess.run([SQUIDC, "run", *args, src], capture_output=True, text=True, env=dict(os.environ, **env))
            assert (r.returncode, r.stdout) == (0, f"{count} ways\n"), (how, r.returncode, r.stdout[:2000], r.stderr[:4000])
    print(f"{count} ways to read from what the same call changes")


if __name__ == "__main__":
    sys.exit(main())
