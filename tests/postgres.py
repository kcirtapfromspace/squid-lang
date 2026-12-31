#!/usr/bin/env python3
"""Integration tests for std/postgres against a throwaway local PostgreSQL server."""
import glob
import os
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

# A small or busy machine: waits and limits grow together, so that the tests still show the same.
STRETCH = float(os.environ.get("SQUID_SLOW", "1"))

ROOT = Path(__file__).resolve().parent.parent
SQUIDC = os.environ.get("SQUIDC", str(ROOT / "zig-out/bin/squidc"))

MAIN_SUITE = r'''
import "std/env"
import "std/postgres"
import "std/task"
import "std/time"

struct Note {
    id: i64
    text: str
    tag: str = "none"
    note_opt: Option(str)
}

struct AllScalars {
    c_i8: i8
    c_i16: i16
    c_i32: i32
    c_i64: i64
    c_u8: u8
    c_u16: u16
    c_u32: u32
    c_u64: u64
    c_f4: f64
    c_f8: f64
    c_num: f64
    c_bool: bool
    c_text: str
    c_bytes: Vec(u8)
    c_opt_some: Option(i64)
    c_opt_none: Option(i64)
}

struct TypeTexts {
    c_i2: i16
    c_i4: i32
    c_i8: i64
    c_num: str
    c_text: str
    c_uuid: str
    c_json: str
    c_jsonb: str
    c_ts: str
    c_date: str
    c_enum: str
    c_bool: bool
    c_bytes: Vec(u8)
}

struct ArrayRow {
    ints: Vec(i64)
    smalls: Vec(u8)
    floats: Vec(f64)
    nums: Vec(f64)
    flags: Vec(bool)
    words: Vec(str)
    enums: Vec(str)
    blobs: Vec(Vec(u8))
    maybes: Vec(Option(i64))
    empty_arr: Vec(i64)
    null_arr: Option(Vec(i64))
    some_arr: Option(Vec(i64))
}

struct OneI8 { v: i8 }
struct OneI16 { v: i16 }
struct OneI32 { v: i32 }
struct OneI64 { v: i64 }
struct OneU8 { v: u8 }
struct OneU16 { v: u16 }
struct OneU32 { v: u32 }
struct OneU64 { v: u64 }
struct OneF64 { v: f64 }
struct OneBool { v: bool }
struct OneStr { v: str }
struct OneBytes { v: Vec(u8) }
struct OneArray { v: [i64; 2] }
struct OneArrI64 { v: Vec(i64) }
struct OneArrStr { v: Vec(str) }

struct BadRow { required_col: i64, other: str }

fn test_basic_and_errors(url: str) !db !net !panic !alloc -> Result(unit, postgres.DbError) {
    let db = postgres.open(url)?
    db.script("create table notes(id bigserial primary key, text text not null unique)")?
    assert_eq(db.exec("insert into notes(text) values ($1)", [.text("hi")])?, 1)
    assert_eq(db.exec("insert into notes(text) values ($1)", [.text("bye")])?, 1)

    // Rows into struct, extra columns ignored, defaults and Option applied.
    let notes = db.query<Note>("select id, text, 999 as extra_col from notes where id > $1 order by id", [.int(0)])?
    assert_eq(notes, [
        Note { id: 1, text: "hi", tag: "none", note_opt: .none },
        Note { id: 2, text: "bye", tag: "none", note_opt: .none },
    ])

    let one = db.query_one<Note>("select id, text from notes where id = $1", [.int(1)])?
    assert_eq(one, .some(Note { id: 1, text: "hi", tag: "none", note_opt: .none }))
    let missing_row = db.query_one<Note>("select id, text from notes where id = $1", [.int(999)])?
    assert_eq(missing_row, .none)

    // Single-column scalar query and update/delete row counts.
    let ids = db.query<i64>("select id from notes order by id", [])?
    assert_eq(ids, [1, 2])
    assert_eq(db.exec("select 1", [])?, 0)
    assert_eq(db.exec("select * from notes", [])?, 0)
    assert_eq(db.exec("insert into notes(text) values ($1) returning id", [.text("ret")])?, 1)
    assert_eq(db.exec("update notes set text = text returning id", [])?, 3)
    assert_eq(db.exec("delete from notes where text = $1 returning id", [.text("ret")])?, 1)
    assert_eq(db.exec("update notes set text = $1 where id = $2", [.text("hello"), .int(1)])?, 1)
    assert_eq(db.exec("delete from notes where id = $1", [.int(2)])?, 1)

    // Unique violation gives SQLSTATE 23505 and is_unique() == true.
    let dup = db.exec("insert into notes(text) values ($1)", [.text("hello")])
    assert(dup.is_err())
    let de = dup.error().unwrap()
    assert_eq(de.code, "23505")
    assert(de.is_unique())
    assert_eq(de.sql, "insert into notes(text) values ($1)")
    assert("${de}".contains("23505"))

    // Non-unique SQL error has real SQLSTATE and is_unique() == false.
    let syntax_err: Result(Vec(i64), postgres.DbError) = db.query("select from where", [])
    assert(syntax_err.is_err())
    let se = syntax_err.error().unwrap()
    assert_eq(se.code, "42601")
    assert(!se.is_unique())

    // Missing required column names the column (both with rows and with zero rows).
    let miss1: Result(Vec(BadRow), postgres.DbError) = db.query("select 'x'::text as other", [])
    assert(miss1.is_err())
    assert(miss1.error().unwrap().message.contains("required_col"))
    let miss0: Result(Vec(BadRow), postgres.DbError) = db.query("select 'x'::text as other where false", [])
    assert(miss0.is_err())
    assert(miss0.error().unwrap().message.contains("required_col"))

    // Null into non-Option field names the column.
    let null_err: Result(Vec(OneI64), postgres.DbError) = db.query("select null::bigint as v", [])
    assert(null_err.is_err())
    assert(null_err.error().unwrap().message.contains("v"))

    // Empty query and multi-statement query in exec/query are errors.
    assert(db.exec("", []).is_err())
    assert(db.exec("select 1; select 2", []).is_err())
    let no_cols: Result(Vec(i64), postgres.DbError) = db.query("create temp table _empty_t(x int)", [])
    assert(no_cols.is_err())
    let fixed: Result(Vec(OneArray), postgres.DbError) = db.query("select array[1, 2]::bigint[] as v", [])
    assert(fixed.error().unwrap().message.contains("a `Vec` is needed, not an array of fixed size, for column: v"))
    .ok
}

fn test_params_and_injection(url: str) !db !net !panic !alloc -> Result(unit, postgres.DbError) {
    let db = postgres.open(url)?
    db.script("""
        create type mood as enum ('happy', 'calm');
        create table typed(
            c_i2 smallint,
            c_i4 integer,
            c_i8 bigint,
            c_num numeric,
            c_text text,
            c_uuid uuid,
            c_json json,
            c_jsonb jsonb,
            c_ts timestamptz,
            c_date date,
            c_enum mood,
            c_bool boolean,
            c_bytes bytea
        );
    """)?

    let evil = "'; drop table typed; -- $1 $$ \\ ' or '1'='1"
    let u = "550e8400-e29b-41d4-a716-446655440000"
    let _ = db.exec(
        "insert into typed values ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13)",
        [
            .int(32000),
            .int(2000000000),
            .int(9000000000000),
            .int(123456789012345),
            .text(evil),
            .text(u),
            .text("{\"k\":1}"),
            .text("{\"a\":[1,2]}"),
            .text("2026-05-01T12:30:00Z"),
            .text("2026-05-01"),
            .text("happy"),
            .bool(true),
            .bytes([0, 1, 127, 128, 255]),
        ]
    )?

    let rows = db.query<TypeTexts>("select * from typed", [])?
    assert_eq(rows.len(), 1)
    let r = rows[0]
    assert_eq(r.c_i2, 32000)
    assert_eq(r.c_i4, 2000000000)
    assert_eq(r.c_i8, 9000000000000)
    assert_eq(r.c_num, "123456789012345")
    assert_eq(r.c_text, evil)
    assert_eq(r.c_uuid, u)
    assert_eq(r.c_json, "{\"k\":1}")
    assert(r.c_jsonb.contains("[1, 2]"))
    assert(r.c_ts.starts_with("2026-05-01"))
    assert_eq(r.c_date, "2026-05-01")
    assert_eq(r.c_enum, "happy")
    assert_eq(r.c_bool, true)
    assert_eq(r.c_bytes, [0, 1, 127, 128, 255])

    // Empty bytes and UTF-8 text round-trip.
    let utf8 = "café 日本語 🦑"
    let got_s = db.query_one<str>("select $1::text", [.text(utf8)])?
    assert_eq(got_s, .some(utf8))
    let got_b = db.query_one<Vec(u8)>("select $1", [.bytes([])])?
    assert_eq(got_b, .some([]))

    // NUL byte in text parameter is rejected, never truncated.
    let nul_str = "abc" + str.from_utf8([0]).unwrap() + "def"
    let nul_res = db.exec("insert into typed(c_text) values ($1)", [.text(nul_str)])
    assert(nul_res.is_err())
    assert_eq(nul_res.error().unwrap().code, "")

    // .int goes as bigint (int8) and .float as float8, so numeric comparisons and arithmetic work.
    assert_eq(db.query_one<bool>("select $1 < $2", [.int(10), .int(2)])?, .some(false))
    assert_eq(db.query_one<i64>("select $1 + $2", [.int(1), .int(2)])?, .some(3))
    assert_eq(db.query_one<bool>("select $1 < $2", [.float(10.5), .float(2.5)])?, .some(false))
    assert_eq(db.query_one<f64>("select $1 + $2", [.float(1.5), .float(2.25)])?, .some(3.75))

    // Operations requiring int4 fail with 42883 and include the bigint hint only when an int was given.
    let date_add: Result(Option(str), postgres.DbError) = db.query_one("select ('2026-01-01'::date + $1)::text", [.int(1)])
    assert(date_add.is_err())
    let dae = date_add.error().unwrap()
    assert_eq(dae.code, "42883")
    assert(dae.message.contains("bigint") && dae.message.contains("$1::int"))
    let rep_err: Result(Option(str), postgres.DbError) = db.query_one("select repeat('x', $1)", [.int(3)])
    assert(rep_err.is_err() && rep_err.error().unwrap().code == "42883")
    assert(rep_err.error().unwrap().message.contains("$1::int"))
    assert_eq(db.query_one<str>("select repeat('x', $1::int)", [.int(3)])?, .some("xxx"))
    // Without an int parameter, 42883 has no bigint hint.
    let no_int_42883: Result(Option(str), postgres.DbError) = db.query_one("select repeat('x', $1)", [.float(3.0)])
    assert(no_int_42883.is_err() && no_int_42883.error().unwrap().code == "42883")
    assert(!no_int_42883.error().unwrap().message.contains("whole number"))
    // Also check 42883 hint with prepared: false.
    let np_hint = postgres.open_with(postgres.Options { url, connections: 1, prepared: false })?
    let rep_np: Result(Option(str), postgres.DbError) = np_hint.query_one("select repeat('x', $1)", [.int(3)])
    assert(rep_np.is_err() && rep_np.error().unwrap().code == "42883")
    assert(rep_np.error().unwrap().message.contains("$1::int"))

    // Type inference failures return 42P18 / 42725 with a clear cast hint.
    let ambig_op: Result(Option(str), postgres.DbError) = db.query_one("select $1 + $2", [.null, .null])
    assert(ambig_op.is_err())
    let ae1 = ambig_op.error().unwrap()
    assert_eq(ae1.code, "42725")
    assert(ae1.message.contains("cast"))
    let ambig_param: Result(Option(bool), postgres.DbError) = db.query_one("select $1 is null", [.null])
    assert(ambig_param.is_err())
    let ae2 = ambig_param.error().unwrap()
    assert_eq(ae2.code, "42P18")
    assert(ae2.message.contains("cast"))

    // Unused parameter is caught before sending; $12 does not satisfy $1.
    let extra_p: Result(Vec(i64), postgres.DbError) = db.query("select $1, $2", [.int(1), .int(2), .int(3)])
    assert(extra_p.is_err())
    assert_eq(extra_p.error().unwrap().code, "")
    assert_eq(extra_p.error().unwrap().message, "there are 3 values but no $3")
    let digit_p: Result(Vec(i64), postgres.DbError) = db.query("select $12", [.int(1), .int(2)])
    assert(digit_p.is_err() && digit_p.error().unwrap().message == "there are 2 values but no $1")
    let one_p: Result(Vec(i64), postgres.DbError) = db.query("select 1", [.int(1)])
    assert(one_p.is_err() && one_p.error().unwrap().message == "there is 1 value but no $1")

    // 08P01 (too few values) does not close the connection (both prepared true and false).
    for prep in [true, false] {
        let p1 = postgres.open_with(postgres.Options { url, connections: 1, prepared: prep })?
        let pid_a = p1.query_one<i64>("select pg_backend_pid()", [])?.unwrap()
        let few: Result(Vec(i64), postgres.DbError) = p1.query("select $1::bigint + $2::bigint", [.int(1)])
        assert(few.is_err() && few.error().unwrap().code == "08P01")
        let pid_b = p1.query_one<i64>("select pg_backend_pid()", [])?.unwrap()
        assert_eq(pid_a, pid_b)
    }

    // Large parameters (2 MB) flush and read without blocking or deadlocking.
    let big_text = "abcdefgh".repeat(262144)
    assert_eq(db.query_one<i64>("select octet_length($1::text)", [.text(big_text)])?, .some(2097152))
    let big_bytes: Vec(u8) = Vec.filled(1048576, 42)
    assert_eq(db.query_one<i64>("select octet_length($1)", [.bytes(big_bytes)])?, .some(1048576))

    // Nullable parameter via .null.
    let null_out = db.query_one<Option(str)>("select $1::text", [.null])?
    assert_eq(null_out, .some(.none))
    .ok
}

fn test_types_and_limits(url: str) !db !net !panic !alloc -> Result(unit, postgres.DbError) {
    let db = postgres.open(url)?

    // All scalar types at their exact limits.
    let lo = db.query_one<AllScalars>("""
        select
            (-128)::smallint as c_i8,
            (-32768)::smallint as c_i16,
            (-2147483648)::int as c_i32,
            (-9223372036854775808)::bigint as c_i64,
            0::smallint as c_u8,
            0::int as c_u16,
            0::bigint as c_u32,
            0::numeric as c_u64,
            (-1.5)::real as c_f4,
            (-1e300)::double precision as c_f8,
            (-12345.6789)::numeric as c_num,
            false as c_bool,
            ''::text as c_text,
            ''::bytea as c_bytes,
            42::bigint as c_opt_some,
            null::bigint as c_opt_none
    """, [])?.unwrap()
    assert_eq(lo.c_i8, -128)
    assert_eq(lo.c_i16, -32768)
    assert_eq(lo.c_i32, -2147483648)
    assert_eq(lo.c_i64, -9223372036854775807 - 1)
    assert_eq(lo.c_u8, 0)
    assert_eq(lo.c_u16, 0)
    assert_eq(lo.c_u32, 0)
    assert_eq(lo.c_u64, 0)
    assert_eq(lo.c_f4, -1.5)
    assert_eq(lo.c_f8, -1e300)
    assert((lo.c_num + 12345.6789).abs() < 1e-9)
    assert_eq(lo.c_bool, false)
    assert_eq(lo.c_text, "")
    assert_eq(lo.c_bytes, [])
    assert_eq(lo.c_opt_some, .some(42))
    assert_eq(lo.c_opt_none, .none)

    let hi = db.query_one<AllScalars>("""
        select
            127::smallint as c_i8,
            32767::smallint as c_i16,
            2147483647::int as c_i32,
            9223372036854775807::bigint as c_i64,
            255::smallint as c_u8,
            65535::int as c_u16,
            4294967295::bigint as c_u32,
            18446744073709551615::numeric as c_u64,
            3.5::real as c_f4,
            1e308::double precision as c_f8,
            987654321.125::numeric as c_num,
            true as c_bool,
            'ok'::text as c_text,
            '\\x00ff7f'::bytea as c_bytes,
            0::bigint as c_opt_some,
            null::bigint as c_opt_none
    """, [])?.unwrap()
    assert_eq(hi.c_i8, 127)
    assert_eq(hi.c_i16, 32767)
    assert_eq(hi.c_i32, 2147483647)
    assert_eq(hi.c_i64, 9223372036854775807)
    assert_eq(hi.c_u8, 255)
    assert_eq(hi.c_u16, 65535)
    assert_eq(hi.c_u32, 4294967295)
    assert_eq(hi.c_u64, 18446744073709551615)
    assert_eq(hi.c_f4, 3.5)
    assert_eq(hi.c_f8, 1e308)
    assert_eq(hi.c_num, 987654321.125)
    assert_eq(hi.c_bool, true)
    assert_eq(hi.c_text, "ok")
    assert_eq(hi.c_bytes, [0, 255, 127])

    // Out-of-range checks must fail and name the column.
    let bad_i8_hi: Result(Vec(OneI8), postgres.DbError) = db.query("select 128::int as v", [])
    assert(bad_i8_hi.is_err() && bad_i8_hi.error().unwrap().message.contains("v"))
    let bad_i8_lo: Result(Vec(OneI8), postgres.DbError) = db.query("select (-129)::int as v", [])
    assert(bad_i8_lo.is_err() && bad_i8_lo.error().unwrap().message.contains("v"))
    let bad_i16: Result(Vec(OneI16), postgres.DbError) = db.query("select 32768::int as v", [])
    assert(bad_i16.is_err() && bad_i16.error().unwrap().message.contains("v"))
    let bad_i32: Result(Vec(OneI32), postgres.DbError) = db.query("select 2147483648::bigint as v", [])
    assert(bad_i32.is_err() && bad_i32.error().unwrap().message.contains("v"))
    let bad_i64: Result(Vec(OneI64), postgres.DbError) = db.query("select 9223372036854775808::numeric as v", [])
    assert(bad_i64.is_err() && bad_i64.error().unwrap().message.contains("v"))
    let bad_u8_neg: Result(Vec(OneU8), postgres.DbError) = db.query("select (-1)::int as v", [])
    assert(bad_u8_neg.is_err() && bad_u8_neg.error().unwrap().message.contains("v"))
    let bad_u8_hi: Result(Vec(OneU8), postgres.DbError) = db.query("select 256::int as v", [])
    assert(bad_u8_hi.is_err() && bad_u8_hi.error().unwrap().message.contains("v"))
    let bad_u16: Result(Vec(OneU16), postgres.DbError) = db.query("select 65536::int as v", [])
    assert(bad_u16.is_err() && bad_u16.error().unwrap().message.contains("v"))
    let bad_u32: Result(Vec(OneU32), postgres.DbError) = db.query("select 4294967296::bigint as v", [])
    assert(bad_u32.is_err() && bad_u32.error().unwrap().message.contains("v"))
    let bad_u64: Result(Vec(OneU64), postgres.DbError) = db.query("select 18446744073709551616::numeric as v", [])
    assert(bad_u64.is_err() && bad_u64.error().unwrap().message.contains("v"))
    let bad_u64_neg: Result(Vec(OneU64), postgres.DbError) = db.query("select (-1)::bigint as v", [])
    assert(bad_u64_neg.is_err() && bad_u64_neg.error().unwrap().message.contains("v"))
    let bad_int_frac: Result(Vec(OneI64), postgres.DbError) = db.query("select 1.5::numeric as v", [])
    assert(bad_int_frac.is_err() && bad_int_frac.error().unwrap().message.contains("v"))
    let bad_int_text: Result(Vec(OneI64), postgres.DbError) = db.query("select '42'::text as v", [])
    assert(bad_int_text.is_err() && bad_int_text.error().unwrap().message.contains("v"))
    let bad_bool: Result(Vec(OneBool), postgres.DbError) = db.query("select 1::int as v", [])
    assert(bad_bool.is_err() && bad_bool.error().unwrap().message.contains("v"))
    let bad_bytes: Result(Vec(OneBytes), postgres.DbError) = db.query("select 'abc'::text as v", [])
    assert(bad_bytes.is_err() && bad_bytes.error().unwrap().message.contains("v"))
    let bad_f64_ovf: Result(Vec(OneF64), postgres.DbError) = db.query("select 1e1000::numeric as v", [])
    assert(bad_f64_ovf.is_err() && bad_f64_ovf.error().unwrap().message.contains("v"))

    // Special float values round-trip via Param.float.
    let nan = (-1.0).sqrt()
    let inf = 1.0 / 0.0
    let ninf = -1.0 / 0.0
    let got_nan = db.query_one<f64>("select $1::double precision", [.float(nan)])?.unwrap()
    assert(!got_nan.is_finite() && got_nan != got_nan)
    assert_eq(db.query_one<f64>("select $1::double precision", [.float(inf)])?, .some(inf))
    assert_eq(db.query_one<f64>("select $1::double precision", [.float(ninf)])?, .some(ninf))

    // 1D arrays of every supported element type.
    let arr = db.query_one<ArrayRow>("""
        select
            array[1, -2, 9223372036854775807]::bigint[] as ints,
            array[0, 128, 255]::smallint[] as smalls,
            array[1.5, -2.25]::double precision[] as floats,
            array[10.5, 20.25]::numeric[] as nums,
            array[true, false, true]::boolean[] as flags,
            array['', 'NULL', 'a,b', 'a"b', 'a\\b', '{x}', ' hi ', '🦑']::text[] as words,
            array['happy', 'calm']::mood[] as enums,
            array['\\x00ff'::bytea, ''::bytea, '\\x0102'::bytea] as blobs,
            array[1, null, 3]::bigint[] as maybes,
            '{}'::bigint[] as empty_arr,
            null::bigint[] as null_arr,
            '[2:4]={10,20,30}'::bigint[] as some_arr
    """, [])?.unwrap()
    assert_eq(arr.ints, [1, -2, 9223372036854775807])
    assert_eq(arr.smalls, [0, 128, 255])
    assert_eq(arr.floats, [1.5, -2.25])
    assert_eq(arr.nums, [10.5, 20.25])
    assert_eq(arr.flags, [true, false, true])
    assert_eq(arr.words, ["", "NULL", "a,b", "a\"b", "a\\b", "{x}", " hi ", "🦑"])
    assert_eq(arr.enums, ["happy", "calm"])
    assert_eq(arr.blobs, [[0, 255], [], [1, 2]])
    assert_eq(arr.maybes, [.some(1), .none, .some(3)])
    assert_eq(arr.empty_arr, [])
    assert_eq(arr.null_arr, .none)
    assert_eq(arr.some_arr, .some([10, 20, 30]))

    // Missing built-in array types decode as text arrays; semicolon-delimited box[] stays rejected.
    assert_eq(db.query_one<Vec(str)>("select array['10.0.0.1'::inet, '192.168.1.2'::inet]", [])?, .some(["10.0.0.1", "192.168.1.2"]))
    assert_eq(db.query_one<Vec(str)>("select array['10.0.0.0/8'::cidr]", [])?, .some(["10.0.0.0/8"]))
    assert_eq(db.query_one<Vec(str)>("select array['08:00:2b:01:02:03'::macaddr]", [])?, .some(["08:00:2b:01:02:03"]))
    assert_eq(db.query_one<Vec(str)>("select array['08:00:2b:01:02:03:04:05'::macaddr8]", [])?, .some(["08:00:2b:01:02:03:04:05"]))
    assert_eq(db.query_one<Vec(str)>("select array['12:34:56'::time]", [])?, .some(["12:34:56"]))
    assert_eq(db.query_one<Vec(str)>("select array['12:34:56+00'::timetz]", [])?, .some(["12:34:56+00"]))
    assert_eq(db.query_one<Vec(str)>("select array['1 day'::interval]", [])?, .some(["1 day"]))
    assert_eq(db.query_one<Vec(str)>("select array['<a/>'::xml]", [])?, .some(["<a/>"]))
    assert_eq(db.query_one<Vec(str)>("select array[1.25::numeric::money]", [])?.unwrap().len(), 1)
    assert_eq(db.query_one<Vec(str)>("select array[B'1010'::bit(4)]", [])?, .some(["1010"]))
    assert_eq(db.query_one<Vec(str)>("select array[B'101'::varbit]", [])?, .some(["101"]))
    assert_eq(db.query_one<Vec(str)>("select array[int4range(1, 5), int4range(10, 20)]", [])?, .some(["[1,5)", "[10,20)"]))
    assert_eq(db.query_one<Vec(str)>("select array[int8range(1, 5)]", [])?, .some(["[1,5)"]))
    assert_eq(db.query_one<Vec(str)>("select array[numrange(1.5, 2.5)]", [])?, .some(["[1.5,2.5)"]))
    assert_eq(db.query_one<Vec(str)>("select array[daterange('2026-01-01', '2026-02-01')]", [])?, .some(["[2026-01-01,2026-02-01)"]))
    assert_eq(db.query_one<Vec(str)>("select array['a fat cat'::tsvector]", [])?.unwrap().len(), 1)
    assert_eq(db.query_one<Vec(str)>("select array[int4multirange(int4range(1, 3))]", [])?, .some(["{[1,3)}"]))
    let bad_box: Result(Vec(OneArrStr), postgres.DbError) = db.query("select array['(1,2),(3,4)'::box] as v", [])
    assert(bad_box.is_err() && bad_box.error().unwrap().message.contains("v"))

    // 2D array, NULL inside non-Option array, non-array text into Vec(str), and element overflow all fail naming column.
    let bad_2d: Result(Vec(OneArrI64), postgres.DbError) = db.query("select array[[1,2],[3,4]]::bigint[] as v", [])
    assert(bad_2d.is_err() && bad_2d.error().unwrap().message.contains("v"))
    let bad_arr_null: Result(Vec(OneArrI64), postgres.DbError) = db.query("select array[1, null, 3]::bigint[] as v", [])
    assert(bad_arr_null.is_err() && bad_arr_null.error().unwrap().message.contains("v"))
    let bad_not_arr: Result(Vec(OneArrStr), postgres.DbError) = db.query("select '{a,b}'::text as v", [])
    assert(bad_not_arr.is_err() && bad_not_arr.error().unwrap().message.contains("v"))
    let bad_arr_ovf: Result(Vec(OneBytes), postgres.DbError) = db.query("select array[1, 256]::int[] as v", [])
    assert(bad_arr_ovf.is_err() && bad_arr_ovf.error().unwrap().message.contains("v"))
    .ok
}

fn test_transactions(url: str) !db !net !thread !panic !alloc -> Result(unit, postgres.DbError) {
    let db = postgres.open_with(postgres.Options { url, connections: 4 })?
    db.script("""
        create table tx_items(x int unique);
        create table tx_parent(id int primary key);
        create table tx_child(id int references tx_parent(id) deferrable initially deferred);
    """)?

    // Rollback discards writes.
    let rb: Result(unit, postgres.DbError) = db.transaction(|| {
        let _ = db.exec("insert into tx_items values ($1)", [.int(10)])?
        .err(postgres.DbError { message: "abort", code: "", sql: "" })
    })
    assert(rb.is_err())
    assert_eq(db.query<i64>("select x from tx_items", [])?, [])

    // Commit + nested savepoint rollback leaves outer transaction usable.
    db.transaction(|| -> Result(unit, postgres.DbError) {
        let pid1 = db.query_one<i64>("select pg_backend_pid()", [])?.unwrap()
        let _ = db.exec("insert into tx_items values ($1)", [.int(1)])?
        let inner = db.transaction(|| -> Result(unit, postgres.DbError) {
            let _ = db.exec("insert into tx_items values ($1)", [.int(2)])?
            let deep = db.transaction(|| -> Result(unit, postgres.DbError) {
                let _ = db.exec("insert into tx_items values ($1)", [.int(99)])?
                // Duplicate key aborts the inner savepoint.
                let _ = db.exec("insert into tx_items values ($1)", [.int(1)])?
                .ok
            })
            assert(deep.is_err() && deep.error().unwrap().is_unique())
            // Middle savepoint is still usable, then intentionally rolled back too.
            let _ = db.exec("insert into tx_items values ($1)", [.int(20)])?
            .err(postgres.DbError { message: "undo middle", code: "", sql: "" })
        })
        assert(inner.is_err())
        // Another thread cannot see uncommitted row 1 and uses a different connection.
        let other = task.spawn(|| {
            let visible = db.query<i64>("select x from tx_items", []).unwrap()
            let pid = db.query_one<i64>("select pg_backend_pid()", []).unwrap().unwrap()
            [visible.len(), pid]
        }).join()
        assert_eq(other[0], 0)
        assert(other[1] != pid1)
        let pid2 = db.query_one<i64>("select pg_backend_pid()", [])?.unwrap()
        assert_eq(pid1, pid2)
        let _ = db.exec("insert into tx_items values ($1)", [.int(3)])?
        .ok
    })?
    assert_eq(db.query<i64>("select x from tx_items order by x", [])?, [1, 3])

    // Deferred foreign key fails at COMMIT with 23503 and rolls back.
    let fk = db.transaction(|| -> Result(unit, postgres.DbError) {
        let _ = db.exec("insert into tx_child values ($1)", [.int(1)])?
        .ok
    })
    assert(fk.is_err())
    assert_eq(fk.error().unwrap().code, "23503")
    assert_eq(db.query_one<i64>("select count(*) from tx_child", [])?, .some(0))

    // Failed statement ignored inside transaction: COMMIT must NOT report .ok, returns 25P02 and rolls back.
    let aborted = db.transaction(|| -> Result(unit, postgres.DbError) {
        let _ = db.exec("insert into tx_items values ($1)", [.int(777)])?
        let _ = db.exec("select 1 / 0", [])
        .ok
    })
    assert(aborted.is_err())
    let abe = aborted.error().unwrap()
    assert_eq(abe.code, "25P02")
    assert_eq(abe.sql, "COMMIT")
    assert(abe.message.contains("nothing was saved"))
    assert_eq(db.query<i64>("select x from tx_items where x = 777", [])?, [])
    // Connection remains healthy after rollback.
    assert_eq(db.query_one<i64>("select 99", [])?, .some(99))

    // _tx_begin reports exact SQL: SAVEPOINT when nested savepoint fails, "" when no connection.
    let sp_err: Result(unit, postgres.DbError) = db.transaction(|| -> Result(unit, postgres.DbError) {
        let _ = db.exec("select 1 / 0", [])
        db.transaction(|| -> Result(unit, postgres.DbError) { .ok })
    })
    assert(sp_err.is_err())
    assert_eq(sp_err.error().unwrap().code, "25P02")
    assert_eq(sp_err.error().unwrap().sql, "SAVEPOINT squid_sp_2")
    .ok
}

fn test_pool_parallel_and_timeout(url: str) !db !net !thread !time !panic !alloc -> Result(unit, postgres.DbError) {
    let db = postgres.open_with(postgres.Options { url, connections: 4, wait: 30.0 })?
    db.script("create table pool_sum(val bigint not null)")?

    // 32 threads on 4 connections: exact sum + duration proves real parallelism.
    // 32 sleeps of 0.08 s on 4 connections = ~0.64 s in parallel vs 2.56 s serial.
    let start = time.monotonic()
    let tasks: Vec(task.Task(i64)) = []
    for i in 1..33 {
        let n = i
        tasks.push(task.spawn(|| {
            let _ = db.query_one<str>("select pg_sleep(@SLEEP@)::text", []).unwrap()
            let _ = db.exec("insert into pool_sum values ($1)", [.int(n)]).unwrap()
            n
        }))
    }
    let local_sum = 0
    for t in tasks { local_sum += t.join() }
    let elapsed = time.monotonic() - start
    assert_eq(local_sum, 528)
    let db_sum = db.query_one<i64>("select sum(val) from pool_sum", [])?.unwrap()
    assert_eq(db_sum, 528)
    assert(elapsed < @LIMIT@)

    // Pool exhaustion timeout: 1 connection busy for 0.5 s, waiter with 0.15 s timeout fails cleanly.
    let small = postgres.open_with(postgres.Options { url, connections: 1, wait: 0.15 })?
    let holder = task.spawn(|| {
        small.query_one<str>("select pg_sleep(0.5)::text", []).unwrap()
    })
    time.sleep(0.05)
    let t0 = time.monotonic()
    let waited = small.query_one<i64>("select 1", [])
    let wait_dt = time.monotonic() - t0
    assert(waited.is_err())
    let we = waited.error().unwrap()
    assert_eq(we.code, "")
    assert(we.message.contains("timed out"))
    assert(wait_dt >= 0.08 && wait_dt < 0.45)
    // _tx_begin with no connection available reports sql == "".
    let tx_wait = small.transaction(|| -> Result(unit, postgres.DbError) { .ok })
    assert(tx_wait.is_err())
    assert_eq(tx_wait.error().unwrap().sql, "")
    assert_eq(tx_wait.error().unwrap().code, "")
    let _ = holder.join()
    // Next call succeeds once the connection is back.
    assert_eq(small.query_one<i64>("select 7", [])?, .some(7))

    // Statement timeout: prepared: true sets server statement_timeout -> 57014 and keeps connection.
    let st_prep = postgres.open_with(postgres.Options { url, connections: 1, timeout: 0.2, prepared: true })?
    let pid_st = st_prep.query_one<i64>("select pg_backend_pid()", [])?.unwrap()
    let t_st = time.monotonic()
    let st_res = st_prep.query_one<str>("select pg_sleep(5)::text", [])
    let st_dt = time.monotonic() - t_st
    assert(st_res.is_err())
    assert_eq(st_res.error().unwrap().code, "57014")
    assert(st_dt < 1.5)
    assert_eq(st_prep.query_one<i64>("select pg_backend_pid()", [])?, .some(pid_st))

    // Statement timeout: prepared: false uses client deadline -> closes connection, next call works.
    let st_noprep = postgres.open_with(postgres.Options { url, connections: 1, timeout: 0.2, prepared: false })?
    let pid_np = st_noprep.query_one<i64>("select pg_backend_pid()", [])?.unwrap()
    let t_np = time.monotonic()
    let np_res = st_noprep.query_one<str>("select pg_sleep(5)::text", [])
    let np_dt = time.monotonic() - t_np
    assert(np_res.is_err())
    assert_eq(np_res.error().unwrap().code, "")
    assert(np_dt >= 0.15 && np_dt < 1.5)
    let pid_np2 = st_noprep.query_one<i64>("select pg_backend_pid()", [])?.unwrap()
    assert(pid_np2 != pid_np)

    // Startup params: default fallback_application_name is "squid", user can override, UTF8 wins over URL.
    assert_eq(db.query_one<str>("show application_name", [])?, .some("squid"))
    let custom_app = postgres.open("${url}?application_name=myapp&client_encoding=LATIN1")?
    assert_eq(custom_app.query_one<str>("show application_name", [])?, .some("myapp"))
    assert_eq(custom_app.query_one<str>("show client_encoding", [])?, .some("UTF8"))
    .ok
}

fn test_prepared_statements(url: str) !db !net !panic !alloc -> Result(unit, postgres.DbError) {
    // Bounded cache: 80 distinct queries on 1 connection leave at most 64 prepared statements.
    let db = postgres.open_with(postgres.Options { url, connections: 1, prepared: true })?
    for i in 0..80 {
        let v = db.query_one<i64>("select ${i}::bigint", [])?
        assert_eq(v, .some(i))
    }
    let count = db.query_one<i64>("select count(*) from pg_prepared_statements", [])?.unwrap()
    assert(count <= 64 && count > 0)

    // Schema change triggers 0A000 (RevalidateCachedQuery); retried once outside tx.
    db.script("create table morph(a int, b int); insert into morph values (1, 2)")?
    assert_eq(db.query_one<i64>("select a from morph", [])?, .some(1))
    db.script("alter table morph alter column a type text using a::text")?
    assert_eq(db.query_one<str>("select a from morph", [])?, .some("1"))

    // 0A000 NOT from RevalidateCachedQuery and 26000 NOT naming our statement must NOT be retried.
    db.script("""
        create sequence retry_seq;
        create function fail_0a000() returns bigint language plpgsql as $$
        begin
            perform nextval('retry_seq');
            raise exception 'not supported here' using errcode = '0A000';
        end $$;
        create function fail_26000() returns bigint language plpgsql as $$
        begin
            perform nextval('retry_seq');
            raise exception 'prepared statement "other_stmt" does not exist' using errcode = '26000';
        end $$;
        create function wipe_stmts() returns void language plpgsql as $$
        begin
            deallocate all;
        end $$;
    """)?
    // First call prepares and caches; second call hits cache and must run only once (seq += 1, not 2).
    assert(db.query_one<i64>("select fail_0a000()", []).is_err())
    let s1 = db.query_one<i64>("select last_value from retry_seq", [])?.unwrap()
    let r0a = db.query_one<i64>("select fail_0a000()", [])
    assert(r0a.is_err() && r0a.error().unwrap().code == "0A000")
    assert_eq(db.query_one<i64>("select last_value from retry_seq", [])?, .some(s1 + 1))

    assert(db.query_one<i64>("select fail_26000()", []).is_err())
    let s2 = db.query_one<i64>("select last_value from retry_seq", [])?.unwrap()
    let r26 = db.query_one<i64>("select fail_26000()", [])
    assert(r26.is_err() && r26.error().unwrap().code == "26000")
    assert_eq(db.query_one<i64>("select last_value from retry_seq", [])?, .some(s2 + 1))

    // script containing DEALLOCATE or DISCARD (any case) forgets cached statements on that connection.
    let q = "select $1::bigint + 10"
    assert_eq(db.query_one<i64>(q, [.int(5)])?, .some(15))
    db.transaction(|| -> Result(unit, postgres.DbError) {
        db.script("DeAlLoCaTe AlL")?
        assert_eq(db.query_one<i64>(q, [.int(6)])?, .some(16))
        .ok
    })?
    db.script("DISCARD ALL")?
    db.transaction(|| -> Result(unit, postgres.DbError) {
        assert_eq(db.query_one<i64>(q, [.int(8)])?, .some(18))
        .ok
    })?

    // Secretly vanished prepared statement (26000 naming our stmt): recovered outside tx, not inside tx.
    assert_eq(db.query_one<i64>(q, [.int(5)])?, .some(15))
    let _ = db.query_one<str>("select wipe_stmts()::text", [])?
    assert_eq(db.query_one<i64>(q, [.int(6)])?, .some(16))
    let tx_err = db.transaction(|| -> Result(i64, postgres.DbError) {
        let _ = db.query_one<str>("select wipe_stmts()::text", [])?
        let v = db.query_one<i64>(q, [.int(7)])?
        .ok(v ?? 0)
    })
    assert(tx_err.is_err())
    assert_eq(tx_err.error().unwrap().code, "26000")
    assert_eq(db.query_one<i64>(q, [.int(7)])?, .some(17))

    // Class 22 and class 42 errors evict cached statement (do not retry same call), so next call sees new schema.
    db.script("create table col_morph(x int)")?
    assert_eq(db.exec("insert into col_morph values ($1)", [.text("1")])?, 1)
    db.script("alter table col_morph alter column x type text")?
    let c22 = db.exec("insert into col_morph values ($1)", [.text("hello")])
    assert(c22.is_err() && c22.error().unwrap().code == "22P02")
    assert_eq(db.exec("insert into col_morph values ($1)", [.text("hello")])?, 1)

    db.script("create table col_drop(x int)")?
    assert_eq(db.exec("insert into col_drop values ($1)", [.text("1")])?, 1)
    db.script("drop table col_drop")?
    let c42 = db.exec("insert into col_drop values ($1)", [.text("hi")])
    // Before version 15 or so, the server reads the value first.
    assert(["42P01", "22P02"].contains(c42.error().unwrap().code))
    db.script("create table col_drop(x text)")?
    assert_eq(db.exec("insert into col_drop values ($1)", [.text("hi")])?, 1)

    // prepared: false (PgBouncer mode) prepares zero statements on the server.
    let noprep = postgres.open_with(postgres.Options { url, connections: 1, prepared: false })?
    for i in 0..5 {
        assert_eq(noprep.query_one<i64>("select $1::bigint", [.int(i)])?, .some(i))
    }
    assert_eq(noprep.query_one<i64>("select count(*) from pg_prepared_statements", [])?, .some(0))
    .ok
}

struct Pair { a: Option(Vec(str)), b: Vec(str) }

fn test_retries_and_many_types(url: str) !db !net !panic !alloc -> Result(unit, postgres.DbError) {
    let db = postgres.open_with(postgres.Options { url, connections: 1 })?
    // It fails like a statement that the server has forgotten, but it has done something before that.
    db.script("""
        create sequence calls;
        create function works() returns bigint language plpgsql as $$
        declare n bigint := nextval('calls');
        begin
            raise exception 'prepared statement "%" does not exist',
                (select name from pg_prepared_statements where statement = 'select works()') using errcode = '26000';
        end $$;
    """)?
    for i in 1..4 {
        assert_eq(db.query<i64>("select works()", []).error().unwrap().code, "26000")
        assert_eq(db.query_one<i64>("select last_value from calls", [])?, .some(i))
    }
    let mine = "select count(*) from pg_prepared_statements where statement = 'select works()'"
    assert_eq(db.query_one<i64>(mine, [])?, .some(1))
    // A string with everything that can stand in one, and the place for a value behind it.
    assert_eq(db.query_one<str>("select E'it''s a \\'test' || $1::text", [.text("x")])?, .some("it's a 'testx"))
    assert_eq(db.query_one<str>("select E'a'\n '\\'b' || $1::text", [.text("x")])?, .some("a'bx"))

    // More types than it keeps in mind, one after the other and all at once.
    let all: Vec(str) = []
    for i in 0..70 {
        db.script("create type t${i} as enum ('v${i}')")?
        all.push("'{v${i}}'::t${i}[] as ${if i == 0 { "a" } else if i == 69 { "b" } else { "x${i}" }}")
    }
    for i in 0..64 { assert_eq(db.query_one<Vec(str)>("select '{v${i}}'::t${i}[]", [])?, .some(["v${i}"])) }
    for i in 64..70 {
        let row = db.query_one<Pair>("select '{v0}'::t0[] as a, '{v${i}}'::t${i}[] as b", [])?.unwrap()
        assert_eq(row.a, .some(["v0"]))
        assert_eq(row.b, ["v${i}"])
    }
    let row = db.query_one<Pair>("select " + all.join(", "), [])?.unwrap()
    assert_eq(row.a, .some(["v0"]))
    assert_eq(row.b, ["v69"])
    .ok
}

fn test_own_types_and_resets(url: str) !db !net !panic !alloc -> Result(unit, postgres.DbError) {
    let db = postgres.open_with(postgres.Options { url, connections: 1, timeout: 0.3 })?
    db.script("""
        create type curly as enum ('{a,b}', 'c');
        create domain corner as box;
        create domain several as text[];
    """)?
    // What only looks like an array is none, and boxes have their own separator.
    assert(db.query_one<Vec(str)>("select '{a,b}'::curly", []).is_err())
    assert_eq(db.query_one<str>("select '{a,b}'::curly", [])?, .some("{a,b}"))
    for _ in 0..2 {
        let pair = db.query_one<Pair>("""
            select array['{a,b}', 'c']::curly[] as a, array['(1,2),(3,4)', '(5,6),(7,8)']::corner[] as b
        """, [])?.unwrap()
        assert_eq(pair.a, .some(["{a,b}", "c"]))
        assert_eq(pair.b, ["(3,4),(1,2)", "(7,8),(5,6)"])
    }
    assert_eq(db.query_one<Vec(str)>("select '{x,y}'::several", [])?, .some(["x", "y"]))
    db.transaction(|| -> Result(unit, postgres.DbError) {
        db.script("create type later as enum ('z')")?
        assert_eq(db.query_one<Vec(str)>("select '{z}'::later[]", [])?, .some(["z"]))
        .ok
    })?

    // The time limit outlives a reset, but the program can set its own.
    let limit = || db.query_one<str>("show statement_timeout", [])
    for reset in ["DISCARD ALL", "reset all", "select 1; RESET ALL; select 2", "reset statement_timeout"] {
        db.script(reset)?
        assert_eq(limit()?, .some("300ms"))
        let _ = db.exec("reset all", [])?
        assert_eq(limit()?, .some("300ms"))
    }
    db.script("set statement_timeout = '7s'; reset work_mem")?
    assert_eq(limit()?, .some("7s"))
    db.script("discard all")?
    let failed = db.transaction(|| -> Result(unit, postgres.DbError) {
        db.script("reset all")?
        assert_eq(limit()?, .some("300ms"))
        .err(postgres.DbError { sql: "", code: "", message: "back" })
    })
    assert(failed.is_err())
    assert_eq(limit()?, .some("300ms"))
    assert_eq(db.query_one<str>("select pg_sleep(1)::text", []).error().unwrap().code, "57014")

    // Forgotten statements are prepared again, also in a transaction. Those of the program are its own.
    let q = "select $1::bigint + 1"
    for forget in ["DEALLOCATE ALL", "discard all", "deallocate /* all */ all"] {
        assert_eq(db.query_one<i64>(q, [.int(10)])?, .some(11))
        let _ = db.exec(forget, [])?
        db.transaction(|| -> Result(unit, postgres.DbError) {
            assert_eq(db.query_one<i64>(q, [.int(10)])?, .some(11))
            .ok
        })?
    }
    db.script("prepare mine as select 1; deallocate mine")?
    assert_eq(db.query_one<str>("select 'deallocate all, discard all'", [])?, .some("deallocate all, discard all"))
    let _ = db.query_one<i64>(q, [.int(1)])?
    assert_eq(db.query_one<i64>("select count(*) from pg_prepared_statements where statement = $1", [.text(q)])?, .some(1))

    // `$2` in a comment, a string or a name is no place for a value.
    for sql in [
        "select $1::text -- $2",
        "select $1::text /* $2 /* */ $2 */",
        "select $1::text || '$2'",
        "select $1::text || 'it''s $2'",
        "select $1::text || E'it\\'s $2'",
        "select $1::text || E'it''s a \\'$2'",
        "select $1::text || E'a'\n  '\\'$2'",
        "select $1::text || E'a' -- it's\n  '\\'$2'",
        "select $1::text || $$ $2 $$",
        "select $1::text || $b$ $2 $$ $2 $b$",
        "select $1::text as \"$2\"",
        "select a$2 || $1::text from (select 'x' as a$2) t",
    ] {
        let r = db.query<str>(sql, [.text("ok"), .int(999)])
        assert_eq(r.error().unwrap().message, "there are 2 values but no $2")
        assert(db.query<str>(sql, [.text("ok")]).is_ok())
    }
    for sql in [
        "select '--' || $1::text || $2::text",
        "select '/*' || $1::text || $2::text",
        "select E'\\\\' || $1::text || $2::text",
        "select $1::text||$2::text",
        "select $$'$$ || $1::text || $2::text",
        "select -- '\n $1::text || $2::text",
        "select 'x\\' || $1::text || $2::text",
        "select $1::text || $2::text as é$3",
    ] { assert(db.query<str>(sql, [.text("a"), .text("b")]).is_ok()) }
    .ok
}

fn test_killed_connections(url: str) !db !net !thread !time !panic !alloc -> Result(unit, postgres.DbError) {
    let victim = postgres.open_with(postgres.Options { url, connections: 1 })?
    let admin = postgres.open_with(postgres.Options { url, connections: 1 })?
    victim.script("create table kill_log(n int)")?

    // 1. Killed BETWEEN queries: dead idle connection is thrown away and query runs once on a fresh one.
    let pid1 = victim.query_one<i64>("select pg_backend_pid()", [])?.unwrap()
    assert_eq(admin.query_one<bool>("select pg_terminate_backend($1::int)", [.int(pid1)])?, .some(true))
    time.sleep(0.05)
    assert_eq(victim.exec("insert into kill_log values ($1)", [.int(1)])?, 1)
    let pid2 = victim.query_one<i64>("select pg_backend_pid()", [])?.unwrap()
    assert(pid2 != pid1)
    assert_eq(victim.query<i64>("select n from kill_log", [])?, [1])

    // 2. Killed DURING a query: caller gets the error (no silent retry), next call works again.
    let killer = task.spawn(|| {
        time.sleep(0.1)
        let _ = admin.query_one<bool>("select pg_terminate_backend($1::int)", [.int(pid2)]).unwrap()
    })
    let mid = victim.query_one<str>("select pg_sleep(5)::text", [])
    killer.join()
    assert(mid.is_err())
    let pid3 = victim.query_one<i64>("select pg_backend_pid()", [])?.unwrap()
    assert(pid3 != pid2)
    assert_eq(victim.exec("insert into kill_log values ($1)", [.int(2)])?, 1)

    // 3. Killed DURING a transaction: returns error, discards broken connection, next tx works.
    let tx_killed = victim.transaction(|| -> Result(unit, postgres.DbError) {
        let tx_pid = victim.query_one<i64>("select pg_backend_pid()", [])?.unwrap()
        let _ = victim.exec("insert into kill_log values ($1)", [.int(999)])?
        let k2 = task.spawn(|| {
            time.sleep(0.08)
            let _ = admin.query_one<bool>("select pg_terminate_backend($1::int)", [.int(tx_pid)]).unwrap()
        })
        let r = victim.query_one<str>("select pg_sleep(5)::text", [])
        k2.join()
        let _ = r?
        .ok
    })
    assert(tx_killed.is_err())
    victim.transaction(|| -> Result(unit, postgres.DbError) {
        let _ = victim.exec("insert into kill_log values ($1)", [.int(3)])?
        .ok
    })?
    assert_eq(victim.query<i64>("select n from kill_log order by n", [])?, [1, 2, 3])
    .ok
}

fn test_listen_notify(url: str) !db !net !thread !time !panic !alloc -> Result(unit, postgres.DbError) {
    // Pool has only 1 connection; listen opens its own dedicated connection.
    let db = postgres.open_with(postgres.Options { url, connections: 1 })?
    let ch = "my-chan \"1\""
    let listener = db.listen(ch)?

    // Timeout returns .none.
    let t0 = time.monotonic()
    assert_eq(listener.next(0.06)?, .none)
    assert(time.monotonic() - t0 >= 0.04)

    // Multiple queued notifications arrive in order with UTF-8 payloads.
    db.notify(ch, "first 🦑")?
    db.notify(ch, "second")?
    assert_eq(listener.next(2.0)?, .some("first 🦑"))
    assert_eq(listener.next(2.0)?, .some("second"))

    // Rolled-back transaction drops notification; committed delivers it.
    let _ = db.transaction(|| -> Result(unit, postgres.DbError) {
        db.notify(ch, "ghost")?
        .err(postgres.DbError { message: "nope", code: "", sql: "" })
    })
    db.transaction(|| -> Result(unit, postgres.DbError) {
        db.notify(ch, "real")?
        .ok
    })?
    assert_eq(listener.next(2.0)?, .some("real"))

    // Wakes up promptly when another thread notifies.
    let sender = task.spawn(|| {
        time.sleep(0.08)
        db.notify(ch, "async-hi").unwrap()
    })
    let t1 = time.monotonic()
    let got = listener.next(5.0)?
    let dt = time.monotonic() - t1
    sender.join()
    assert_eq(got, .some("async-hi"))
    assert(dt < 2.0)

    // Empty, NUL, or > 63 byte channel is an error; 63 bytes is allowed.
    assert(db.listen("").is_err())
    assert(db.listen("a" + str.from_utf8([0]).unwrap()).is_err())
    let ch63 = "a".repeat(63)
    let l63 = db.listen(ch63)?
    db.notify(ch63, "ok63")?
    assert_eq(l63.next(2.0)?, .some("ok63"))
    let bad64 = db.listen("a".repeat(64))
    assert(bad64.is_err() && bad64.error().unwrap().code == "")
    let bad_utf8_len = db.listen("🦑".repeat(16))
    assert(bad_utf8_len.is_err() && bad_utf8_len.error().unwrap().code == "")

    // Listener.next(infinity) waits forever, and two threads on the same listener keep their own limits.
    let inf = 1.0 / 0.0
    let w1 = task.spawn(|| { listener.next(inf).unwrap() })
    time.sleep(0.05)
    let t2 = time.monotonic()
    let short_res = listener.next(0.12)?
    let dt2 = time.monotonic() - t2
    assert_eq(short_res, .none)
    assert(dt2 >= 0.08 && dt2 < 0.5)
    db.notify(ch, "wake-inf")?
    assert_eq(w1.join(), .some("wake-inf"))

    // Reverse: short poller times out first, longer waiter takes over polling and gets the notification.
    let w_short = task.spawn(|| { listener.next(0.10).unwrap() })
    time.sleep(0.03)
    let w_long = task.spawn(|| { listener.next(2.0).unwrap() })
    time.sleep(0.16)
    db.notify(ch, "for-long")?
    assert_eq(w_short.join(), .none)
    assert_eq(w_long.join(), .some("for-long"))
    .ok
}

fn test_passwords_and_encoding(url: str) !db !net !panic !alloc -> Result(unit, postgres.DbError) {
    // No wrong URL may ever leak any part of a password.
    let secret = "S3CR3T_PW_99"
    let bad_urls = [
        "postgres://user:p@${secret}@127.0.0.1/db",
        "postgres://user:${secret}%ZZ@127.0.0.1/db",
        "postgres://user:a\"${secret}%ZZ@127.0.0.1/db",
        "postgres://user:${secret}/evil@127.0.0.1/db",
        "host=127.0.0.1 password=ok ${secret}",
        "not_a_keyword=${secret}",
    ]
    for u in bad_urls {
        let r = postgres.open(u)
        assert(r.is_err())
        let e = r.error().unwrap()
        assert_eq(e.code, "")
        assert(!e.message.contains(secret))
        assert(!e.message.contains("evil"))
    }
    let at_err = postgres.open("postgres://user:p@${secret}@127.0.0.1/db").error().unwrap()
    assert_eq(at_err.message, "an @ in the user name or password must be written as %40")
    let eq_err = postgres.open("host=127.0.0.1 password=ok ${secret}").error().unwrap()
    assert(eq_err.message.contains("\"=\"") && eq_err.message.contains("\"...\""))

    // DISCARD ALL on a non-UTF-8 database keeps client_encoding = UTF8 because startup params set it.
    let admin = postgres.open(url)?
    admin.script("create database ascii_db encoding 'SQL_ASCII' template template0")?
    let ascii_url = url.replace("/postgres", "/ascii_db")
    let adb = postgres.open(ascii_url)?
    assert_eq(adb.query_one<str>("show client_encoding", [])?, .some("UTF8"))
    adb.script("DISCARD ALL")?
    assert_eq(adb.query_one<str>("show client_encoding", [])?, .some("UTF8"))
    .ok
}

fn main() !io !db !net !thread !time !env !panic !alloc -> Result(unit) {
    let url = env.args()[0]
    test_basic_and_errors(url)?
    test_params_and_injection(url)?
    test_types_and_limits(url)?
    test_transactions(url)?
    test_pool_parallel_and_timeout(url)?
    test_prepared_statements(url)?
    test_own_types_and_resets(url)?
    test_retries_and_many_types(url)?
    test_killed_connections(url)?
    test_listen_notify(url)?
    test_passwords_and_encoding(url)?
    print("main suite ok")
    .ok
}
'''

