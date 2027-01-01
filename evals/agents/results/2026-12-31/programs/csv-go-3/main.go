package main

import (
	"bufio"
	"bytes"
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"
	"unicode/utf8"
)

// skipLine returns the position just after the next LF at or after p, or len(d).
func skipLine(d []byte, p int) int {
	i := bytes.IndexByte(d[p:], '\n')
	if i < 0 {
		return len(d)
	}
	return p + i + 1
}

// parseRecord parses one record starting at pos (pos < len(d)).
// It returns the fields, the position where the next record starts,
// the end of the record content (before its terminator), and whether
// a syntax violation occurred.
func parseRecord(d []byte, pos int) (fields []string, next int, contentEnd int, syntax bool) {
	n := len(d)
	for {
		var buf []byte
		if pos < n && d[pos] == '"' {
			// Quoted field.
			pos++
			for {
				if pos >= n {
					// EOF inside quotes: unfinished record rejected.
					return nil, n, n, true
				}
				c := d[pos]
				if c == '"' {
					if pos+1 < n && d[pos+1] == '"' {
						buf = append(buf, '"')
						pos += 2
						continue
					}
					pos++
					break
				}
				buf = append(buf, c)
				pos++
			}
			fields = append(fields, string(buf))
			if pos >= n {
				return fields, n, n, false
			}
			switch {
			case d[pos] == ',':
				pos++
				continue
			case d[pos] == '\n':
				return fields, pos + 1, pos, false
			case d[pos] == '\r' && pos+1 < n && d[pos+1] == '\n':
				return fields, pos + 2, pos, false
			}
			// Closing quote not followed by separator or record end.
			return nil, skipLine(d, pos), pos, true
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
				return nil, skipLine(d, pos), pos, true
			}
			buf = append(buf, c)
			pos++
		}
		fields = append(fields, string(buf))
		if pos >= n {
			return fields, n, n, false
		}
		switch d[pos] {
		case ',':
			pos++
			continue
		case '\n':
			return fields, pos + 1, pos, false
		}
		// CRLF
		return fields, pos + 2, pos, false
	}
}

func isDigits(s string) bool {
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

func escapeLabel(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		switch s[i] {
		case '\\':
			b.WriteString(`\\`)
		case '\r':
			b.WriteString(`\r`)
		case '\n':
			b.WriteString(`\n`)
		default:
			b.WriteByte(s[i])
		}
	}
	return b.String()
}

func main() {
	data, _ := io.ReadAll(os.Stdin)
	data = bytes.TrimPrefix(data, []byte{0xEF, 0xBB, 0xBF})

	w := bufio.NewWriter(os.Stdout)
	defer w.Flush()

	n := len(data)
	pos := 0
	num, accepted, rejected := 0, 0, 0
	seen := map[int64]bool{}

	reject := func(reason string) {
		rejected++
		fmt.Fprintf(w, "ERR %d %s\n", num, reason)
	}

	for pos < n {
		num++
		start := pos
		fields, next, contentEnd, syntax := parseRecord(data, pos)
		pos = next
		if syntax {
			reject("SYNTAX")
			continue
		}
		if !utf8.Valid(data[start:contentEnd]) {
			reject("UTF8")
			continue
		}
		if len(fields) != 3 {
			reject("COUNT")
			continue
		}
		idStr, qtyStr, label := fields[0], fields[2], fields[1]
		if !isDigits(idStr) {
			reject("ID")
			continue
		}
		id, err := strconv.ParseInt(idStr, 10, 32)
		if err != nil || id < 1 {
			reject("ID")
			continue
		}
		qtyDigits := strings.TrimPrefix(qtyStr, "-")
		if !isDigits(qtyDigits) {
			reject("QTY")
			continue
		}
		qty, err := strconv.ParseInt(qtyStr, 10, 32)
		if err != nil {
			reject("QTY")
			continue
		}
		if seen[id] {
			reject("DUP")
			continue
		}
		seen[id] = true
		accepted++
		fmt.Fprintf(w, "OK %d %d %d %s\n", num, id, qty, escapeLabel(label))
	}
	fmt.Fprintf(w, "END %d %d\n", accepted, rejected)
}
