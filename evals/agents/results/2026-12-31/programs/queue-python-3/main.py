import fcntl
import json
import os
import string
import sys

STATE_FILE = "jobq_state.json"
LOCK_FILE = "jobq.lock"
TMP_FILE = "jobq_state.json.tmp"
MAX_NUM = 1000000000

LETTERS = set(string.ascii_letters)


class Invalid(Exception):
    pass


def parse_num(s, minimum):
    if not s or not s.isascii() or not s.isdigit():
        raise Invalid()
    if len(s) > 1 and s[0] == "0":
        raise Invalid()
    v = int(s)
    if v < minimum or v > MAX_NUM:
        raise Invalid()
    return v


def parse_worker(s):
    if not (1 <= len(s) <= 20) or not all(c in LETTERS for c in s):
        raise Invalid()
    return s


def parse_text(s):
    if not (1 <= len(s) <= 200) or not all(0x20 <= ord(c) <= 0x7E for c in s):
        raise Invalid()
    return s


def load_state():
    if not os.path.exists(STATE_FILE):
        return {"next": 1, "jobs": []}
    with open(STATE_FILE, "r", encoding="ascii") as f:
        return json.load(f)


def save_state(state):
    with open(TMP_FILE, "w", encoding="ascii") as f:
        json.dump(state, f, separators=(",", ":"))
        f.flush()
        os.fsync(f.fileno())
    os.replace(TMP_FILE, STATE_FILE)
    dfd = os.open(".", os.O_RDONLY)
    try:
        os.fsync(dfd)
    finally:
        os.close(dfd)


def is_available(job, now):
    return job["worker"] is None or now >= job["expiry"]


def run(args, state):
    """Returns (output_lines, changed)."""
    if not args:
        raise Invalid()
    action, rest = args[0], args[1:]

    if action == "add":
        if len(rest) != 1:
            raise Invalid()
        text = parse_text(rest[0])
        job_id = state["next"]
        state["next"] = job_id + 1
        state["jobs"].append({"id": job_id, "text": text,
                              "worker": None, "expiry": 0})
        return [str(job_id)], True

    if action == "take":
        if len(rest) != 3:
            raise Invalid()
        worker = parse_worker(rest[0])
        seconds = parse_num(rest[1], 1)
        now = parse_num(rest[2], 0)
        for job in sorted(state["jobs"], key=lambda j: j["id"]):
            if is_available(job, now):
                job["worker"] = worker
                job["expiry"] = now + seconds
                return ["%d %s" % (job["id"], job["text"])], True
        return ["EMPTY"], False

    if action == "done":
        if len(rest) != 3:
            raise Invalid()
        job_id = parse_num(rest[0], 1)
        worker = parse_worker(rest[1])
        now = parse_num(rest[2], 0)
        for i, job in enumerate(state["jobs"]):
            if job["id"] == job_id:
                if job["worker"] == worker and now < job["expiry"]:
                    del state["jobs"][i]
                    return ["OK"], True
                raise Invalid()
        raise Invalid()

    if action == "list":
        if len(rest) != 1:
            raise Invalid()
        now = parse_num(rest[0], 0)
        lines = []
        for job in sorted(state["jobs"], key=lambda j: j["id"]):
            if is_available(job, now):
                lines.append("%d READY %s" % (job["id"], job["text"]))
            else:
                lines.append("%d %s %d %s" % (job["id"], job["worker"],
                                              job["expiry"], job["text"]))
        return lines, False

    raise Invalid()


def main():
    args = sys.argv[1:]
    lock_fd = os.open(LOCK_FILE, os.O_RDWR | os.O_CREAT, 0o644)
    try:
        fcntl.flock(lock_fd, fcntl.LOCK_EX)
        try:
            state = load_state()
            lines, changed = run(args, state)
            if changed:
                save_state(state)
        except Exception:
            lines = ["ERR"]
        if lines:
            sys.stdout.write("".join(line + "\n" for line in lines))
            sys.stdout.flush()
    finally:
        os.close(lock_fd)
    sys.exit(0)


if __name__ == "__main__":
    main()
