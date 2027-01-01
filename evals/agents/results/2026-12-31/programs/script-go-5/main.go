package main

import (
	"bufio"
	"fmt"
	"io"
	"math/big"
	"os"
	"strconv"
	"strings"
)

// ---------- AST ----------

const (
	kLet = iota
	kSet
	kPrint
	kIf
	kWhile
	kReturn
)

type Expr interface{}

type VarE struct{ name string }
type IntE struct {
	v  int64
	ok bool
}
type StrE struct{ s string }
type CallE struct {
	name string
	args []Expr
}
type BinE struct {
	op   string
	l, r Expr
}

type Stmt struct {
	kind     int
	line     int
	name     string
	expr     Expr
	body     []Stmt
	elseBody []Stmt
	hasElse  bool
}

type Func struct {
	params  []string
	body    []Stmt
	endLine int
}

// ---------- runtime ----------

type Value struct {
	isStr bool
	i     int64
	s     string
}

type Scope struct {
	vars   map[string]Value
	parent *Scope
}

type rtError struct{ line int }

var (
	funcs   = map[string]*Func{}
	globals *Scope
	out     *bufio.Writer
)

func fail(line int) { panic(rtError{line}) }

func newScope(parent *Scope) *Scope {
	return &Scope{vars: make(map[string]Value), parent: parent}
}

var keywords = map[string]bool{
	"let": true, "set": true, "print": true, "if": true, "else": true,
	"while": true, "end": true, "fn": true, "return": true, "call": true,
}

// ---------- tokenizer ----------

