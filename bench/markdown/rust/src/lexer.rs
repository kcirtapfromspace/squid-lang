pub fn lex(src: &[u8]) -> Vec<Vec<u8>> {
    let mut tokens = Vec::new();

    for raw in src.split(|b| *b == b'\n') {
        let line = match raw.last() {
            Some(b'\r') => &raw[..raw.len() - 1],
            _ => raw,
        };
        tokens.push(line.to_vec());
    }

    tokens
}