HANG_PROG = r'''
import "std/env"
import "std/postgres"
import "std/time"

fn main() !io !db !net !time !env !panic !alloc -> Result(unit) {
    let port_connect = env.args()[0]
    let port_settings = env.args()[1]
    let port_listen = env.args()[2]
    let port_query = env.args()[3]
    let port_idle = env.args()[4]
    let port_rollback_tag = env.args()[5]
    let port_begin_err = env.args()[6]

    // 1. Hang during connect -> times out in wait.
    let t0 = time.monotonic()
    let r1 = postgres.open_with(postgres.Options { url: "postgres://u@127.0.0.1:${port_connect}/db", wait: 0.25 })
    let dt1 = time.monotonic() - t0
    assert(r1.is_err() && r1.error().unwrap().code == "")
    assert(dt1 >= 0.15 && dt1 < 1.5)

    // 2. Hang during initial SET statement_timeout -> times out in remaining wait.
    let t1 = time.monotonic()
    let r2 = postgres.open_with(postgres.Options {
        url: "postgres://u@127.0.0.1:${port_settings}/db",
        wait: 0.25,
        timeout: 1.0,
        prepared: true,
    })
    let dt2 = time.monotonic() - t1
    assert(r2.is_err() && r2.error().unwrap().code == "")
    assert(dt2 >= 0.15 && dt2 < 1.5)

    // 3. Hang during LISTEN -> times out in remaining wait.
    let db_l = postgres.open_with(postgres.Options { url: "postgres://u@127.0.0.1:${port_listen}/db", wait: 0.25, prepared: false })?
    let t2 = time.monotonic()
    let r3 = db_l.listen("ch")
    let dt3 = time.monotonic() - t2
    assert(r3.is_err() && r3.error().unwrap().code == "")
    assert(dt3 >= 0.15 && dt3 < 1.5)

    // 4. Hang during statement (including large parameter) -> times out in timeout and closes connection.
    let db_q = postgres.open_with(postgres.Options {
        url: "postgres://u@127.0.0.1:${port_query}/db",
        connections: 1,
        wait: 1.0,
        timeout: 0.25,
        prepared: false,
    })?
    let t3 = time.monotonic()
    let r4 = db_q.exec("select $1", [.text("x".repeat(524288))])
    let dt4 = time.monotonic() - t3
    assert(r4.is_err() && r4.error().unwrap().code == "")
    assert(dt4 >= 0.15 && dt4 < 1.5)

    // 5. Hang during idle connection check (NoticeResponse triggers check, empty query hangs) -> times out in wait.
    let db_i = postgres.open_with(postgres.Options {
        url: "postgres://u@127.0.0.1:${port_idle}/db",
        connections: 1,
        wait: 0.25,
        timeout: 1.0,
        prepared: false,
    })?
    assert_eq(db_i.exec("select 1", [])?, 0)
    time.sleep(0.05)
    let t4 = time.monotonic()
    let r5 = db_i.exec("select 2", [])
    let dt5 = time.monotonic() - t4
    assert(r5.is_err() && r5.error().unwrap().code == "")
    assert(dt5 >= 0.15 && dt5 < 1.5)

    // 6. COMMIT answered with tag ROLLBACK -> error with code 25P02.
    let db_c = postgres.open_with(postgres.Options {
        url: "postgres://u@127.0.0.1:${port_rollback_tag}/db",
        connections: 1,
        wait: 1.0,
        prepared: false,
    })?
    let r6 = db_c.transaction(|| -> Result(unit, postgres.DbError) { .ok })
    assert(r6.is_err())
    assert_eq(r6.error().unwrap().code, "25P02")
    assert_eq(r6.error().unwrap().sql, "COMMIT")

    // 7. BEGIN returns server error -> _tx_begin reports sql == "BEGIN".
    let db_b = postgres.open_with(postgres.Options {
        url: "postgres://u@127.0.0.1:${port_begin_err}/db",
        connections: 1,
        wait: 1.0,
        prepared: false,
    })?
    let r7 = db_b.transaction(|| -> Result(unit, postgres.DbError) { .ok })
    assert(r7.is_err())
    assert_eq(r7.error().unwrap().sql, "BEGIN")
    assert_eq(r7.error().unwrap().code, "53300")

    print("HANG_AND_PROTO_OK")
    .ok
}
'''

