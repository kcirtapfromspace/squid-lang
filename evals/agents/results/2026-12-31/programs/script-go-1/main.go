package main

import (
	"bufio"
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"
)

// ---------- tokens ----------

const (
	tName = iota
	tKw
	tInt
	tStr
	tOp
	tLP
	tRP
)

type token struct {
	kind int
	text string
}

// rtError carries the line of the offending instruction.
type rtError struct{ line int }

func fail(line int) { panic(rtError{line}) }

var keywords = map[string]bool{
	"let": true, "set": true, "print": true, "if": true, "else": true,
	"while": true, "end": true, "fn": true, "return": true, "call": true,
}

func isDigit(c byte) bool  { return c >= '0' && c <= '9' }
func isLetter(c byte) bool { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') }

func tokenize(s string, line int) []token {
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
			j := i + 1
			for j < len(s) && s[j] != '"' {
				j++
			}
			if j >= len(s) {
				fail(line)
			}
			out = append(out, token{tStr, s[i+1 : j]})
			i = j + 1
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
			for j < len(s) && isLetter(s[j]) {
				j++
			}
			w := s[i:j]
			if keywords[w] {
				out = append(out, token{tKw, w})
			} else {
				out = append(out, token{tName, w})
			}
			i = j
		default:
			fail(line)
		}
	}
	return out
}

// ---------- AST ----------

const (
	eInt = iota
	eStr
	eVar
	eCall
	eBin
)

type Expr struct {
	kind int
	line int
	text string // integer literal text
	s    string // string literal
	name string // variable or function name
	args []*Expr
	op   string
	l, r *Expr
}

const (
	sLet = iota
	sSet
	sPrint
	sIf
	sWhile
	sReturn
)

type Stmt struct {
	kind     int
	line     int
	name     string
	expr     *Expr
	body     []*Stmt
	elseBody []*Stmt
}

type fnDef struct {
	params  []string
	body    []*Stmt
	endLine int
}

// ---------- parser ----------

type pline struct {
	toks []token
	no   int
}

type parser struct {
	lines []pline
	li    int
	funcs map[string]*fnDef
}

type sub struct {
	toks []token
	pos  int
	line int
}

func (p *sub) peek() *token {
	if p.pos >= len(p.toks) {
		return nil
	}
	return &p.toks[p.pos]
}

func (p *sub) expr() *Expr {
	t := p.peek()
	if t == nil {
		fail(p.line)
	}
	switch t.kind {
	case tName:
		p.pos++
		return &Expr{kind: eVar, name: t.text, line: p.line}
	case tInt:
		p.pos++
		return &Expr{kind: eInt, text: t.text, line: p.line}
	case tStr:
		p.pos++
		return &Expr{kind: eStr, s: t.text, line: p.line}
	case tLP:
		p.pos++
		if n := p.peek(); n != nil && n.kind == tKw && n.text == "call" {
			p.pos++
			nm := p.peek()
			if nm == nil || nm.kind != tName {
				fail(p.line)
			}
			p.pos++
			var args []*Expr
			for {
				n := p.peek()
				if n == nil {
					fail(p.line)
				}
				if n.kind == tRP {
					break
				}
				args = append(args, p.expr())
			}
			p.pos++
			return &Expr{kind: eCall, name: nm.text, args: args, line: p.line}
		}
		left := p.expr()
		op := p.peek()
		if op == nil {
			fail(p.line)
		}
		var opText string
		if op.kind == tOp {
			opText = op.text
			p.pos++
		} else if op.kind == tInt && op.text[0] == '-' {
			// "a -1" : the minus is a binary operator here
			opText = "-"
			op.text = op.text[1:]
		} else {
			fail(p.line)
		}
		right := p.expr()
		cl := p.peek()
		if cl == nil || cl.kind != tRP {
			fail(p.line)
		}
		p.pos++
		return &Expr{kind: eBin, op: opText, l: left, r: right, line: p.line}
	}
	fail(p.line)
	return nil
}

func parseWhole(toks []token, line int) *Expr {
	sp := &sub{toks: toks, line: line}
	e := sp.expr()
	if sp.pos != len(toks) {
		fail(line)
	}
	return e
}

