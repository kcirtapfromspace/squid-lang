package main

import (
	"bufio"
	"bytes"
	"fmt"
	"io"
	"os"
	"strings"
	"unicode/utf8"
)

// parseRecord parses one record starting at pos. It returns the fields,
// the index just past the record terminator, and whether a syntax error
// occurred. On a syntax error the returned index is past the next LF (or EOF).
func parseRecord(data []byte, pos int) ([]string, int, bool) {
	n := len(data)
	var fields []string
	for {
		if pos < n && data[pos] == '"' {
			// quoted field
			pos++
			var buf []byte
			for {
				if pos >= n {
					// EOF inside quotes
					return nil, skipLine(data, n), true
				}
				c := data[pos]
				if c == '"' {
					if pos+1 < n && data[pos+1] == '"' {
						buf = append(buf, '"')
						pos += 2
						continue
					}
					pos++ // closing quote
					break
				}
				buf = append(buf, c)
				pos++
			}
			fields = append(fields, string(buf))
			if pos >= n {
				return fields, n, false
			}
			switch {
			case data[pos] == ',':
				pos++
				continue
			case data[pos] == '\n':
				return fields, pos + 1, false
			case data[pos] == '\r' && pos+1 < n && data[pos+1] == '\n':
				return fields, pos + 2, false
			}
			return nil, skipLine(data, pos), true
		}

		// unquoted field
		start := pos
		for pos < n {
			c := data[pos]
			if c == ',' || c == '\n' {
				break
			}
			if c == '\r' && pos+1 < n && data[pos+1] == '\n' {
				break
			}
			if c == '"' {
				return nil, skipLine(data, pos), true
			}
			pos++
		}
		fields = append(fields, string(data[start:pos]))
		if pos >= n {
			return fields, n, false
		}
		switch {
		case data[pos] == ',':
			pos++
			continue
		case data[pos] == '\n':
			return fields, pos + 1, false
		}
		// CRLF
		return fields, pos + 2, false
	}
}

// skipLine returns the index just past the next LF at or after pos, or n.
func skipLine(data []byte, pos int) int {
	for pos < len(data) && data[pos] != '\n' {
		pos++
	}
	if pos < len(data) {
		pos++
	}
	return pos
}

func parseID(s string) (int64, bool) {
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
		if v > 2147483647 {
			return 0, false
		}
	}
	if v < 1 {
		return 0, false
	}
	return v, true
}

func parseQty(s string) (int64, bool) {
	neg := false
	digits := s
	if len(s) > 0 && s[0] == '-' {
		neg = true
		digits = s[1:]
	}
	if len(digits) == 0 {
		return 0, false
	}
	var v int64
	for i := 0; i < len(digits); i++ {
		c := digits[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		v = v*10 + int64(c-'0')
		if v > 2147483648 {
			return 0, false
		}
	}
	if neg {
		v = -v
	}
	if v < -2147483648 || v > 2147483647 {
		return 0, false
	}
	return v, true
}

var labelEscaper = strings.NewReplacer("\\", `\\`, "\r", `\r`, "\n", `\n`)

func main() {
	data, err := io.ReadAll(os.Stdin)
	if err != nil {
		os.Exit(1)
	}
	data = bytes.TrimPrefix(data, []byte{0xEF, 0xBB, 0xBF})

	out := bufio.NewWriter(os.Stdout)
	defer out.Flush()

	seen := make(map[int64]bool)
	accepted, rejected := 0, 0
	pos := 0
	num := 0
	for pos < len(data) {
		num++
		start := pos
		fields, next, syntax := parseRecord(data, pos)
		pos = next
		reason := ""
		switch {
		case syntax:
			reason = "SYNTAX"
		case !utf8.Valid(data[start:next]):
			reason = "UTF8"
		case len(fields) != 3:
			reason = "COUNT"
		default:
			id, ok := parseID(fields[0])
			if !ok {
				reason = "ID"
				break
			}
			qty, ok := parseQty(fields[2])
			if !ok {
				reason = "QTY"
				break
			}
			if seen[id] {
				reason = "DUP"
				break
			}
			seen[id] = true
			accepted++
			fmt.Fprintf(out, "OK %d %d %d %s\n", num, id, qty, labelEscaper.Replace(fields[1]))
			continue
		}
		rejected++
		fmt.Fprintf(out, "ERR %d %s\n", num, reason)
	}
	fmt.Fprintf(out, "END %d %d\n", accepted, rejected)
}
