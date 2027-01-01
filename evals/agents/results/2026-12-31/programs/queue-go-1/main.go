package main

// A persistent job queue kept in the current directory.
//
// State lives in "queue.log", an append-only file with one record per line:
//
//	A TEXT            a job was added (its ID is its position, starting at 1)
//	L ID WORKER EXP   a lease was taken on job ID, expiring at EXP
//	D ID              job ID was removed
//
// Every invocation holds an exclusive flock on the log for its whole run,
// which serialises concurrent actions. A state change is one write of one
// newline-terminated record followed by fsync; output is printed only after
// that. A record that was not fully written has no trailing newline, so it is
// ignored on read and truncated away before the next change. A killed process
// therefore either committed its record completely or left no trace, and its
// kernel-held lock is released automatically.

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"
	"syscall"
)

const (
	logName  = "queue.log"
	maxNum   = 1000000000
	maxText  = 200
	maxWorks = 20
)

var errBad = errors.New("bad request")

type job struct {
	text    string
	removed bool
	leased  bool
	worker  string
	expiry  int64
}

type queue struct {
	jobs []job // index ID-1; removed jobs stay in place so IDs are never reused
}

// available reports whether a job can be taken at time now.
func available(j *job, now int64) bool {
	return !j.leased || now >= j.expiry
}

// apply replays one complete record onto the queue. Malformed records are
// skipped; the writer never produces them.
func (q *queue) apply(line string) {
	switch {
	case strings.HasPrefix(line, "A "):
		q.jobs = append(q.jobs, job{text: line[2:]})
	case strings.HasPrefix(line, "L "):
		f := strings.Split(line[2:], " ")
		if len(f) != 3 {
			return
		}
		id, err1 := strconv.Atoi(f[0])
		exp, err2 := strconv.ParseInt(f[2], 10, 64)
		if err1 != nil || err2 != nil || id < 1 || id > len(q.jobs) {
			return
		}
		j := &q.jobs[id-1]
		j.leased = true
		j.worker = f[1]
		j.expiry = exp
	case strings.HasPrefix(line, "D "):
		id, err := strconv.Atoi(line[2:])
		if err != nil || id < 1 || id > len(q.jobs) {
			return
		}
		q.jobs[id-1].removed = true
	}
}

// load reads all committed records. It returns the queue and the byte length
// of the committed prefix (up to and including the last newline).
func load(f *os.File) (*queue, int, error) {
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		return nil, 0, err
	}
	data, err := io.ReadAll(f)
	if err != nil {
		return nil, 0, err
	}
	end := bytes.LastIndexByte(data, '\n') + 1
	q := &queue{}
	start := 0
	for start < end {
		i := bytes.IndexByte(data[start:end], '\n') + start
		q.apply(string(data[start:i]))
		start = i + 1
	}
	return q, end, nil
}

// commit durably appends one complete record, first discarding any torn tail.
func commit(f *os.File, end int, rec string) error {
	st, err := f.Stat()
	if err != nil {
		return err
	}
	if st.Size() != int64(end) {
		if err := f.Truncate(int64(end)); err != nil {
			return err
		}
	}
	if _, err := f.Write([]byte(rec)); err != nil {
		return err
	}
	return f.Sync()
}

// parseNum accepts canonical decimal numbers in [min, maxNum].
func parseNum(s string, min int64) (int64, error) {
	if s == "" || len(s) > 10 || (len(s) > 1 && s[0] == '0') {
		return 0, errBad
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, errBad
		}
	}
	v, err := strconv.ParseInt(s, 10, 64)
	if err != nil || v < min || v > maxNum {
		return 0, errBad
	}
	return v, nil
}

func validText(s string) bool {
	if len(s) < 1 || len(s) > maxText {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] > 0x7e {
			return false
		}
	}
	return true
}

func validWorker(s string) bool {
	if len(s) < 1 || len(s) > maxWorks {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
			return false
		}
	}
	return true
}

// run performs one action and returns its stdout text.
func run(args []string) (string, error) {
	if len(args) == 0 {
		return "", errBad
	}
	f, err := os.OpenFile(logName, os.O_RDWR|os.O_CREATE|os.O_APPEND, 0o644)
	if err != nil {
		return "", err
	}
	defer f.Close()
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX); err != nil {
		return "", err
	}
	q, end, err := load(f)
	if err != nil {
		return "", err
	}

	switch args[0] {
	case "add":
		if len(args) != 2 || !validText(args[1]) {
			return "", errBad
		}
		id := len(q.jobs) + 1
		if err := commit(f, end, "A "+args[1]+"\n"); err != nil {
			return "", err
		}
		return fmt.Sprintf("%d\n", id), nil

	case "take":
		if len(args) != 4 || !validWorker(args[1]) {
			return "", errBad
		}
		secs, err := parseNum(args[2], 1)
		if err != nil {
			return "", err
		}
		now, err := parseNum(args[3], 0)
		if err != nil {
			return "", err
		}
		for i := range q.jobs {
			j := &q.jobs[i]
			if j.removed || !available(j, now) {
				continue
			}
			rec := fmt.Sprintf("L %d %s %d\n", i+1, args[1], now+secs)
			if err := commit(f, end, rec); err != nil {
				return "", err
			}
			return fmt.Sprintf("%d %s\n", i+1, j.text), nil
		}
		return "EMPTY\n", nil

	case "done":
		if len(args) != 4 || !validWorker(args[2]) {
			return "", errBad
		}
		id, err := parseNum(args[1], 1)
		if err != nil {
			return "", err
		}
		now, err := parseNum(args[3], 0)
		if err != nil {
			return "", err
		}
		if int(id) > len(q.jobs) {
			return "", errBad
		}
		j := &q.jobs[id-1]
		if j.removed || !j.leased || j.worker != args[2] || now >= j.expiry {
			return "", errBad
		}
		if err := commit(f, end, fmt.Sprintf("D %d\n", id)); err != nil {
			return "", err
		}
		return "OK\n", nil

	case "list":
		if len(args) != 2 {
			return "", errBad
		}
		now, err := parseNum(args[1], 0)
		if err != nil {
			return "", err
		}
		var b strings.Builder
		for i := range q.jobs {
			j := &q.jobs[i]
			if j.removed {
				continue
			}
			if available(j, now) {
				fmt.Fprintf(&b, "%d READY %s\n", i+1, j.text)
			} else {
				fmt.Fprintf(&b, "%d %s %d %s\n", i+1, j.worker, j.expiry, j.text)
			}
		}
		return b.String(), nil
	}
	return "", errBad
}

func main() {
	out, err := run(os.Args[1:])
	if err != nil {
		fmt.Print("ERR\n")
		return
	}
	fmt.Print(out)
}
