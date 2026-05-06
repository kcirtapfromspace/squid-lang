def lex(src: bytes) -> list[bytes]:
    lines = src.split(b"\n")
    tokens: list[bytes] = []
    i = 0
    while i < len(lines):
        raw = lines[i]
        line = raw
        n = len(raw)
        if n > 0:
            if raw[n - 1] == 13:
                line = raw[: n - 1]
        tokens.append(line)
        i = i + 1
    return tokens
