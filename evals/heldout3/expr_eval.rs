struct Rng {
    state: u64,
}

impl Rng {
    fn next_u64(&mut self) -> u64 {
        self.state = self.state.wrapping_add(0x9e3779b97f4a7c15);
        let mut z = self.state;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58476d1ce4e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d049bb133111eb);
        z ^ (z >> 31)
    }

    fn next_range(&mut self, bound: i64) -> i64 {
        (self.next_u64() % (bound as u64)) as i64
    }
}

fn push_ascii(buf: &mut Vec<u8>, s: &str) {
    buf.extend_from_slice(s.as_bytes());
}

fn push_int(buf: &mut Vec<u8>, n: i64) {
    if n == 0 {
        buf.push(b'0');
        return;
    }
    let mut tmp = [0u8; 20];
    let mut len = 0usize;
    let mut v = n;
    if v < 0 {
        buf.push(b'-');
        v = -v;
    }
    while v > 0 {
        tmp[len] = (48 + (v % 10)) as u8;
        len += 1;
        v /= 10;
    }
    while len > 0 {
        len -= 1;
        buf.push(tmp[len]);
    }
}

fn gen_expr(buf: &mut Vec<u8>, rng: &mut Rng, depth: i64) {
    if depth <= 0 {
        let kind = rng.next_range(3);
        if kind == 0 {
            push_int(buf, rng.next_range(997) + 1);
        } else if kind == 1 {
            buf.push(b'x');
            buf.push((48 + rng.next_range(8)) as u8);
        } else {
            push_ascii(buf, "abs(");
            buf.push(b'-');
            buf.push(b'x');
            buf.push((48 + rng.next_range(8)) as u8);
            buf.push(b')');
        }
        return;
    }

    let form = rng.next_range(10);
    if form == 0 {
        push_ascii(buf, "min(");
        gen_expr(buf, rng, depth - 1);
        push_ascii(buf, ", ");
        gen_expr(buf, rng, depth - 1);
        buf.push(b')');
    } else if form == 1 {
        push_ascii(buf, "max(");
        gen_expr(buf, rng, depth - 1);
        push_ascii(buf, ", ");
        gen_expr(buf, rng, depth - 1);
        buf.push(b')');
    } else if form == 2 {
        push_ascii(buf, "abs(");
        gen_expr(buf, rng, depth - 1);
        buf.push(b')');
    } else if form == 3 {
        buf.push(b'-');
        buf.push(b'(');
        gen_expr(buf, rng, depth - 1);
        buf.push(b')');
    } else {
        let paren = rng.next_range(2) == 0;
        if paren {
            buf.push(b'(');
        }
        gen_expr(buf, rng, depth - 1);
        let op = rng.next_range(5);
        if op == 0 {
            push_ascii(buf, " + ");
        } else if op == 1 {
            push_ascii(buf, " - ");
        } else if op == 2 {
            push_ascii(buf, " * ");
        } else if op == 3 {
            push_ascii(buf, " / ");
        } else {
            push_ascii(buf, " % ");
        }
        gen_expr(buf, rng, depth - 1);
        if paren {
            buf.push(b')');
        }
    }
}

fn generate_program(count: i64) -> String {
    let mut rng = Rng {
        state: 0x517cc1b727220a95 ^ (count as u64),
    };
    let mut buf = Vec::with_capacity((count * 72) as usize);
    for i in 0..count {
        if i > 0 {
            buf.push(b'\n');
        }
        let depth = 2 + rng.next_range(2);
        gen_expr(&mut buf, &mut rng, depth);
    }
    String::from_utf8(buf).unwrap_or_default()
}

#[derive(Clone, Copy)]
enum Token<'a> {
    Num(i64),
    Ident(&'a str),
    Plus,
    Minus,
    Star,
    Slash,
    Percent,
    LParen,
    RParen,
    Comma,
    Eof,
}

