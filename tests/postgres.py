#!/usr/bin/env python3
"""Integration tests for std/postgres against a throwaway local PostgreSQL server."""
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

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

    // Type inference failures return 42P18 / 42725 with a clear cast hint.
    let ambig_op: Result(Option(i64), postgres.DbError) = db.query_one("select $1 + $2", [.int(1), .int(2)])
    assert(ambig_op.is_err())
    let ae1 = ambig_op.error().unwrap()
    assert_eq(ae1.code, "42725")
    assert(ae1.message.contains("cast"))
    let ambig_param: Result(Option(bool), postgres.DbError) = db.query_one("select $1 is null", [.null])
    assert(ambig_param.is_err())
    let ae2 = ambig_param.error().unwrap()
    assert_eq(ae2.code, "42P18")
    assert(ae2.message.contains("cast"))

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
            let _ = db.query_one<str>("select pg_sleep(0.08)::text", []).unwrap()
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
    assert(elapsed < 1.8)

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
    let _ = holder.join()
    // Next call succeeds once the connection is back.
    assert_eq(small.query_one<i64>("select 7", [])?, .some(7))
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

    // Schema change triggers 0A000 ("cached plan must not change result type"); retried once outside tx.
    db.script("create table morph(a int, b int); insert into morph values (1, 2)")?
    assert_eq(db.query_one<i64>("select a from morph", [])?, .some(1))
    db.script("alter table morph alter column a type text using a::text")?
    assert_eq(db.query_one<str>("select a from morph", [])?, .some("1"))

    // Prepared statement disappearing (DEALLOCATE ALL -> 26000) is recovered once outside tx.
    let q = "select $1::bigint + 10"
    assert_eq(db.query_one<i64>(q, [.int(5)])?, .some(15))
    db.script("deallocate all")?
    assert_eq(db.query_one<i64>(q, [.int(6)])?, .some(16))

    // Inside a transaction, a vanished prepared statement is NOT silently retried.
    let tx_err = db.transaction(|| -> Result(i64, postgres.DbError) {
        db.script("deallocate all")?
        let v = db.query_one<i64>(q, [.int(7)])?
        .ok(v ?? 0)
    })
    assert(tx_err.is_err())
    assert_eq(tx_err.error().unwrap().code, "26000")
    // After the failed tx, the next call works again.
    assert_eq(db.query_one<i64>(q, [.int(7)])?, .some(17))

    // prepared: false (PgBouncer mode) prepares zero statements on the server.
    let noprep = postgres.open_with(postgres.Options { url, connections: 1, prepared: false })?
    for i in 0..5 {
        assert_eq(noprep.query_one<i64>("select $1::bigint", [.int(i)])?, .some(i))
    }
    assert_eq(noprep.query_one<i64>("select count(*) from pg_prepared_statements", [])?, .some(0))
    .ok
}

fn test_killed_connections(url: str) !db !net !thread !time !panic !alloc -> Result(unit, postgres.DbError) {
    let victim = postgres.open_with(postgres.Options { url, connections: 1 })?
    let admin = postgres.open_with(postgres.Options { url, connections: 1 })?
    victim.script("create table kill_log(n int)")?

    // 1. Killed BETWEEN queries: dead idle connection is thrown away and query runs once on a fresh one.
    let pid1 = victim.query_one<i64>("select pg_backend_pid()", [])?.unwrap()
    assert_eq(admin.query_one<bool>("select pg_terminate_backend($1)", [.int(pid1)])?, .some(true))
    time.sleep(0.05)
    assert_eq(victim.exec("insert into kill_log values ($1)", [.int(1)])?, 1)
    let pid2 = victim.query_one<i64>("select pg_backend_pid()", [])?.unwrap()
    assert(pid2 != pid1)
    assert_eq(victim.query<i64>("select n from kill_log", [])?, [1])

    // 2. Killed DURING a query: caller gets the error (no silent retry), next call works again.
    let killer = task.spawn(|| {
        time.sleep(0.1)
        let _ = admin.query_one<bool>("select pg_terminate_backend($1)", [.int(pid2)]).unwrap()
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
            let _ = admin.query_one<bool>("select pg_terminate_backend($1)", [.int(tx_pid)]).unwrap()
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

    // Empty channel or NUL in channel is an error.
    assert(db.listen("").is_err())
    assert(db.listen("a" + str.from_utf8([0]).unwrap()).is_err())
    .ok
}

fn main() !io !db !net !thread !time !proc !panic !alloc -> Result(unit) {
    let url = env.args()[0]
    test_basic_and_errors(url)?
    test_params_and_injection(url)?
    test_types_and_limits(url)?
    test_transactions(url)?
    test_pool_parallel_and_timeout(url)?
    test_prepared_statements(url)?
    test_killed_connections(url)?
    test_listen_notify(url)?
    print("main suite ok")
    .ok
}
'''

RESTART_PROG = r'''
import "std/env"
import "std/io"
import "std/postgres"

fn main() !io !db !net !proc !panic !alloc -> Result(unit) {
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

fn main() !io !db !net !proc !panic !alloc -> Result(unit) {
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
        self.sock = self.workdir / "sock"
        self.log = self.workdir / "pg.log"
        self.port = port
        self.ssl = ssl
        self.proc = None
        self.sock.mkdir(parents=True, exist_ok=True)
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
            "-k", str(self.sock),
            "-c", "max_connections=64",
            "-c", "shared_buffers=16MB",
            *extra_args,
        ]
        self.proc = subprocess.Popen(cmd, stdout=self.log_f, stderr=self.log_f)
        if not wait_port(self.port):
            self.stop()
            raise RuntimeError(f"postgres failed to start on {self.port}:\n{self.log.read_text(errors='replace')}")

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


def main():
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

        # 1. Effect check and missing-libpq linker diagnostic.
        test_effects_enforced(tmp, env)
        test_missing_libpq_hint(tmp, env)

        # 2. Main feature suite under --sanitize.
        port = free_port()
        pg = PgServer(tmp / "srv1", port)
        try:
            pg.start()
            url = f"postgres://pgtest@127.0.0.1:{port}/postgres"
            main_sq = tmp / "main_suite.sq"
            main_sq.write_text(MAIN_SUITE)
            out = run_squid(main_sq, [url], env, sanitize=True)
            assert "main suite ok" in out, out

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
                    'fn main() !db !net !proc !alloc -> Result(unit) {\n'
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
            finally:
                tpg.stop()

    print("postgres: all tests passed")


if __name__ == "__main__":
    main()
