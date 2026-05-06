export function lex(src: Buffer): Buffer[] {
  const tokens: Buffer[] = [];
  let start = 0;

  for (let i = 0; i < src.length; i += 1) {
    if (src[i] === 10) {
      tokens.push(stripTrailingCr(src.subarray(start, i)));
      start = i + 1;
    }
  }

  tokens.push(stripTrailingCr(src.subarray(start)));
  return tokens;
}

function stripTrailingCr(raw: Buffer): Buffer {
  if (raw.length > 0 && raw[raw.length - 1] === 13) {
    return raw.subarray(0, raw.length - 1);
  }
  return raw;
}
