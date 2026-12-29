package main

import "bytes"

const (
	escapeText = iota
	escapeCode
	escapeHref
)

func escapeByte(b byte, mode int) []byte {
	if b == '<' {
		return []byte("&lt;")
	}
	if b == '&' {
		return []byte("&amp;")
	}
	if mode != escapeHref && b == '>' {
		return []byte("&gt;")
	}
	if mode != escapeCode && b == '"' {
		return []byte("&quot;")
	}
	if mode == escapeText && b == '\'' {
		return []byte("&#39;")
	}
	return []byte{b}
}

func escaped(s []byte, mode int) []byte {
	var out bytes.Buffer
	out.Grow(len(s))
	for _, b := range s {
		out.Write(escapeByte(b, mode))
	}
	return out.Bytes()
}

func findFrom(s []byte, start int, needle []byte) int {
	if start > len(s) {
		return -1
	}
	i := bytes.Index(s[start:], needle)
	if i < 0 {
		return -1
	}
	return start + i
}

func linkEnd(s []byte, i int) int {
	rb := findFrom(s, i+1, []byte("]"))
	if rb < 0 {
		return -1
	}
	if rb+1 >= len(s) {
		return -1
	}
	if s[rb+1] != '(' {
		return -1
	}
	rp := findFrom(s, rb+2, []byte(")"))
	if rp < 0 {
		return -1
	}
	return rp + 1
}

func renderLink(out *bytes.Buffer, s []byte, i int, end int) {
	rb := findFrom(s, i+1, []byte("]"))
	text := escaped(s[i+1:rb], escapeText)
	href := escaped(s[rb+2:end-1], escapeHref)
	out.WriteString("<a href=\"")
	out.Write(href)
	out.WriteString("\">")
	out.Write(text)
	out.WriteString("</a>")
}

func renderInline(s []byte) []byte {
	var out bytes.Buffer
	out.Grow(len(s))
	for i := 0; i < len(s); {
		b := s[i]
		done := false
		if b == '`' {
			end := findFrom(s, i+1, []byte("`"))
			if end >= 0 {
				out.WriteString("<code>")
				out.Write(escaped(s[i+1:end], escapeCode))
				out.WriteString("</code>")
				i = end + 1
				done = true
			}
		}
		if !done && b == '*' {
			if i+1 < len(s) && s[i+1] == '*' {
				end := findFrom(s, i+2, []byte("**"))
				if end >= 0 {
					out.WriteString("<strong>")
					out.Write(escaped(s[i+2:end], escapeText))
					out.WriteString("</strong>")
					i = end + 2
					done = true
				}
			}
		}
		if !done && b == '[' {
			next := linkEnd(s, i)
			if next >= 0 {
				renderLink(&out, s, i, next)
				i = next
				done = true
			} else {
				rb := findFrom(s, i+1, []byte("]"))
				if rb >= 0 {
					out.Write(escaped(s[i:rb+1], escapeText))
					i = rb + 1
				} else {
					out.Write(escaped(s[i:], escapeText))
					i = len(s)
				}
				done = true
			}
		}
		if !done {
			out.Write(escapeByte(b, escapeText))
			i++
		}
	}
	return out.Bytes()
}

func renderHeader(level int, body []byte) []byte {
	var out bytes.Buffer
	tag := byte('0' + level)
	out.WriteString("<h")
	out.WriteByte(tag)
	out.WriteString(">")
	out.Write(escaped(body, escapeText))
	out.WriteString("</h")
	out.WriteByte(tag)
	out.WriteString(">")
	return out.Bytes()
}

func renderList(items [][]byte) []byte {
	var out bytes.Buffer
	out.WriteString("<ul>")
	for _, item := range items {
		out.WriteString("\n<li>")
		out.Write(renderInline(item))
		out.WriteString("</li>")
	}
	out.WriteString("\n</ul>")
	return out.Bytes()
}

func renderBlock(block block) []byte {
	var out bytes.Buffer
	switch block.kind {
	case blockHeader:
		return renderHeader(block.level, block.text)
	case blockParagraph:
		out.WriteString("<p>")
		out.Write(renderInline(block.text))
		out.WriteString("</p>")
	case blockCode:
		out.WriteString("<pre><code>")
		out.Write(escaped(block.text, escapeCode))
		out.WriteString("</code></pre>")
	case blockList:
		return renderList(block.items)
	}
	return out.Bytes()
}

func renderBlocks(blocks []block) []byte {
	var out bytes.Buffer
	for i, block := range blocks {
		if i != 0 {
			out.WriteByte('\n')
		}
		out.Write(renderBlock(block))
	}
	if len(blocks) != 0 {
		out.WriteByte('\n')
	}
	return out.Bytes()
}

func convert(src []byte) []byte {
	tokens := lex(src)
	blocks := parseTokens(tokens)
	return renderBlocks(blocks)
}