// block parses statements until a line starting with end or else (not consumed) or EOF.
func (p *parser) block() []*Stmt {
	var out []*Stmt
	for p.li < len(p.lines) {
		t0 := p.lines[p.li].toks[0]
		if t0.kind == tKw && (t0.text == "end" || t0.text == "else") {
			break
		}
		if s := p.stmt(); s != nil {
			out = append(out, s)
		}
	}
	return out
}

func (p *parser) expectEnd(line int) {
	if p.li >= len(p.lines) {
		fail(line)
	}
	t0 := p.lines[p.li].toks[0]
	if !(t0.kind == tKw && t0.text == "end") {
		fail(line)
	}
	p.li++
}

func (p *parser) stmt() *Stmt {
	ln := p.lines[p.li]
	p.li++
	toks := ln.toks
	no := ln.no
	first := toks[0]
	if first.kind != tKw {
		fail(no)
	}
	switch first.text {
	case "let", "set":
		if len(toks) < 3 || toks[1].kind != tName {
			fail(no)
		}
		k := sLet
		if first.text == "set" {
			k = sSet
		}
		return &Stmt{kind: k, line: no, name: toks[1].text, expr: parseWhole(toks[2:], no)}
	case "print":
		return &Stmt{kind: sPrint, line: no, expr: parseWhole(toks[1:], no)}
	case "return":
		return &Stmt{kind: sReturn, line: no, expr: parseWhole(toks[1:], no)}
	case "if":
		cond := parseWhole(toks[1:], no)
		s := &Stmt{kind: sIf, line: no, expr: cond}
		s.body = p.block()
		if p.li < len(p.lines) {
			t0 := p.lines[p.li].toks[0]
			if t0.kind == tKw && t0.text == "else" {
				p.li++
				s.elseBody = p.block()
			}
		}
		p.expectEnd(no)
		return s
	case "while":
		cond := parseWhole(toks[1:], no)
		s := &Stmt{kind: sWhile, line: no, expr: cond}
		s.body = p.block()
		p.expectEnd(no)
		return s
	case "fn":
		if len(toks) < 2 || toks[1].kind != tName {
			fail(no)
		}
		def := &fnDef{}
		for _, t := range toks[2:] {
			if t.kind != tName {
				fail(no)
			}
			def.params = append(def.params, t.text)
		}
		def.body = p.block()
		if p.li >= len(p.lines) {
			fail(no)
		}
		def.endLine = p.lines[p.li].no
		p.expectEnd(no)
		p.funcs[toks[1].text] = def
		return nil
	}
	fail(no)
	return nil
}

// ---------- runtime ----------

type Value struct {
	isStr bool
	n     int64
	s     string
}

type Env struct {
	vars   map[string]Value
	parent *Env
}

func newEnv(parent *Env) *Env {
	return &Env{vars: map[string]Value{}, parent: parent}
}

func lookupEnv(env *Env, name string) *Env {
	for e := env; e != nil; e = e.parent {
		if _, ok := e.vars[name]; ok {
			return e
		}
	}
	return nil
}

var (
	out       *bufio.Writer
	funcs     = map[string]*fnDef{}
	globalEnv *Env
	funcDepth int
)

const minInt64 = -1 << 63

func boolVal(b bool) Value {
	if b {
		return Value{n: 1}
	}
	return Value{n: 0}
}

