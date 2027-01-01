import fcntl
import json
import os
import re
import sys

STATE = "queue.json"
TMP = "queue.json.tmp"
LOCK = "queue.lock"
LIMIT = 1000000000


class Bad(Exception):
    pass


def check_text(s):
    if not (1 <= len(s) <= 200):
        raise Bad()
    for ch in s:
        if not (32 <= ord(ch) <= 126):
            raise Bad()
    return s


def check_worker(s):
    if not re.fullmatch(r"[A-Za-z]{1,20}", s):
        raise Bad()
    return s


def check_pos(s):
    if not re.fullmatch(r"[1-9][0-9]*", s):
        raise Bad()
    v = int(s)
    if v > LIMIT:
        raise Bad()
    return v


def check_nonneg(s):
    if not re.fullmatch(r"0|[1-9][0-9]*", s):
        raise Bad()
    v = int(s)
    if v > LIMIT:
        raise Bad()
    return v


def load():
    try:
        with open(STATE, "r", encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return {"next": 1, "jobs": []}


def save(st):
    # Write a complete new file, flush it to disk, then atomically rename it
    # over the old one. A SIGKILL leaves either the old or the new state.
    with open(TMP, "w", encoding="utf-8") as f:
        json.dump(st, f, separators=(",", ":"))
        f.flush()
        os.fsync(f.fileno())
    os.replace(TMP, STATE)
    dfd = os.open(".", os.O_RDONLY)
    try:
        os.fsync(dfd)
    finally:
        os.close(dfd)


def available(j, now):
    return j["expiry"] is None or now >= j["expiry"]


def run():
    a = sys.argv[1:]
    if not a:
        raise Bad()
    cmd, args = a[0], a[1:]

    # Validate everything before touching the filesystem.
    if cmd == "add":
        if len(args) != 1:
            raise Bad()
        text = check_text(args[0])
    elif cmd == "take":
        if len(args) != 3:
            raise Bad()
        worker = check_worker(args[0])
        secs = check_pos(args[1])
        now = check_nonneg(args[2])
    elif cmd == "done":
        if len(args) != 3:
            raise Bad()
        jid = check_pos(args[0])
        worker = check_worker(args[1])
        now = check_nonneg(args[2])
    elif cmd == "list":
        if len(args) != 1:
            raise Bad()
        now = check_nonneg(args[0])
    else:
        raise Bad()

    lock_fd = os.open(LOCK, os.O_RDWR | os.O_CREAT, 0o644)
    fcntl.flock(lock_fd, fcntl.LOCK_EX)

    st = load()
    jobs = st["jobs"]
    out = []

    if cmd == "add":
        jid = st["next"]
        st["next"] = jid + 1
        jobs.append({"id": jid, "text": text, "worker": None, "expiry": None})
        save(st)
        out.append(str(jid))

    elif cmd == "take":
        chosen = None
        for j in jobs:
            if available(j, now):
                chosen = j
                break
        if chosen is None:
            out.append("EMPTY")
        else:
            chosen["worker"] = worker
            chosen["expiry"] = now + secs
            save(st)
            out.append("%d %s" % (chosen["id"], chosen["text"]))

    elif cmd == "done":
        target = None
        for j in jobs:
            if j["id"] == jid:
                target = j
                break
        if (
            target is None
            or target["worker"] != worker
            or target["expiry"] is None
            or now >= target["expiry"]
        ):
            raise Bad()
        jobs.remove(target)
        save(st)
        out.append("OK")

    elif cmd == "list":
        for j in jobs:
            if available(j, now):
                out.append("%d READY %s" % (j["id"], j["text"]))
            else:
                out.append("%d %s %d %s" % (j["id"], j["worker"], j["expiry"], j["text"]))

    # Output only after the state change (if any) has been committed.
    for line in out:
        sys.stdout.write(line + "\n")
    sys.stdout.flush()


def main():
    try:
        run()
    except Exception:
        sys.stdout.write("ERR\n")
        sys.stdout.flush()
    sys.exit(0)


if __name__ == "__main__":
    main()