func isDigit(c byte) bool  { return c >= '0' && c <= '9' }
func isLetter(c byte) bool { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' }

func tokenize(s string) []string {
	var toks []string
	n := len(s)
	i := 0
	for i < n {
		c := s[i]
		switch {
		case c == ' ' || c == '\t' || c == '\r':
			i++
		case c == '"':
			j := i + 1
			for j < n && s[j] != '"' {
				j++
			}
			if j < n {
				j++
			}
			toks = append(toks, s[i:j])
			i = j
		case c == '-' && i+1 < n && isDigit(s[i+1]):
			j := i + 1
			for j < n && isDigit(s[j]) {
				j++
			}
			toks = append(toks, s[i:j])
			i = j
		case isDigit(c):
			j := i
			for j < n && isDigit(s[j]) {
				j++
			}
			toks = append(toks, s[i:j])
			i = j
		case isLetter(c):
			j := i
			for j < n && (isLetter(s[j]) || isDigit(s[j])) {
				j++
			}
			toks = append(toks, s[i:j])
			i = j
		case c == '=' && i+1 < n && s[i+1] == '=':
			toks = append(toks, "==")
			i += 2
		default:
			toks = append(toks, string(c))
			i++
		}
	}
	return toks
}

// ---------- parser ----------

func parseExprAll(toks []string, line int) (e Expr) {
	defer func() {
		if r := recover(); r != nil {
			panic(rtError{line})
		}
	}()
	p := 0
	e = parseExpr(toks, &p)
	if p != len(toks) {
		panic(rtError{line})
	}
	return e
}

func parseExpr(toks []string, p *int) Expr {
	t := toks[*p]
	*p++
	switch {
	case t == "(":
		if toks[*p] == "call" {
			*p++
			name := toks[*p]
			*p++
			args := []Expr{}
			for toks[*p] != ")" {
				args = append(args, parseExpr(toks, p))
			}
			*p++
			return CallE{name: name, args: args}
		}
		l := parseExpr(toks, p)
		op := toks[*p]
		*p++
		r := parseExpr(toks, p)
		if toks[*p] != ")" {
			panic("expected )")
		}
		*p++
		return BinE{op: op, l: l, r: r}
	case t[0] == '"':
		s := t[1:]
		if len(s) > 0 && s[len(s)-1] == '"' {
			s = s[:len(s)-1]
		}
		return StrE{s: s}
	case isDigit(t[0]) || (t[0] == '-' && len(t) > 1):
		v, err := strconv.ParseInt(t, 10, 64)
		return IntE{v: v, ok: err == nil}
	case isLetter(t[0]):
		if keywords[t] {
			panic("keyword used as name")
		}
		return VarE{name: t}
	}
	panic("bad expression token " + t)
}

type parser struct {
	lines [][]string
	pos   int
}

// parseBlock parses statements until "end" or "else" (or EOF).
// It returns the terminator keyword and its line number (0 at EOF).
func (p *parser) parseBlock() ([]Stmt, string, int) {
	var stmts []Stmt
	for p.pos < len(p.lines) {
		toks := p.lines[p.pos]
		ln := p.pos + 1
		p.pos++
		if len(toks) == 0 {
			continue
		}
		switch toks[0] {
		case "end":
			return stmts, "end", ln
		case "else":
			return stmts, "else", ln
		case "let":
			stmts = append(stmts, Stmt{kind: kLet, line: ln, name: toks[1], expr: parseExprAll(toks[2:], ln)})
		case "set":
			stmts = append(stmts, Stmt{kind: kSet, line: ln, name: toks[1], expr: parseExprAll(toks[2:], ln)})
		case "print":
			stmts = append(stmts, Stmt{kind: kPrint, line: ln, expr: parseExprAll(toks[1:], ln)})
		case "return":
			stmts = append(stmts, Stmt{kind: kReturn, line: ln, expr: parseExprAll(toks[1:], ln)})
		case "if":
			cond := parseExprAll(toks[1:], ln)
			then, term, _ := p.parseBlock()
			st := Stmt{kind: kIf, line: ln, expr: cond, body: then}
			if term == "else" {
				st.hasElse = true
				els, _, _ := p.parseBlock()
				st.elseBody = els
			}
			stmts = append(stmts, st)
		case "while":
			cond := parseExprAll(toks[1:], ln)
			body, _, _ := p.parseBlock()
			stmts = append(stmts, Stmt{kind: kWhile, line: ln, expr: cond, body: body})
		case "fn":
			params := append([]string{}, toks[2:]...)
			body, _, endLn := p.parseBlock()
			funcs[toks[1]] = &Func{params: params, body: body, endLine: endLn}
		default:
			fail(ln)
		}
	}
	return stmts, "", 0
}

// ---------- evaluation ----------

func lookup(sc *Scope, name string) (*Scope, bool) {
	for s := sc; s != nil; s = s.parent {
		if _, ok := s.vars[name]; ok {
			return s, true
		}
	}
	return nil, false
}

func boolVal(b bool) Value {
	if b {
		return Value{i: 1}
	}
	return Value{i: 0}
}

func binop(op string, l, r Value, line int) Value {
	switch op {
	case "+":
		if l.isStr && r.isStr {
			return Value{isStr: true, s: l.s + r.s}
		}
		if !l.isStr && !r.isStr {
			sum := l.i + r.i
			if (r.i > 0 && sum < l.i) || (r.i < 0 && sum > l.i) {
				fail(line)
			}
			return Value{i: sum}
		}
		fail(line)
	case "-":
		if l.isStr || r.isStr {
			fail(line)
		}
		d := l.i - r.i
		if (r.i > 0 && d > l.i) || (r.i < 0 && d < l.i) {
			fail(line)
		}
		return Value{i: d}
	case "*":
		if l.isStr || r.isStr {
			fail(line)
		}
		prod := new(big.Int).Mul(big.NewInt(l.i), big.NewInt(r.i))
		if !prod.IsInt64() {
			fail(line)
		}
		return Value{i: prod.Int64()}
	case "/":
		if l.isStr || r.isStr {
			fail(line)
		}
		if r.i == 0 {
			fail(line)
		}
		if l.i == -1<<63 && r.i == -1 {
			fail(line)
		}
		return Value{i: l.i / r.i}
	case "<":
		if l.isStr || r.isStr {
			fail(line)
		}
		return boolVal(l.i < r.i)
	case "==":
		if l.isStr != r.isStr {
			fail(line)
		}
		if l.isStr {
			return boolVal(l.s == r.s)
		}
		return boolVal(l.i == r.i)
	}
	fail(line)
	return Value{}
}

func eval(e Expr, line int, sc *Scope) Value {
	switch x := e.(type) {
	case IntE:
		if !x.ok {
			fail(line)
		}
		return Value{i: x.v}
	case StrE:
		return Value{isStr: true, s: x.s}
	case VarE:
		s, ok := lookup(sc, x.name)
		if !ok {
			fail(line)
		}
		return s.vars[x.name]
	case CallE:
		args := make([]Value, len(x.args))
		for i, a := range x.args {
			args[i] = eval(a, line, sc)
		}
		return callFunc(x.name, args, line)
	case BinE:
		l := eval(x.l, line, sc)
		r := eval(x.r, line, sc)
		return binop(x.op, l, r, line)
	}
	fail(line)
	return Value{}
}

func callFunc(name string, args []Value, line int) Value {
	f, ok := funcs[name]
	if !ok || len(args) != len(f.params) {
		fail(line)
	}
	sc := newScope(globals)
	for i, p := range f.params {
		sc.vars[p] = args[i]
	}
	v, ret := execBlock(f.body, sc, true)
	if !ret {
		fail(f.endLine)
	}
	return v
}

// execBlock runs statements in scope sc. It reports whether a return happened.
func execBlock(stmts []Stmt, sc *Scope, inFn bool) (Value, bool) {
	for i := range stmts {
		st := &stmts[i]
		switch st.kind {
		case kLet:
			v := eval(st.expr, st.line, sc)
			if _, ok := sc.vars[st.name]; ok {
				fail(st.line)
			}
			sc.vars[st.name] = v
		case kSet:
			v := eval(st.expr, st.line, sc)
			s, ok := lookup(sc, st.name)
			if !ok {
				fail(st.line)
			}
			s.vars[st.name] = v
		case kPrint:
			v := eval(st.expr, st.line, sc)
			if v.isStr {
				out.WriteString(v.s)
			} else {
				out.WriteString(strconv.FormatInt(v.i, 10))
			}
			out.WriteByte('\n')
		case kIf:
			c := eval(st.expr, st.line, sc)
			if c.isStr {
				fail(st.line)
			}
			var body []Stmt
			if c.i != 0 {
				body = st.body
			} else if st.hasElse {
				body = st.elseBody
			} else {
				continue
			}
			if v, ret := execBlock(body, newScope(sc), inFn); ret {
				return v, true
			}
		case kWhile:
			for {
				c := eval(st.expr, st.line, sc)
				if c.isStr {
					fail(st.line)
				}
				if c.i == 0 {
					break
				}
				if v, ret := execBlock(st.body, newScope(sc), inFn); ret {
					return v, true
				}
			}
		case kReturn:
			if !inFn {
				fail(st.line)
			}
			return eval(st.expr, st.line, sc), true
		}
	}
	return Value{}, false
}

// ---------- main ----------

func main() {
	data, _ := io.ReadAll(os.Stdin)
	lines := strings.Split(string(data), "\n")
	if len(lines) > 0 && lines[len(lines)-1] == "" {
		lines = lines[:len(lines)-1]
	}
	tokenized := make([][]string, len(lines))
	for i, l := range lines {
		tokenized[i] = tokenize(l)
	}

	out = bufio.NewWriter(os.Stdout)
	globals = newScope(nil)
	code := 0

	func() {
		defer func() {
			if r := recover(); r != nil {
				if e, ok := r.(rtError); ok {
					out.Flush()
					fmt.Fprintf(os.Stderr, "ERROR %d\n", e.line)
					code = 2
					return
				}
				panic(r)
			}
		}()
		p := &parser{lines: tokenized}
		stmts, term, tl := p.parseBlock()
		if term != "" {
			fail(tl)
		}
		execBlock(stmts, globals, false)
	}()

	out.Flush()
	os.Exit(code)
}
