package main

import "bytes"

type blockKind int

const (
	blockHeader blockKind = iota
	blockParagraph
	blockCode
	blockList
)

type block struct {
	kind  blockKind
	level int
	text  []byte
	items [][]byte
}

func tokenAt(tokens [][]byte, i int) []byte {
	if i >= 0 && i < len(tokens) {
		return tokens[i]
	}
	return nil
}

func headerLevel(line []byte) int {
	n := 0
	for n < len(line) {
		if line[n] == '#' {
			n++
		} else {
			if n > 0 && n <= 6 && line[n] == ' ' {
				return n
			}
			return 0
		}
	}
	return 0
}

func headerBody(line []byte, level int) []byte {
	end := len(line)
	for end > level+1 {
		b := line[end-1]
		if b == ' ' || b == '\t' {
			end--
		} else {
			return line[level+1 : end]
		}
	}
	return line[level+1 : end]
}

func pushPara(blocks []block, inPara bool, text []byte) ([]block, bool) {
	if inPara {
		blocks = append(blocks, block{kind: blockParagraph, text: text})
	}
	return blocks, false
}

func pushList(blocks []block, items [][]byte, inList bool) ([]block, bool) {
	if inList {
		blocks = append(blocks, block{kind: blockList, items: items})
	}
	return blocks, false
}

func parseFence(tokens [][]byte, blocks []block, i int) ([]block, int) {
	code := make([]byte, 0)
	j := i + 1
	for j < len(tokens) {
		line := tokenAt(tokens, j)
		if bytes.Equal(line, []byte("```")) {
			blocks = append(blocks, block{kind: blockCode, text: code})
			return blocks, j
		}
		code = append(code, line...)
		code = append(code, '\n')
		j++
	}
	blocks = append(blocks, block{kind: blockCode, text: code})
	return blocks, len(tokens)
}

func joinParagraphLine(para []byte, line []byte) []byte {
	out := make([]byte, 0, len(para)+1+len(line))
	out = append(out, para...)
	out = append(out, ' ')
	out = append(out, line...)
	return out
}

func parseTokens(tokens [][]byte) []block {
	blocks := make([]block, 0)
	var para []byte
	inPara := false
	items := make([][]byte, 0)
	inList := false

	for i := 0; i < len(tokens); i++ {
		line := tokenAt(tokens, i)
		if len(line) == 0 {
			blocks, inPara = pushPara(blocks, inPara, para)
			para = nil
			blocks, inList = pushList(blocks, items, inList)
			items = make([][]byte, 0)
			continue
		}

		if bytes.Equal(line, []byte("```")) {
			blocks, inPara = pushPara(blocks, inPara, para)
			para = nil
			blocks, inList = pushList(blocks, items, inList)
			items = make([][]byte, 0)
			blocks, i = parseFence(tokens, blocks, i)
			continue
		}

		level := headerLevel(line)
		if level != 0 {
			blocks, inPara = pushPara(blocks, inPara, para)
			para = nil
			blocks, inList = pushList(blocks, items, inList)
			items = make([][]byte, 0)
			blocks = append(blocks, block{kind: blockHeader, level: level, text: headerBody(line, level)})
			continue
		}

		if bytes.HasPrefix(line, []byte("- ")) {
			blocks, inPara = pushPara(blocks, inPara, para)
			para = nil
			if !inList {
				inList = true
			}
			items = append(items, line[2:])
			continue
		}

		blocks, inList = pushList(blocks, items, inList)
		items = make([][]byte, 0)
		if inPara {
			para = joinParagraphLine(para, line)
		} else {
			para = line
			inPara = true
		}
	}

	blocks, _ = pushPara(blocks, inPara, para)
	if inList {
		blocks = append(blocks, block{kind: blockList, items: items})
	}
	return blocks
}
