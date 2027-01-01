#!/usr/bin/env python3
"""Persistent job queue, stored in ./queue.db (SQLite, standard library).

Every invocation runs inside one IMMEDIATE transaction, so concurrent calls
are serialized, and a SIGKILL either leaves the transaction fully committed
or not at all (SQLite rolls back a hot journal on the next open).
Output is printed only after COMMIT.
"""
import re
import sqlite3
import sys

DB_FILE = "queue.db"
LIMIT = 1000000000


class QueueError(Exception):
    pass


def parse_num(s, positive):
    if not re.fullmatch(r"0|[1-9][0-9]*", s):
        raise QueueError("bad number")
    v = int(s)
    if v > LIMIT:
        raise QueueError("number too large")
    if positive and v < 1:
        raise QueueError("must be positive")
    return v


def parse_worker(s):
    if not re.fullmatch(r"[A-Za-z]{1,20}", s):
        raise QueueError("bad worker")
    return s


def parse_text(s):
    if not (1 <= len(s) <= 200) or any(not (32 <= ord(c) <= 126) for c in s):
        raise QueueError("bad text")
    return s


SCHEMA = (
    "CREATE TABLE IF NOT EXISTS jobs ("
    " id INTEGER PRIMARY KEY AUTOINCREMENT,"
    " text TEXT NOT NULL,"
    " worker TEXT,"
    " expiry INTEGER)"
)


def run(action, args):
    # Validate arguments before touching the database.
    if action == "add" and len(args) == 1:
        text = parse_text(args[0])
        params = None
    elif action == "take" and len(args) == 3:
        worker = parse_worker(args[0])
        seconds = parse_num(args[1], True)
        now = parse_num(args[2], False)
        params = (worker, seconds, now)
    elif action == "done" and len(args) == 3:
        job_id = parse_num(args[0], True)
        worker = parse_worker(args[1])
        now = parse_num(args[2], False)
        params = (job_id, worker, now)
    elif action == "list" and len(args) == 1:
        now = parse_num(args[0], False)
        params = (now,)
    else:
        raise QueueError("unknown action or bad arguments")

    con = sqlite3.connect(DB_FILE, timeout=120, isolation_level=None)
    try:
        con.execute("BEGIN IMMEDIATE")
        try:
            con.execute(SCHEMA)
            out = []
            if action == "add":
                cur = con.execute("INSERT INTO jobs (text) VALUES (?)", (text,))
                out.append(str(cur.lastrowid))
            elif action == "take":
                worker, seconds, now = params
                row = con.execute(
                    "SELECT id, text FROM jobs"
                    " WHERE expiry IS NULL OR expiry <= ?"
                    " ORDER BY id LIMIT 1",
                    (now,),
                ).fetchone()
                if row is None:
                    out.append("EMPTY")
                else:
                    con.execute(
                        "UPDATE jobs SET worker = ?, expiry = ? WHERE id = ?",
                        (worker, now + seconds, row[0]),
                    )
                    out.append("%d %s" % (row[0], row[1]))
            elif action == "done":
                job_id, worker, now = params
                row = con.execute(
                    "SELECT worker, expiry FROM jobs WHERE id = ?", (job_id,)
                ).fetchone()
                if row is None:
                    raise QueueError("no such job")
                lease_worker, expiry = row
                if lease_worker != worker or expiry is None or now >= expiry:
                    raise QueueError("lease not valid")
                con.execute("DELETE FROM jobs WHERE id = ?", (job_id,))
                out.append("OK")
            elif action == "list":
                (now,) = params
                for job_id, text, lease_worker, expiry in con.execute(
                    "SELECT id, text, worker, expiry FROM jobs ORDER BY id"
                ).fetchall():
                    if expiry is None or now >= expiry:
                        out.append("%d READY %s" % (job_id, text))
                    else:
                        out.append("%d %s %d %s" % (job_id, lease_worker, expiry, text))
            con.execute("COMMIT")
        except BaseException:
            try:
                con.execute("ROLLBACK")
            except sqlite3.Error:
                pass
            raise
    finally:
        con.close()
    return out


def main(argv):
    try:
        if not argv:
            raise QueueError("no action")
        lines = run(argv[0], argv[1:])
    except Exception:
        lines = ["ERR"]
    if lines:
        sys.stdout.write("\n".join(lines) + "\n")
        sys.stdout.flush()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
