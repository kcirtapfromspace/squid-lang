package main

import "bytes"

func lex(src []byte) [][]byte {
	lines := bytes.Split(src, []byte{'\n'})
	tokens := make([][]byte, 0, len(lines))
	for _, raw := range lines {
		line := raw
		if len(raw) > 0 && raw[len(raw)-1] == '\r' {
			line = raw[:len(raw)-1]
		}
		tokens = append(tokens, line)
	}
	return tokens
}
