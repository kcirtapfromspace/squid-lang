package main

import (
	"bufio"
	"io"
	"math/big"
	"os"
	"strconv"
	"strings"
)

// Balances are stored in cents.
const limitCents int64 = 9000000000000000 // 90000000000000.00

type cmd struct {
	op    string
	a     string
	b     string
	amt   int64
	n     int
	rate  int64
	names []string // split recipients
}

func isName(s string) bool {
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

// parseAmount parses "digits.dd" into cents, requiring 0 < value <= limit.
func parseAmount(s string) (int64, bool) {
	dot := strings.IndexByte(s, '.')
	if dot < 0 || len(s)-dot != 3 {
		return 0, false
	}
	ip, fp := s[:dot], s[dot+1:]
	if !allDigits(ip) || !allDigits(fp) {
		return 0, false
	}
	ip = strings.TrimLeft(ip, "0")
	if len(ip) > 14 {
		return 0, false
	}
	var whole int64
	if ip != "" {
		v, err := strconv.ParseInt(ip, 10, 64)
		if err != nil {
			return 0, false
		}
		whole = v
	}
	frac, _ := strconv.ParseInt(fp, 10, 64)
	c := whole*100 + frac
	if c <= 0 || c > limitCents {
		return 0, false
	}
	return c, true
}

// parseSmallUint parses an unsigned decimal integer within [lo, hi].
func parseSmallUint(s string, lo, hi int64) (int64, bool) {
	if !allDigits(s) {
		return 0, false
	}
	s = strings.TrimLeft(s, "0")
	if len(s) > 10 {
		return 0, false
	}
	var v int64
	if s != "" {
		x, err := strconv.ParseInt(s, 10, 64)
		if err != nil {
			return 0, false
		}
		v = x
	}
	if v < lo || v > hi {
		return 0, false
	}
	return v, true
}

// parseCmd validates the syntax of one command line.
func parseCmd(line string) (cmd, bool) {
	f := strings.Split(line, " ")
	switch f[0] {
	case "open":
		if len(f) != 2 || !isName(f[1]) {
			return cmd{}, false
		}
		return cmd{op: "open", a: f[1]}, true
	case "deposit":
		if len(f) != 3 || !isName(f[1]) {
			return cmd{}, false
		}
		amt, ok := parseAmount(f[2])
		if !ok {
			return cmd{}, false
		}
		return cmd{op: "deposit", a: f[1], amt: amt}, true
	case "transfer":
		if len(f) != 4 || !isName(f[1]) || !isName(f[2]) || f[1] == f[2] {
			return cmd{}, false
		}
		amt, ok := parseAmount(f[3])
		if !ok {
			return cmd{}, false
		}
		return cmd{op: "transfer", a: f[1], b: f[2], amt: amt}, true
	case "split":
		if len(f) < 4 || !isName(f[1]) {
			return cmd{}, false
		}
		amt, ok := parseAmount(f[2])
		if !ok {
			return cmd{}, false
		}
		n, ok := parseSmallUint(f[3], 1, 100)
		if !ok {
			return cmd{}, false
		}
		if len(f) != 4+int(n) {
			return cmd{}, false
		}
		seen := map[string]bool{f[1]: true}
		names := make([]string, 0, n)
		for _, nm := range f[4:] {
			if !isName(nm) || seen[nm] {
				return cmd{}, false
			}
			seen[nm] = true
			names = append(names, nm)
		}
		return cmd{op: "split", a: f[1], amt: amt, n: int(n), names: names}, true
	case "fee":
		if len(f) != 3 || !isName(f[1]) {
			return cmd{}, false
		}
		rate, ok := parseSmallUint(f[2], 0, 10000)
		if !ok {
			return cmd{}, false
		}
		return cmd{op: "fee", a: f[1], rate: rate}, true
	case "balance":
		if len(f) != 2 || !isName(f[1]) {
			return cmd{}, false
		}
		return cmd{op: "balance", a: f[1]}, true
	}
	return cmd{}, false
}

// apply executes a validated mutating command. It validates everything
// before changing st, so a false result leaves st unchanged.
func apply(st map[string]int64, c cmd) bool {
	switch c.op {
	case "open":
		if _, ok := st[c.a]; ok {
			return false
		}
		st[c.a] = 0
		return true
	case "deposit":
		bal, ok := st[c.a]
		if !ok || bal+c.amt > limitCents {
			return false
		}
		st[c.a] = bal + c.amt
		return true
	case "transfer":
		balA, okA := st[c.a]
		balB, okB := st[c.b]
		if !okA || !okB || balA < c.amt || balB+c.amt > limitCents {
			return false
		}
		st[c.a] = balA - c.amt
		st[c.b] = balB + c.amt
		return true
	case "split":
		balA, ok := st[c.a]
		if !ok || balA < c.amt {
			return false
		}
		q := c.amt / int64(c.n)
		r := c.amt % int64(c.n)
		shares := make([]int64, c.n)
		for i, nm := range c.names {
			bal, ok := st[nm]
			if !ok {
				return false
			}
			share := q
			if int64(i) < r {
				share++
			}
			if bal+share > limitCents {
				return false
			}
			shares[i] = share
		}
		st[c.a] = balA - c.amt
		for i, nm := range c.names {
			st[nm] += shares[i]
		}
		return true
	case "fee":
		bal, ok := st[c.a]
		if !ok {
			return false
		}
		// fee = round_half_up(bal * rate / 10000)
		p := new(big.Int).Mul(big.NewInt(bal), big.NewInt(c.rate))
		p.Add(p, big.NewInt(5000))
		p.Quo(p, big.NewInt(10000))
		fee := p.Int64()
		if fee > bal {
			return false
		}
		st[c.a] = bal - fee
		return true
	}
	return false
}

func formatCents(c int64) string {
	return strconv.FormatInt(c/100, 10) + "." + pad2(c%100)
}

func pad2(v int64) string {
	if v < 10 {
		return "0" + strconv.FormatInt(v, 10)
	}
	return strconv.FormatInt(v, 10)
}

// runBatch executes the batch body atomically. complete is false when the
// batch had no closing "end" line.
func runBatch(st map[string]int64, body []string, complete bool) bool {
	if !complete {
		return false
	}
	cmds := make([]cmd, 0, len(body))
	for _, line := range body {
		c, ok := parseCmd(line)
		if !ok || c.op == "balance" {
			return false
		}
		cmds = append(cmds, c)
	}
	work := make(map[string]int64, len(st))
	for k, v := range st {
		work[k] = v
	}
	for _, c := range cmds {
		if !apply(work, c) {
			return false
		}
	}
	for k := range st {
		delete(st, k)
	}
	for k, v := range work {
		st[k] = v
	}
	return true
}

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

	st := make(map[string]int64)
	i := 0
	for i < len(lines) {
		line := lines[i]
		if line == "begin" {
			j := i + 1
			for j < len(lines) && lines[j] != "end" {
				j++
			}
			complete := j < len(lines)
			body := lines[i+1 : j]
			if complete {
				i = j + 1
			} else {
				i = len(lines)
			}
			if runBatch(st, body, complete) {
				out.WriteString("OK\n")
			} else {
				out.WriteString("ERR\n")
			}
			continue
		}
		i++
		c, ok := parseCmd(line)
		if !ok {
			out.WriteString("ERR\n")
			continue
		}
		if c.op == "balance" {
			bal, exists := st[c.a]
			if !exists {
				out.WriteString("ERR\n")
			} else {
				out.WriteString(formatCents(bal) + "\n")
			}
			continue
		}
		if apply(st, c) {
			out.WriteString("OK\n")
		} else {
			out.WriteString("ERR\n")
		}
	}
}
