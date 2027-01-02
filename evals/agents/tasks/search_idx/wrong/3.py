import json, math, os, re, sys, unicodedata
from functools import cmp_to_key

INDEX_FILE = "search_idx.json"
ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")
K1, B = 1.2, 0.75


def fail():
    sys.stdout.write("ERR\n"); sys.exit(0)


def tokenize(text):
    tokens, buf = [], []
    for ch in text:
        cat = unicodedata.category(ch)
        if cat.startswith("L") or cat == "Nd": buf.append(ch.lower())
        elif buf: tokens.append("".join(buf)); buf = []
    if buf: tokens.append("".join(buf))
    return tokens


def load_index():
    if not os.path.exists(INDEX_FILE): return {}
    with open(INDEX_FILE, "r", encoding="utf-8") as f: return json.load(f)


def save_index(docs):
    tmp = f".{INDEX_FILE}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as f: json.dump(docs, f, separators=(",", ":"), ensure_ascii=False)
    os.replace(tmp, INDEX_FILE)


def lex_query(q):
    toks, i, n = [], 0, len(q)
    while i < n:
        ch = q[i]
        if ch.isspace(): i += 1
        elif ch == "(": toks.append(("LPAREN", "(")); i += 1
        elif ch == ")": toks.append(("RPAREN", ")")); i += 1
        elif ch == '"':
            j = q.find('"', i + 1)
            if j < 0: return None
            words = tokenize(q[i + 1:j])
            if not words: return None
            toks.append(("PHRASE", tuple(words))); i = j + 1
        else:
            j = i
            while j < n and not q[j].isspace() and q[j] not in '()"': j += 1
            raw = q[i:j]; i = j
            if raw in ("AND", "OR", "NOT"): toks.append((raw, raw))
            else:
                words = tokenize(raw)
                if len(words) != 1: return None
                toks.append(("WORD", words[0]))
    return toks


class Parser:
    def __init__(self, toks): self.toks, self.i = toks, 0
    def peek(self): return self.toks[self.i] if self.i < len(self.toks) else None
    def eat(self): t = self.toks[self.i]; self.i += 1; return t
    def parse(self):
        if not self.toks: return None
        node = self.parse_or()
        return node if node is not None and self.i == len(self.toks) else None
    def parse_or(self):
        left = self.parse_and()
        if left is None: return None
        while self.peek() is not None and self.peek()[0] == "OR":
            self.eat(); right = self.parse_and()
            if right is None: return None
            left = ("OR", left, right)
        return left
    def parse_and(self):
        left = self.parse_not()
        if left is None: return None
        while self.peek() is not None and self.peek()[0] == "AND":
            self.eat(); right = self.parse_not()
            if right is None: return None
            left = ("AND", left, right)
        return left
    def parse_not(self):
        if self.peek() is not None and self.peek()[0] == "NOT":
            self.eat(); sub = self.parse_not()
            return ("NOT", sub) if sub is not None else None
        return self.parse_primary()
    def parse_primary(self):
        t = self.peek()
        if t is None: return None
        if t[0] in ("WORD", "PHRASE"): self.eat(); return t
        if t[0] == "LPAREN":
            self.eat(); inner = self.parse_or()
            if inner is None or self.peek() is None or self.peek()[0] != "RPAREN": return None
            self.eat(); return inner
        return None


def leaf_tf(doc_tokens, leaf):
    kind, val = leaf
    if kind == "WORD": return doc_tokens.count(val)
    # BUG: matches phrase if all words exist anywhere in doc instead of contiguous order
    return min(doc_tokens.count(w) for w in val)


def eval_ast(node, all_ids, leaf_matches):
    k = node[0]
    if k in ("WORD", "PHRASE"): return leaf_matches[node]
    if k == "NOT": return all_ids - eval_ast(node[1], all_ids, leaf_matches)
    if k == "AND": return eval_ast(node[1], all_ids, leaf_matches) & eval_ast(node[2], all_ids, leaf_matches)
    return eval_ast(node[1], all_ids, leaf_matches) | eval_ast(node[2], all_ids, leaf_matches)


def collect_leaves(node, under_not, all_leaves, pos_leaves):
    k = node[0]
    if k in ("WORD", "PHRASE"):
        all_leaves.add(node)
        if not under_not: pos_leaves.add(node)
    elif k == "NOT": collect_leaves(node[1], True, all_leaves, pos_leaves)
    else:
        collect_leaves(node[1], under_not, all_leaves, pos_leaves)
        collect_leaves(node[2], under_not, all_leaves, pos_leaves)


def parse_limit(s):
    if not s or not all("0" <= c <= "9" for c in s) or s[0] == "0": return None
    v = int(s)
    return v if 1 <= v <= 1000 else None


def main():
    args = sys.argv[1:]
    if not args: fail()
    cmd, docs = args[0], load_index()
    if cmd == "count":
        if len(args) != 1: fail()
        sys.stdout.write(f"{len(docs)}\n"); return
    if cmd in ("add", "put"):
        if len(args) != 3 or not ID_RE.match(args[1]) or (cmd == "add" and args[1] in docs): fail()
        docs[args[1]] = tokenize(args[2]); save_index(docs); sys.stdout.write("OK\n"); return
    if cmd == "del":
        if len(args) != 2 or not ID_RE.match(args[1]) or args[1] not in docs: fail()
        del docs[args[1]]; save_index(docs); sys.stdout.write("OK\n"); return
    if cmd == "search":
        if len(args) not in (2, 3): fail()
        limit = 10 if len(args) == 2 else parse_limit(args[2])
        if limit is None: fail()
        toks = lex_query(args[1])
        ast = Parser(toks).parse() if toks is not None else None
        if ast is None: fail()
        n = len(docs)
        if n == 0: return
        all_leaves, pos_leaves = set(), set()
        collect_leaves(ast, False, all_leaves, pos_leaves)
        tf_cache, leaf_matches = {}, {}
        for leaf in all_leaves:
            mset, tmap = set(), {}
            for doc_id, dtoks in docs.items():
                tf = leaf_tf(dtoks, leaf)
                if tf > 0: mset.add(doc_id); tmap[doc_id] = tf
            leaf_matches[leaf], tf_cache[leaf] = mset, tmap
        matched = eval_ast(ast, set(docs.keys()), leaf_matches)
        if not matched: return
        avgdl = sum(len(v) for v in docs.values()) / n
        sorted_pos = sorted(pos_leaves, key=lambda lf: (lf[0], lf[1] if lf[0] == "WORD" else " ".join(lf[1])))
        idfs = {lf: math.log((n - len(leaf_matches[lf]) + 0.5) / (len(leaf_matches[lf]) + 0.5) + 1.0) for lf in sorted_pos}
        scored = []
        for doc_id in matched:
            dl, score = len(docs[doc_id]), 0.0
            if avgdl > 0.0:
                db = K1 * (1.0 - B + B * dl / avgdl)
                for lf in sorted_pos:
                    tf = tf_cache[lf].get(doc_id, 0)
                    if tf > 0: score += idfs[lf] * (tf * (K1 + 1.0)) / (tf + db)
            scored.append((doc_id, score))
        scored.sort(key=cmp_to_key(lambda a, b: (-1 if a[1] > b[1] else 1) if abs(a[1] - b[1]) > 1e-9 else (-1 if a[0].encode() < b[0].encode() else (1 if a[0].encode() > b[0].encode() else 0))))
        for doc_id, _ in scored[:limit]: sys.stdout.write(doc_id + "\n")
        return
    fail()


if __name__ == "__main__":
    main()
