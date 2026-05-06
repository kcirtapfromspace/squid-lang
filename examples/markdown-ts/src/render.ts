import { lex } from "./lexer.js";
import { parseTokens, type Block } from "./parser.js";

const enum EscapeMode {
  Text = 0,
  Code = 1,
  Href = 2
}

const LT: Buffer = Buffer.from("&lt;");
const GT: Buffer = Buffer.from("&gt;");
const AMP: Buffer = Buffer.from("&amp;");
const QUOT: Buffer = Buffer.from("&quot;");
const APOS: Buffer = Buffer.from("&#39;");

function escapeReplacement(b: number, mode: EscapeMode): Buffer | undefined {
  if (b === 60) {
    return LT;
  }
  if (b === 38) {
    return AMP;
  }
  if (mode !== EscapeMode.Href && b === 62) {
    return GT;
  }
  if (mode !== EscapeMode.Code && b === 34) {
    return QUOT;
  }
  if (mode === EscapeMode.Text && b === 39) {
    return APOS;
  }
  return undefined;
}

function escaped(s: Buffer, mode: EscapeMode): Buffer {
  const chunks: Buffer[] = [];
  let start = 0;

  for (let i = 0; i < s.length; i += 1) {
    const replacement = escapeReplacement(s[i], mode);
    if (replacement !== undefined) {
      if (i > start) {
        chunks.push(s.subarray(start, i));
      }
      chunks.push(replacement);
      start = i + 1;
    }
  }

  if (start === 0) {
    return s;
  }
  if (start < s.length) {
    chunks.push(s.subarray(start));
  }
  return Buffer.concat(chunks);
}

function escapeByte(s: Buffer, i: number, mode: EscapeMode): Buffer {
  const replacement = escapeReplacement(s[i], mode);
  return replacement ?? s.subarray(i, i + 1);
}

function findFrom(s: Buffer, start: number, needle: Buffer): number {
  if (start > s.length) {
    return -1;
  }
  return s.indexOf(needle, start);
}

function linkEnd(s: Buffer, i: number): number {
  const rb = findFrom(s, i + 1, Buffer.from("]"));
  if (rb < 0) {
    return -1;
  }
  if (rb + 1 >= s.length) {
    return -1;
  }
  if (s[rb + 1] !== 40) {
    return -1;
  }
  const rp = findFrom(s, rb + 2, Buffer.from(")"));
  if (rp < 0) {
    return -1;
  }
  return rp + 1;
}

function renderLink(out: Buffer[], s: Buffer, i: number, end: number): void {
  const rb = findFrom(s, i + 1, Buffer.from("]"));
  const text = escaped(s.subarray(i + 1, rb), EscapeMode.Text);
  const href = escaped(s.subarray(rb + 2, end - 1), EscapeMode.Href);
  out.push(Buffer.from("<a href=\""), href, Buffer.from("\">"), text, Buffer.from("</a>"));
}

function renderInline(s: Buffer): Buffer {
  const out: Buffer[] = [];
  let i = 0;

  while (i < s.length) {
    const b = s[i];
    let done = false;

    if (b === 96) {
      const end = findFrom(s, i + 1, Buffer.from("`"));
      if (end >= 0) {
        out.push(
          Buffer.from("<code>"),
          escaped(s.subarray(i + 1, end), EscapeMode.Code),
          Buffer.from("</code>")
        );
        i = end + 1;
        done = true;
      }
    }

    if (!done && b === 42) {
      if (i + 1 < s.length && s[i + 1] === 42) {
        const end = findFrom(s, i + 2, Buffer.from("**"));
        if (end >= 0) {
          out.push(
            Buffer.from("<strong>"),
            escaped(s.subarray(i + 2, end), EscapeMode.Text),
            Buffer.from("</strong>")
          );
          i = end + 2;
          done = true;
        }
      }
    }

    if (!done && b === 91) {
      const next = linkEnd(s, i);
      if (next >= 0) {
        renderLink(out, s, i, next);
        i = next;
        done = true;
      } else {
        const rb = findFrom(s, i + 1, Buffer.from("]"));
        if (rb >= 0) {
          out.push(escaped(s.subarray(i, rb + 1), EscapeMode.Text));
          i = rb + 1;
        } else {
          out.push(escaped(s.subarray(i), EscapeMode.Text));
          i = s.length;
        }
        done = true;
      }
    }

    if (!done) {
      out.push(escapeByte(s, i, EscapeMode.Text));
      i += 1;
    }
  }

  return Buffer.concat(out);
}

function renderHeader(level: number, body: Buffer): Buffer {
  const tag = Buffer.from(String(level));
  return Buffer.concat([
    Buffer.from("<h"),
    tag,
    Buffer.from(">"),
    escaped(body, EscapeMode.Text),
    Buffer.from("</h"),
    tag,
    Buffer.from(">")
  ]);
}

function renderList(items: Buffer[]): Buffer {
  const out: Buffer[] = [Buffer.from("<ul>")];
  for (const item of items) {
    out.push(Buffer.from("\n<li>"), renderInline(item), Buffer.from("</li>"));
  }
  out.push(Buffer.from("\n</ul>"));
  return Buffer.concat(out);
}

function renderBlock(block: Block): Buffer {
  switch (block.kind) {
    case "header":
      return renderHeader(block.level, block.text);
    case "paragraph":
      return Buffer.concat([Buffer.from("<p>"), renderInline(block.text), Buffer.from("</p>")]);
    case "code":
      return Buffer.concat([
        Buffer.from("<pre><code>"),
        escaped(block.text, EscapeMode.Code),
        Buffer.from("</code></pre>")
      ]);
    case "list":
      return renderList(block.items);
  }
}

function renderBlocks(blocks: Block[]): Buffer {
  const out: Buffer[] = [];
  for (let i = 0; i < blocks.length; i += 1) {
    if (i !== 0) {
      out.push(Buffer.from("\n"));
    }
    out.push(renderBlock(blocks[i]));
  }
  if (blocks.length !== 0) {
    out.push(Buffer.from("\n"));
  }
  return Buffer.concat(out);
}

export function convert(src: Buffer): Buffer {
  const tokens = lex(src);
  const blocks = parseTokens(tokens);
  return renderBlocks(blocks);
}
