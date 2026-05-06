from dataclasses import dataclass


@dataclass(frozen=True)
class Header:
    level: int
    body: bytes


@dataclass(frozen=True)
class Paragraph:
    text: bytes


@dataclass(frozen=True)
class Code:
    code: bytes


@dataclass(frozen=True)
class ListBlock:
    items: list[bytes]


Block = Header | Paragraph | Code | ListBlock


def token_at(tokens: list[bytes], i: int) -> bytes:
    if 0 <= i < len(tokens):
        return tokens[i]
    return b""


def header_level(line: bytes) -> int:
    n = 0
    while n < len(line):
        if line[n] == 35:
            n = n + 1
        else:
            if n > 0:
                if n <= 6:
                    if line[n] == 32:
                        return n
            return 0
    return 0


def header_body(line: bytes, level: int) -> bytes:
    end = len(line)
    while end > level + 1:
        b = line[end - 1]
        if b == 32:
            end = end - 1
        else:
            if b == 9:
                end = end - 1
            else:
                return line[level + 1 : end]
    return line[level + 1 : end]


def push_para(blocks: list[Block], in_para: bool, text: bytes) -> bool:
    if in_para:
        blocks.append(Paragraph(text))
    return False


def push_list(blocks: list[Block], items: list[bytes], in_list: bool) -> bool:
    if in_list:
        blocks.append(ListBlock(items))
    return False


def parse_fence(tokens: list[bytes], blocks: list[Block], i: int) -> int:
    code = b""
    closed = False
    after = i
    j = i + 1
    while j < len(tokens):
        line = token_at(tokens, j)
        if line == b"```":
            blocks.append(Code(code))
            closed = True
            after = j
            j = len(tokens)
        else:
            code = code + line + b"\n"
            j = j + 1
    if closed is False:
        blocks.append(Code(code))
        return len(tokens)
    return after


def parse_tokens(tokens: list[bytes]) -> list[Block]:
    blocks: list[Block] = []
    para = b""
    in_para = False
    items: list[bytes] = []
    in_list = False
    i = 0
    while i < len(tokens):
        line = token_at(tokens, i)
        if line == b"":
            in_para = push_para(blocks, in_para, para)
            para = b""
            in_list = push_list(blocks, items, in_list)
            items = []
        else:
            if line == b"```":
                in_para = push_para(blocks, in_para, para)
                para = b""
                in_list = push_list(blocks, items, in_list)
                items = []
                i = parse_fence(tokens, blocks, i)
            else:
                level = header_level(line)
                if level != 0:
                    in_para = push_para(blocks, in_para, para)
                    para = b""
                    in_list = push_list(blocks, items, in_list)
                    items = []
                    blocks.append(Header(level, header_body(line, level)))
                else:
                    if line.startswith(b"- "):
                        in_para = push_para(blocks, in_para, para)
                        para = b""
                        if in_list is False:
                            in_list = True
                        items.append(line[2 : len(line)])
                    else:
                        in_list = push_list(blocks, items, in_list)
                        items = []
                        if in_para:
                            para = para + b" " + line
                        else:
                            para = line
                            in_para = True
        i = i + 1
    in_para = push_para(blocks, in_para, para)
    if in_list:
        blocks.append(ListBlock(items))
    return blocks
