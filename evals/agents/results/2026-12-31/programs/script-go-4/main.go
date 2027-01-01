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

// ---------- runtime errors ----------

type rtErr struct{ line int }

func fail(line int) { panic(rtErr{line}) }

// ---------- values ----------

type Value struct {
	isStr bool
	i     int64
	s     string
}

// ---------- AST ----------

type Expr interface{}

type IntLit struct{ text string }
type StrLit struct{ s string }
type VarRef struct{ name string }
type CallExpr struct {
	name string
	args []Expr
}
type BinExpr struct {
	op   string
	l, r Expr
}

type Stmt struct {
	kind     string
	line     int
	name     string
	expr     Expr
	body     []*Stmt
	elseBody []*Stmt
	hasElse  bool
}

type Func struct {
	params  []string
	body    []*Stmt
	endLine int
}

// ---------- scopes ----------

type Scope struct {
	vars   map[string]*Value
	parent *Scope
}

func newScope(parent *Scope) *Scope {
	return &Scope{vars: map[string]*Value{}, parent: parent}
}

func (s *Scope) lookup(name string) *Value {
	for c := s; c != nil; c = c.parent {
		if v, ok := c.vars[name]; ok {
			return v
		}
	}
	return nil
}

var (
	funcs       = map[string]*Func{}
	globalScope *Scope
	out         *bufio.Writer
)

// ---------- lexing ----------

type Line struct {
	no   int
	toks []string
}

func tokenize(s string) []string {
	var toks []string
	i := 0
	for i < len(s) {
		c := s[i]
		switch {
		case c == ' ' || c == '\t' || c == '\r':
			i++
		case c == '(' || c == ')':
			toks = append(toks, string(c))
			i++
		case c == '"':
			j := i + 1
			for j < len(s) && s[j] != '"' {
				j++
			}
			if j >= len(s) {
				toks = append(toks, s[i:])
				i = len(s)
			} else {
				toks = append(toks, s[i:j+1])
				i = j + 1
			}
		default:
			j := i
			for j < len(s) && !strings.ContainsRune(" \t\r()\"", rune(s[j])) {
				j++
			}
			toks = append(toks, s[i:j])
			i = j
		}
	}
	return toks
}

func isIntTok(t string) bool {
	d := strings.TrimPrefix(t, "-")
	if d == "" {
		return false
	}
	for _, c := range d {
		if c < '0' || c > '9' {
			return false
		}
	}
	return true
}

// ---------- parsing ----------

func parseExpr(toks []string, pos *int) Expr {
	t := toks[*pos]
	if t == "(" {
		*pos++
		if toks[*pos] == "call" {
			*pos++
			name := toks[*pos]
			*pos++
			var args []Expr
			for toks[*pos] != ")" {
				args = append(args, parseExpr(toks, pos))
			}
			*pos++
			return &CallExpr{name: name, args: args}
		}
		l := parseExpr(toks, pos)
		op := toks[*pos]
		*pos++
		r := parseExpr(toks, pos)
		*pos++ // ")"
		return &BinExpr{op: op, l: l, r: r}
	}
	*pos++
	if strings.HasPrefix(t, "\"") {
		return &StrLit{s: strings.TrimSuffix(t[1:], "\"")}
	}
	if isIntTok(t) {
		return &IntLit{text: t}
	}
	return &VarRef{name: t}
}

type parser struct {
	lines []Line
	pos   int
}

// block parses statements until `end`, or `else` when allowed, or EOF.
func (p *parser) block(allowElse bool) ([]*Stmt, string, int) {
	var stmts []*Stmt
	for p.pos < len(p.lines) {
		ln := p.lines[p.pos]
		toks := ln.toks
		kw := toks[0]
		p.pos++
		switch kw {
		case "end":
			return stmts, "end", ln.no
		case "else":
			if allowElse {
				return stmts, "else", ln.no
			}
		case "let", "set":
			pos := 2
			stmts = append(stmts, &Stmt{kind: kw, line: ln.no, name: toks[1], expr: parseExpr(toks, &pos)})
		case "print", "return":
			pos := 1
			stmts = append(stmts, &Stmt{kind: kw, line: ln.no, expr: parseExpr(toks, &pos)})
		case "if", "while":
			pos := 1
			st := &Stmt{kind: kw, line: ln.no, expr: parseExpr(toks, &pos)}
			if kw == "if" {
				body, term, _ := p.block(true)
				st.body = body
				if term == "else" {
					st.hasElse = true
					st.elseBody, _, _ = p.block(false)
				}
			} else {
				st.body, _, _ = p.block(false)
			}
			stmts = append(stmts, st)
		case "fn":
			body, _, end := p.block(false)
			funcs[toks[1]] = &Func{params: toks[2:], body: body, endLine: end}
		}
	}
	return stmts, "", 0
}

// ---------- evaluation ----------

type ctl int

const (
	ctlNone ctl = iota
	ctlRet
)

func addInt(a, b int64, line int) int64 {
	r := a + b
	if (b > 0 && r < a) || (b < 0 && r > a) {
		fail(line)
	}
	return r
}

func subInt(a, b int64, line int) int64 {
	r := a - b
	if (b > 0 && r > a) || (b < 0 && r < a) {
		fail(line)
	}
	return r
}

