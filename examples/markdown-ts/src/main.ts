import * as fs from "node:fs";
import { convert } from "./render.js";

const fixtureInputs = [
  "examples/markdown/fixtures/hello.md",
  "examples/markdown/fixtures/full.md",
  "examples/markdown/fixtures/edge.md"
];

function actualPath(input: string): string {
  return input.endsWith(".md") ? `${input.slice(0, -3)}.actual.html` : input;
}

function resolveFixturePath(path: string): string {
  const prefix = "examples/markdown/";
  if (path.startsWith(prefix)) {
    if (fs.existsSync("examples/markdown/fixtures")) {
      return path;
    }
    if (fs.existsSync("../markdown/fixtures")) {
      return `../markdown/${path.slice(prefix.length)}`;
    }
  }
  return path;
}

function convertFile(input: string, output: string): number {
  let src: Buffer;
  try {
    src = fs.readFileSync(resolveFixturePath(input));
  } catch {
    return 1;
  }

  const html = convert(src);
  try {
    fs.writeFileSync(resolveFixturePath(output), html);
  } catch {
    return 2;
  }
  return 0;
}

function runFixtures(): number {
  for (const input of fixtureInputs) {
    const code = convertFile(input, actualPath(input));
    if (code !== 0) {
      return code;
    }
  }
  return 0;
}

function runBig(): number {
  const input = "examples/markdown/fixtures/big.md";
  return convertFile(input, actualPath(input));
}

const code = process.env.MARKDOWN_BIG === "1" ? runBig() : runFixtures();
if (code !== 0) {
  process.exit(code);
}