RESTART_PROG = r'''
import "std/env"
import "std/io"
import "std/postgres"

fn main() !io !db !net !env !panic !alloc -> Result(unit) {
    let url = env.args()[0]
    let db = postgres.open_with(postgres.Options { url, connections: 2, wait: 2.0 })?
    assert_eq(db.query_one<i64>("select 1", [])?, .some(1))
    eprint("READY")
    let _ = io.read_line()
    // Server is stopped now: query must fail with empty SQLSTATE.
    let down = db.query_one<i64>("select 2", [])
    assert(down.is_err())
    assert_eq(down.error().unwrap().code, "")
    eprint("DOWN_OK")
    let _ = io.read_line()
    // Server is back now: the same pool must recover transparently.
    assert_eq(db.query_one<i64>("select 3", [])?, .some(3))
    eprint("RECOVERED_OK")
    .ok
}
'''

AUTH_TLS_PROG = r'''
import "std/env"
import "std/postgres"

fn main() !io !db !net !env !panic !alloc -> Result(unit) {
    let ok_url = env.args()[0]
    let bad_pw_url = env.args()[1]
    let bad_host_url = env.args()[2]

    // Wrong password refused.
    let bad_pw = postgres.open(bad_pw_url)
    assert(bad_pw.is_err())

    // Wrong cert name refused under sslmode=verify-full.
    let bad_host = postgres.open(bad_host_url)
    assert(bad_host.is_err())

    // SCRAM-SHA-256 + sslmode=verify-full succeeds and uses SSL.
    let db = postgres.open(ok_url)?
    assert_eq(db.query_one<bool>("select ssl from pg_stat_ssl where pid = pg_backend_pid()", [])?, .some(true))
    assert_eq(db.query_one<i64>("select 42", [])?, .some(42))
    print("AUTH_TLS_OK")
    .ok
}
'''

