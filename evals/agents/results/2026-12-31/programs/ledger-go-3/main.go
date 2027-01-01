package main

import (
	"bufio"
	"io"
	"maps"
	"os"
	"strings"
)

// maxCents is the balance limit 90000000000000.00 expressed in cents.
const maxCents int64 = 9000000000000000

// accounts maps account name to balance in cents.
var accounts = map[string]int64{}

func main() {
	data, _ := io.ReadAll(os.Stdin)
	text := string(data)
	var lines []string
	if text != "" {
		lines = strings.Split(text, "\n")
		if strings.HasSuffix(text, "\n") {
			lines = lines[:len(lines)-1]
		}
	}

	out := bufio.NewWriter(os.Stdout)
	defer out.Flush()

	for i := 0; i < len(lines); i++ {
		line := lines[i]
		switch {
		case line == "begin":
			end := -1
			for j := i + 1; j < len(lines); j++ {
				if lines[j] == "end" {
					end = j
					break
				}
			}
			if end < 0 {
				// Missing end: the batch swallows the rest and is invalid.
				out.WriteString("ERR\n")
				i = len(lines)
				continue
			}
			if runBatch(lines[i+1 : end]) {
				out.WriteString("OK\n")
			} else {
				out.WriteString("ERR\n")
			}
			i = end

		case line == "end":
			out.WriteString("ERR\n")

		default:
			fields := strings.Split(line, " ")
			if fields[0] == "balance" {
				if len(fields) == 2 {
					if name, ok := parseName(fields[1]); ok {
						if bal, exists := accounts[name]; exists {
							out.WriteString(formatCents(bal))
							out.WriteString("\n")
							continue
						}
					}
				}
				out.WriteString("ERR\n")
				continue
			}
			if apply(accounts, fields) {
				out.WriteString("OK\n")
			} else {
				out.WriteString("ERR\n")
			}
		}
	}
}

// runBatch executes the batch body atomically. It returns false and leaves
// the accounts unchanged if any line is invalid or fails.
func runBatch(body []string) bool {
	backup := maps.Clone(accounts)
	for _, line := range body {
		fields := strings.Split(line, " ")
		switch fields[0] {
		case "open", "deposit", "transfer", "split", "fee":
		default:
			accounts = backup
			return false
		}
		if !apply(accounts, fields) {
			accounts = backup
			return false
		}
	}
	return true
}

// apply executes one state-changing command. Every check happens before any
// mutation, so a false result leaves st unchanged.
func apply(st map[string]int64, f []string) bool {
	switch f[0] {
	case "open":
		if len(f) != 2 {
			return false
		}
		name, ok := parseName(f[1])
		if !ok {
			return false
		}
		if _, exists := st[name]; exists {
			return false
		}
		st[name] = 0
		return true

	case "deposit":
		if len(f) != 3 {
			return false
		}
		name, ok := parseName(f[1])
		if !ok {
			return false
		}
		amt, ok := parseAmount(f[2])
		if !ok {
			return false
		}
		bal, exists := st[name]
		if !exists || bal+amt > maxCents {
			return false
		}
		st[name] = bal + amt
		return true

	case "transfer":
		if len(f) != 4 {
			return false
		}
		a, ok := parseName(f[1])
		if !ok {
			return false
		}
		b, ok := parseName(f[2])
		if !ok || a == b {
			return false
		}
		amt, ok := parseAmount(f[3])
		if !ok {
			return false
		}
		balA, existsA := st[a]
		balB, existsB := st[b]
		if !existsA || !existsB || balA < amt || balB+amt > maxCents {
			return false
		}
		st[a] = balA - amt
		st[b] = balB + amt
		return true

	case "split":
		if len(f) < 4 {
			return false
		}
		a, ok := parseName(f[1])
		if !ok {
			return false
		}
		amt, ok := parseAmount(f[2])
		if !ok {
			return false
		}
		n64, ok := parseUint(f[3], 100)
		if !ok || n64 < 1 {
			return false
		}
		n := int(n64)
		if len(f) != 4+n {
			return false
		}
		recips := make([]string, n)
		seen := map[string]bool{a: true}
		for i := 0; i < n; i++ {
			b, ok := parseName(f[4+i])
			if !ok || seen[b] {
				return false
			}
			seen[b] = true
			recips[i] = b
		}
		balA, existsA := st[a]
		if !existsA || balA < amt {
			return false
		}
		for _, b := range recips {
			if _, exists := st[b]; !exists {
				return false
			}
		}
		q := amt / int64(n)
		r := int(amt % int64(n))
		shares := make([]int64, n)
		for i, b := range recips {
			add := q
			if i < r {
				add++
			}
			shares[i] = add
			if st[b]+add > maxCents {
				return false
			}
		}
		st[a] = balA - amt
		for i, b := range recips {
			st[b] += shares[i]
		}
		return true

	case "fee":
		if len(f) != 3 {
			return false
		}
		a, ok := parseName(f[1])
		if !ok {
			return false
		}
		rate, ok := parseUint(f[2], 10000)
		if !ok {
			return false
		}
		bal, exists := st[a]
		if !exists {
			return false
		}
		fee := feeCents(bal, rate)
		st[a] = bal - fee
		return true
	}
	return false
}

// feeCents returns round(bal*rate/10000) with ties rounded up, computed
// without overflow: bal = q*10000 + rem.
func feeCents(bal, rate int64) int64 {
	q := bal / 10000
	rem := bal % 10000
	return q*rate + (rem*rate+5000)/10000
}

// parseName accepts 1 to 16 ASCII letters.
func parseName(s string) (string, bool) {
	if len(s) < 1 || len(s) > 16 {
		return "", false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
			return "", false
		}
	}
	return s, true
}

// parseUint accepts an unsigned decimal integer (leading zeros allowed)
// no greater than max.
func parseUint(s string, max int64) (int64, bool) {
	if len(s) == 0 {
		return 0, false
	}
	var v int64
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		v = v*10 + int64(c-'0')
		if v > max {
			return 0, false
		}
	}
	return v, true
}

// parseAmount accepts digits, a point and exactly two digits, returning cents.
// The value must be positive and at most the balance limit.
func parseAmount(s string) (int64, bool) {
	dot := strings.IndexByte(s, '.')
	if dot < 1 || len(s)-dot != 3 {
		return 0, false
	}
	intPart := s[:dot]
	frac := s[dot+1:]
	for i := 0; i < len(intPart); i++ {
		if intPart[i] < '0' || intPart[i] > '9' {
			return 0, false
		}
	}
	for i := 0; i < len(frac); i++ {
		if frac[i] < '0' || frac[i] > '9' {
			return 0, false
		}
	}
	// Strip leading zeros; more than 14 significant digits is out of range.
	trimmed := strings.TrimLeft(intPart, "0")
	if len(trimmed) > 14 {
		return 0, false
	}
	var whole int64
	for i := 0; i < len(trimmed); i++ {
		whole = whole*10 + int64(trimmed[i]-'0')
	}
	cents := whole*100 + int64(frac[0]-'0')*10 + int64(frac[1]-'0')
	if cents <= 0 || cents > maxCents {
		return 0, false
	}
	return cents, true
}

// formatCents prints cents as decimal with exactly two fractional digits.
func formatCents(c int64) string {
	return itoa(c/100) + "." + string([]byte{byte('0' + (c%100)/10), byte('0' + c%10)})
}

func itoa(v int64) string {
	if v == 0 {
		return "0"
	}
	var buf [20]byte
	i := len(buf)
	for v > 0 {
		i--
		buf[i] = byte('0' + v%10)
		v /= 10
	}
	return string(buf[i:])
}
