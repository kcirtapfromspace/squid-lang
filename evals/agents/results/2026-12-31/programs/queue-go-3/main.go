package main

import (
	"bufio"
	"bytes"
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"
	"syscall"
)

const (
	stateFile = "queue.state"
	tmpFile   = "queue.state.tmp"
	lockFile  = "queue.lock"
	maxNum    = 1000000000
	noWorker  = "-"
)

type job struct {
	id     int64
	worker string // noWorker if never leased
	expiry int64
	text   string
}

type state struct {
	next int64
	jobs []job
}

// fail prints the error marker and exits successfully, as the spec requires.
func fail() {
	fmt.Println("ERR")
	os.Exit(0)
}

// parseNum accepts canonical decimal numbers (no redundant leading zeros)
// within [min, maxNum].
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
	v, err := strconv.ParseInt(s, 10, 64)
	if err != nil || v > maxNum || v < min {
		return 0, false
	}
	return v, true
}

func validText(s string) bool {
	if len(s) < 1 || len(s) > 200 {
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

func load() (state, error) {
	st := state{next: 1}
	f, err := os.Open(stateFile)
	if os.IsNotExist(err) {
		return st, nil
	}
	if err != nil {
		return st, err
	}
	defer f.Close()

	sc := bufio.NewScanner(f)
	sc.Buffer(make([]byte, 0, 1<<16), 1<<20)
	first := true
	for sc.Scan() {
		line := sc.Text()
		if first {
			first = false
			parts := strings.SplitN(line, " ", 2)
			if len(parts) != 2 || parts[0] != "next" {
				return st, fmt.Errorf("bad header")
			}
			n, err := strconv.ParseInt(parts[1], 10, 64)
			if err != nil {
				return st, err
			}
			st.next = n
			continue
		}
		parts := strings.SplitN(line, " ", 5)
		if len(parts) != 5 || parts[0] != "job" {
			return st, fmt.Errorf("bad job line")
		}
		id, err := strconv.ParseInt(parts[1], 10, 64)
		if err != nil {
			return st, err
		}
		exp, err := strconv.ParseInt(parts[3], 10, 64)
		if err != nil {
			return st, err
		}
		st.jobs = append(st.jobs, job{id: id, worker: parts[2], expiry: exp, text: parts[4]})
	}
	if err := sc.Err(); err != nil {
		return st, err
	}
	if first {
		return st, fmt.Errorf("empty state")
	}
	return st, nil
}

// save writes the whole state to a temporary file, syncs it and atomically
// renames it over the old state, so a kill leaves either the old or new state.
func save(st state) error {
	var b bytes.Buffer
	fmt.Fprintf(&b, "next %d\n", st.next)
	for _, j := range st.jobs {
		fmt.Fprintf(&b, "job %d %s %d %s\n", j.id, j.worker, j.expiry, j.text)
	}
	f, err := os.OpenFile(tmpFile, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0644)
	if err != nil {
		return err
	}
	if _, err := io.Copy(f, &b); err != nil {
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
	return os.Rename(tmpFile, stateFile)
}

func main() {
	args := os.Args[1:]
	if len(args) == 0 {
		fail()
	}
	cmd := args[0]

	// Validate arguments before touching the queue.
	var text, worker string
	var id, secs, now int64
	var ok bool
	switch cmd {
	case "add":
		if len(args) != 2 || !validText(args[1]) {
			fail()
		}
		text = args[1]
	case "take":
		if len(args) != 4 || !validWorker(args[1]) {
			fail()
		}
		worker = args[1]
		if secs, ok = parseNum(args[2], 1); !ok {
			fail()
		}
		if now, ok = parseNum(args[3], 0); !ok {
			fail()
		}
	case "done":
		if len(args) != 4 || !validWorker(args[2]) {
			fail()
		}
		if id, ok = parseNum(args[1], 1); !ok {
			fail()
		}
		worker = args[2]
		if now, ok = parseNum(args[3], 0); !ok {
			fail()
		}
	case "list":
		if len(args) != 2 {
			fail()
		}
		if now, ok = parseNum(args[1], 0); !ok {
			fail()
		}
	default:
		fail()
	}

	// Serialize all actions through an exclusive lock.
	lf, err := os.OpenFile(lockFile, os.O_CREATE|os.O_RDWR, 0644)
	if err != nil {
		fail()
	}
	defer lf.Close()
	if err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX); err != nil {
		fail()
	}

	st, err := load()
	if err != nil {
		fail()
	}

	switch cmd {
	case "add":
		j := job{id: st.next, worker: noWorker, text: text}
		st.next++
		st.jobs = append(st.jobs, j)
		if err := save(st); err != nil {
			fail()
		}
		fmt.Println(j.id)

	case "take":
		for i := range st.jobs {
			j := &st.jobs[i]
			if j.worker == noWorker || now >= j.expiry {
				j.worker = worker
				j.expiry = now + secs
				if err := save(st); err != nil {
					fail()
				}
				fmt.Printf("%d %s\n", j.id, j.text)
				return
			}
		}
		fmt.Println("EMPTY")

	case "done":
		for i := range st.jobs {
			j := st.jobs[i]
			if j.id != id {
				continue
			}
			if j.worker != worker || now >= j.expiry {
				fail()
			}
			st.jobs = append(st.jobs[:i], st.jobs[i+1:]...)
			if err := save(st); err != nil {
				fail()
			}
			fmt.Println("OK")
			return
		}
		fail()

	case "list":
		w := bufio.NewWriter(os.Stdout)
		defer w.Flush()
		for _, j := range st.jobs {
			if j.worker == noWorker || now >= j.expiry {
				fmt.Fprintf(w, "%d READY %s\n", j.id, j.text)
			} else {
				fmt.Fprintf(w, "%d %s %d %s\n", j.id, j.worker, j.expiry, j.text)
			}
		}
	}
}
