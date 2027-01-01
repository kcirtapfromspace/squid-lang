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

// parseRecord parses one record starting at data[i]. It returns the fields,
// whether the record is syntactically valid, and the position after it.
func parseRecord(data []byte, i int) ([][]byte, bool, int) {
	var fields [][]byte
	for {
		var cur []byte
		if i < len(data) && data[i] == '"' {
			i++
			for {
				if i >= len(data) {
					// EOF inside quotes: unfinished record.
					return nil, false, len(data)
				}
				c := data[i]
				if c == '"' {
					if i+1 < len(data) && data[i+1] == '"' {
						cur = append(cur, '"')
						i += 2
						continue
					}
					i++ // closing quote
					break
				}
				cur = append(cur, c)
				i++
			}
			fields = append(fields, cur)
			if i >= len(data) {
				return fields, true, i
			}
			switch data[i] {
			case ',':
				i++
				continue
			case '\n':
				return fields, true, i + 1
			case '\r':
				if i+1 < len(data) && data[i+1] == '\n' {
					return fields, true, i + 2
				}
			}
			return nil, false, i
		}
		// Unquoted field.
		for i < len(data) {
			c := data[i]
			if c == ',' || c == '\n' {
				break
			}
			if c == '\r' && i+1 < len(data) && data[i+1] == '\n' {
				break
			}
			if c == '"' {
				return nil, false, i
			}
			cur = append(cur, c)
			i++
		}
		fields = append(fields, cur)
		if i >= len(data) {
			return fields, true, i
		}
		switch data[i] {
		case ',':
			i++
			continue
		case '\n':
			return fields, true, i + 1
		case '\r':
			return fields, true, i + 2
		}
	}
}

// parseInt64Range parses optional-minus ASCII digits within [lo, hi].
func parseInt64Range(s []byte, signed bool, lo, hi int64) (int64, bool) {
	t := s
	neg := false
	if signed && len(t) > 0 && t[0] == '-' {
		neg = true
		t = t[1:]
	}
	if len(t) == 0 {
		return 0, false
	}
	for _, c := range t {
		if c < '0' || c > '9' {
			return 0, false
		}
	}
	// Strip leading zeros so huge zero-padded inputs do not overflow.
	j := 0
	for j < len(t)-1 && t[j] == '0' {
		j++
	}
	t = t[j:]
	if len(t) > 19 {
		return 0, false
	}
	v, err := strconv.ParseInt(string(t), 10, 64)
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

func escapeLabel(b []byte) string {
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
	return string(out)
}

func main() {
	data, _ := io.ReadAll(os.Stdin)
	data = bytes.TrimPrefix(data, []byte{0xEF, 0xBB, 0xBF})

	w := bufio.NewWriter(os.Stdout)
	defer w.Flush()

	seen := map[int64]bool{}
	accepted, rejected := 0, 0
	num := 0
	i := 0
	for i < len(data) {
		num++
		fields, ok, next := parseRecord(data, i)
		if !ok {
			// Skip through the next LF (or EOF), ignoring quotes.
			// Unterminated quote at EOF: next is len(data) already.
			if next < len(data) {
				if k := bytes.IndexByte(data[next:], '\n'); k >= 0 {
					i = next + k + 1
				} else {
					i = len(data)
				}
			} else {
				i = len(data)
			}
			fmt.Fprintf(w, "ERR %d SYNTAX\n", num)
			rejected++
			continue
		}
		i = next

		reason := ""
		var id, qty int64
		utf := true
		for _, f := range fields {
			if !utf8.Valid(f) {
				utf = false
			}
		}
		switch {
		case !utf:
			reason = "UTF8"
		case len(fields) != 3:
			reason = "COUNT"
		}
		if reason == "" {
			var v bool
			id, v = parseInt64Range(fields[0], false, 1, 2147483647)
			if !v {
				reason = "ID"
			}
		}
		if reason == "" {
			var v bool
			qty, v = parseInt64Range(fields[2], true, -2147483648, 2147483647)
			if !v {
				reason = "QTY"
			}
		}
		if reason == "" && seen[id] {
			reason = "DUP"
		}
		if reason != "" {
			fmt.Fprintf(w, "ERR %d %s\n", num, reason)
			rejected++
			continue
		}
		seen[id] = true
		accepted++
		fmt.Fprintf(w, "OK %d %d %d %s\n", num, id, qty, escapeLabel(fields[1]))
	}
	fmt.Fprintf(w, "END %d %d\n", accepted, rejected)
}
