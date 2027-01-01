package main

import (
	"bufio"
	"bytes"
	"fmt"
	"os"
	"strconv"
	"strings"
	"syscall"
)

const (
	stateFile = "queue.dat"
	tmpFile   = "queue.dat.tmp"
	lockFile  = "queue.lock"
	maxNum    = 1000000000
)

type job struct {
	id     int64
	worker string // "" when never leased
	expiry int64
	text   string
}

type state struct {
	next int64
	jobs []job
}

// fail reports an error on stdout as required; stderr stays empty.
func fail() {
	fmt.Print("ERR\n")
	os.Exit(0)
}

// parseNum accepts canonical decimal numbers in [0, maxNum]; zero is
// accepted only when zeroOK is set.
func parseNum(s string, zeroOK bool) (int64, bool) {
	if s == "" || len(s) > 10 {
		return 0, false
	}
	if s[0] == '0' && len(s) > 1 {
		return 0, false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
	}
	v, err := strconv.ParseInt(s, 10, 64)
	if err != nil || v > maxNum {
		return 0, false
	}
	if !zeroOK && v == 0 {
		return 0, false
	}
	return v, true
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
		if s[i] < 0x20 || s[i] > 0x7e {
			return false
		}
	}
	return true
}

func available(j job, now int64) bool {
	return j.worker == "" || now >= j.expiry
}

// load reads the committed state; a missing file means an empty queue.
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
	sc.Buffer(make([]byte, 1<<20), 1<<20)
	first := true
	for sc.Scan() {
		line := sc.Text()
		if first {
			first = false
			var n int64
			if _, err := fmt.Sscanf(line, "next %d", &n); err != nil {
				return st, err
			}
			st.next = n
			continue
		}
		parts := strings.SplitN(line, "\t", 4)
		if len(parts) != 4 {
			return st, fmt.Errorf("bad line")
		}
		id, err1 := strconv.ParseInt(parts[0], 10, 64)
		exp, err2 := strconv.ParseInt(parts[2], 10, 64)
		if err1 != nil || err2 != nil {
			return st, fmt.Errorf("bad number")
		}
		w := parts[1]
		if w == "-" {
			w = ""
		}
		st.jobs = append(st.jobs, job{id: id, worker: w, expiry: exp, text: parts[3]})
	}
	if err := sc.Err(); err != nil {
		return st, err
	}
	return st, nil
}

// commit writes the whole state atomically: temp file, fsync, rename.
func commit(st state) error {
	var buf bytes.Buffer
	fmt.Fprintf(&buf, "next %d\n", st.next)
	for _, j := range st.jobs {
		w := j.worker
		if w == "" {
			w = "-"
		}
		fmt.Fprintf(&buf, "%d\t%s\t%d\t%s\n", j.id, w, j.expiry, j.text)
	}
	f, err := os.OpenFile(tmpFile, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0644)
	if err != nil {
		return err
	}
	if _, err := f.Write(buf.Bytes()); err != nil {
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
	if err := os.Rename(tmpFile, stateFile); err != nil {
		return err
	}
	if d, err := os.Open("."); err == nil {
		d.Sync()
		d.Close()
	}
	return nil
}

func main() {
	args := os.Args[1:]
	if len(args) == 0 {
		fail()
	}

	lk, err := os.OpenFile(lockFile, os.O_CREATE|os.O_RDWR, 0644)
	if err != nil {
		fail()
	}
	// The lock is released by the kernel if the process dies.
	if err := syscall.Flock(int(lk.Fd()), syscall.LOCK_EX); err != nil {
		fail()
	}

	st, err := load()
	if err != nil {
		fail()
	}

	switch args[0] {
	case "add":
		if len(args) != 2 || !validText(args[1]) {
			fail()
		}
		id := st.next
		st.next++
		st.jobs = append(st.jobs, job{id: id, text: args[1]})
		if commit(st) != nil {
			fail()
		}
		fmt.Printf("%d\n", id)

	case "take":
		if len(args) != 4 || !validWorker(args[1]) {
			fail()
		}
		secs, ok1 := parseNum(args[2], false)
		now, ok2 := parseNum(args[3], true)
		if !ok1 || !ok2 {
			fail()
		}
		for i := range st.jobs {
			if available(st.jobs[i], now) {
				st.jobs[i].worker = args[1]
				st.jobs[i].expiry = now + secs
				if commit(st) != nil {
					fail()
				}
				fmt.Printf("%d %s\n", st.jobs[i].id, st.jobs[i].text)
				return
			}
		}
		fmt.Print("EMPTY\n")

	case "done":
		if len(args) != 4 || !validWorker(args[2]) {
			fail()
		}
		id, ok1 := parseNum(args[1], false)
		now, ok2 := parseNum(args[3], true)
		if !ok1 || !ok2 {
			fail()
		}
		idx := -1
		for i := range st.jobs {
			if st.jobs[i].id == id {
				idx = i
				break
			}
		}
		if idx < 0 {
			fail()
		}
		j := st.jobs[idx]
		if j.worker == "" || j.worker != args[2] || now >= j.expiry {
			fail()
		}
		st.jobs = append(st.jobs[:idx], st.jobs[idx+1:]...)
		if commit(st) != nil {
			fail()
		}
		fmt.Print("OK\n")

	case "list":
		if len(args) != 2 {
			fail()
		}
		now, ok := parseNum(args[1], true)
		if !ok {
			fail()
		}
		out := bufio.NewWriter(os.Stdout)
		for _, j := range st.jobs {
			if available(j, now) {
				fmt.Fprintf(out, "%d READY %s\n", j.id, j.text)
			} else {
				fmt.Fprintf(out, "%d %s %d %s\n", j.id, j.worker, j.expiry, j.text)
			}
		}
		out.Flush()

	default:
		fail()
	}
}
