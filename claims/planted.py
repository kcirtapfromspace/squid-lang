"""Faults that we put into the compiler on purpose, one at a time. A check that does not find them is not worth much, and the share that it finds is its proof.

Each has a name, the claim that it breaks, the systems where it does so, and what is replaced by what. Written before the check was tried on them."""
import json
from pathlib import Path

RUNTIME, MAIN, STD = "compiler/lib/runtime/confine.c", "compiler/main.zig", "compiler/lib/std/"
STOP = 'cannot be held to the limits in its squid.toml: %s\\n", sq_confine_why);\n    _exit(1);'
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
    ("closed", "a limit with a slip in its name is passed over", BOTH, [("compiler/manifest.zig", 'return r.fail("`[limits]` has no setting `{s}`; there are read, write, listen and connect", .{k});', "continue;")]),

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
]

# By somebody who had not seen the checks, and who wanted them to miss something.
BLIND = Path(__file__).with_name("planted.json")
if BLIND.exists(): FAULTS += [(f["claim"], "blind: " + f["what"], tuple(f.get("on", BOTH)), [(c["file"], c["old"], c["new"]) for c in f["changes"]]) for f in json.loads(BLIND.read_text())]