fn tokenize<'a>(line: &'a str) -> Vec<Token<'a>> {
    let mut tokens = Vec::with_capacity(32);
    let bytes = line.as_bytes();
    let n = bytes.len();
    let mut i = 0usize;
    while i < n {
        let b = bytes[i];
        if b == b' ' || b == b'\t' || b == b'\r' {
            i += 1;
        } else if b.is_ascii_digit() {
            let mut val: i64 = 0;
            while i < n {
                let c = bytes[i];
                if c.is_ascii_digit() {
                    val = val * 10 + (c - b'0') as i64;
                    i += 1;
                } else {
                    break;
                }
            }
            tokens.push(Token::Num(val));
        } else if b.is_ascii_alphabetic() || b == b'_' {
            let start = i;
            i += 1;
            while i < n {
                let c = bytes[i];
                if c.is_ascii_alphanumeric() || c == b'_' {
                    i += 1;
                } else {
                    break;
                }
            }
            tokens.push(Token::Ident(&line[start..i]));
        } else if b == b'+' {
            tokens.push(Token::Plus);
            i += 1;
        } else if b == b'-' {
            tokens.push(Token::Minus);
            i += 1;
        } else if b == b'*' {
            tokens.push(Token::Star);
            i += 1;
        } else if b == b'/' {
            tokens.push(Token::Slash);
            i += 1;
        } else if b == b'%' {
            tokens.push(Token::Percent);
            i += 1;
        } else if b == b'(' {
            tokens.push(Token::LParen);
            i += 1;
        } else if b == b')' {
            tokens.push(Token::RParen);
            i += 1;
        } else if b == b',' {
            tokens.push(Token::Comma);
            i += 1;
        } else {
            i += 1;
        }
    }
    tokens.push(Token::Eof);
    tokens
}

enum Expr {
    Num(i64),
    Var(usize),
    Neg(Box<Expr>),
    AbsCall(Box<Expr>),
    Add(Box<Expr>, Box<Expr>),
    Sub(Box<Expr>, Box<Expr>),
    Mul(Box<Expr>, Box<Expr>),
    Div(Box<Expr>, Box<Expr>),
    Rem(Box<Expr>, Box<Expr>),
    MinCall(Box<Expr>, Box<Expr>),
    MaxCall(Box<Expr>, Box<Expr>),
}

struct Parser<'a> {
    tokens: Vec<Token<'a>>,
    pos: usize,
}

impl<'a> Parser<'a> {
    fn peek(&self) -> Token<'a> {
        if self.pos < self.tokens.len() {
            self.tokens[self.pos]
        } else {
            Token::Eof
        }
    }

    fn advance(&mut self) -> Token<'a> {
        let tok = self.peek();
        if self.pos < self.tokens.len() {
            self.pos += 1;
        }
        tok
    }

    fn parse_expr(&mut self) -> Expr {
        let mut left = self.parse_term();
        loop {
            match self.peek() {
                Token::Plus => {
                    self.advance();
                    let right = self.parse_term();
                    left = Expr::Add(Box::new(left), Box::new(right));
                }
                Token::Minus => {
                    self.advance();
                    let right = self.parse_term();
                    left = Expr::Sub(Box::new(left), Box::new(right));
                }
                _ => break,
            }
        }
        left
    }

    fn parse_term(&mut self) -> Expr {
        let mut left = self.parse_unary();
        loop {
            match self.peek() {
                Token::Star => {
                    self.advance();
                    let right = self.parse_unary();
                    left = Expr::Mul(Box::new(left), Box::new(right));
                }
                Token::Slash => {
                    self.advance();
                    let right = self.parse_unary();
                    left = Expr::Div(Box::new(left), Box::new(right));
                }
                Token::Percent => {
                    self.advance();
                    let right = self.parse_unary();
                    left = Expr::Rem(Box::new(left), Box::new(right));
                }
                _ => break,
            }
        }
        left
    }

    fn parse_unary(&mut self) -> Expr {
        match self.peek() {
            Token::Minus => {
                self.advance();
                Expr::Neg(Box::new(self.parse_unary()))
            }
            _ => self.parse_primary(),
        }
    }

    fn parse_primary(&mut self) -> Expr {
        match self.advance() {
            Token::Num(v) => Expr::Num(v),
            Token::LParen => {
                let inner = self.parse_expr();
                if let Token::RParen = self.peek() {
                    self.advance();
                }
                inner
            }
            Token::Ident(name) => {
                if let Token::LParen = self.peek() {
                    self.advance();
                    let first = self.parse_expr();
                    if name == "abs" {
                        if let Token::RParen = self.peek() {
                            self.advance();
                        }
                        Expr::AbsCall(Box::new(first))
                    } else {
                        if let Token::Comma = self.peek() {
                            self.advance();
                        }
                        let second = self.parse_expr();
                        if let Token::RParen = self.peek() {
                            self.advance();
                        }
                        if name == "min" {
                            Expr::MinCall(Box::new(first), Box::new(second))
                        } else {
                            Expr::MaxCall(Box::new(first), Box::new(second))
                        }
                    }
                } else {
                    let b = name.as_bytes();
                    if b.len() == 2 && b[0] == b'x' {
                        let idx = (b[1].wrapping_sub(b'0')) as usize;
                        if idx < 8 {
                            Expr::Var(idx)
                        } else {
                            Expr::Num(0)
                        }
                    } else {
                        Expr::Num(0)
                    }
                }
            }
            _ => Expr::Num(0),
        }
    }
}

