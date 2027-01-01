package main

import (
	"bufio"
	"fmt"
	"io"
	"math/bits"
	"os"
	"strings"
)

// maxCents is the balance limit 90000000000000.00 expressed in cents.
const maxCents int64 = 9000000000000000

// maxDollars is the limit for the integer part of an amount.
const maxDollars int64 = 90000000000000

type ledger map[string]int64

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
	if dot < 1 || len(s)-dot-1 != 2 {
		return 0, false
	}
	intPart, frac := s[:dot], s[dot+1:]
	if !allDigits(intPart) || !allDigits(frac) {
		return 0, false
	}
	var dollars int64
	for i := 0; i < len(intPart); i++ {
		dollars = dollars*10 + int64(intPart[i]-'0')
		if dollars > maxDollars {
			return 0, false
		}
	}
	cents := dollars*100 + int64(frac[0]-'0')*10 + int64(frac[1]-'0')
	if cents <= 0 || cents > maxCents {
		return 0, false
	}
	return cents, true
}

// parseUint parses an unsigned decimal integer not exceeding max.
func parseUint(s string, max int64) (int64, bool) {
	if !allDigits(s) {
		return 0, false
	}
	var v int64
	for i := 0; i < len(s); i++ {
		v = v*10 + int64(s[i]-'0')
		if v > max {
			return 0, false
		}
	}
	return v, true
}

// applyOp executes one non-batch-only-checked operation on l.
// It validates everything first and only mutates l on success.
func applyOp(l ledger, t []string) bool {
	if len(t) == 0 {
		return false
	}
	switch t[0] {
	case "open":
		if len(t) != 2 || !validName(t[1]) {
			return false
		}
		if _, ok := l[t[1]]; ok {
			return false
		}
		l[t[1]] = 0
		return true

	case "deposit":
		if len(t) != 3 {
			return false
		}
		bal, ok := l[t[1]]
		if !ok {
			return false
		}
		amt, ok := parseAmount(t[2])
		if !ok || bal+amt > maxCents {
			return false
		}
		l[t[1]] = bal + amt
		return true

	case "transfer":
		if len(t) != 4 || t[1] == t[2] {
			return false
		}
		a, okA := l[t[1]]
		b, okB := l[t[2]]
		if !okA || !okB {
			return false
		}
		amt, ok := parseAmount(t[3])
		if !ok || a < amt || b+amt > maxCents {
			return false
		}
		l[t[1]] = a - amt
		l[t[2]] = b + amt
		return true

	case "split":
		if len(t) < 5 {
			return false
		}
		n, ok := parseUint(t[3], 100)
		if !ok || n < 1 || int64(len(t)) != 4+n {
			return false
		}
		recips := t[4:]
		seen := map[string]bool{t[1]: true}
		if _, ok := l[t[1]]; !ok {
			return false
		}
		for _, r := range recips {
			if seen[r] {
				return false
			}
			seen[r] = true
			if _, ok := l[r]; !ok {
				return false
			}
		}
		amt, ok := parseAmount(t[2])
		if !ok {
			return false
		}
		a := l[t[1]]
		if a < amt {
			return false
		}
		q := amt / n
		r := amt % n
		shares := make([]int64, n)
		for i := range shares {
			shares[i] = q
			if int64(i) < r {
				shares[i]++
			}
		}
		for i, name := range recips {
			if l[name]+shares[i] > maxCents {
				return false
			}
		}
		l[t[1]] = a - amt
		for i, name := range recips {
			l[name] += shares[i]
		}
		return true

	case "fee":
		if len(t) != 3 {
			return false
		}
		bal, ok := l[t[1]]
		if !ok {
			return false
		}
		rate, ok := parseUint(t[2], 10000)
		if !ok {
			return false
		}
		// bal*rate may exceed 64 bits, so use a 128-bit product.
		hi, lo := bits.Mul64(uint64(bal), uint64(rate))
		q, r := bits.Div64(hi, lo, 10000)
		if r*2 >= 10000 { // ties round up
			q++
		}
		fee := int64(q)
		if fee > bal {
			return false
		}
		l[t[1]] = bal - fee
		return true
	}
	return false
}

func isBatchOp(s string) bool {
	switch strings.SplitN(s, " ", 2)[0] {
	case "open", "deposit", "transfer", "split", "fee":
		return true
	}
	return false
}

func main() {
	data, err := io.ReadAll(os.Stdin)
	if err != nil {
		os.Exit(0)
	}
	out := bufio.NewWriter(os.Stdout)
	defer out.Flush()

	var lines []string
	if len(data) > 0 {
		s := strings.TrimSuffix(string(data), "\n")
		lines = strings.Split(s, "\n")
	}

	l := ledger{}
	for i := 0; i < len(lines); i++ {
		line := lines[i]
		if line == "begin" {
			var batch []string
			closed := false
			j := i + 1
			for ; j < len(lines); j++ {
				if lines[j] == "end" {
					closed = true
					break
				}
				batch = append(batch, lines[j])
			}
			i = j
			if !closed {
				fmt.Fprintln(out, "ERR")
				continue
			}
			ok := true
			for _, bl := range batch {
				if !isBatchOp(bl) {
					ok = false
					break
				}
			}
			if ok {
				tmp := make(ledger, len(l))
				for k, v := range l {
					tmp[k] = v
				}
				for _, bl := range batch {
					if !applyOp(tmp, strings.Split(bl, " ")) {
						ok = false
						break
					}
				}
				if ok {
					l = tmp
				}
			}
			if ok {
				fmt.Fprintln(out, "OK")
			} else {
				fmt.Fprintln(out, "ERR")
			}
			continue
		}

		t := strings.Split(line, " ")
		if t[0] == "balance" {
			if len(t) != 2 || !validName(t[1]) {
				fmt.Fprintln(out, "ERR")
				continue
			}
			bal, ok := l[t[1]]
			if !ok {
				fmt.Fprintln(out, "ERR")
				continue
			}
			fmt.Fprintf(out, "%d.%02d\n", bal/100, bal%100)
			continue
		}
		if applyOp(l, t) {
			fmt.Fprintln(out, "OK")
		} else {
			fmt.Fprintln(out, "ERR")
		}
	}
}
