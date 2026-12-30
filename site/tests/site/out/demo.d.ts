export interface Options {
  print?: (text: string) => void;
  wasm?: URL | string | ArrayBuffer | Uint8Array;
}

export interface Module {
  twice(x: bigint | number): bigint;
}

export default function load(options?: Options): Promise<Module>;
