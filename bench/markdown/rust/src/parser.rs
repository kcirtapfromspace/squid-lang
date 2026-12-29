#[derive(Debug, PartialEq, Eq)]
pub enum Block {
    Header(usize, Vec<u8>),
    Paragraph(Vec<u8>),
    Code(Vec<u8>),
    List(Vec<Vec<u8>>),
}

fn header_level(line: &[u8]) -> usize {
    let mut n = 0;

    while n < line.len() {
        if line[n] == b'#' {
            n += 1;
        } else {
            if n > 0 && n <= 6 && line[n] == b' ' {
                return n;
            }
            return 0;
        }
    }

    0
}

fn header_body(line: &[u8], level: usize) -> Vec<u8> {
    let mut end = line.len();

    while end > level + 1 {
        let b = line[end - 1];
        if b == b' ' || b == b'\t' {
            end -= 1;
        } else {
            break;
        }
    }

    line[level + 1..end].to_vec()
}

fn push_para(blocks: &mut Vec<Block>, in_para: &mut bool, text: &mut Vec<u8>) {
    if *in_para {
        blocks.push(Block::Paragraph(std::mem::take(text)));
    }
    *in_para = false;
}

fn push_list(blocks: &mut Vec<Block>, items: &mut Vec<Vec<u8>>, in_list: &mut bool) {
    if *in_list {
        blocks.push(Block::List(std::mem::take(items)));
    }
    *in_list = false;
}

fn parse_fence(tokens: &[Vec<u8>], blocks: &mut Vec<Block>, i: usize) -> usize {
    let mut code = Vec::new();
    let mut j = i + 1;

    while j < tokens.len() {
        let line = &tokens[j];
        if line == b"```" {
            blocks.push(Block::Code(code));
            return j;
        }

        code.extend_from_slice(line);
        code.push(b'\n');
        j += 1;
    }

    blocks.push(Block::Code(code));
    tokens.len()
}

pub fn parse_tokens(tokens: &[Vec<u8>]) -> Vec<Block> {
    let mut blocks = Vec::new();
    let mut para = Vec::new();
    let mut in_para = false;
    let mut items: Vec<Vec<u8>> = Vec::new();
    let mut in_list = false;
    let mut i = 0;

    while i < tokens.len() {
        let line = &tokens[i];

        if line.is_empty() {
            push_para(&mut blocks, &mut in_para, &mut para);
            push_list(&mut blocks, &mut items, &mut in_list);
        } else if line == b"```" {
            push_para(&mut blocks, &mut in_para, &mut para);
            push_list(&mut blocks, &mut items, &mut in_list);
            i = parse_fence(tokens, &mut blocks, i);
        } else {
            let level = header_level(line);
            if level != 0 {
                push_para(&mut blocks, &mut in_para, &mut para);
                push_list(&mut blocks, &mut items, &mut in_list);
                blocks.push(Block::Header(level, header_body(line, level)));
            } else if line.starts_with(b"- ") {
                push_para(&mut blocks, &mut in_para, &mut para);
                in_list = true;
                items.push(line[2..].to_vec());
            } else {
                push_list(&mut blocks, &mut items, &mut in_list);
                if in_para {
                    para.push(b' ');
                    para.extend_from_slice(line);
                } else {
                    para = line.to_vec();
                    in_para = true;
                }
            }
        }

        i += 1;
    }

    push_para(&mut blocks, &mut in_para, &mut para);
    if in_list {
        blocks.push(Block::List(items));
    }

    blocks
}
