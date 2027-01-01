package main

import (
	"fmt"
	"io"
	"math/big"
	"os"
	"strconv"
	"strings"
)

// All money is kept in integer cents.
const maxCents int64 = 9000000000000000 // 90000000000000.00

type accounts map[string]int64

func isDigits(s string) bool {
	if s == "" {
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

// parseAmount parses "digits.dd" into cents; the value must be positive and within the limit.
func parseAmount(s string) (int64, bool) {
	idx := strings.IndexByte(s, '.')
	if idx < 0 || len(s)-idx-1 != 2 {
		return 0, false
	}
	intPart, frac := s[:idx], s[idx+1:]
	if !isDigits(intPart) || !isDigits(frac) {
		return 0, false
	}
	intPart = strings.TrimLeft(intPart, "0")
	if len(intPart) > 14 {
		return 0, false
	}
	var v int64
	if intPart != "" {
		x, err := strconv.ParseInt(intPart, 10, 64)
		if err != nil {
			return 0, false
		}
		v = x
	}
	f, _ := strconv.ParseInt(frac, 10, 64)
	cents := v*100 + f
	if cents <= 0 || cents > maxCents {
		return 0, false
	}
	return cents, true
}

// parseSmall parses an unsigned decimal integer (leading zeros allowed) up to a sane bound.
func parseSmall(s string) (int64, bool) {
	if !isDigits(s) {
		return 0, false
	}
	t := strings.TrimLeft(s, "0")
	if len(t) > 18 {
		return 0, false
	}
	if t == "" {
		return 0, true
	}
	x, err := strconv.ParseInt(t, 10, 64)
	if err != nil {
		return 0, false
	}
	return x, true
}

func formatCents(c int64) string {
	return fmt.Sprintf("%d.%02d", c/100, c%100)
}

// apply validates one state-changing operation and applies it only if it succeeds.
func apply(acc accounts, toks []string) bool {
	if len(toks) == 0 {
		return false
	}
	switch toks[0] {
	case "open":
		if len(toks) != 2 || !validName(toks[1]) {
			return false
		}
		if _, ok := acc[toks[1]]; ok {
			return false
		}
		acc[toks[1]] = 0
		return true

	case "deposit":
		if len(toks) != 3 || !validName(toks[1]) {
			return false
		}
		bal, ok := acc[toks[1]]
		if !ok {
			return false
		}
		amt, ok := parseAmount(toks[2])
		if !ok || bal+amt > maxCents {
			return false
		}
		acc[toks[1]] = bal + amt
		return true

	case "transfer":
		if len(toks) != 4 || !validName(toks[1]) || !validName(toks[2]) || toks[1] == toks[2] {
			return false
		}
		from, ok1 := acc[toks[1]]
		to, ok2 := acc[toks[2]]
		if !ok1 || !ok2 {
			return false
		}
		amt, ok := parseAmount(toks[3])
		if !ok || from < amt || to+amt > maxCents {
			return false
		}
		acc[toks[1]] = from - amt
		acc[toks[2]] = to + amt
		return true

	case "split":
		if len(toks) < 4 || !validName(toks[1]) {
			return false
		}
		from, ok := acc[toks[1]]
		if !ok {
			return false
		}
		amt, ok := parseAmount(toks[2])
		if !ok {
			return false
		}
		n, ok := parseSmall(toks[3])
		if !ok || n < 1 || n > 100 || int64(len(toks)) != 4+n {
			return false
		}
		if from < amt {
			return false
		}
		seen := map[string]bool{toks[1]: true}
		recips := toks[4:]
		for _, r := range recips {
			if !validName(r) || seen[r] {
				return false
			}
			if _, ok := acc[r]; !ok {
				return false
			}
			seen[r] = true
		}
		q := amt / n
		rem := amt % n
		shares := make([]int64, len(recips))
		for i, r := range recips {
			share := q
			if int64(i) < rem {
				share++
			}
			if acc[r]+share > maxCents {
				return false
			}
			shares[i] = share
		}
		acc[toks[1]] = from - amt
		for i, r := range recips {
			acc[r] += shares[i]
		}
		return true

	case "fee":
		if len(toks) != 3 || !validName(toks[1]) {
			return false
		}
		bal, ok := acc[toks[1]]
		if !ok {
			return false
		}
		rate, ok := parseSmall(toks[2])
		if !ok || rate > 10000 {
			return false
		}
		// fee = round(bal * rate / 10000), ties up: floor((bal*rate + 5000) / 10000)
		p := new(big.Int).Mul(big.NewInt(bal), big.NewInt(rate))
		p.Add(p, big.NewInt(5000))
		p.Quo(p, big.NewInt(10000))
		fee := p.Int64()
		acc[toks[1]] = bal - fee
		return true
	}
	return false
}

func clone(acc accounts) accounts {
	c := make(accounts, len(acc))
	for k, v := range acc {
		c[k] = v
	}
	return c
}

func main() {
	data, _ := io.ReadAll(os.Stdin)
	s := string(data)
	var lines []string
	if s != "" {
		lines = strings.Split(s, "\n")
		if lines[len(lines)-1] == "" {
			lines = lines[:len(lines)-1]
		}
	}

	out := make([]string, 0, len(lines))
	acc := accounts{}

	for i := 0; i < len(lines); i++ {
		line := lines[i]
		if line == "begin" {
			j := i + 1
			found := false
			for ; j < len(lines); j++ {
				if lines[j] == "end" {
					found = true
					break
				}
			}
			if !found {
				out = append(out, "ERR")
				break
			}
			work := clone(acc)
			ok := true
			for _, l := range lines[i+1 : j] {
				toks := strings.Split(l, " ")
				if !apply(work, toks) {
					ok = false
					break
				}
			}
			if ok {
				acc = work
				out = append(out, "OK")
			} else {
				out = append(out, "ERR")
			}
			i = j
			continue
		}

		toks := strings.Split(line, " ")
		if len(toks) == 2 && toks[0] == "balance" {
			if !validName(toks[1]) {
				out = append(out, "ERR")
				continue
			}
			if b, ok := acc[toks[1]]; ok {
				out = append(out, formatCents(b))
			} else {
				out = append(out, "ERR")
			}
			continue
		}
		if apply(acc, toks) {
			out = append(out, "OK")
		} else {
			out = append(out, "ERR")
		}
	}

	for _, l := range out {
		fmt.Println(l)
	}
}
