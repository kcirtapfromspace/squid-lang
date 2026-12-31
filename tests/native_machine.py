"""Forced native tests on Apple silicon and System V x86-64. Run from the repository root."""
import sys
import platform
import os
import re
import struct
import subprocess
from pathlib import Path

tmp = Path(".cache/native").resolve()
tmp.mkdir(parents=True, exist_ok=True)
os.environ["SQUID_CACHE"] = str(tmp)
root = Path(__file__).resolve().parents[1]
worktrees = root.parent if root.parent.name == "wt" else root / ".tools/wt"
sc = worktrees / "self/zig-out/bin/squidc-self"
if not sc.exists():
    sc = Path(os.environ.get("SQUIDC_SELF", root / "self/zig-out/bin/squidc-self"))
intel = platform.machine() in ("x86_64", "AMD64")
mac = platform.system() == "Darwin"
src = Path("self/src")


def run(*args):
    subprocess.run(args, check=True, timeout=120)


def encoder():
    source = (src / "native_arm64.sq").read_text()
    vectors = {"regs.page(9,0)": "adrp x9, 0", "jump(-16) | 0x80000000": "bl .-16", "jump(-16)": "b .-16", "skip(6)": "b.vs .+8", "boolean(9, 11)": "cset x9,lt"}
    vectors.update({
        "imm(0xb1000000,11,13,7)": "adds x11,x13,#7",
        "imm(0xf1000000,31,13,7)": "cmp x13,#7",
        "rr(LX - 0x1000000,9,13) | (511 << 12)": "ldur x9,[x13,#-1]",
        "rr(SX - 0x1000000,9,13) | (511 << 12)": "stur x9,[x13,#-1]",
        "0x1000006a": "adr x10,.+12",
        "0x8b0b094a": "add x10,x10,x11,lsl #2",
        "0xd61f0140": "br x10",
    })
    for name, asm in re.findall(r"^const (\w+) = 0x\w+ // (.*)", source, re.M):
        expr = dict(FCMP="tri(FCMP,0,13,23)", MSUB="tri(MSUB,9,13,23) | (12 << 10)",
                    ADD_SP="tri(ADD_SP,9,31,23)").get(name)
        if not expr:
            if name in ("MOVK", "MOVZ"):
                expr = f"wide({name},9,32769,3)"
            elif "#7" in asm or "[x13" in asm:
                expr = f"imm({name},9,13,7)"
            elif "23" in asm:
                expr = f"tri({name},9,13,23)"
            elif "13" in asm:
                expr = f"rr({name},9,13)"
            else:
                expr = name
        vectors[expr] = asm
    assert len(vectors) >= 64
    (tmp / "check.s").write_text(".text\n" + "\n".join(vectors.values()) + "\n")
    run("cc", "-c", tmp / "check.s", "-o", tmp / "check.o")
    obj = (tmp / "check.o").read_bytes()
    pos = obj.index(b"__text\0")
    size, offset = struct.unpack_from("<QI", obj, pos + 40)
    (tmp / "native_ir.sq").write_bytes((src / "native_ir.sq").read_bytes())
    (tmp / "native_regs.sq").write_bytes((src / "native_regs.sq").read_bytes())
    body = "\n".join(f"word(mut out, {expr})" for expr in vectors)
    (tmp / "check.sq").write_text('import "std/fs"\n' + source + f"""
fn main() !fs !alloc !panic {{
let out: Vec(u8) = []
{body}
fs.write("{tmp}/bytes",out).unwrap()
}}
""")
    run(sc, "run", tmp / "check.sq")
    actual = (tmp / "bytes").read_bytes()
    assert len(actual) == size
    for i, asm in enumerate(vectors.values()):
        assert actual[i*4:i*4+4] == obj[offset+i*4:offset+i*4+4], asm
    print(len(vectors), "assembler comparisons")


def generate(x64):
    run(sc, "run", "self/tests/arm.sq", "--", "x64" if x64 else "arm64")


def execute():
    runner = tmp / "runner"
    tester = tmp / "tester"
    flags = ["cc", "-Wall", "-Wextra", "-Werror", "-O1", "-fno-omit-frame-pointer", "compiler/lib/runtime/runner.c"]
    if not mac:
        flags.extend(["-pthread", "-lm"])
        flags.remove("-Werror")
    run(*flags, "-o", runner)
    header = Path("self/tests/arm_abi.h").resolve()
    run(*flags, f'-DSQ_RUNNER_TEST="{header}"', "-o", tester)
    generate(intel)
    assert subprocess.check_output([runner, tmp / "plain.bin"], timeout=10) == b"42\n"
    for name in ("numbers", "abi", "pressure", "far", "calls", "edges"):
        run(tester, tmp / f"{name}.bin")

    def result(path, status, message):
        p = subprocess.run([runner, path], capture_output=True, timeout=10)
        assert p.returncode == status and message in p.stderr, p

    result(tmp / "sum.bin", 42, b"")
    assert struct.unpack_from("<Q", (tmp / "calls.bin").read_bytes(), 40)[0] == 1
    result(tmp / "trace.bin", 134, b"trap: deliberate\n  from inner\n  from main\n")
    result(tmp / "abi.bin", 126, b"unknown import")
    trace = (tmp / "trace.bin").read_bytes()
    code, ro, rw, imports, fixes = struct.unpack_from("<5Q", trace, 8)
    assert imports == 1 and fixes == 1
    start = 72 + code + ro + rw + 8 + len("sq_trap")
    bad = tmp / "invalid.bin"
    for at, value, reason in [(start, code-4, b"fix location"),
                              (start+8, imports, b"fix import"),
                              (64, code, b"image header")]:
        buf = bytearray(trace)
        struct.pack_into("<Q", buf, at, value)
        bad.write_bytes(buf)
        result(bad, 126, reason)
    bad.write_bytes(trace[:-1])
    result(bad, 126, b"short image")
    print("native execution, trap frames and loader checks passed")