func eval(e *Expr, env *Env) Value {
	switch e.kind {
	case eInt:
		n, err := strconv.ParseInt(e.text, 10, 64)
		if err != nil {
			fail(e.line)
		}
		return Value{n: n}
	case eStr:
		return Value{isStr: true, s: e.s}
	case eVar:
		en := lookupEnv(env, e.name)
		if en == nil {
			fail(e.line)
		}
		return en.vars[e.name]
	case eCall:
		args := make([]Value, len(e.args))
		for i, a := range e.args {
			args[i] = eval(a, env)
		}
		return callFn(e.name, args, e.line)
	case eBin:
		l := eval(e.l, env)
		r := eval(e.r, env)
		if e.op == "==" {
			if l.isStr != r.isStr {
				fail(e.line)
			}
			if l.isStr {
				return boolVal(l.s == r.s)
			}
			return boolVal(l.n == r.n)
		}
		if e.op == "+" && l.isStr && r.isStr {
			return Value{isStr: true, s: l.s + r.s}
		}
		if l.isStr || r.isStr {
			fail(e.line)
		}
		a, b := l.n, r.n
		switch e.op {
		case "+":
			c := a + b
			if (b > 0 && c < a) || (b < 0 && c > a) {
				fail(e.line)
			}
			return Value{n: c}
		case "-":
			c := a - b
			if (b > 0 && c > a) || (b < 0 && c < a) {
				fail(e.line)
			}
			return Value{n: c}
		case "*":
			if a == 0 || b == 0 {
				return Value{n: 0}
			}
			c := a * b
			if c/b != a || (a == -1 && b == minInt64) || (b == -1 && a == minInt64) {
				fail(e.line)
			}
			return Value{n: c}
		case "/":
			if b == 0 || (a == minInt64 && b == -1) {
				fail(e.line)
			}
			return Value{n: a / b}
		case "<":
			return boolVal(a < b)
		}
		fail(e.line)
	}
	fail(e.line)
	return Value{}
}

func callFn(name string, args []Value, line int) Value {
	f, ok := funcs[name]
	if !ok || len(args) != len(f.params) {
		fail(line)
	}
	env := newEnv(globalEnv)
	for i, p := range f.params {
		env.vars[p] = args[i]
	}
	funcDepth++
	returned, v := exec(f.body, env)
	funcDepth--
	if !returned {
		fail(f.endLine)
	}
	return v
}

func needInt(v Value, line int) int64 {
	if v.isStr {
		fail(line)
	}
	return v.n
}

// exec runs statements in env. It reports whether a return happened.
func exec(stmts []*Stmt, env *Env) (bool, Value) {
	for _, s := range stmts {
		switch s.kind {
		case sLet:
			v := eval(s.expr, env)
			if _, ok := env.vars[s.name]; ok {
				fail(s.line)
			}
			env.vars[s.name] = v
		case sSet:
			v := eval(s.expr, env)
			en := lookupEnv(env, s.name)
			if en == nil {
				fail(s.line)
			}
			en.vars[s.name] = v
		case sPrint:
			v := eval(s.expr, env)
			if v.isStr {
				out.WriteString(v.s)
			} else {
				out.WriteString(strconv.FormatInt(v.n, 10))
			}
			out.WriteByte('\n')
		case sIf:
			c := needInt(eval(s.expr, env), s.line)
			branch := s.elseBody
			if c != 0 {
				branch = s.body
			}
			if r, v := exec(branch, newEnv(env)); r {
				return true, v
			}
		case sWhile:
			for {
				c := needInt(eval(s.expr, env), s.line)
				if c == 0 {
					break
				}
				if r, v := exec(s.body, newEnv(env)); r {
					return true, v
				}
			}
		case sReturn:
			if funcDepth == 0 {
				fail(s.line)
			}
			return true, eval(s.expr, env)
		}
	}
	return false, Value{}
}

func run(src []byte) (errLine int) {
	defer func() {
		if r := recover(); r != nil {
			if re, ok := r.(rtError); ok {
				errLine = re.line
				return
			}
			panic(r)
		}
	}()
	var plines []pline
	for i, l := range strings.Split(string(src), "\n") {
		toks := tokenize(l, i+1)
		if len(toks) > 0 {
			plines = append(plines, pline{toks: toks, no: i + 1})
		}
	}
	p := &parser{lines: plines, funcs: funcs}
	stmts := p.block()
	if p.li < len(p.lines) {
		fail(p.lines[p.li].no)
	}
	globalEnv = newEnv(nil)
	exec(stmts, globalEnv)
	return 0
}

func main() {
	src, _ := io.ReadAll(os.Stdin)
	out = bufio.NewWriter(os.Stdout)
	line := run(src)
	out.Flush()
	if line != 0 {
		fmt.Fprintf(os.Stderr, "ERROR %d\n", line)
		os.Exit(2)
	}
}
