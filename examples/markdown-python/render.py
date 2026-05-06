from lexer import lex
from parser import Block, Code, Header, ListBlock, Paragraph, parse_tokens


ESCAPE_TEXT = 0
ESCAPE_CODE = 1
ESCAPE_HREF = 2


def escape_byte(b: int, mode: int) -> bytes:
    if b == 60:
        return b"&lt;"
    if b == 38:
        return b"&amp;"
    if mode != ESCAPE_HREF:
        if b == 62:
            return b"&gt;"
    if mode != ESCAPE_CODE:
        if b == 34:
            return b"&quot;"
    if mode == ESCAPE_TEXT:
        if b == 39:
            return b"&#39;"
    return bytes([b])


def escaped(s: bytes, mode: int) -> bytes:
    out = b""
    i = 0
    while i < len(s):
        out = out + escape_byte(s[i], mode)
        i = i + 1
    return out


def find_from(s: bytes, start: int, needle: bytes) -> int:
    return s.find(needle, start)


def link_end(s: bytes, i: int) -> int:
    rb = find_from(s, i + 1, b"]")
    if rb < 0:
        return -1
    if rb + 1 >= len(s):
        return -1
    if s[rb + 1] != 40:
        return -1
    rp = find_from(s, rb + 2, b")")
    if rp < 0:
        return -1
    return rp + 1


def render_link(out: bytes, s: bytes, i: int, end: int) -> bytes:
    rb = find_from(s, i + 1, b"]")
    text = escaped(s[i + 1 : rb], ESCAPE_TEXT)
    href = escaped(s[rb + 2 : end - 1], ESCAPE_HREF)
    return out + b'<a href="' + href + b'">' + text + b"</a>"


def render_inline(s: bytes) -> bytes:
    out = b""
    i = 0
    while i < len(s):
        b = s[i]
        done = False
        if b == 96:
            end = find_from(s, i + 1, b"`")
            if end >= 0:
                out = out + b"<code>" + escaped(s[i + 1 : end], ESCAPE_CODE) + b"</code>"
                i = end + 1
                done = True
        if done is False:
            if b == 42:
                if i + 1 < len(s):
                    if s[i + 1] == 42:
                        end = find_from(s, i + 2, b"**")
                        if end >= 0:
                            out = out + b"<strong>" + escaped(s[i + 2 : end], ESCAPE_TEXT) + b"</strong>"
                            i = end + 2
                            done = True
        if done is False:
            if b == 91:
                next_i = link_end(s, i)
                if next_i >= 0:
                    out = render_link(out, s, i, next_i)
                    i = next_i
                    done = True
                else:
                    rb = find_from(s, i + 1, b"]")
                    if rb >= 0:
                        out = out + escaped(s[i : rb + 1], ESCAPE_TEXT)
                        i = rb + 1
                    else:
                        out = out + escaped(s[i : len(s)], ESCAPE_TEXT)
                        i = len(s)
                    done = True
        if done is False:
            out = out + escaped(s[i : i + 1], ESCAPE_TEXT)
            i = i + 1
    return out


def render_header(level: int, body: bytes) -> bytes:
    tag = str(level).encode("ascii")
    return b"<h" + tag + b">" + escaped(body, ESCAPE_TEXT) + b"</h" + tag + b">"


def render_list(items: list[bytes]) -> bytes:
    out = b"<ul>"
    j = 0
    while j < len(items):
        item = items[j]
        out = out + b"\n<li>" + render_inline(item) + b"</li>"
        j = j + 1
    return out + b"\n</ul>"


def render_block(block: Block) -> bytes:
    if isinstance(block, Header):
        return render_header(block.level, block.body)
    if isinstance(block, Paragraph):
        return b"<p>" + render_inline(block.text) + b"</p>"
    if isinstance(block, Code):
        return b"<pre><code>" + escaped(block.code, ESCAPE_CODE) + b"</code></pre>"
    if isinstance(block, ListBlock):
        return render_list(block.items)
    return b""


def render_blocks(blocks: list[Block]) -> bytes:
    out = b""
    i = 0
    while i < len(blocks):
        if i != 0:
            out = out + b"\n"
        block = blocks[i]
        out = out + render_block(block)
        i = i + 1
    if len(blocks) != 0:
        out = out + b"\n"
    return out


def convert(src: bytes) -> bytes:
    tokens = lex(src)
    blocks = parse_tokens(tokens)
    return render_blocks(blocks)
