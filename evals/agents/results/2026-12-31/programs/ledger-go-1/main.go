package main

import (
	"bufio"
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"
)

// limit is 90000000000000.00 expressed in cents.
const limit int64 = 9000000000000000

type state map[string]int64

func allDigits(s string) bool {
	if len(s) == 0 {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

func validName(s string) bool {
	if len(s) < 1 || len(s) > 16 {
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

// parseAmount parses "digits.dd" into cents, requiring 0 < value <= limit.
func parseAmount(s string) (int64, bool) {
	dot := strings.IndexByte(s, '.')
	if dot < 0 {
		return 0, false
	}
	ip, fp := s[:dot], s[dot+1:]
	if !allDigits(ip) || len(fp) != 2 || !allDigits(fp) {
		return 0, false
	}
	ip = strings.TrimLeft(ip, "0")
	if len(ip) > 14 {
		return 0, false
	}
	var v int64
	if ip != "" {
		v, _ = strconv.ParseInt(ip, 10, 64)
	}
	f, _ := strconv.ParseInt(fp, 10, 64)
	total := v*100 + f
	if total <= 0 || total > limit {
		return 0, false
	}
	return total, true
}

// parseUint parses an unsigned decimal integer with optional leading zeros.
func parseUint(s string) (int64, bool) {
	if !allDigits(s) {
		return 0, false
	}
	s = strings.TrimLeft(s, "0")
	if len(s) > 9 {
		return 0, false
	}
	if s == "" {
		return 0, true
	}
	v, _ := strconv.ParseInt(s, 10, 64)
	return v, true
}

func apply(st state, t []string) bool {
	if len(t) == 0 {
		return false
	}
	switch t[0] {
	case "open":
		if len(t) != 2 || !validName(t[1]) {
			return false
		}
		if _, ok := st[t[1]]; ok {
			return false
		}
		st[t[1]] = 0
		return true

	case "deposit":
		if len(t) != 3 || !validName(t[1]) {
			return false
		}
		a := t[1]
		if _, ok := st[a]; !ok {
			return false
		}
		amt, ok := parseAmount(t[2])
		if !ok || st[a]+amt > limit {
			return false
		}
		st[a] += amt
		return true

	case "transfer":
		if len(t) != 4 || !validName(t[1]) || !validName(t[2]) {
			return false
		}
		a, b := t[1], t[2]
		if a == b {
			return false
		}
		if _, ok := st[a]; !ok {
			return false
		}
		if _, ok := st[b]; !ok {
			return false
		}
		amt, ok := parseAmount(t[3])
		if !ok || st[a] < amt || st[b]+amt > limit {
			return false
		}
		st[a] -= amt
		st[b] += amt
		return true

	case "split":
		if len(t) < 4 || !validName(t[1]) {
			return false
		}
		a := t[1]
		if _, ok := st[a]; !ok {
			return false
		}
		amt, ok := parseAmount(t[2])
		if !ok {
			return false
		}
		nn, ok := parseUint(t[3])
		if !ok || nn < 1 || nn > 100 {
			return false
		}
		n := int(nn)
		if len(t) != 4+n {
			return false
		}
		recips := t[4:]
		seen := map[string]bool{a: true}
		for _, b := range recips {
			if !validName(b) || seen[b] {
				return false
			}
			if _, ok := st[b]; !ok {
				return false
			}
			seen[b] = true
		}
		if st[a] < amt {
			return false
		}
		q := amt / int64(n)
		r := int(amt % int64(n))
		shares := make([]int64, n)
		for i := range shares {
			shares[i] = q
			if i < r {
				shares[i]++
			}
			if st[recips[i]]+shares[i] > limit {
				return false
			}
		}
		st[a] -= amt
		for i, b := range recips {
			st[b] += shares[i]
		}
		return true

	case "fee":
		if len(t) != 3 || !validName(t[1]) {
			return false
		}
		a := t[1]
		if _, ok := st[a]; !ok {
			return false
		}
		rate, ok := parseUint(t[2])
		if !ok || rate > 10000 {
			return false
		}
		c := st[a]
		// round(c*rate/10000), ties up, computed without overflow
		fee := (c/10000)*rate + ((c%10000)*rate+5000)/10000
		st[a] -= fee
		return true
	}
	return false
}

func runBatch(st state, body []string) bool {
	snapshot := make(state, len(st))
	for k, v := range st {
		snapshot[k] = v
	}
	for _, line := range body {
		if !apply(st, strings.Split(line, " ")) {
			clear(st)
			for k, v := range snapshot {
				st[k] = v
			}
			return false
		}
	}
	return true
}

func main() {
	w := bufio.NewWriter(os.Stdout)
	defer w.Flush()

	data, _ := io.ReadAll(os.Stdin)
	var lines []string
	if len(data) > 0 {
		s := strings.TrimSuffix(string(data), "\n")
		lines = strings.Split(s, "\n")
	}

	st := state{}
	for i := 0; i < len(lines); {
		line := lines[i]
		if line == "begin" {
			j := i + 1
			for j < len(lines) && lines[j] != "end" {
				j++
			}
			if j == len(lines) {
				// missing end: the whole batch is invalid
				fmt.Fprintln(w, "ERR")
				break
			}
			if runBatch(st, lines[i+1:j]) {
				fmt.Fprintln(w, "OK")
			} else {
				fmt.Fprintln(w, "ERR")
			}
			i = j + 1
			continue
		}

		t := strings.Split(line, " ")
		if t[0] == "balance" {
			if len(t) == 2 && validName(t[1]) {
				if c, ok := st[t[1]]; ok {
					fmt.Fprintf(w, "%d.%02d\n", c/100, c%100)
					i++
					continue
				}
			}
			fmt.Fprintln(w, "ERR")
		} else if apply(st, t) {
			fmt.Fprintln(w, "OK")
		} else {
			fmt.Fprintln(w, "ERR")
		}
		i++
	}
}