def assemble(source):
    (tmp / "intel.s").write_text(".text\n" + source + "\n")
    run("cc", "-target", "x86_64-apple-macos", "-c", tmp / "intel.s", "-o", tmp / "intel.o")
    obj = (tmp / "intel.o").read_bytes()
    pos = obj.index(b"__text\0")
    size, offset = struct.unpack_from("<QI", obj, pos + 40)
    return obj[offset:offset + size]


def x64_encoder():
    vectors = []

    def add(expr, asm):
        vectors.append(("c." + expr, asm))

    add("number(9, 4294967295)", "movl $4294967295,%r9d")
    add("number(0, 0x8000000000000000)", "movabsq $0x8000000000000000,%rax")
    add("mov(13, 11)", "movq %r11,%r13")
    add("mem(0x8d, 7, 4, 0, true)", "leaq (%rsp),%rdi")
    add("mem(0xc6, 0, 4, 0, false)\nc.byte(0)", "movb $0,(%rsp)")
    add("mem(0x8d, 0, 5, 16, true)", "leaq 16(%rbp),%rax")
    for ty, op, store, reg in [
        ("i8", "movsbq", "movb", "al"), ("i16", "movswq", "movw", "ax"),
        ("i32", "movslq", "movl", "eax"), ("i64", "movq", "movq", "rax"),
        ("u8", "movzbq", "movb", "al"), ("u16", "movzwq", "movw", "ax"),
        ("u32", "movl", "movl", "eax"), ("u64", "movq", "movq", "rax"),
        ("f64", "movsd", "movsd", "xmm14"),
    ]:
        d = 14 if ty == "f64" else 0
        dst = "xmm14" if d else "eax" if ty == "u32" else "rax"
        add(f"access(true, {d}, 4, 70001, .{ty})", f"{op} 70001(%rsp),%{dst}")
        add(f"access(false, {d}, 1, -1, .{ty})", f"{store} %{reg},-1(%rcx)")
        if not d:
            add(f"extend(1, 0, .{ty})", f"{op} %{reg},%{'ecx' if ty == 'u32' else 'rcx'}")
    add("extend(0, 7, .i8)", "movsbq %dil,%rax")
    for op, mnemonic in [(1, "add"), (9, "or"), (0x21, "and"), (0x29, "sub"),
                         (0x31, "xor"), (0x39, "cmp"), (0x85, "test")]:
        add(f"rr({op}, 1, 0, true)", f"{mnemonic}q %rcx,%rax")
    for op, mnemonic in [(4, "mul"), (6, "div"), (7, "idiv")]:
        add(f"rr(0xf7, {op}, 1, true)", f"{mnemonic}q %rcx")
    for op, mnemonic in [(4, "shl"), (5, "shr"), (7, "sar")]:
        add(f"rr(0xd3, {op}, 0, true)", f"{mnemonic}q %cl,%rax")
    add("rr(0x83, 0, 0, true)\nc.byte(8)", "addq $8,%rax")
    add("rr(0x83, 5, 0, true)\nc.byte(8)", "subq $8,%rax")
    add("rr(0x83, 7, 0, true)\nc.byte(8)", "cmpq $8,%rax")
    for op, mnemonic in [(4, "shl"), (5, "shr"), (7, "sar")]:
        add(f"rr(0xc1, {op}, 0, true)\nc.byte(3)", f"{mnemonic}q $3,%rax")
        add(f"rr(0xd1, {op}, 0, true)", f"{mnemonic}q %rax")
    add("rr(0xfaf, 0, 1, true)", "imulq %rcx,%rax")
    add("rr(0x6b, 0, 0, true)\nc.byte(5)", "imulq $5,%rax,%rax")
    add("rr(0xd1, 5, 0, true)", "shrq %rax")
    add("rr(0x83, 4, 1, true)\nc.byte(1)", "andq $1,%rcx")
    add("rr(0x83, 7, 1, true)\nc.byte(-1)", "cmpq $-1,%rcx")
    add("rr(0x81, 5, 4, true)\nc.long(4096)", "subq $4096,%rsp")
    add("rr(0x83, 5, 4, true)\nc.byte(32)", "subq $32,%rsp")
    add("rr(0x20, 1, 0, false)", "andb %cl,%al")
    add("rr(8, 1, 0, false)", "orb %cl,%al")
    add("rr(0xff, 2, 0, false)", "callq *%rax")
    add("rr(0xff, 4, 0, false)", "jmpq *%rax")
    add("byte(0xff)\nc.byte(0x15)\nc.long(16)", "callq *16(%rip)")
    add("address(.runtime(0), 0)", "movq 0(%rip),%rax")
    add("address(.func(0), 0)", "leaq 0(%rip),%rax")
    add("opcode(0x488d)\nc.byte(13)\nc.long(5)", "leaq 5(%rip),%rcx")
    add("byte(0xe8)\nc.long(0)", "callq Lcall\nLcall:")
    add("branch(-1, 0)", "{disp32} jmp Lend\nLend:")
    for i, cond in enumerate("o no b ae e ne be a s ns p np l ge le g".split()):
        add(f"setcc({i}, 0)", f"set{cond} %al")
        add(f"branch({i}, 0)", f"{{disp32}} j{cond} L{i}\nL{i}:")
    for op, m in [(0xf10, "mov"), (0xf58, "add"), (0xf5c, "sub"), (0xf59, "mul"), (0xf5e, "div")]:
        add(f"sse({op}, 14, 15)", f"{m}sd %xmm15,%xmm14")
    add("sse(0xf2a, 14, 0)", "cvtsi2sdq %rax,%xmm14")
    add("sse(0xf2c, 0, 14)", "cvttsd2siq %xmm14,%rax")
    add("bits(true, 14, 0)", "movq %rax,%xmm14")
    add("bits(false, 14, 0)", "movq %xmm14,%rax")
    add("byte(0x66)\nc.rr(0xf2e, 14, 15, false)", "ucomisd %xmm15,%xmm14")
    add("rr(0xfba, 5, 0, true)\nc.byte(63)", "btsq $63,%rax")
    add("rr(0xfba, 7, 0, true)\nc.byte(63)", "btcq $63,%rax")
    add("copy(24, false)", "movl $24,%ecx\nrep movsb")
    add("copy(8, true)", "movl $0,%eax\nmovl $8,%ecx\nrep stosb")
    add("byte(0x55)\nc.mov(5, 4)\nc.end()", "pushq %rbp\nmovq %rsp,%rbp\nleave\nretq")
    add("opcode(0x4899)\nc.opcode(0xf0b)", "cqto\nud2")
    expected = assemble("\n".join(asm for _, asm in vectors))
    body = "\n".join(expr for expr, _ in vectors)
    for file in ("native_ir.sq", "native_regs.sq"):
        (tmp / file).write_bytes((src / file).read_bytes())
    source = (src / "native_x64.sq").read_text()
    (tmp / "intel.sq").write_text('import "std/fs"\n' + source + f"""
fn main() !fs !alloc !panic {{
let c = Code {{}}
{body}
fs.write("{tmp}/intel.bytes", c.bytes).unwrap()
}}
""")
    run(sc, "run", tmp / "intel.sq")
    assert (tmp / "intel.bytes").read_bytes() == expected
    print(len(vectors), "x86-64 assembler comparisons")