MISSING_NET_EFFECT = r'''
import "std/postgres"

fn bad() !db !alloc -> Result(postgres.Db, postgres.DbError) {
    postgres.open("postgres://127.0.0.1/db")
}
'''


def free_port():
    while True:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
            if port >= 20000:
                return port


def wait_port(port, timeout=15.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.2):
                return True
        except OSError:
            time.sleep(0.05)
    return False


class PgServer:
    def __init__(self, workdir, port, ssl=False):
        self.workdir = Path(workdir)
        self.data = self.workdir / "data"
        self.log = self.workdir / "pg.log"
        self.port = port
        self.ssl = ssl
        self.proc = None
        subprocess.run(
            ["initdb", "-D", str(self.data), "-U", "pgtest", "--auth=trust", "--encoding=UTF8", "--no-locale"],
            check=True,
            capture_output=True,
            text=True,
        )

    def start(self, extra_args=()):
        self.log_f = open(self.log, "ab")
        cmd = [
            "postgres",
            "-D", str(self.data),
            "-h", "127.0.0.1",
            "-p", str(self.port),
            "-k", "",  # no socket file: its path may be too long for the system
            "-c", "max_connections=64",
            "-c", "shared_buffers=16MB",
            *extra_args,
        ]
        self.proc = subprocess.Popen(cmd, stdout=self.log_f, stderr=self.log_f)
        if not wait_port(self.port):
            self.stop()
            raise RuntimeError(f"postgres failed to start on {self.port}:\n{self.log.read_text(errors='replace')}")
        # It takes connections before it is ready for them.
        for _ in range(400):
            if subprocess.run(["pg_isready", "-q", "-h", "127.0.0.1", "-p", str(self.port)]).returncode == 0: break
            time.sleep(0.05)
        else: raise RuntimeError(f"postgres on {self.port} does not get ready:\n{self.log.read_text(errors='replace')}")

    def stop(self):
        if self.proc is not None:
            if self.proc.poll() is None:
                self.proc.send_signal(signal.SIGINT)  # fast shutdown
                try:
                    self.proc.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    self.proc.kill()
                    self.proc.wait(timeout=5)
            self.proc = None
        if hasattr(self, "log_f") and self.log_f and not self.log_f.closed:
            self.log_f.close()


