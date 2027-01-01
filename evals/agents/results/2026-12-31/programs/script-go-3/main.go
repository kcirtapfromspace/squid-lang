package main

import (
	"bufio"
	"io"
	"math"
	"os"
	"strconv"
	"strings"
)

// ---------- values ----------

type Value struct {
	isStr bool
	i     int64
	s     string
}

// ---------- tokens ----------

type tokKind int

const (
	tLParen tokKind = iota
	tRParen
	tStr
	tWord
)

type token struct {
	kind tokKind
	text string
}

const opChars = "+*/<="

func isSep(c byte) bool {
	return c == ' ' || c == '\t' || c == '\r' || c == '(' || c == ')' || c == '"' || strings.IndexByte(opChars, c) >= 0
}

func tokenize(line string) []token {
	var toks []token
	n := len(line)
	i := 0
	for i < n {
		c := line[i]
		switch {
		case c == ' ' || c == '\t' || c == '\r':
			i++
		case c == '(':
			toks = append(toks, token{tLParen, "("})
			i++
		case c == ')':
			toks = append(toks, token{tRParen, ")"})
			i++
		case c == '"':
			j := i + 1
			for j < n && line[j] != '"' {
				j++
			}
			toks = append(toks, token{tStr, line[i+1 : j]})
			i = j + 1
		case strings.IndexByte(opChars, c) >= 0:
			j := i
			for j < n && strings.IndexByte(opChars, line[j]) >= 0 {
				j++
			}
			toks = append(toks, token{tWord, line[i:j]})
			i = j
		default:
			j := i
			for j < n && !isSep(line[j]) {
				j++
			}
			toks = append(toks, token{tWord, line[i:j]})
			i = j
		}
	}
	return toks
}

// ---------- AST ----------

type Expr interface{}

type Lit struct {
	v   Value
	bad bool
}

type Var struct{ name string }

type Call struct {
	name string
	args []Expr
}

type Bin struct {
	op   string
	l, r Expr
}

type Stmt struct {
	kind    string
	line    int
	name    string
	expr    Expr
	then    []Stmt
	els     []Stmt
	hasElse bool
}

type FuncDef struct {
	params  []string
	body    []Stmt
	endLine int
}

// ---------- parser ----------

type srcLine struct {
	no   int
	toks []token
}

var (
	lines []srcLine
	pos   int
	funcs = map[string]*FuncDef{}
)

