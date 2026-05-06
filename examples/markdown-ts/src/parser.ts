export type Block = HeaderBlock | ParagraphBlock | CodeBlock | ListBlock;

export interface HeaderBlock {
  kind: "header";
  level: number;
  text: Buffer;
}

export interface ParagraphBlock {
  kind: "paragraph";
  text: Buffer;
}

export interface CodeBlock {
  kind: "code";
  text: Buffer;
}

export interface ListBlock {
  kind: "list";
  items: Buffer[];
}

const EMPTY: Buffer = Buffer.alloc(0);
const FENCE: Buffer = Buffer.from("```");
const DASH_SPACE: Buffer = Buffer.from("- ");
const SPACE: Buffer = Buffer.from(" ");

function tokenAt(tokens: Buffer[], i: number): Buffer {
  return i >= 0 && i < tokens.length ? tokens[i] : EMPTY;
}

function headerLevel(line: Buffer): number {
  let n = 0;
  while (n < line.length) {
    if (line[n] === 35) {
      n += 1;
    } else {
      if (n > 0 && n <= 6 && line[n] === 32) {
        return n;
      }
      return 0;
    }
  }
  return 0;
}

function headerBody(line: Buffer, level: number): Buffer {
  let end = line.length;
  while (end > level + 1) {
    const b = line[end - 1];
    if (b === 32 || b === 9) {
      end -= 1;
    } else {
      return line.subarray(level + 1, end);
    }
  }
  return line.subarray(level + 1, end);
}

function pushPara(blocks: Block[], inPara: boolean, text: Buffer): boolean {
  if (inPara) {
    blocks.push({ kind: "paragraph", text });
  }
  return false;
}

function pushList(blocks: Block[], items: Buffer[], inList: boolean): boolean {
  if (inList) {
    blocks.push({ kind: "list", items });
  }
  return false;
}

function parseFence(tokens: Buffer[], blocks: Block[], i: number): number {
  const chunks: Buffer[] = [];
  let j = i + 1;
  while (j < tokens.length) {
    const line = tokenAt(tokens, j);
    if (line.equals(FENCE)) {
      blocks.push({ kind: "code", text: Buffer.concat(chunks) });
      return j;
    }
    chunks.push(line, Buffer.from("\n"));
    j += 1;
  }
  blocks.push({ kind: "code", text: Buffer.concat(chunks) });
  return tokens.length;
}

function joinParagraphLine(para: Buffer, line: Buffer): Buffer {
  return Buffer.concat([para, SPACE, line]);
}

export function parseTokens(tokens: Buffer[]): Block[] {
  const blocks: Block[] = [];
  let para: Buffer = EMPTY;
  let inPara = false;
  let items: Buffer[] = [];
  let inList = false;

  for (let i = 0; i < tokens.length; i += 1) {
    const line = tokenAt(tokens, i);
    if (line.length === 0) {
      inPara = pushPara(blocks, inPara, para);
      para = EMPTY;
      inList = pushList(blocks, items, inList);
      items = [];
      continue;
    }

    if (line.equals(FENCE)) {
      inPara = pushPara(blocks, inPara, para);
      para = EMPTY;
      inList = pushList(blocks, items, inList);
      items = [];
      i = parseFence(tokens, blocks, i);
      continue;
    }

    const level = headerLevel(line);
    if (level !== 0) {
      inPara = pushPara(blocks, inPara, para);
      para = EMPTY;
      inList = pushList(blocks, items, inList);
      items = [];
      blocks.push({ kind: "header", level, text: headerBody(line, level) });
      continue;
    }

    if (line.subarray(0, 2).equals(DASH_SPACE)) {
      inPara = pushPara(blocks, inPara, para);
      para = EMPTY;
      if (!inList) {
        inList = true;
      }
      items.push(line.subarray(2));
      continue;
    }

    inList = pushList(blocks, items, inList);
    items = [];
    if (inPara) {
      para = joinParagraphLine(para, line);
    } else {
      para = line;
      inPara = true;
    }
  }

  pushPara(blocks, inPara, para);
  if (inList) {
    blocks.push({ kind: "list", items });
  }
  return blocks;
}