def generate_certs(cert_dir):
    cert_dir = Path(cert_dir)
    ca_key = cert_dir / "ca.key"
    ca_crt = cert_dir / "ca.crt"
    srv_key = cert_dir / "server.key"
    srv_csr = cert_dir / "server.csr"
    srv_crt = cert_dir / "server.crt"
    ext = cert_dir / "ext.cnf"
    ext.write_text("subjectAltName=DNS:localhost,IP:127.0.0.1\n")

    def ossl(*args):
        subprocess.run(["openssl", *args], check=True, capture_output=True, text=True)

    ossl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
         "-subj", "/CN=SquidTestCA", "-keyout", str(ca_key), "-out", str(ca_crt))
    ossl("req", "-newkey", "rsa:2048", "-nodes",
         "-subj", "/CN=localhost", "-keyout", str(srv_key), "-out", str(srv_csr))
    ossl("x509", "-req", "-in", str(srv_csr), "-CA", str(ca_crt), "-CAkey", str(ca_key),
         "-CAcreateserial", "-out", str(srv_crt), "-days", "2", "-extfile", str(ext))
    os.chmod(srv_key, 0o600)
    return ca_crt, srv_crt, srv_key


def run_squid(source_path, args, env, sanitize=True):
    cmd = [SQUIDC, "run"]
    if sanitize:
        cmd.append("--sanitize")
    cmd += [str(source_path), "--", *args]
    r = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True, timeout=120)
    if r.returncode != 0:
        raise AssertionError(f"command failed ({r.returncode}): {' '.join(cmd)}\nSTDOUT:\n{r.stdout}\nSTDERR:\n{r.stderr}")
    return r.stdout