func isInt(s string) bool {
	if strings.HasPrefix(s, "-") {
		s = s[1:]
	}
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

func parseExpr(toks []token, i *int) Expr {
	t := toks[*i]
	if t.kind == tLParen {
		*i++
		if toks[*i].kind == tWord && toks[*i].text == "call" {
			*i++
			name := toks[*i].text
			*i++
			var args []Expr
			for toks[*i].kind != tRParen {
				args = append(args, parseExpr(toks, i))
			}
			*i++
			return Call{name, args}
		}
		l := parseExpr(toks, i)
		op := toks[*i].text
		*i++
		r := parseExpr(toks, i)
		*i++ // ')'
		return Bin{op, l, r}
	}
	*i++
	if t.kind == tStr {
		return Lit{v: Value{isStr: true, s: t.text}}
	}
	if isInt(t.text) {
		v, err := strconv.ParseInt(t.text, 10, 64)
		return Lit{v: Value{i: v}, bad: err != nil}
	}
	return Var{t.text}
}

func parseExprToks(toks []token) Expr {
	i := 0
	return parseExpr(toks, &i)
}

// parseBlock reads statements until `end` (or `else` when stopElse is set).
// It returns the statements, the terminating keyword and its line number.
func parseBlock(stopElse bool) ([]Stmt, string, int) {
	var stmts []Stmt
	for pos < len(lines) {
		ln := lines[pos]
		toks := ln.toks
		k := toks[0]
		if k.kind == tWord && (k.text == "end" || (stopElse && k.text == "else")) {
			pos++
			return stmts, k.text, ln.no
		}
		pos++
		if k.kind != tWord {
			continue
		}
		switch k.text {
		case "let", "set":
			stmts = append(stmts, Stmt{kind: k.text, line: ln.no, name: toks[1].text, expr: parseExprToks(toks[2:])})
		case "print", "return":
			stmts = append(stmts, Stmt{kind: k.text, line: ln.no, expr: parseExprToks(toks[1:])})
		case "if":
			s := Stmt{kind: "if", line: ln.no, expr: parseExprToks(toks[1:])}
			var term string
			s.then, term, _ = parseBlock(true)
			if term == "else" {
				s.hasElse = true
				s.els, _, _ = parseBlock(false)
			}
			stmts = append(stmts, s)
		case "while":
			s := Stmt{kind: "while", line: ln.no, expr: parseExprToks(toks[1:])}
			s.then, _, _ = parseBlock(false)
			stmts = append(stmts, s)
		case "fn":
			f := &FuncDef{}
			for _, t := range toks[2:] {
				f.params = append(f.params, t.text)
			}
			f.body, _, f.endLine = parseBlock(false)
			funcs[toks[1].text] = f
		}
	}
	return stmts, "", 0
}

// ---------- runtime ----------

type Env struct {
	vars   map[string]Value
	parent *Env
}

func newEnv(parent *Env) *Env {
	return &Env{vars: map[string]Value{}, parent: parent}
}

type rtErr struct{ line int }

var (
	out       *bufio.Writer
	globalEnv *Env
	funcDepth int
)

func fail(line int) {
	panic(rtErr{line})
}

func lookup(env *Env, name string) (Value, bool) {
	for e := env; e != nil; e = e.parent {
		if v, ok := e.vars[name]; ok {
			return v, true
		}
	}
	return Value{}, false
}

func findEnv(env *Env, name string) *Env {
	for e := env; e != nil; e = e.parent {
		if _, ok := e.vars[name]; ok {
			return e
		}
	}
	return nil
}

func boolVal(b bool) Value {
	if b {
		return Value{i: 1}
	}
	return Value{i: 0}
}

func arith(op string, a, b int64, line int) Value {
	switch op {
	case "+":
		s := a + b
		if (b > 0 && s < a) || (b < 0 && s > a) {
			fail(line)
		}
		return Value{i: s}
	case "-":
		s := a - b
		if (b > 0 && s > a) || (b < 0 && s < a) {
			fail(line)
		}
		return Value{i: s}
	case "*":
		if a == 0 || b == 0 {
			return Value{i: 0}
		}
		if (a == -1 && b == math.MinInt64) || (b == -1 && a == math.MinInt64) {
			fail(line)
		}
		p := a * b
		if p/b != a {
			fail(line)
		}
		return Value{i: p}
	case "/":
		if b == 0 || (a == math.MinInt64 && b == -1) {
			fail(line)
		}
		return Value{i: a / b}
	}
	fail(line)
	return Value{}
}

func evalBin(op string, l, r Value, line int) Value {
	switch op {
	case "+":
		if l.isStr && r.isStr {
			return Value{isStr: true, s: l.s + r.s}
		}
		if !l.isStr && !r.isStr {
			return arith(op, l.i, r.i, line)
		}
		fail(line)
	case "-", "*", "/":
		if l.isStr || r.isStr {
			fail(line)
		}
		return arith(op, l.i, r.i, line)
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

func eval(e Expr, env *Env, line int) Value {
	switch x := e.(type) {
	case Lit:
		if x.bad {
			fail(line)
		}
		return x.v
	case Var:
		v, ok := lookup(env, x.name)
		if !ok {
			fail(line)
		}
		return v
	case Call:
		args := make([]Value, len(x.args))
		for i, a := range x.args {
			args[i] = eval(a, env, line)
		}
		f, ok := funcs[x.name]
		if !ok || len(f.params) != len(args) {
			fail(line)
		}
		fenv := newEnv(globalEnv)
		for i, p := range f.params {
			fenv.vars[p] = args[i]
		}
		funcDepth++
		returned, v := execStmts(f.body, fenv)
		funcDepth--
		if !returned {
			fail(f.endLine)
		}
		return v
	case Bin:
		l := eval(x.l, env, line)
		r := eval(x.r, env, line)
		return evalBin(x.op, l, r, line)
	}
	fail(line)
	return Value{}
}

func condInt(v Value, line int) int64 {
	if v.isStr {
		fail(line)
	}
	return v.i
}

func execStmts(stmts []Stmt, env *Env) (bool, Value) {
	for _, s := range stmts {
		switch s.kind {
		case "let":
			v := eval(s.expr, env, s.line)
			if _, exists := env.vars[s.name]; exists {
				fail(s.line)
			}
			env.vars[s.name] = v
		case "set":
			v := eval(s.expr, env, s.line)
			e := findEnv(env, s.name)
			if e == nil {
				fail(s.line)
			}
			e.vars[s.name] = v
		case "print":
			v := eval(s.expr, env, s.line)
			if v.isStr {
				out.WriteString(v.s)
			} else {
				out.WriteString(strconv.FormatInt(v.i, 10))
			}
			out.WriteByte('\n')
		case "if":
			c := condInt(eval(s.expr, env, s.line), s.line)
			var branch []Stmt
			if c != 0 {
				branch = s.then
			} else if s.hasElse {
				branch = s.els
			} else {
				continue
			}
			if ret, v := execStmts(branch, newEnv(env)); ret {
				return true, v
			}
		case "while":
			for {
				c := condInt(eval(s.expr, env, s.line), s.line)
				if c == 0 {
					break
				}
				if ret, v := execStmts(s.then, newEnv(env)); ret {
					return true, v
				}
			}
		case "return":
			if funcDepth == 0 {
				fail(s.line)
			}
			return true, eval(s.expr, env, s.line)
		}
	}
	return false, Value{}
}

func run(prog []Stmt) (code int) {
	defer func() {
		if r := recover(); r != nil {
			e, ok := r.(rtErr)
			if !ok {
				panic(r)
			}
			out.Flush()
			os.Stderr.WriteString("ERROR " + strconv.Itoa(e.line) + "\n")
			code = 2
		}
	}()
	execStmts(prog, globalEnv)
	return 0
}

func main() {
	data, _ := io.ReadAll(os.Stdin)
	for idx, raw := range strings.Split(string(data), "\n") {
		toks := tokenize(raw)
		if len(toks) == 0 {
			continue
		}
		lines = append(lines, srcLine{no: idx + 1, toks: toks})
	}

	prog, _, _ := parseBlock(false)

	out = bufio.NewWriter(os.Stdout)
	globalEnv = newEnv(nil)
	code := run(prog)
	out.Flush()
	os.Exit(code)
}
