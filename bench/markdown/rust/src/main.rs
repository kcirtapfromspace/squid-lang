mod lexer;
mod parser;
mod render;

use std::env;
use std::fs;
use std::io;

use render::convert;

const FIXTURES: [(&str, &str); 3] = [
    (
        "../markdown/fixtures/hello.md",
        "../markdown/fixtures/hello.actual.html",
    ),
    (
        "../markdown/fixtures/full.md",
        "../markdown/fixtures/full.actual.html",
    ),
    (
        "../markdown/fixtures/edge.md",
        "../markdown/fixtures/edge.actual.html",
    ),
];

const BIG_FIXTURE: (&str, &str) = (
    "../markdown/fixtures/big.md",
    "../markdown/fixtures/big.actual.html",
);

fn convert_file(input: &str, output: &str) -> io::Result<()> {
    let src = fs::read(input)?;
    let html = convert(&src);
    fs::write(output, html)
}

fn run() -> io::Result<()> {
    if env::var("MARKDOWN_BIG").as_deref() == Ok("1") {
        return convert_file(BIG_FIXTURE.0, BIG_FIXTURE.1);
    }

    for (input, output) in FIXTURES {
        convert_file(input, output)?;
    }

    Ok(())
}

fn main() {
    if let Err(err) = run() {
        eprintln!("{err}");
        std::process::exit(1);
    }
}