def test_missing_libpq_hint(tmp, env):
    fake_cc = tmp / "fake_cc.sh"
    fake_cc.write_text("#!/bin/sh\necho \"ld: library 'pq' not found\" >&2\nexit 1\n")
    fake_cc.chmod(0o755)
    prog = tmp / "link_hint.sq"
    prog.write_text('import "std/postgres"\nfn main() !db !net !alloc -> Result(unit) {\n    let _ = postgres.open("x")?\n    .ok\n}\n')
    bad_env = dict(env, SQUID_CC=str(fake_cc), SQUID_CACHE=str(tmp / "hint_cache"))
    r = subprocess.run([SQUIDC, "build", str(prog), "-o", str(tmp / "nope")], cwd=ROOT, env=bad_env, capture_output=True, text=True)
    assert r.returncode == 3, r
    out = r.stdout + r.stderr
    assert "brew install libpq" in out and "apt install libpq-dev" in out, out


def test_effects_enforced(tmp, env):
    prog = tmp / "missing_net.sq"
    prog.write_text(MISSING_NET_EFFECT)
    r = subprocess.run([SQUIDC, "check", str(prog)], cwd=ROOT, env=env, capture_output=True, text=True)
    assert r.returncode == 1, r
    assert "!net" in (r.stdout + r.stderr), r.stdout + r.stderr


