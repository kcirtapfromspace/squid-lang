package main

import (
	"bufio"
	"bytes"
	"fmt"
	"io"
	"os"
	"strconv"
	"unicode/utf8"
)

// parseRecord parses one record starting at pos in d.
// It returns the decoded fields, the raw record content (without its
// terminator), the position of the next record, and whether a syntax
// violation (including EOF inside quotes) occurred.
func parseRecord(d []byte, pos int) (fields [][]byte, raw []byte, next int, syntax bool) {
	n := len(d)
	start := pos

	// skip rejects the record: skip through the next LF or EOF, ignoring quotes.
	skip := func(from int) int {
		if i := bytes.IndexByte(d[from:], '\n'); i >= 0 {
			return from + i + 1
		}
		return n
	}

	for {
		var f []byte
		if pos < n && d[pos] == '"' {
			pos++
			for {
				if pos >= n {
					// EOF inside quotes: unfinished record.
					return nil, nil, n, true
				}
				c := d[pos]
				if c == '"' {
					if pos+1 < n && d[pos+1] == '"' {
						f = append(f, '"')
						pos += 2
						continue
					}
					pos++ // closing quote
					break
				}
				f = append(f, c)
				pos++
			}
			fields = append(fields, f)
			if pos >= n {
				return fields, d[start:n], n, false
			}
			c := d[pos]
			if c == ',' {
				pos++
				continue
			}
			if c == '\n' {
				return fields, d[start:pos], pos + 1, false
			}
			if c == '\r' && pos+1 < n && d[pos+1] == '\n' {
				return fields, d[start:pos], pos + 2, false
			}
			// Closing quote not followed by separator or record end.
			return nil, nil, skip(pos), true
		}

		// Unquoted field.
		for pos < n {
			c := d[pos]
			if c == ',' || c == '\n' {
				break
			}
			if c == '\r' && pos+1 < n && d[pos+1] == '\n' {
				break
			}
			if c == '"' {
				return nil, nil, skip(pos), true
			}
			f = append(f, c)
			pos++
		}
		fields = append(fields, f)
		if pos >= n {
			return fields, d[start:n], n, false
		}
		c := d[pos]
		if c == ',' {
			pos++
			continue
		}
		end := pos
		if c == '\n' {
			return fields, d[start:end], pos + 1, false
		}
		return fields, d[start:end], pos + 2, false // CRLF
	}
}

// parseNum parses ASCII digits (optionally preceded by '-' when signed)
// and checks the value range [lo, hi].
func parseNum(s []byte, signed bool, lo, hi int64) (int64, bool) {
	neg := false
	if signed && len(s) > 0 && s[0] == '-' {
		neg = true
		s = s[1:]
	}
	if len(s) == 0 {
		return 0, false
	}
	for _, c := range s {
		if c < '0' || c > '9' {
			return 0, false
		}
	}
	// Strip leading zeros; more than 10 significant digits is out of range.
	i := 0
	for i < len(s)-1 && s[i] == '0' {
		i++
	}
	s = s[i:]
	if len(s) > 10 {
		return 0, false
	}
	v, err := strconv.ParseInt(string(s), 10, 64)
	if err != nil {
		return 0, false
	}
	if neg {
		v = -v
	}
	if v < lo || v > hi {
		return 0, false
	}
	return v, true
}

func escapeLabel(b []byte) []byte {
	var out []byte
	for _, c := range b {
		switch c {
		case '\\':
			out = append(out, '\\', '\\')
		case '\r':
			out = append(out, '\\', 'r')
		case '\n':
			out = append(out, '\\', 'n')
		default:
			out = append(out, c)
		}
	}
	return out
}

func main() {
	data, err := io.ReadAll(os.Stdin)
	if err != nil {
		os.Exit(1)
	}
	if len(data) >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF {
		data = data[3:]
	}

	w := bufio.NewWriter(os.Stdout)
	defer w.Flush()

	seen := map[int64]bool{}
	accepted, rejected := 0, 0
	pos, num := 0, 0
	for pos < len(data) {
		num++
		fields, raw, next, syntax := parseRecord(data, pos)
		pos = next

		reason := ""
		var id, qty int64
		var label []byte
		switch {
		case syntax:
			reason = "SYNTAX"
		case !utf8.Valid(raw):
			reason = "UTF8"
		case len(fields) != 3:
			reason = "COUNT"
		default:
			var ok bool
			id, ok = parseNum(fields[0], false, 1, 2147483647)
			if !ok {
				reason = "ID"
				break
			}
			qty, ok = parseNum(fields[2], true, -2147483648, 2147483647)
			if !ok {
				reason = "QTY"
				break
			}
			if seen[id] {
				reason = "DUP"
				break
			}
			label = fields[1]
		}

		if reason != "" {
			rejected++
			fmt.Fprintf(w, "ERR %d %s\n", num, reason)
			continue
		}
		seen[id] = true
		accepted++
		fmt.Fprintf(w, "OK %d %d %d %s\n", num, id, qty, escapeLabel(label))
	}
	fmt.Fprintf(w, "END %d %d\n", accepted, rejected)
}