fn eval_expr(e: &Expr, vars: &[i64; 8]) -> i64 {
    match e {
        Expr::Num(v) => *v,
        Expr::Var(i) => vars[*i],
        Expr::Neg(inner) => 0i64.wrapping_sub(eval_expr(inner, vars)),
        Expr::AbsCall(inner) => {
            let v = eval_expr(inner, vars);
            if v < 0 {
                0i64.wrapping_sub(v)
            } else {
                v
            }
        }
        Expr::Add(a, b) => eval_expr(a, vars).wrapping_add(eval_expr(b, vars)),
        Expr::Sub(a, b) => eval_expr(a, vars).wrapping_sub(eval_expr(b, vars)),
        Expr::Mul(a, b) => eval_expr(a, vars).wrapping_mul(eval_expr(b, vars)),
        Expr::Div(a, b) => {
            let lhs = eval_expr(a, vars);
            let rhs = eval_expr(b, vars);
            lhs.checked_div(rhs).unwrap_or(lhs)
        }
        Expr::Rem(a, b) => {
            let lhs = eval_expr(a, vars);
            let rhs = eval_expr(b, vars);
            if rhs == 0 {
                lhs
            } else if rhs == -1 {
                0
            } else {
                lhs % rhs
            }
        }
        Expr::MinCall(a, b) => {
            let lhs = eval_expr(a, vars);
            let rhs = eval_expr(b, vars);
            if lhs < rhs {
                lhs
            } else {
                rhs
            }
        }
        Expr::MaxCall(a, b) => {
            let lhs = eval_expr(a, vars);
            let rhs = eval_expr(b, vars);
            if lhs > rhs {
                lhs
            } else {
                rhs
            }
        }
    }
}

fn count_nodes(e: &Expr) -> i64 {
    match e {
        Expr::Num(_) | Expr::Var(_) => 1,
        Expr::Neg(a) | Expr::AbsCall(a) => 1 + count_nodes(a),
        Expr::Add(a, b)
        | Expr::Sub(a, b)
        | Expr::Mul(a, b)
        | Expr::Div(a, b)
        | Expr::Rem(a, b)
        | Expr::MinCall(a, b)
        | Expr::MaxCall(a, b) => 1 + count_nodes(a) + count_nodes(b),
    }
}

fn parse_size(default_val: i64) -> i64 {
    std::env::args()
        .nth(1)
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or(default_val)
}

fn main() {
    let mut count = parse_size(20000);
    if count < 1 {
        count = 1;
    }
    let source = generate_program(count);
    let lines: Vec<&str> = source.lines().collect();
    let mut vars: [i64; 8] = [13, -7, 42, 101, -29, 88, 5, -63];
    let mut total_nodes: i64 = 0;
    let mut acc: u64 = 0xcbf29ce484222325;

    for (idx, line) in lines.iter().enumerate() {
        let tokens = tokenize(line);
        let mut parser = Parser { tokens, pos: 0 };
        let ast = parser.parse_expr();
        let val = eval_expr(&ast, &vars);
        let nodes = count_nodes(&ast);
        total_nodes += nodes;
        acc = (acc ^ (val as u64)).wrapping_mul(0x100000001b3);
        vars[idx % 8] = (val % 1000) + 17;
    }

    println!(
        "expr_eval count={} bytes={} nodes={} hash={}",
        lines.len(),
        source.len(),
        total_nodes,
        acc
    );
}