def roundtrip():
    """Reassemble complete Intel images, retaining the chosen branch widths."""
    for name in ("sum", "edges", "trace", "abi", "numbers", "pressure", "plain", "calls", "far"):
        blob = (tmp / f"{name}.bin").read_bytes()
        assert blob[:8] == b"SQX64001"
        size = struct.unpack_from("<Q", blob, 8)[0]
        code = blob[72:72 + size]
        assert assemble(f'.incbin "{tmp}/{name}.bin",72,{size}') == code
        instructions = []
        targets = set()
        with subprocess.Popen(["xcrun", "llvm-objdump", "-d", tmp / "intel.o"],
                              stdout=subprocess.PIPE, text=True) as dump:
            for line in dump.stdout:
                if not re.match(r"^\s*[0-9a-f]+:", line):
                    continue
                head, asm = line.split("\t", 1)
                addr = int(head.split(":")[0], 16)
                asm = asm.split("##")[0].strip()
                branch = re.fullmatch(r"(j\w+|callq)\s+0x([\da-f]+).*", asm)
                if branch:
                    dest = int(branch[2], 16)
                    targets.add(dest)
                    prefix = "{disp32} " if code[addr] in (0xe9, 0xf) else ""
                    asm = f"{prefix}{branch[1]} L{dest}"
                instructions.append((addr, asm))
            assert dump.wait() == 0
        actual = assemble("\n".join((f"L{a}: " if a in targets else "") + asm
                                    for a, asm in instructions))
        assert actual == code, name
        print(name, len(instructions), "instructions reassembled")


def main():
    if mac:
        if not intel:
            encoder()
        generate(True)
        x64_encoder()
        if "--roundtrip" in sys.argv:
            roundtrip()
    execute()


if __name__ == "__main__":
    main()
