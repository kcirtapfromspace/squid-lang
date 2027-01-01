package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"strings"
	"syscall"
)

const (
	dataFile = "queue.json"
	tmpFile  = "queue.json.tmp"
	lockFile = "queue.lock"
	maxNum   = 1000000000
)

// Job is one queued job. Leased reports whether a lease was ever taken;
// Worker and Expiry describe the latest lease.
type Job struct {
	ID     int64  `json:"id"`
	Text   string `json:"text"`
	Leased bool   `json:"leased"`
	Worker string `json:"worker"`
	Expiry int64  `json:"expiry"`
}

// State is the whole queue. Jobs are kept in increasing ID order.
type State struct {
	Next int64 `json:"next"`
	Jobs []Job `json:"jobs"`
}

var errBad = errors.New("bad")

func main() {
	out, err := run(os.Args[1:])
	if err != nil {
		fmt.Print("ERR\n")
	} else {
		fmt.Print(out)
	}
	os.Exit(0)
}

// parseNum accepts canonical decimal numbers in [0, maxNum].
func parseNum(s string) (int64, bool) {
	if len(s) == 0 || len(s) > 10 {
		return 0, false
	}
	if len(s) > 1 && s[0] == '0' {
		return 0, false
	}
	var v int64
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		v = v*10 + int64(c-'0')
	}
	if v > maxNum {
		return 0, false
	}
	return v, true
}

func parsePos(s string) (int64, bool) {
	v, ok := parseNum(s)
	if !ok || v == 0 {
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

func run(args []string) (string, error) {
	if len(args) == 0 {
		return "", errBad
	}
	switch args[0] {
	case "add":
		if len(args) != 2 || !validText(args[1]) {
			return "", errBad
		}
		text := args[1]
		return withQueue(func(st *State) (string, bool, error) {
			id := st.Next
			st.Next++
			st.Jobs = append(st.Jobs, Job{ID: id, Text: text})
			return fmt.Sprintf("%d\n", id), true, nil
		})

	case "take":
		if len(args) != 4 || !validWorker(args[1]) {
			return "", errBad
		}
		worker := args[1]
		secs, ok1 := parsePos(args[2])
		now, ok2 := parseNum(args[3])
		if !ok1 || !ok2 {
			return "", errBad
		}
		return withQueue(func(st *State) (string, bool, error) {
			for i := range st.Jobs {
				j := &st.Jobs[i]
				if !j.Leased || now >= j.Expiry {
					j.Leased = true
					j.Worker = worker
					j.Expiry = now + secs
					return fmt.Sprintf("%d %s\n", j.ID, j.Text), true, nil
				}
			}
			return "EMPTY\n", false, nil
		})

	case "done":
		if len(args) != 4 || !validWorker(args[2]) {
			return "", errBad
		}
		id, ok1 := parsePos(args[1])
		now, ok2 := parseNum(args[3])
		if !ok1 || !ok2 {
			return "", errBad
		}
		worker := args[2]
		return withQueue(func(st *State) (string, bool, error) {
			for i := range st.Jobs {
				j := st.Jobs[i]
				if j.ID != id {
					continue
				}
				if !j.Leased || j.Worker != worker || now >= j.Expiry {
					return "", false, errBad
				}
				st.Jobs = append(st.Jobs[:i], st.Jobs[i+1:]...)
				return "OK\n", true, nil
			}
			return "", false, errBad
		})

	case "list":
		if len(args) != 2 {
			return "", errBad
		}
		now, ok := parseNum(args[1])
		if !ok {
			return "", errBad
		}
		return withQueue(func(st *State) (string, bool, error) {
			var b strings.Builder
			for _, j := range st.Jobs {
				if !j.Leased || now >= j.Expiry {
					fmt.Fprintf(&b, "%d READY %s\n", j.ID, j.Text)
				} else {
					fmt.Fprintf(&b, "%d %s %d %s\n", j.ID, j.Worker, j.Expiry, j.Text)
				}
			}
			return b.String(), false, nil
		})
	}
	return "", errBad
}

// withQueue takes the exclusive lock, loads the state, runs fn, and saves
// the state atomically (temp file + fsync + rename) only if fn reports a change.
// Output is returned only after the commit has succeeded.
func withQueue(fn func(st *State) (string, bool, error)) (string, error) {
	lf, err := os.OpenFile(lockFile, os.O_RDWR|os.O_CREATE, 0644)
	if err != nil {
		return "", err
	}
	defer lf.Close()
	if err := syscall.Flock(int(lf.Fd()), syscall.LOCK_EX); err != nil {
		return "", err
	}
	defer syscall.Flock(int(lf.Fd()), syscall.LOCK_UN)

	st, err := load()
	if err != nil {
		return "", err
	}
	out, changed, err := fn(&st)
	if err != nil {
		return "", err
	}
	if changed {
		if err := save(st); err != nil {
			return "", err
		}
	}
	return out, nil
}

func load() (State, error) {
	st := State{Next: 1}
	data, err := os.ReadFile(dataFile)
	if err != nil {
		if os.IsNotExist(err) {
			return st, nil
		}
		return st, err
	}
	if len(data) == 0 {
		return st, nil
	}
	if err := json.Unmarshal(data, &st); err != nil {
		return st, err
	}
	return st, nil
}

func save(st State) error {
	data, err := json.Marshal(st)
	if err != nil {
		return err
	}
	f, err := os.OpenFile(tmpFile, os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0644)
	if err != nil {
		return err
	}
	if _, err := f.Write(data); err != nil {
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
	if err := os.Rename(tmpFile, dataFile); err != nil {
		return err
	}
	if d, err := os.Open("."); err == nil {
		d.Sync()
		d.Close()
	}
	return nil
}
