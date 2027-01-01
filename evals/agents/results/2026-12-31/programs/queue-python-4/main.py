#!/usr/bin/env python3
"""Persistent job queue driven by one command per invocation.

State lives in SQLite (standard library) in the current directory. Every
action runs in a single BEGIN IMMEDIATE transaction, so concurrent processes
are serialized, a SIGKILL either commits the whole action or none of it
(rollback journal), and output is printed only after COMMIT.
"""

import os
import re
import sqlite3
import sys

DB_NAME = "queue.db"
LIMIT = 1000000000
NUM_RE = re.compile(r"(?:0|[1-9][0-9]*)")
WORKER_RE = re.compile(r"[A-Za-z]{1,20}")

SCHEMA = """
CREATE TABLE IF NOT EXISTS jobs (
    id     INTEGER PRIMARY KEY AUTOINCREMENT,
    text   TEXT NOT NULL,
    worker TEXT,
    expiry INTEGER
)
"""


class Fail(Exception):
    """Any error: reported as ERR with no state change."""


def parse_num(s, minimum):
    if not NUM_RE.fullmatch(s):
        raise Fail()
    v = int(s)
    if v < minimum or v > LIMIT:
        raise Fail()
    return v


def parse_text(s):
    if not (1 <= len(s) <= 200):
        raise Fail()
    if any(not (32 <= ord(c) <= 126) for c in s):
        raise Fail()
    return s


def parse_worker(s):
    if not WORKER_RE.fullmatch(s):
        raise Fail()
    return s


def parse(argv):
    if not argv:
        raise Fail()
    cmd, args = argv[0], argv[1:]
    if cmd == "add" and len(args) == 1:
        return ("add", parse_text(args[0]))
    if cmd == "take" and len(args) == 3:
        return ("take", parse_worker(args[0]),
                parse_num(args[1], 1), parse_num(args[2], 0))
    if cmd == "done" and len(args) == 3:
        return ("done", parse_num(args[0], 1),
                parse_worker(args[1]), parse_num(args[2], 0))
    if cmd == "list" and len(args) == 1:
        return ("list", parse_num(args[0], 0))
    raise Fail()


def do_add(conn, text):
    cur = conn.execute("INSERT INTO jobs(text) VALUES (?)", (text,))
    return [str(cur.lastrowid)]


def do_take(conn, worker, seconds, now):
    row = conn.execute(
        "SELECT id, text FROM jobs WHERE expiry IS NULL OR expiry <= ? "
        "ORDER BY id LIMIT 1", (now,)).fetchone()
    if row is None:
        return ["EMPTY"]
    jid, text = row
    conn.execute("UPDATE jobs SET worker = ?, expiry = ? WHERE id = ?",
                 (worker, now + seconds, jid))
    return ["%d %s" % (jid, text)]


def do_done(conn, jid, worker, now):
    row = conn.execute("SELECT worker, expiry FROM jobs WHERE id = ?",
                       (jid,)).fetchone()
    if row is None:
        raise Fail()
    lease_worker, expiry = row
    if expiry is None or lease_worker != worker or not now < expiry:
        raise Fail()
    conn.execute("DELETE FROM jobs WHERE id = ?", (jid,))
    return ["OK"]


def do_list(conn, now):
    out = []
    for jid, worker, expiry, text in conn.execute(
            "SELECT id, worker, expiry, text FROM jobs ORDER BY id"):
        if expiry is None or expiry <= now:
            out.append("%d READY %s" % (jid, text))
        else:
            out.append("%d %s %d %s" % (jid, worker, expiry, text))
    return out


def run(cmd):
    path = os.path.join(os.getcwd(), DB_NAME)
    exists = os.path.exists(path)
    # Read-only or no-op cases on a queue that does not exist yet: answer
    # without creating any file.
    if not exists:
        if cmd[0] == "list":
            return []
        if cmd[0] == "take":
            return ["EMPTY"]
        if cmd[0] == "done":
            raise Fail()

    conn = sqlite3.connect(path, timeout=60, isolation_level=None)
    try:
        conn.execute("BEGIN IMMEDIATE")
        try:
            conn.execute(SCHEMA)
            kind = cmd[0]
            if kind == "add":
                out = do_add(conn, cmd[1])
            elif kind == "take":
                out = do_take(conn, cmd[1], cmd[2], cmd[3])
            elif kind == "done":
                out = do_done(conn, cmd[1], cmd[2], cmd[3])
            else:
                out = do_list(conn, cmd[1])
            conn.execute("COMMIT")
        except BaseException:
            try:
                conn.execute("ROLLBACK")
            except sqlite3.Error:
                pass
            raise
    finally:
        conn.close()
    return out


def main():
    try:
        lines = run(parse(sys.argv[1:]))
    except Exception:
        lines = ["ERR"]
    try:
        for line in lines:
            sys.stdout.write(line + "\n")
        sys.stdout.flush()
    except OSError:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