func mulInt(a, b int64, line int) int64 {
	if a == 0 || b == 0 {
		return 0
	}
	if (a == -1 && b == math.MinInt64) || (b == -1 && a == math.MinInt64) {
		fail(line)
	}
	r := a * b
	if r/b != a {
		fail(line)
	}
	return r
}

func divInt(a, b int64, line int) int64 {
	if b == 0 || (a == math.MinInt64 && b == -1) {
		fail(line)
	}
	return a / b
}

func ints(l, r Value, line int) (int64, int64) {
	if l.isStr || r.isStr {
		fail(line)
	}
	return l.i, r.i
}

func boolInt(b bool) int64 {
	if b {
		return 1
	}
	return 0
}

func condInt(v Value, line int) int64 {
	if v.isStr {
		fail(line)
	}
	return v.i
}

func eval(e Expr, sc *Scope, line int) Value {
	switch x := e.(type) {
	case *IntLit:
		n, err := strconv.ParseInt(x.text, 10, 64)
		if err != nil {
			fail(line)
		}
		return Value{i: n}
	case *StrLit:
		return Value{isStr: true, s: x.s}
	case *VarRef:
		b := sc.lookup(x.name)
		if b == nil {
			fail(line)
		}
		return *b
	case *CallExpr:
		args := make([]Value, len(x.args))
		for i, a := range x.args {
			args[i] = eval(a, sc, line)
		}
		f := funcs[x.name]
		if f == nil || len(f.params) != len(args) {
			fail(line)
		}
		fs := newScope(globalScope)
		for i, p := range f.params {
			v := args[i]
			fs.vars[p] = &v
		}
		r, v := execBlock(f.body, fs)
		if r != ctlRet {
			fail(f.endLine)
		}
		return v
	case *BinExpr:
		l := eval(x.l, sc, line)
		r := eval(x.r, sc, line)
		switch x.op {
		case "+":
			if l.isStr && r.isStr {
				return Value{isStr: true, s: l.s + r.s}
			}
			a, b := ints(l, r, line)
			return Value{i: addInt(a, b, line)}
		case "-":
			a, b := ints(l, r, line)
			return Value{i: subInt(a, b, line)}
		case "*":
			a, b := ints(l, r, line)
			return Value{i: mulInt(a, b, line)}
		case "/":
			a, b := ints(l, r, line)
			return Value{i: divInt(a, b, line)}
		case "<":
			a, b := ints(l, r, line)
			return Value{i: boolInt(a < b)}
		case "==":
			if l.isStr != r.isStr {
				fail(line)
			}
			if l.isStr {
				return Value{i: boolInt(l.s == r.s)}
			}
			return Value{i: boolInt(l.i == r.i)}
		}
		fail(line)
	}
	fail(line)
	return Value{}
}

func execBlock(stmts []*Stmt, sc *Scope) (ctl, Value) {
	for _, st := range stmts {
		if c, v := exec(st, sc); c == ctlRet {
			return c, v
		}
	}
	return ctlNone, Value{}
}

func exec(st *Stmt, sc *Scope) (ctl, Value) {
	switch st.kind {
	case "let":
		v := eval(st.expr, sc, st.line)
		if _, ok := sc.vars[st.name]; ok {
			fail(st.line)
		}
		sc.vars[st.name] = &v
	case "set":
		v := eval(st.expr, sc, st.line)
		b := sc.lookup(st.name)
		if b == nil {
			fail(st.line)
		}
		*b = v
	case "print":
		v := eval(st.expr, sc, st.line)
		if v.isStr {
			out.WriteString(v.s)
		} else {
			out.WriteString(strconv.FormatInt(v.i, 10))
		}
		out.WriteByte('\n')
	case "if":
		c := condInt(eval(st.expr, sc, st.line), st.line)
		if c != 0 {
			return execBlock(st.body, newScope(sc))
		} else if st.hasElse {
			return execBlock(st.elseBody, newScope(sc))
		}
	case "while":
		for {
			c := condInt(eval(st.expr, sc, st.line), st.line)
			if c == 0 {
				break
			}
			if r, v := execBlock(st.body, newScope(sc)); r == ctlRet {
				return r, v
			}
		}
	case "return":
		return ctlRet, eval(st.expr, sc, st.line)
	}
	return ctlNone, Value{}
}

// ---------- driver ----------

func run(p *parser) (code int) {
	defer func() {
		if r := recover(); r != nil {
			e, ok := r.(rtErr)
			if !ok {
				panic(r)
			}
			fmt.Fprintf(os.Stderr, "ERROR %d\n", e.line)
			code = 2
		}
	}()
	stmts, _, _ := p.block(false)
	execBlock(stmts, globalScope)
	return 0
}

func main() {
	data, _ := io.ReadAll(os.Stdin)
	var lines []Line
	for i, raw := range strings.Split(string(data), "\n") {
		toks := tokenize(raw)
		if len(toks) == 0 {
			continue
		}
		lines = append(lines, Line{no: i + 1, toks: toks})
	}
	out = bufio.NewWriter(os.Stdout)
	globalScope = newScope(nil)
	code := run(&parser{lines: lines})
	out.Flush()
	os.Exit(code)
}
