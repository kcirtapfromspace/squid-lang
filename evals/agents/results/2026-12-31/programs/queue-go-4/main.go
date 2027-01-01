package main

import (
	"fmt"
	"os"
	"strconv"
	"strings"
	"syscall"
)

// The queue lives in the current directory:
//   - .jobqueue.lock : empty file used only for flock(2) serialization.
//   - jobs.db        : the state. Line 1 is the next ID to issue. Each
//                      following line is "ID<TAB>WORKER<TAB>EXPIRY<TAB>TEXT",
//                      with WORKER empty when the job has never been leased.
//
// Every state change is written to jobs.tmp, fsynced, and renamed over
// jobs.db, so a SIGKILL leaves either the old or the new state intact.

const (
	lockName  = ".jobqueue.lock"
	stateName = "jobs.db"
	tmpName   = "jobs.tmp"
	maxNum    = 1000000000
)

type job struct {
	id     int64
	worker string
	expiry int64
	text   string
}

type state struct {
	next int64
	jobs []job
}

var errBad = fmt.Errorf("bad request")

func main() {
	lock, err := os.OpenFile(lockName, os.O_CREATE|os.O_RDWR, 0644)
	if err != nil {
		fail()
	}
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
		fail()
	}
	out, err := run(os.Args[1:])
	if err != nil {
		fail()
	}
	fmt.Print(out)
	// Closing the lock file (or process exit) releases the flock.
	lock.Close()
}

func fail() {
	fmt.Println("ERR")
	os.Exit(0)
}

func run(args []string) (string, error) {
	if len(args) == 0 {
		return "", errBad
	}
	switch args[0] {
	case "add":
		if len(args) != 2 || !validText(args[1]) {
			return "", errBad
		}
		st, err := load()
		if err != nil {
			return "", err
		}
		id := st.next
		st.next++
		st.jobs = append(st.jobs, job{id: id, text: args[1]})
		if err := save(st); err != nil {
			return "", err
		}
		return fmt.Sprintf("%d\n", id), nil

	case "take":
		if len(args) != 4 || !validWorker(args[1]) {
			return "", errBad
		}
		secs, ok1 := parseNum(args[2], 1)
		now, ok2 := parseNum(args[3], 0)
		if !ok1 || !ok2 {
			return "", errBad
		}
		st, err := load()
		if err != nil {
			return "", err
		}
		for i := range st.jobs {
			j := &st.jobs[i]
			if j.worker == "" || now >= j.expiry {
				j.worker = args[1]
				j.expiry = now + secs
				if err := save(st); err != nil {
					return "", err
				}
				return fmt.Sprintf("%d %s\n", j.id, j.text), nil
			}
		}
		return "EMPTY\n", nil

	case "done":
		if len(args) != 4 || !validWorker(args[2]) {
			return "", errBad
		}
		id, ok1 := parseNum(args[1], 1)
		now, ok2 := parseNum(args[3], 0)
		if !ok1 || !ok2 {
			return "", errBad
		}
		st, err := load()
		if err != nil {
			return "", err
		}
		for i := range st.jobs {
			j := st.jobs[i]
			if j.id != id {
				continue
			}
			if j.worker == "" || j.worker != args[2] || now >= j.expiry {
				return "", errBad
			}
			st.jobs = append(st.jobs[:i], st.jobs[i+1:]...)
			if err := save(st); err != nil {
				return "", err
			}
			return "OK\n", nil
		}
		return "", errBad

	case "list":
		if len(args) != 2 {
			return "", errBad
		}
		now, ok := parseNum(args[1], 0)
		if !ok {
			return "", errBad
		}
		st, err := load()
		if err != nil {
			return "", err
		}
		var b strings.Builder
		for _, j := range st.jobs {
			if j.worker == "" || now >= j.expiry {
				fmt.Fprintf(&b, "%d READY %s\n", j.id, j.text)
			} else {
				fmt.Fprintf(&b, "%d %s %d %s\n", j.id, j.worker, j.expiry, j.text)
			}
		}
		return b.String(), nil
	}
	return "", errBad
}

// parseNum accepts canonical ASCII decimal numbers in [min, maxNum].
func parseNum(s string, min int64) (int64, bool) {
	if len(s) == 0 || len(s) > 10 {
		return 0, false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
	}
	if len(s) > 1 && s[0] == '0' {
		return 0, false
	}
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil || n < min || n > maxNum {
		return 0, false
	}
	return n, true
}

func validWorker(s string) bool {
	if len(s) < 1 || len(s) > 20 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) {
			return false
		}
	}
	return true
}

func validText(s string) bool {
	if len(s) < 1 || len(s) > 200 {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < 0x20 || s[i] > 0x7E {
			return false
		}
	}
	return true
}

func load() (*state, error) {
	st := &state{next: 1}
	data, err := os.ReadFile(stateName)
	if os.IsNotExist(err) {
		return st, nil
	}
	if err != nil {
		return nil, err
	}
	lines := strings.Split(string(data), "\n")
	if len(lines) == 0 || lines[len(lines)-1] != "" {
		return nil, fmt.Errorf("corrupt state")
	}
	lines = lines[:len(lines)-1]
	if len(lines) == 0 {
		return nil, fmt.Errorf("corrupt state")
	}
	next, err := strconv.ParseInt(lines[0], 10, 64)
	if err != nil {
		return nil, err
	}
	st.next = next
	for _, line := range lines[1:] {
		f := strings.SplitN(line, "\t", 4)
		if len(f) != 4 {
			return nil, fmt.Errorf("corrupt state")
		}
		id, err1 := strconv.ParseInt(f[0], 10, 64)
		exp, err2 := strconv.ParseInt(f[2], 10, 64)
		if err1 != nil || err2 != nil {
			return nil, fmt.Errorf("corrupt state")
		}
		st.jobs = append(st.jobs, job{id: id, worker: f[1], expiry: exp, text: f[3]})
	}
	return st, nil
}

func save(st *state) error {
	var b strings.Builder
	fmt.Fprintf(&b, "%d\n", st.next)
	for _, j := range st.jobs {
		fmt.Fprintf(&b, "%d\t%s\t%d\t%s\n", j.id, j.worker, j.expiry, j.text)
	}
	f, err := os.OpenFile(tmpName, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0644)
	if err != nil {
		return err
	}
	if _, err := f.WriteString(b.String()); err != nil {
		f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	return os.Rename(tmpName, stateName)
}
