# Diff two directory trees

Implement a command-line program that compares two directory trees and prints a deterministic JSON report.

Invoke with exactly two arguments: `LEFT RIGHT`. Read no stdin. Trailing slashes on `LEFT` and `RIGHT` are allowed. Follow symbolic links only when resolving `LEFT` and `RIGHT` themselves, never for entries inside either tree. If the argument count is not 2, or either path does not exist or is not a directory, print `ERR` followed by LF to stdout, leave stderr empty, and exit `2`.

Classify each entry inside a tree without following symbolic links:
* `link`: a symbolic link (including dangling links and cycles). Its `target` is the literal target string stored in the link.
* `dir`: a directory (including empty directories).
* `file`: a regular file. Compute its `size` (byte count), lowercase 64-character hex `sha256`, `exec` (`true` if owner execute permission is set, `false` otherwise), and `encoding`: `"text"` if the bytes are valid UTF-8 and contain no NUL byte (`0x00`), otherwise `"binary"`. An empty file is `"text"`.

Compare entries at each relative path `p` (using `/` separators, with no leading `./` or `/`):
* Present only in `RIGHT`: emit an `"add"` record.
  * For `dir`: `{"op":"add","path":p,"kind":"dir"}`, and recursively emit `"add"` for every entry inside `RIGHT/p`.
  * For `link`: `{"op":"add","path":p,"kind":"link","target":target}`.
  * For `file`: `{"op":"add","path":p,"kind":"file","encoding":enc,"exec":exec,"size":size,"sha256":sha}`.
* Present only in `LEFT`: emit a `"del"` record with the same fields as `"add"` (and recursively emit `"del"` for entries inside an only-left directory).
* Present in both with different kinds: emit `{"op":"type","path":p,"from":left_kind,"to":right_kind}`. Do not descend into `p` (do not emit separate `"add"` or `"del"` records for descendants of a replaced directory).
* Present in both as `dir`: emit nothing for `p` itself and compare its children recursively.
* Present in both as `link`: if `left_target != right_target`, emit `{"op":"mod","path":p,"kind":"link","from":left_target,"to":right_target}`; otherwise emit nothing.
* Present in both as `file`: let `content` be whether the raw bytes differ and `mode` be whether `exec` differs. If either is true, emit:
  `{"op":"mod","path":p,"kind":"file","content":content,"mode":mode,"from_encoding":l_enc,"to_encoding":r_enc,"from_exec":l_exec,"to_exec":r_exec,"from_size":l_size,"to_size":r_size,"from_sha256":l_sha,"to_sha256":r_sha}`.
  Otherwise emit nothing.

Sort all records in `changes` strictly by UTF-8 byte order of `path`. Write one JSON object to stdout followed by LF:
```json
{"summary":{"add":A,"del":D,"mod":M,"type":T},"changes":[...]}
```
where `A`, `D`, `M`, `T` are the counts of records with `"op"` equal to `"add"`, `"del"`, `"mod"`, `"type"`. Leave stderr empty and exit `0`.

## Example 1

`LEFT` has `a.txt` (`"hi\n"`, mode 0644). `RIGHT` has `a.txt` (`"hi\n"`, mode 0755) and an empty directory `empty`.

Output
```json
{"summary":{"add":1,"del":0,"mod":1,"type":0},"changes":[{"op":"mod","path":"a.txt","kind":"file","content":false,"mode":true,"from_encoding":"text","to_encoding":"text","from_exec":false,"to_exec":true,"from_size":3,"to_size":3,"from_sha256":"98ea6e4f216f2fb4b69fff9b3a44842c38686ca685f3f55dc48c5d3fb1107be4","to_sha256":"98ea6e4f216f2fb4b69fff9b3a44842c38686ca685f3f55dc48c5d3fb1107be4"},{"op":"add","path":"empty","kind":"dir"}]}
```

## Example 2

`LEFT` has directory `sub` containing `sub/x.txt`. `RIGHT` has symlink `sub` pointing to `missing`.

Output
```json
{"summary":{"add":0,"del":0,"mod":0,"type":1},"changes":[{"op":"type","path":"sub","from":"dir","to":"link"}]}
```
