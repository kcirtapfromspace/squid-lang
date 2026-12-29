use crate::lexer::lex;
use crate::parser::{parse_tokens, Block};

fn append_escaped(out: &mut Vec<u8>, s: &[u8], mode: u8) {
    for b in s {
        if *b == b'<' {
            out.extend_from_slice(b"&lt;");
        } else if *b == b'&' {
            out.extend_from_slice(b"&amp;");
        } else if mode != 2 && *b == b'>' {
            out.extend_from_slice(b"&gt;");
        } else if mode != 1 && *b == b'"' {
            out.extend_from_slice(b"&quot;");
        } else if mode == 0 && *b == b'\'' {
            out.extend_from_slice(b"&#39;");
        } else {
            out.push(*b);
        }
    }
}

fn find_from(s: &[u8], start: usize, needle: &[u8]) -> Option<usize> {
    if start > s.len() {
        return None;
    }

    s[start..]
        .windows(needle.len())
        .position(|window| window == needle)
        .map(|i| start + i)
}

fn link_end(s: &[u8], i: usize) -> Option<usize> {
    let rb = find_from(s, i + 1, b"]")?;
    if rb + 1 >= s.len() || s[rb + 1] != b'(' {
        return None;
    }

    let rp = find_from(s, rb + 2, b")")?;
    Some(rp + 1)
}

fn render_link(out: &mut Vec<u8>, s: &[u8], i: usize, end: usize) {
    let rb = find_from(s, i + 1, b"]").expect("valid link has a closing bracket");
    out.extend_from_slice(b"<a href=\"");
    append_escaped(out, &s[rb + 2..end - 1], 2);
    out.extend_from_slice(b"\">");
    append_escaped(out, &s[i + 1..rb], 0);
    out.extend_from_slice(b"</a>");
}

fn render_inline(s: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    let mut i = 0;

    while i < s.len() {
        let b = s[i];
        let mut done = false;

        if b == b'`' {
            if let Some(end) = find_from(s, i + 1, b"`") {
                out.extend_from_slice(b"<code>");
                append_escaped(&mut out, &s[i + 1..end], 1);
                out.extend_from_slice(b"</code>");
                i = end + 1;
                done = true;
            }
        }

        if !done && b == b'*' && i + 1 < s.len() && s[i + 1] == b'*' {
            if let Some(end) = find_from(s, i + 2, b"**") {
                out.extend_from_slice(b"<strong>");
                append_escaped(&mut out, &s[i + 2..end], 0);
                out.extend_from_slice(b"</strong>");
                i = end + 2;
                done = true;
            }
        }

        if !done && b == b'[' {
            if let Some(next) = link_end(s, i) {
                render_link(&mut out, s, i, next);
                i = next;
            } else if let Some(rb) = find_from(s, i + 1, b"]") {
                append_escaped(&mut out, &s[i..rb + 1], 0);
                i = rb + 1;
            } else {
                append_escaped(&mut out, &s[i..], 0);
                i = s.len();
            }
            done = true;
        }

        if !done {
            append_escaped(&mut out, &s[i..i + 1], 0);
            i += 1;
        }
    }

    out
}

fn render_header(level: usize, body: &[u8]) -> Vec<u8> {
    let tag = level.to_string();
    let mut out = Vec::new();
    out.extend_from_slice(b"<h");
    out.extend_from_slice(tag.as_bytes());
    out.extend_from_slice(b">");
    append_escaped(&mut out, body, 0);
    out.extend_from_slice(b"</h");
    out.extend_from_slice(tag.as_bytes());
    out.extend_from_slice(b">");
    out
}

fn render_list(items: &[Vec<u8>]) -> Vec<u8> {
    let mut out = Vec::new();
    out.extend_from_slice(b"<ul>");

    for item in items {
        out.extend_from_slice(b"\n<li>");
        out.extend_from_slice(&render_inline(item));
        out.extend_from_slice(b"</li>");
    }

    out.extend_from_slice(b"\n</ul>");
    out
}

fn render_block(block: &Block) -> Vec<u8> {
    match block {
        Block::Header(level, body) => render_header(*level, body),
        Block::Paragraph(text) => {
            let mut out = Vec::new();
            out.extend_from_slice(b"<p>");
            out.extend_from_slice(&render_inline(text));
            out.extend_from_slice(b"</p>");
            out
        }
        Block::Code(code) => {
            let mut out = Vec::new();
            out.extend_from_slice(b"<pre><code>");
            append_escaped(&mut out, code, 1);
            out.extend_from_slice(b"</code></pre>");
            out
        }
        Block::List(items) => render_list(items),
    }
}

fn render_blocks(blocks: &[Block]) -> Vec<u8> {
    let mut out = Vec::new();

    for (i, block) in blocks.iter().enumerate() {
        if i != 0 {
            out.push(b'\n');
        }
        out.extend_from_slice(&render_block(block));
    }

    if !blocks.is_empty() {
        out.push(b'\n');
    }

    out
}

pub fn convert(src: &[u8]) -> Vec<u8> {
    let tokens = lex(src);
    let blocks = parse_tokens(&tokens);
    render_blocks(&blocks)
}
