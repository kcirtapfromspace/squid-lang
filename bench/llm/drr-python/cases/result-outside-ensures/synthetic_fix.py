# Not directly comparable: Squid contract result binding is language-specific
def bad() -> int:
    result = 0
    assert result >= 0
    return result