class FakePgServer:
    """Minimal PostgreSQL v3 wire-protocol server to test hangs and edge tags."""

    def __init__(self, mode):
        self.mode = mode
        self.stop_ev = threading.Event()
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        while True:
            self.port = free_port()
            try:
                self.sock.bind(("127.0.0.1", self.port))
                break
            except OSError:
                continue
        self.sock.listen(16)
        self.sock.settimeout(0.2)
        self.conns = []
        self.thread = threading.Thread(target=self._serve, daemon=True)
        self.thread.start()

    def _recv_exact(self, conn, n):
        buf = bytearray()
        while len(buf) < n:
            chunk = conn.recv(n - len(buf))
            if not chunk:
                return None
            buf.extend(chunk)
        return bytes(buf)

    def _handshake(self, conn):
        while True:
            hdr = self._recv_exact(conn, 8)
            if not hdr:
                return False
            length, code = struct.unpack("!II", hdr)
            if code == 80877103:  # SSLRequest
                conn.sendall(b"N")
                continue
            if length > 8 and self._recv_exact(conn, length - 8) is None:
                return False
            break
        auth_ok = b"R" + struct.pack("!II", 8, 0)
        ready = b"Z" + struct.pack("!I", 5) + b"I"
        conn.sendall(auth_ok + ready)
        return True

    def _read_msg(self, conn):
        hdr = self._recv_exact(conn, 5)
        if not hdr:
            return None, None
        mtype = hdr[0:1]
        length = struct.unpack("!I", hdr[1:5])[0]
        body = self._recv_exact(conn, length - 4) if length > 4 else b""
        return mtype, body

    def _cmd_complete(self, tag, tx=b"I"):
        t = tag.encode() + b"\x00"
        return b"C" + struct.pack("!I", 4 + len(t)) + t + b"Z" + struct.pack("!I", 5) + tx

    def _handle(self, conn):
        try:
            conn.settimeout(5.0)
            if self.mode == "hang_connect":
                self.stop_ev.wait(5.0)
                return
            if not self._handshake(conn):
                return
            if self.mode in ("hang_settings", "hang_listen", "hang_query"):
                self.stop_ev.wait(5.0)
                return
            if self.mode == "hang_idle":
                # Answer first Parse/Bind/Describe/Execute/Sync (extended) or Simple Query, then push NoticeResponse and hang.
                while True:
                    mtype, _ = self._read_msg(conn)
                    if mtype is None:
                        return
                    if mtype == b"Q":
                        conn.sendall(self._cmd_complete("SELECT 0"))
                        break
                    if mtype == b"S":
                        # Extended protocol: ParseComplete, BindComplete, NoData, CommandComplete, ReadyForQuery
                        resp = (
                            b"1" + struct.pack("!I", 4)
                            + b"2" + struct.pack("!I", 4)
                            + b"n" + struct.pack("!I", 4)
                            + self._cmd_complete("SELECT 0")
                        )
                        conn.sendall(resp)
                        break
                notice = b"SNOTICE\x00Mping\x00\x00"
                conn.sendall(b"N" + struct.pack("!I", 4 + len(notice)) + notice)
                self.stop_ev.wait(5.0)
                return
            if self.mode == "commit_rollback_tag":
                while True:
                    mtype, body = self._read_msg(conn)
                    if mtype is None or mtype == b"X":
                        return
                    if mtype == b"Q":
                        sql = body.rstrip(b"\x00").decode(errors="replace").strip().upper()
                        if sql == "BEGIN":
                            conn.sendall(self._cmd_complete("BEGIN", tx=b"T"))
                        elif sql == "COMMIT":
                            conn.sendall(self._cmd_complete("ROLLBACK", tx=b"I"))
                        else:
                            conn.sendall(self._cmd_complete("OK", tx=b"I"))
            if self.mode == "begin_error":
                while True:
                    mtype, body = self._read_msg(conn)
                    if mtype is None or mtype == b"X":
                        return
                    if mtype == b"Q":
                        err = b"SERROR\x00C53300\x00Mtoo many connections\x00\x00"
                        conn.sendall(b"E" + struct.pack("!I", 4 + len(err)) + err + b"Z" + struct.pack("!I", 5) + b"I")
        except OSError:
            pass
        finally:
            try:
                conn.close()
            except OSError:
                pass

    def _serve(self):
        while not self.stop_ev.is_set():
            try:
                conn, _ = self.sock.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            self.conns.append(conn)
            threading.Thread(target=self._handle, args=(conn,), daemon=True).start()

    def close(self):
        self.stop_ev.set()
        try:
            self.sock.close()
        except OSError:
            pass
        for c in self.conns:
            try:
                c.close()
            except OSError:
                pass
        self.thread.join(timeout=2.0)


