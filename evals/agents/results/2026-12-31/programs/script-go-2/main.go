package main

import (
	"bufio"
	"fmt"
	"io"
	"math"
	"os"
	"strconv"
	"strings"
)

// ---------------------------------------------------------------- errors

// rtError is raised (via panic) for the first runtime or syntax error.
type rtError struct{ line int }

func fail(line int) { panic(rtError{line}) }

// ---------------------------------------------------------------- lexer

type tokKind int

const (
	tLP tokKind = iota
	tRP
	tName
	tInt
	tStr
	tOp
)

type token struct {
	kind tokKind
	text string
}

func isDigit(c byte) bool  { return c >= '0' && c <= '9' }
func isLetter(c byte) bool { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') }

// lexLine splits one source line into tokens. A '-' directly followed by a
// digit is lexed as a negative integer literal; the parser turns it into a
// subtraction when it appears where an operator is expected.
func lexLine(s string, line int) []token {
	var out []token
	i := 0
	for i < len(s) {
		c := s[i]
		switch {
		case c == ' ' || c == '\t' || c == '\r':
			i++
		case c == '(':
			out = append(out, token{tLP, "("})
			i++
		case c == ')':
			out = append(out, token{tRP, ")"})
			i++
		case c == '"':
			j := strings.IndexByte(s[i+1:], '"')
			if j < 0 {
				fail(line)
			}
			out = append(out, token{tStr, s[i+1 : i+1+j]})
			i += j + 2
		case c == '=':
			if i+1 < len(s) && s[i+1] == '=' {
				out = append(out, token{tOp, "=="})
				i += 2
			} else {
				fail(line)
			}
		case c == '<' || c == '+' || c == '*' || c == '/':
			out = append(out, token{tOp, string(c)})
			i++
		case c == '-':
			if i+1 < len(s) && isDigit(s[i+1]) {
				j := i + 1
				for j < len(s) && isDigit(s[j]) {
					j++
				}
				out = append(out, token{tInt, s[i:j]})
				i = j
			} else {
				out = append(out, token{tOp, "-"})
				i++
			}
		case isDigit(c):
			j := i
			for j < len(s) && isDigit(s[j]) {
				j++
			}
			out = append(out, token{tInt, s[i:j]})
			i = j
		case isLetter(c):
			j := i
			for j < len(s) && (isLetter(s[j]) || isDigit(s[j]) || s[j] == '_') {
				j++
			}
			out = append(out, token{tName, s[i:j]})
			i = j
		default:
			fail(line)
		}
	}
	return out
}

// ---------------------------------------------------------------- AST

type Value struct {
	isStr bool
	i     int64
	s     string
}

type exprKind int

const (
	eLit exprKind = iota
	eVar
	eBin
	eCall
)

type Expr struct {
	kind exprKind
	val  Value
	name string
	op   string
	l, r *Expr
	args []*Expr
}

type stmtKind int

const (
	sLet stmtKind = iota
	sSet
	sPrint
	sIf
	sWhile
	sReturn
)

type Stmt struct {
	kind    stmtKind
	line    int
	name    string
	e       *Expr
	body    []*Stmt
	alt     []*Stmt
	hasElse bool
}

type Func struct {
	name    string
	params  []string
	body    []*Stmt
	endLine int
}

// ---------------------------------------------------------------- expression parser

type exprParser struct {
	toks []token
	pos  int
	line int
}

func (p *exprParser) next() token {
	if p.pos >= len(p.toks) {
		fail(p.line)
	}
	t := p.toks[p.pos]
	p.pos++
	return t
}

func (p *exprParser) peek() (token, bool) {
	if p.pos >= len(p.toks) {
		return token{}, false
	}
	return p.toks[p.pos], true
}

func literal(t token, line int) Value {
	switch t.kind {
	case tInt:
		v, err := strconv.ParseInt(t.text, 10, 64)
		if err != nil {
			fail(line)
		}
		return Value{i: v}
	case tStr:
		return Value{isStr: true, s: t.text}
	}
	fail(line)
	return Value{}
}

func (p *exprParser) operand() *Expr {
	t := p.next()
	switch t.kind {
	case tName:
		return &Expr{kind: eVar, name: t.text}
	case tInt, tStr:
		return &Expr{kind: eLit, val: literal(t, p.line)}
	case tLP:
		if nt, ok := p.peek(); ok && nt.kind == tName && nt.text == "call" {
			p.next()
			nm := p.next()
			if nm.kind != tName {
				fail(p.line)
			}
			e := &Expr{kind: eCall, name: nm.text}
			for {
				t2, ok := p.peek()
				if !ok {
					fail(p.line)
				}
				if t2.kind == tRP {
					p.next()
					break
				}
				e.args = append(e.args, p.operand())
			}
			return e
		}
		l := p.operand()
		opTok := p.next()
		var op string
		var r *Expr
		switch {
		case opTok.kind == tOp:
			op = opTok.text
			r = p.operand()
		case opTok.kind == tInt && opTok.text[0] == '-':
			// "a -1" : "-1" in operator position means a - 1. Using
			// "+" with the negative literal gives identical results
			// (values and errors) and also covers -9223372036854775808.
			op = "+"
			r = &Expr{kind: eLit, val: literal(opTok, p.line)}
		default:
			fail(p.line)
		}
		if c := p.next(); c.kind != tRP {
			fail(p.line)
		}
		return &Expr{kind: eBin, op: op, l: l, r: r}
	}
	fail(p.line)
	return nil
}

func parseExprTokens(toks []token, line int) *Expr {
	if len(toks) == 0 {
		fail(line)
	}
	p := &exprParser{toks: toks, line: line}
	e := p.operand()
	if p.pos != len(toks) {
		fail(line)
	}
	return e
}

// ---------------------------------------------------------------- statement parser

type srcLine struct {
	num  int
	toks []token
}

type program struct {
	lines []srcLine
	pos   int
	funcs map[string]*Func
}

// parseBlock parses statements up to a closing keyword (end / else) or EOF.
// It returns the statements, the closing keyword ("" at EOF) and its line.
func (p *program) parseBlock() ([]*Stmt, string, int) {
	var stmts []*Stmt
	for p.pos < len(p.lines) {
		ln := p.lines[p.pos]
		kw := ln.toks[0]
		if kw.kind != tName {
			fail(ln.num)
		}
		switch kw.text {
		case "end", "else":
			if len(ln.toks) != 1 {
				fail(ln.num)
			}
			p.pos++
			return stmts, kw.text, ln.num
		case "fn":
			p.pos++
			p.parseFunc(ln)
		case "let", "set":
			if len(ln.toks) < 3 || ln.toks[1].kind != tName {
				fail(ln.num)
			}
			k := sLet
			if kw.text == "set" {
				k = sSet
			}
			e := parseExprTokens(ln.toks[2:], ln.num)
			stmts = append(stmts, &Stmt{kind: k, line: ln.num, name: ln.toks[1].text, e: e})
			p.pos++
		case "print", "return":
			e := parseExprTokens(ln.toks[1:], ln.num)
			k := sPrint
			if kw.text == "return" {
				k = sReturn
			}
			stmts = append(stmts, &Stmt{kind: k, line: ln.num, e: e})
			p.pos++
		case "if", "while":
			cond := parseExprTokens(ln.toks[1:], ln.num)
			p.pos++
			body, term, _ := p.parseBlock()
			st := &Stmt{line: ln.num, e: cond, body: body}
			if kw.text == "if" {
				st.kind = sIf
				if term == "else" {
					alt, term2, _ := p.parseBlock()
					if term2 != "end" {
						fail(ln.num)
					}
					st.alt = alt
					st.hasElse = true
				} else if term != "end" {
					fail(ln.num)
				}
			} else {
				st.kind = sWhile
				if term != "end" {
					fail(ln.num)
				}
			}
			stmts = append(stmts, st)
		default:
			fail(ln.num)
		}
	}
	return stmts, "", 0
}

func (p *program) parseFunc(ln srcLine) {
	if len(ln.toks) < 2 || ln.toks[1].kind != tName {
		fail(ln.num)
	}
	f := &Func{name: ln.toks[1].text}
	seen := map[string]bool{}
	for _, t := range ln.toks[2:] {
		if t.kind != tName || seen[t.text] {
			fail(ln.num)
		}
		seen[t.text] = true
		f.params = append(f.params, t.text)
	}
	if _, dup := p.funcs[f.name]; dup {
		fail(ln.num)
	}
	body, term, endLine := p.parseBlock()
	if term != "end" {
		fail(ln.num)
	}
	f.body = body
	f.endLine = endLine
	p.funcs[f.name] = f
}

// ---------------------------------------------------------------- interpreter

type Scope struct {
	vars   map[string]*Value
	parent *Scope
}

func newScope(parent *Scope) *Scope {
	return &Scope{vars: map[string]*Value{}, parent: parent}
}

func (s *Scope) lookup(name string) *Value {
	for sc := s; sc != nil; sc = sc.parent {
		if v, ok := sc.vars[name]; ok {
			return v
		}
	}
	return nil
}

type Interp struct {
	funcs   map[string]*Func
	globals *Scope
	out     *bufio.Writer
	depth   int
}

func (in *Interp) execBlock(stmts []*Stmt, sc *Scope) (Value, bool) {
	for _, st := range stmts {
		if v, ret := in.exec(st, sc); ret {
			return v, true
		}
	}
	return Value{}, false
}

func (in *Interp) cond(e *Expr, sc *Scope, line int) bool {
	v := in.eval(e, sc, line)
	if v.isStr {
		fail(line)
	}
	return v.i != 0
}

func (in *Interp) exec(st *Stmt, sc *Scope) (Value, bool) {
	switch st.kind {
	case sLet:
		v := in.eval(st.e, sc, st.line)
		if _, ok := sc.vars[st.name]; ok {
			fail(st.line)
		}
		sc.vars[st.name] = &v
	case sSet:
		v := in.eval(st.e, sc, st.line)
		p := sc.lookup(st.name)
		if p == nil {
			fail(st.line)
		}
		*p = v
	case sPrint:
		v := in.eval(st.e, sc, st.line)
		if v.isStr {
			in.out.WriteString(v.s)
		} else {
			in.out.WriteString(strconv.FormatInt(v.i, 10))
		}
		in.out.WriteByte('\n')
	case sIf:
		if in.cond(st.e, sc, st.line) {
			return in.execBlock(st.body, newScope(sc))
		}
		if st.hasElse {
			return in.execBlock(st.alt, newScope(sc))
		}
	case sWhile:
		for in.cond(st.e, sc, st.line) {
			if v, ret := in.execBlock(st.body, newScope(sc)); ret {
				return v, true
			}
		}
	case sReturn:
		if in.depth == 0 {
			fail(st.line)
		}
		return in.eval(st.e, sc, st.line), true
	}
	return Value{}, false
}

func (in *Interp) call(name string, args []Value, line int) Value {
	f, ok := in.funcs[name]
	if !ok || len(args) != len(f.params) {
		fail(line)
	}
	sc := newScope(in.globals)
	for i, p := range f.params {
		v := args[i]
		sc.vars[p] = &v
	}
	in.depth++
	v, ret := in.execBlock(f.body, sc)
	in.depth--
	if !ret {
		fail(f.endLine)
	}
	return v
}

func (in *Interp) eval(e *Expr, sc *Scope, line int) Value {
	switch e.kind {
	case eLit:
		return e.val
	case eVar:
		p := sc.lookup(e.name)
		if p == nil {
			fail(line)
		}
		return *p
	case eCall:
		args := make([]Value, len(e.args))
		for i, a := range e.args {
			args[i] = in.eval(a, sc, line)
		}
		return in.call(e.name, args, line)
	case eBin:
		l := in.eval(e.l, sc, line)
		r := in.eval(e.r, sc, line)
		return binop(e.op, l, r, line)
	}
	fail(line)
	return Value{}
}

func boolVal(b bool) Value {
	if b {
		return Value{i: 1}
	}
	return Value{i: 0}
}

// checkedInt performs an int64 operation with overflow detection.
func binop(op string, l, r Value, line int) Value {
	switch op {
	case "+":
		if l.isStr && r.isStr {
			return Value{isStr: true, s: l.s + r.s}
		}
		if !l.isStr && !r.isStr {
			a, b := l.i, r.i
			c := a + b
			if (b > 0 && c < a) || (b < 0 && c > a) {
				fail(line)
			}
			return Value{i: c}
		}
		fail(line)
	case "-":
		a, b := intOperands(l, r, line)
		c := a - b
		if (b > 0 && c > a) || (b < 0 && c < a) {
			fail(line)
		}
		return Value{i: c}
	case "*":
		a, b := intOperands(l, r, line)
		if a == 0 || b == 0 {
			return Value{i: 0}
		}
		if (a == -1 && b == math.MinInt64) || (b == -1 && a == math.MinInt64) {
			fail(line)
		}
		c := a * b
		if c/b != a {
			fail(line)
		}
		return Value{i: c}
	case "/":
		a, b := intOperands(l, r, line)
		if b == 0 {
			fail(line)
		}
		if a == math.MinInt64 && b == -1 {
			fail(line)
		}
		return Value{i: a / b}
	case "<":
		a, b := intOperands(l, r, line)
		return boolVal(a < b)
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

func intOperands(l, r Value, line int) (int64, int64) {
	if l.isStr || r.isStr {
		fail(line)
	}
	return l.i, r.i
}

// ---------------------------------------------------------------- driver

func run(src string, out *bufio.Writer) (code int) {
	defer func() {
		if r := recover(); r != nil {
			rt, ok := r.(rtError)
			if !ok {
				panic(r)
			}
			out.Flush()
			fmt.Fprintf(os.Stderr, "ERROR %d\n", rt.line)
			code = 2
		}
	}()

	var lines []srcLine
	for i, text := range strings.Split(src, "\n") {
		toks := lexLine(text, i+1)
		if len(toks) > 0 {
			lines = append(lines, srcLine{num: i + 1, toks: toks})
		}
	}

	p := &program{lines: lines, funcs: map[string]*Func{}}
	top, term, termLine := p.parseBlock()
	if term != "" {
		fail(termLine)
	}

	in := &Interp{funcs: p.funcs, globals: newScope(nil), out: out}
	in.execBlock(top, in.globals)
	return 0
}

func main() {
	data, err := io.ReadAll(os.Stdin)
	if err != nil {
		fmt.Fprintln(os.Stderr, "ERROR 0")
		os.Exit(2)
	}
	out := bufio.NewWriter(os.Stdout)
	code := run(string(data), out)
	out.Flush()
	os.Exit(code)
}
