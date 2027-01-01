package main

import (
	"bufio"
	"bytes"
	"fmt"
	"io"
	"os"
	"unicode/utf8"
)

// skipLine returns the position just after the next LF at or after p, or len(d).
func skipLine(d []byte, p int) int {
	for p < len(d) {
		if d[p] == '\n' {
			return p + 1
		}
		p++
	}
	return p
}

// parseRecord parses one record starting at p. It returns the fields, the
// position after the record, and whether a syntax violation occurred.
func parseRecord(d []byte, p int) ([][]byte, int, bool) {
	var fields [][]byte
	for {
		if p < len(d) && d[p] == '"' {
			// quoted field
			p++
			var buf []byte
			sepAfterQuote := false
			for {
				if p >= len(d) {
					// EOF inside quotes
					return nil, len(d), true
				}
				c := d[p]
				if c != '"' {
					buf = append(buf, c)
					p++
					continue
				}
				if p+1 < len(d) && d[p+1] == '"' {
					buf = append(buf, '"')
					p += 2
					continue
				}
				// closing quote
				p++
				fields = append(fields, buf)
				if p >= len(d) {
					return fields, p, false
				}
				sepAfterQuote = false
				switch d[p] {
				case ',':
					p++
					sepAfterQuote = true
				case '\n':
					return fields, p + 1, false
				case '\r':
					if p+1 < len(d) && d[p+1] == '\n' {
						return fields, p + 2, false
					}
					return nil, skipLine(d, p), true
				default:
					return nil, skipLine(d, p), true
				}
				break
			}
			if !sepAfterQuote {
				return fields, p, false
			}
		}
		// unquoted field
		start := p
		sep := false
		for {
			if p >= len(d) {
				fields = append(fields, d[start:p])
				return fields, p, false
			}
			c := d[p]
			if c == ',' {
				fields = append(fields, d[start:p])
				p++
				sep = true
				break
			}
			if c == '\n' {
				fields = append(fields, d[start:p])
				return fields, p + 1, false
			}
			if c == '\r' && p+1 < len(d) && d[p+1] == '\n' {
				fields = append(fields, d[start:p])
				return fields, p + 2, false
			}
			if c == '"' {
				return nil, skipLine(d, p), true
			}
			p++
		}
		if !sep {
			return fields, p, false
		}
	}
}

// digitsValue returns the value of a non-empty run of ASCII digits,
// saturating far above the valid ranges.
func digitsValue(b []byte) (int64, bool) {
	if len(b) == 0 {
		return 0, false
	}
	var v int64
	for _, c := range b {
		if c < '0' || c > '9' {
			return 0, false
		}
		if v <= 1e17 {
			v = v*10 + int64(c-'0')
		}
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
	data = bytes.TrimPrefix(data, []byte{0xEF, 0xBB, 0xBF})

	w := bufio.NewWriter(os.Stdout)
	defer w.Flush()

	seen := map[int64]bool{}
	accepted, rejected := 0, 0
	pos := 0
	for n := 1; pos < len(data); n++ {
		fields, next, bad := parseRecord(data, pos)
		pos = next
		reason := ""
		var id, qty int64
		if bad {
			reason = "SYNTAX"
		} else {
			all := true
			for _, f := range fields {
				if !utf8.Valid(f) {
					all = false
					break
				}
			}
			var okID, okQty bool
			if !all {
				reason = "UTF8"
			} else if len(fields) != 3 {
				reason = "COUNT"
			} else {
				id, okID = digitsValue(fields[0])
				if !okID || id < 1 || id > 2147483647 {
					reason = "ID"
				} else {
					q := fields[2]
					neg := len(q) > 0 && q[0] == '-'
					digits := q
					if neg {
						digits = q[1:]
					}
					var mag int64
					mag, okQty = digitsValue(digits)
					if !okQty {
						reason = "QTY"
					} else if neg && mag > 2147483648 || !neg && mag > 2147483647 {
						reason = "QTY"
					} else {
						qty = mag
						if neg {
							qty = -mag
						}
					}
					if reason == "" && seen[id] {
						reason = "DUP"
					}
				}
			}
		}
		if reason != "" {
			rejected++
			fmt.Fprintf(w, "ERR %d %s\n", n, reason)
			continue
		}
		seen[id] = true
		accepted++
		label := escapeLabel(fields[1])
		fmt.Fprintf(w, "OK %d %d %d %s\n", n, id, qty, label)
	}
	fmt.Fprintf(w, "END %d %d\n", accepted, rejected)
}
