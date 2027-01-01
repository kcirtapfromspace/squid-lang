import re
import sqlite3
import sys

DB_FILE = "queue.db"
MAX_NUM = 10 ** 9


def fail():
    sys.stdout.write("ERR\n")


def number(text, low):
    if not re.fullmatch(r"0|[1-9][0-9]*", text):
        raise ValueError("bad number")
    value = int(text)
    if value < low or value > MAX_NUM:
        raise ValueError("number out of range")
    return value


def worker_name(text):
    if not re.fullmatch(r"[A-Za-z]{1,20}", text):
        raise ValueError("bad worker")
    return text


def task_text(text):
    if not (1 <= len(text) <= 200):
        raise ValueError("bad text length")
    for ch in text:
        if not (32 <= ord(ch) <= 126):
            raise ValueError("non printable text")
    return text


def connect():
    con = sqlite3.connect(DB_FILE, timeout=60, isolation_level=None)
    con.execute(
        "CREATE TABLE IF NOT EXISTS jobs ("
        " id INTEGER PRIMARY KEY AUTOINCREMENT,"
        " text TEXT NOT NULL,"
        " worker TEXT,"
        " expiry INTEGER)"
    )
    return con


def run(argv):
    if not argv:
        raise ValueError("no action")
    action, args = argv[0], argv[1:]

    if action == "add":
        if len(args) != 1:
            raise ValueError("arity")
        text = task_text(args[0])
        con = connect()
        try:
            con.execute("BEGIN IMMEDIATE")
            try:
                cur = con.execute("INSERT INTO jobs(text) VALUES (?)", (text,))
                job_id = cur.lastrowid
                con.execute("COMMIT")
            except BaseException:
                con.execute("ROLLBACK")
                raise
        finally:
            con.close()
        return "%d\n" % job_id

    if action == "take":
        if len(args) != 3:
            raise ValueError("arity")
        worker = worker_name(args[0])
        seconds = number(args[1], 1)
        now = number(args[2], 0)
        con = connect()
        try:
            con.execute("BEGIN IMMEDIATE")
            try:
                row = con.execute(
                    "SELECT id, text FROM jobs"
                    " WHERE expiry IS NULL OR expiry <= ?"
                    " ORDER BY id LIMIT 1",
                    (now,),
                ).fetchone()
                if row is None:
                    con.execute("COMMIT")
                    return "EMPTY\n"
                job_id, job_text = row
                con.execute(
                    "UPDATE jobs SET worker = ?, expiry = ? WHERE id = ?",
                    (worker, now + seconds, job_id),
                )
                con.execute("COMMIT")
            except BaseException:
                con.execute("ROLLBACK")
                raise
        finally:
            con.close()
        return "%d %s\n" % (job_id, job_text)

    if action == "done":
        if len(args) != 3:
            raise ValueError("arity")
        job_id = number(args[0], 1)
        worker = worker_name(args[1])
        now = number(args[2], 0)
        con = connect()
        try:
            con.execute("BEGIN IMMEDIATE")
            try:
                row = con.execute(
                    "SELECT worker, expiry FROM jobs WHERE id = ?", (job_id,)
                ).fetchone()
                if row is None:
                    raise ValueError("no such job")
                leased_by, expiry = row
                if leased_by != worker or expiry is None or not (now < expiry):
                    raise ValueError("not allowed")
                con.execute("DELETE FROM jobs WHERE id = ?", (job_id,))
                con.execute("COMMIT")
            except BaseException:
                con.execute("ROLLBACK")
                raise
        finally:
            con.close()
        return "OK\n"

    if action == "list":
        if len(args) != 1:
            raise ValueError("arity")
        now = number(args[0], 0)
        con = connect()
        try:
            rows = con.execute(
                "SELECT id, text, worker, expiry FROM jobs ORDER BY id"
            ).fetchall()
        finally:
            con.close()
        out = []
        for job_id, job_text, worker, expiry in rows:
            if expiry is None or expiry <= now:
                out.append("%d READY %s\n" % (job_id, job_text))
            else:
                out.append("%d %s %d %s\n" % (job_id, worker, expiry, job_text))
        return "".join(out)

    raise ValueError("unknown action")


def main():
    try:
        output = run(sys.argv[1:])
    except Exception:
        fail()
        return
    sys.stdout.write(output)
    sys.stdout.flush()


if __name__ == "__main__":
    main()
