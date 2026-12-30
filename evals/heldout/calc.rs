fn next(seed: &mut u64, limit: usize) -> usize {
    *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
    (*seed >> 32) as usize % limit
}
#[derive(Clone, Copy, PartialEq)]
enum Token {
    Num(i64),
    Op(u8),
}
enum Expr {
    Num(i64),
    Binary(u8, Box<Expr>, Box<Expr>),
}
fn tokenize(s: &str) -> Vec<Token> {
    let mut tokens = Vec::new();
    let mut bytes = s.bytes().peekable();
    while let Some(c) = bytes.next() {
        if c.is_ascii_digit() {
            let mut value = i64::from(c - b'0');
            while let Some(d) = bytes.next_if(u8::is_ascii_digit) {
                value = value * 10 + i64::from(d - b'0');
            }
            tokens.push(Token::Num(value));
        } else {
            tokens.push(Token::Op(c));
        }
    }
    tokens
}
struct Parser {
    tokens: Vec<Token>,
    pos: usize,
}
impl Parser {
    fn atom(&mut self) -> Expr {
        let t = self.tokens[self.pos];
        self.pos += 1;
        match t {
            Token::Num(x) => Expr::Num(x),
            Token::Op(c) => {
                assert!(c == b'(');
                let e = self.expr();
                assert!(self.tokens[self.pos] == Token::Op(b')'));
                self.pos += 1;
                e
            }
        }
    }
    fn term(&mut self) -> Expr {
        let mut e = self.atom();
        while self.tokens.get(self.pos) == Some(&Token::Op(b'*')) {
            self.pos += 1;
            e = Expr::Binary(b'*', Box::new(e), Box::new(self.atom()));
        }
        e
    }
    fn expr(&mut self) -> Expr {
        let mut e = self.term();
        while let Some(&Token::Op(c @ (b'+' | b'-'))) = self.tokens.get(self.pos) {
            self.pos += 1;
            e = Expr::Binary(c, Box::new(e), Box::new(self.term()));
        }
        e
    }
}
fn eval(e: &Expr) -> i64 {
    match e {
        Expr::Num(x) => *x,
        Expr::Binary(c, l, r) => {
            let a = eval(l);
            let b = eval(r);
            match c {
                b'+' => a + b,
                b'-' => a - b,
                _ => a * b,
            }
        }
    }
}
fn main() {
    let n: usize = std::env::args().nth(1).unwrap().parse().unwrap();
    let mut seed = 42;
    let mut total = 0;
    for _ in 0..n {
        let a = next(&mut seed, 100);
        let b = next(&mut seed, 100);
        let c = next(&mut seed, 100);
        let d = next(&mut seed, 100);
        let e = next(&mut seed, 100);
        let op = if next(&mut seed, 2) == 0 { "+" } else { "-" };
        let s = format!("{a}*({b}{op}{c})+{d}*{e}-{b}");
        let mut p = Parser {
            tokens: tokenize(&s),
            pos: 0,
        };
        let tree = p.expr();
        assert!(p.pos == p.tokens.len());
        total += eval(&tree);
    }
    println!("{total}");
}
