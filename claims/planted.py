"""Faults that we put into the compiler on purpose, one at a time. A check that does not find them is not worth much, and the share that it finds is its proof.

Each has a name, the claim that it breaks, the systems where it does so, and what is replaced by what. Written before the check was tried on them."""
import json
from pathlib import Path

RUNTIME, MAIN, STD = "compiler/lib/runtime/confine.c", "compiler/main.zig", "compiler/lib/std/"
STOP = 'cannot be held to the limits in its squid.toml: %s\\n", sq_confine_why);\n    _exit(1);'
HEAD = "compiler/lib/runtime/squid.h"
CODE, CORE, SQUID_C = "compiler/codegen.zig", "compiler/lib/std/core.sq", "compiler/lib/runtime/squid.c"
BOTH = ("linux", "macos")

FAULTS = [
    # By whoever wrote the check.
    # What was asked for is not held, and the program starts.
    ("closed", "limits that cannot be held are a message only", BOTH, [(RUNTIME, STOP, STOP.replace("_exit(1)", "return"))]),
    ("closed", "limits that cannot be held say nothing", BOTH, [(RUNTIME, "    fprintf(stderr, \"error: the program does not start, because it " + STOP, "")]),
    ("closed", "--confined lets a program start that may start others", BOTH, [(RUNTIME, "if (sq_confined < 2 || programs) {", "if (sq_confined < 2 && !programs) {")]),
    ("closed", "--confined lets a program start that nobody holds", BOTH, [(RUNTIME, "if (sq_confined < 2 || programs) {", "if (programs) {")]),
    ("closed", "the compiler forgets --confined", BOTH, [(MAIN, 'if (app.confined) try argv.append(app.a, "-DSQ_CONFINED");', ""), (MAIN, 'if (app.confined) "#define SQ_CONFINED 1\\n" else ', "")]),
    ("closed", "a gate that does not start counts as one", BOTH, [(RUNTIME, 'if (some && !sq_gate_start(sq_gate_serve_net, &sq_gate_net)) sq_confine_why = "it cannot start its gate";', "if (some && !sq_gate_start(sq_gate_serve_net, &sq_gate_net)) sq_confined = 2;")]),
    ("closed", "a folder that is not there is left out of the limits", BOTH, [(RUNTIME, "if (e) wrong = sq_limit_wrong(kind, path, strerror(e));", "(void)e;"),
        (RUNTIME, "(wrong = sq_rule_path(p, \"subpath\", path))) wrong = sq_limit_wrong(kind, path, wrong);", "sq_rule_path(p, \"subpath\", path)) continue;")]),
    ("closed", "the system refuses, and it counts as held", BOTH, [(RUNTIME, '{ sq_confine_why = "it already runs inside a sandbox"; return; }', "{ sq_confined = 2; return; }"), (RUNTIME, "sq_confined = folders ? 1 : 2;", "sq_confined = 2;")]),
    ("closed", "limits.files says yes when nothing holds", BOTH, [(RUNTIME, "    if (!(sq_may & SQ_NARROW_FILES)) return NULL;\n    if (sq_confined < 2) return sq_confine_why;", "    if (!(sq_may & SQ_NARROW_FILES) || sq_confined < 2) return NULL;")]),
    ("closed", "--confined and --sanitize go together", BOTH, [(MAIN, "if (app.confined and (app.unconfined or app.thread_sanitize or app.sanitize))", "if (app.confined and app.unconfined)")]),
    ("closed", "a limit with a slip in its name is passed over", BOTH, [("compiler/manifest.zig", 'return r.fail("`[limits]` has no setting `{s}`; there are read, write, listen, connect and graphics", .{k});', "continue;")]),

    # A program that compiled does not any more, or does something else.
    ("kept", "a function has another name", BOTH, [(STD + "stats.sq", "pub fn min_max(", "pub fn extremes("), (STD + "stats.sq", "assert_eq(min_max(xs)?", "assert_eq(extremes(xs)?"), (STD + "stats.sq", "= min_max([])", "= extremes([])")]),
    ("kept", "two parameters of one type change places", BOTH, [(STD + "bytes.sq", "pub fn starts_with(data: Vec(u8), prefix: Vec(u8))", "pub fn starts_with(prefix: Vec(u8), data: Vec(u8))")]),
    ("kept", "a function has one effect more", BOTH, [(STD + "stats.sq", "pub fn median(xs: Vec(f64)) !alloc ->", "pub fn median(xs: Vec(f64)) !alloc !io ->")]),
    ("kept", "a server has one thread where it had sixteen", BOTH, [(STD + "http.sq", "    threads: i64 = 16\n", "    threads: i64 = 1\n")]),
    ("kept", "`grid` is a word of the language now", BOTH, [("compiler/lexer.zig", '.{ "ensures", .kw_ensures },', '.{ "ensures", .kw_ensures }, .{ "grid", .kw_ensures },')]),
    ("kept", "a warning is an error now", BOTH, [("compiler/check.zig", '.severity = .warning, .code = "EFF_UNUSED"', '.severity = .@"error", .code = "EFF_UNUSED"')]),
    ("kept", "a trap ends with another number", BOTH, [("compiler/lib/runtime/squid.c", "_exit(134);", "_exit(1);")]),
    ("kept", "HTML lets `'` through", BOTH, [(STD + "html.sq", '.replace("\\"", "&quot;").replace("\'", "&#39;")', '.replace("\\"", "&quot;")')]),
    ("kept", "bytes.starts_with looks at the first byte only", BOTH, [(STD + "bytes.sq", "data.len() >= prefix.len() && matches(data, 0, prefix)", "data.len() >= prefix.len() && (prefix.len() == 0 || data[0] == prefix[0])")]),

    # A mistake goes on, or is told of somewhere else.
    ("loud", "sums that are too big go round", BOTH, [(HEAD, '{ T r; if (SQ_UNLIKELY(__builtin_add_overflow(a, b, &r))) sq_trap(s, "integer overflow"); return r; }', "{ T r; (void)s; (void)__builtin_add_overflow(a, b, &r); return r; }")]),
    ("loud", "differences below the smallest number go round", BOTH, [(HEAD, '{ T r; if (SQ_UNLIKELY(__builtin_sub_overflow(a, b, &r))) sq_trap(s, "integer overflow"); return r; }', "{ T r; (void)s; (void)__builtin_sub_overflow(a, b, &r); return r; }")]),
    ("loud", "a number that does not fit loses its upper part", BOTH, [(HEAD, "(int64_t x, const SqSite *s) { T r; if (SQ_UNLIKELY(__builtin_add_overflow(x, 0, &r))) sq_trap_convert(s, #name); return r; }", "(int64_t x, const SqSite *s) { (void)s; return (T)x; }")]),
    ("loud", "a float that does not fit is the largest number", BOTH, [(HEAD, "{ if (SQ_UNLIKELY(!(x > lo && x < hi))) sq_trap_convert(s, #name); return (T)x; }", "{ (void)s; return x > lo && x < hi ? (T)x : (T)0; }")]),
    ("loud", "a shift that is too far gives zero", BOTH, [(HEAD, '{ if (SQ_UNLIKELY(b >= sizeof(T) * 8)) sq_trap(s, "shift out of range"); T r', "{ if (b >= sizeof(T) * 8) return 0; T r")]),
    ("loud", "a slice may cut a character in two", BOTH, [("compiler/lib/runtime/squid.c", 'if (SQ_UNLIKELY(!sq_boundary(s, from) || !sq_boundary(s, to))) sq_trap(site, "the slice cuts a character in two");', "")]),
    ("loud", "an error that nobody looks at is a value like others", BOTH, [("compiler/check.zig", 'return c.fail("TYP_UNUSED_RESULT", n.span, "this can fail and nothing looks at the error; use `?`, `match`, or `let _ = ...` to ignore it", .{});', "return n;")]),
    ("loud", "a case that is missing is not told of", BOTH, [("compiler/check.zig", "        if (gap) |w| {\n            if (std.mem.eql(u8, w[0], \"_\")", "        if (gap) |w| {\n            if (w.len > 0) return;\n            if (std.mem.eql(u8, w[0], \"_\")")]),
    ("loud", "a closure may change its copy", BOTH, [("compiler/check.zig", "                    .let_, .param_mut => {},\n                    .param => return c.failNote(\"MUT_PARAM\", e.span, l.span, \"it is declared here\"", "                    .let_, .param_mut, .captured => {},\n                    .param => return c.failNote(\"MUT_PARAM\", e.span, l.span, \"it is declared here\""),
        ("compiler/check.zig", '                    .captured => return c.fail("MUT_CAPTURED", e.span, "a closure holds a copy of `{s}`, so changing it here would be lost; return the new value, or share a `Mutex`", .{name}),\n', "")]),
    # The claim `memory`, by the one who wrote its check: a copy left out before a change,
    ("memory", "a value that was read is not copied although the same statement changes its variable afterwards", BOTH, [(CODE, "        for (later) |x| if (Mutates.check_(x, r)) return f.keep(v);\n", "        for (later) |x| if (Mutates.check_(x, r)) break;\n")]),
    ("memory", "a list that two variables hold is changed in place", BOTH, [(HEAD, "if (x ? SQ_UNLIKELY(!sq_unique(&x->h) || extra > x->cap - x->len) : extra != 0) sq_vec_make(v, extra, t);", "if (x ? SQ_UNLIKELY(extra > x->cap - x->len) : extra != 0) sq_vec_make(v, extra, t);")]),
    ("memory", "an entry of a map that two variables hold is changed in place", BOTH, [(HEAD, "    sq_map_own(m, k, v);\n    return sq_map_value(*m, i);", "    return sq_map_value(*m, i);")]),
    ("memory", "a loop that writes a list by its index keeps the old address after the list was copied", BOTH, [(HEAD, "        sq_vec_own(v, 0, t);\n        *data = (*v)->data;\n        *mine = true;", "        sq_vec_own(v, 0, t);\n        *mine = true;")]),
    # a count dropped a statement too early,
    ("memory", "a variable is emptied for `return` although a `defer` still reads it", BOTH, [(CODE, "            .defer_ => return false, // It may still read the variable.\n", "            .defer_ => {},\n")]),
    ("memory", "the error that `?` passes on is not counted", BOTH, [(CODE, "                        f.line(\"{s}\", .{g.retainText(from, code)});\n", "")]),
    ("memory", "`extend` does not count the elements that it copies", BOTH, [(SQUID_C, "    if (t->retain)\n        for (int64_t i = 0; i < n; i++) t->retain(at + i * t->size);\n    (*v)->len += n;\n}", "    (*v)->len += n;\n}")]),
    ("memory", "`truncate` lets go of the last element that it keeps", BOTH, [(SQUID_C, "        for (int64_t i = n; i < old; i++) t->drop((*v)->data + i * t->size);", "        for (int64_t i = n > 0 ? n - 1 : 0; i < old; i++) t->drop((*v)->data + i * t->size);")]),
    # a borrowed value kept past its owner,
    ("memory", "a closure does not count what it takes along", BOTH, [(CODE, "                f.line(\"{s}\", .{g.retainText(x.ty, at)});\n", "")]),
    ("memory", "the names of a pattern stay borrowed although the body changes what they were taken from", BOTH, [(CODE, "            later.append(f.g.a, then) catch oom();\n            const v = f.subject(c.node, later.items);", "            const v = f.subject(c.node, later.items);")]),
    ("memory", "the key of `m[k] = ...` stays borrowed from the map that is written", BOTH, [(CODE, "const own_key = if (x.index.kind == .str) f.owned(m.key, i.code) else f.keep(i);", "const own_key = if (x.index.kind == .str) f.owned(m.key, i.code) else f.alias(i);")]),
    ("memory", "the length of a row is taken before the loop although its index changes the list (67eee35)", BOTH, [(CODE, "if (u.g.isLen(c.inst) and u.isRow(c.args[0].node) and !Mutates.check_(c.args[0].node.kind.index.index, root(c.args[0].node).?)) {", "if (u.g.isLen(c.inst) and u.isRow(c.args[0].node)) {")]),
    ("memory", "the text whose pieces a loop goes through stays borrowed although the body changes it", BOTH, [(CODE, "                        var v = f.steady(x.node, f.expr(x.node), later);\n                        if (!v.cheap) v = f.alias(v);", "                        var v = f.steady(x.node, f.expr(x.node), later[0..0]);\n                        if (!v.cheap) v = f.alias(v);")]),
    ("memory", "`map.get` reads the entry before the first for a key that is not there", BOTH, [(CORE, "if slot < 0 { .none } else { .some(self._value(slot)) }", "if slot < -1 { .none } else { .some(self._value(slot)) }")]),
    # and a `mut` argument that is also read.
    ("memory", "`f(mut a, a?)`: nobody knows that what `a?` gives lies in `a` (0.2.0)", BOTH, [(CODE, "        .try_ => |t| root(t.value),\n", "")]),
    ("memory", "`f(mut a, a.x)`: what is read from the variable that the call changes is not copied", BOTH, [(CODE, "            if (!v.owned and a.node.kind != .str) if (g.holder(a.node)) |r| for (args) |x| {\n                if (x.is_mut and root(x.node) == r) {", "            if (!v.owned and a.node.kind != .str) if (g.holder(a.node)) |r| for (args) |x| {\n                if (x.is_mut and root(x.node) == r and a.is_mut) {")]),
    ("memory", "`xs.insert(0, xs[1])`: what a function of the library reads from the list that it changes is not copied", BOTH, [(CODE, "            } else if (!v.owned and !copes and a.node.kind != .str) if (g.holder(a.node)) |r| for (args) |x| {\n                if (x.is_mut and root(x.node) == r) {", "            } else if (!v.owned and !copes and a.node.kind != .str) if (g.holder(a.node)) |r| for (args) |x| {\n                if (x.is_mut and root(x.node) == r and a.is_mut) {")]),
    ("memory", "`xs.extend(xs[a..b])` reads the old elements after the list has moved", BOTH, [(HEAD, "    if (same) more = x;\n", "")]),
    # The claim `twins`, by the one who wrote its check: one compiler disagrees with the other.
    ("twins", "the Zig compiler names temporaries differently from the self-hosted compiler", BOTH, [(CODE, 'return f.g.fmt("t{d}", .{f.n});', 'return f.g.fmt("tmp_{d}", .{f.n});')]),
    ("twins", "the Zig compiler phrases an unknown guide topic differently", BOTH, [(MAIN, 'fatal("the guide has no topic {s}. There are {s}", .{ topic, names });', 'fatal("unknown guide topic {s}. Available: {s}", .{ topic, names });')]),
    ("twins", "the Zig compiler formats diagnostic carets differently", BOTH, [("compiler/diag.zig", "try w.writeByte('^');", "try w.writeByte('~');")]),
]

# By somebody who had not seen the checks, and who wanted them to miss something.
BLIND = Path(__file__).with_name("planted.json")
THEIRS = json.loads(BLIND.read_text()) if BLIND.exists() else []
FAULTS += [(f["claim"], "blind: " + f["what"], tuple(f.get("on", BOTH)), [(c["file"], c["old"], c["new"]) for c in f["changes"]]) for f in THEIRS]
# Whether the check found it the first time. Nobody is blind twice, so this is written down once and stays.
FIRST = {(f["claim"], f["what"]): f["first"] for f in THEIRS}
if not all(x in ("found", "missed") for x in FIRST.values()): raise SystemExit("planted.json: `first` is found or missed")