def test_hangs_and_protocol(tmp, env):
    modes = ["hang_connect", "hang_settings", "hang_listen", "hang_query", "hang_idle", "commit_rollback_tag", "begin_error"]
    servers = [FakePgServer(m) for m in modes]
    try:
        prog = tmp / "hang_proto.sq"
        prog.write_text(HANG_PROG)
        out = run_squid(prog, [str(s.port) for s in servers], env, sanitize=True)
        assert "HANG_AND_PROTO_OK" in out, out
    finally:
        for s in servers:
            s.close()


LIMITED = r"""
import "std/env"
import "std/postgres"

fn main() !alloc !db !env !fs !io !net {
    for url in env.args() {
        match postgres.open(url) {
            .ok(db) => print(db.query_one<i64>("select 42", []).is_ok())
            .err(e) => print(e.show().replace("\n", " "))
        }
    }
}
"""


def test_limits(tmp, env, connect, *cases):
    """A program that may connect to `connect` alone, once by the same compiler's C and once by its machine code. `cases`: an address, and what comes of it."""
    p = tmp / "limited"
    p.mkdir(exist_ok=True)
    (p / "squid.toml").write_text(f'[package]\nname = "limited"\n\n[limits]\nread = ["/"]\nconnect = ["{connect}"]\n')
    (p / "main.sq").write_text(LIMITED)
    for native in ("yes", "no"):
        out = run_squid(p / "main.sq", [url for url, _ in cases], dict(env, SQUID_NATIVE=native), sanitize=False).splitlines()
        assert len(out) == len(cases) and all(want in got for got, (_, want) in zip(out, cases)), (native, out)


def main():
    # Debian does not put them in PATH.
    os.environ["PATH"] = os.pathsep.join([os.environ["PATH"], *sorted(glob.glob("/usr/lib/postgresql/*/bin"), reverse=True)])
    if not (shutil.which("initdb") and shutil.which("postgres")):
        if not os.environ.get("SQUID_PG_IN_NIX") and shutil.which("nix"):
            env = dict(os.environ, SQUID_PG_IN_NIX="1")
            r = subprocess.run(["nix", "shell", "nixpkgs#postgresql", "-c", sys.executable, __file__], env=env)
            sys.exit(r.returncode)
        print("skipped: no PostgreSQL here")
        sys.exit(0)

    tmp_root = ROOT / "tmp"
    tmp_root.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="pg-", dir=tmp_root) as td:
        tmp = Path(td)
        env = dict(os.environ, SQUID_CACHE=str(tmp / "cache"))

        # 1. Effect check, missing-libpq linker diagnostic, and hang/protocol mock tests.
        test_effects_enforced(tmp, env)
        test_missing_libpq_hint(tmp, env)
        test_hangs_and_protocol(tmp, env)

        # 2. Main feature suite under --sanitize.
        port = free_port()
        pg = PgServer(tmp / "srv1", port)
        try:
            pg.start()
            url = f"postgres://pgtest@127.0.0.1:{port}/postgres"
            main_sq = tmp / "main_suite.sq"
            main_sq.write_text(MAIN_SUITE.replace("@SLEEP@", f"{0.08 * STRETCH}").replace("@LIMIT@", f"{1.8 * STRETCH}"))
            out = run_squid(main_sq, [url], env, sanitize=True)
            assert "main suite ok" in out, out

            # A limited program. A Mac knows one host by its name, and the server listens on one address.
            no = "only at `localhost`" if sys.platform == "darwin" else "Permission denied"
            local = f"postgres://pgtest@localhost:{port}/postgres"
            test_limits(tmp, env, f"localhost:{port}", (local, "true"), (f"postgres://pgtest@localhost:{port + 1}/postgres", no))
            if sys.platform != "darwin":
                test_limits(tmp, env, f"127.0.0.1:{port}", (url, "true"), (local, no), (f"postgres://pgtest@localhost,127.0.0.1:{port}/postgres", "true"),
                            (f"postgres://pgtest@%2Ftmp:{port}/postgres", "no sockets with a path"), (f"postgres:///postgres?user=pgtest", "no sockets with a path"))

            # 3. Stopped server and its return (under --sanitize).
            restart_sq = tmp / "restart.sq"
            restart_sq.write_text(RESTART_PROG)
            p = subprocess.Popen(
                [SQUIDC, "run", "--sanitize", str(restart_sq), "--", url],
                cwd=ROOT, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            )
            try:
                assert p.stderr.readline().strip() == "READY", p.stdout.read() + p.stderr.read()
                pg.stop()
                p.stdin.write("go\n")
                p.stdin.flush()
                assert p.stderr.readline().strip() == "DOWN_OK", p.stdout.read() + p.stderr.read()
                pg.start()
                p.stdin.write("go\n")
                p.stdin.flush()
                assert p.stderr.readline().strip() == "RECOVERED_OK", p.stdout.read() + p.stderr.read()
                rc = p.wait(timeout=15)
                assert rc == 0, p.stdout.read() + p.stderr.read()
            finally:
                if p.poll() is None:
                    p.kill()
                    p.wait(timeout=5)
        finally:
            pg.stop()

        # 4. SCRAM-SHA-256 authentication + TLS (sslmode=verify-full works, wrong name refused).
        if shutil.which("openssl"):
            tls_port = free_port()
            tpg = PgServer(tmp / "srv_tls", tls_port, ssl=True)
            try:
                ca_crt, srv_crt, srv_key = generate_certs(tmp / "srv_tls")
                # Start once with trust to create SCRAM-SHA-256 user, then enforce scram + ssl.
                tpg.start(["-c", "password_encryption=scram-sha-256"])
                setup_sq = tmp / "setup_user.sq"
                setup_sq.write_text(
                    'import "std/env"\nimport "std/postgres"\n'
                    'fn main() !db !net !env !alloc -> Result(unit) {\n'
                    '    let db = postgres.open(env.args()[0])?\n'
                    '    db.script("create role app login password \'s3cr3t-pg\'")?\n'
                    '    .ok\n}\n'
                )
                run_squid(setup_sq, [f"postgres://pgtest@127.0.0.1:{tls_port}/postgres"], env, sanitize=True)
                tpg.stop()

                (tpg.data / "pg_hba.conf").write_text(
                    "hostssl all app 127.0.0.1/32 scram-sha-256\n"
                    "hostssl all app ::1/128 scram-sha-256\n"
                )
                tpg.start([
                    "-c", "ssl=on",
                    "-c", f"ssl_cert_file={srv_crt}",
                    "-c", f"ssl_key_file={srv_key}",
                    "-c", f"ssl_ca_file={ca_crt}",
                    "-c", "password_encryption=scram-sha-256",
                ])

                # A second cert with wrong hostname (wrong.example.test) to verify sslmode=verify-full refuses name mismatch.
                ok_url = f"postgres://app:s3cr3t-pg@localhost:{tls_port}/postgres?hostaddr=127.0.0.1&sslmode=verify-full&sslrootcert={ca_crt}"
                bad_pw_url = f"postgres://app:wrong-pw@localhost:{tls_port}/postgres?hostaddr=127.0.0.1&sslmode=verify-full&sslrootcert={ca_crt}"
                bad_host_url = f"postgres://app:s3cr3t-pg@wrong.example.test:{tls_port}/postgres?hostaddr=127.0.0.1&sslmode=verify-full&sslrootcert={ca_crt}"

                auth_sq = tmp / "auth_tls.sq"
                auth_sq.write_text(AUTH_TLS_PROG)
                out = run_squid(auth_sq, [ok_url, bad_pw_url, bad_host_url], env, sanitize=True)
                assert "AUTH_TLS_OK" in out, out
                if sys.platform != "darwin":
                    # The name that TLS looks at stays the one in the URL, though libpq believes to talk to another address.
                    by_name = ok_url.replace("hostaddr=127.0.0.1&", "")
                    test_limits(tmp, env, f"localhost:{tls_port}", (by_name, "true"), (by_name.replace("s3cr3t", "wrong"), "authentication failed"))
                    test_limits(tmp, env, f"127.0.0.1:{tls_port}", (bad_host_url, "does not match host name"), (ok_url, "true"))
            finally:
                tpg.stop()

    print("postgres: all tests passed")


if __name__ == "__main__":
    main()
