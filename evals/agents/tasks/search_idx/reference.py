import json
import math
import os
import re
import sys
import unicodedata

INDEX_FILE = "search_idx.json"
ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")
K1 = 1.2
B = 0.75


def fail():
    sys.stdout.write("ERR\n")
    sys.exit(0)


def is_token_char(ch):
    cat = unicodedata.category(ch)
    return cat.startswith("L") or cat == "Nd"


def tokenize(text):
    tokens = []
    buf = []
    for ch in text:
        if is_token_char(ch):
            buf.append(ch.lower())
        else:
            if buf:
                tokens.append("".join(buf))
                buf = []
    if buf:
        tokens.append("".join(buf))
    return tokens


def load_index():
    if not os.path.exists(INDEX_FILE):
        return {}
    with open(INDEX_FILE, "r", encoding="utf-8") as f:
        return json.load(f)


def save_index(docs):
    tmp = f".{INDEX_FILE}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(docs, f, separators=(",", ":"), ensure_ascii=False)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, INDEX_FILE)


def lex_query(q):
    toks = []
    i, n = 0, len(q)
    while i < n:
        ch = q[i]
        if ch.isspace():
            i += 1
        elif ch == "(":
            toks.append(("LPAREN", "("))
            i += 1
        elif ch == ")":
            toks.append(("RPAREN", ")"))
            i += 1
        elif ch == '"':
            j = q.find('"', i + 1)
            if j < 0:
                return None
            words = tokenize(q[i + 1:j])
            if not words:
                return None
            toks.append(("PHRASE", tuple(words)))
            i = j + 1
        else:
            j = i
            while j < n and not q[j].isspace() and q[j] not in '()"':
                j += 1
            raw = q[i:j]
            i = j
            if raw in ("AND", "OR", "NOT"):
                toks.append((raw, raw))
            else:
                words = tokenize(raw)
                if len(words) != 1:
                    return None
                toks.append(("WORD", words[0]))
    return toks


class Parser:
    def __init__(self, toks):
        self.toks = toks
        self.i = 0

    def peek(self):
        return self.toks[self.i] if self.i < len(self.toks) else None

    def eat(self):
        t = self.toks[self.i]
        self.i += 1
        return t

    def parse(self):
        if not self.toks:
            return None
        node = self.parse_or()
        if node is None or self.i != len(self.toks):
            return None
        return node

    def parse_or(self):
        left = self.parse_and()
        if left is None:
            return None
        while self.peek() is not None and self.peek()[0] == "OR":
            self.eat()
            right = self.parse_and()
            if right is None:
                return None
            left = ("OR", left, right)
        return left

    def parse_and(self):
        left = self.parse_not()
        if left is None:
            return None
        while self.peek() is not None and self.peek()[0] == "AND":
            self.eat()
            right = self.parse_not()
            if right is None:
                return None
            left = ("AND", left, right)
        return left

    def parse_not(self):
        if self.peek() is not None and self.peek()[0] == "NOT":
            self.eat()
            sub = self.parse_not()
            return ("NOT", sub) if sub is not None else None
        return self.parse_primary()

    def parse_primary(self):
        t = self.peek()
        if t is None:
            return None
        if t[0] in ("WORD", "PHRASE"):
            self.eat()
            return t
        if t[0] == "LPAREN":
            self.eat()
            inner = self.parse_or()
            if inner is None or self.peek() is None or self.peek()[0] != "RPAREN":
                return None
            self.eat()
            return inner
        return None


def leaf_tf(doc_tokens, leaf):
    kind, val = leaf
    if kind == "WORD":
        return doc_tokens.count(val)
    k = len(val)
    if k > len(doc_tokens):
        return 0
    count = 0
    first = val[0]
    for idx in range(len(doc_tokens) - k + 1):
        if doc_tokens[idx] == first and tuple(doc_tokens[idx:idx + k]) == val:
            count += 1
    return count


def eval_ast(node, all_ids, docs, leaf_matches):
    kind = node[0]
    if kind in ("WORD", "PHRASE"):
        return leaf_matches[node]
    if kind == "NOT":
        return all_ids - eval_ast(node[1], all_ids, docs, leaf_matches)
    if kind == "AND":
        return eval_ast(node[1], all_ids, docs, leaf_matches) & eval_ast(node[2], all_ids, docs, leaf_matches)
    if kind == "OR":
        return eval_ast(node[1], all_ids, docs, leaf_matches) | eval_ast(node[2], all_ids, docs, leaf_matches)
    return set()


def collect_leaves(node, under_not, all_leaves, pos_leaves):
    kind = node[0]
    if kind in ("WORD", "PHRASE"):
        all_leaves.add(node)
        if not under_not:
            pos_leaves.add(node)
    elif kind == "NOT":
        collect_leaves(node[1], True, all_leaves, pos_leaves)
    else:
        collect_leaves(node[1], under_not, all_leaves, pos_leaves)
        collect_leaves(node[2], under_not, all_leaves, pos_leaves)


def parse_limit(s):
    if not s or not all("0" <= c <= "9" for c in s) or s[0] == "0":
        return None
    v = int(s)
    return v if 1 <= v <= 1000 else None


def main():
    args = sys.argv[1:]
    if not args:
        fail()
    cmd = args[0]
    docs = load_index()

    if cmd == "count":
        if len(args) != 1:
            fail()
        sys.stdout.write(f"{len(docs)}\n")
        return

    if cmd in ("add", "put"):
        if len(args) != 3:
            fail()
        doc_id, text = args[1], args[2]
        if not ID_RE.match(doc_id):
            fail()
        if cmd == "add" and doc_id in docs:
            fail()
        docs[doc_id] = tokenize(text)
        save_index(docs)
        sys.stdout.write("OK\n")
        return

    if cmd == "del":
        if len(args) != 2:
            fail()
        doc_id = args[1]
        if not ID_RE.match(doc_id) or doc_id not in docs:
            fail()
        del docs[doc_id]
        save_index(docs)
        sys.stdout.write("OK\n")
        return

    if cmd == "search":
        if len(args) not in (2, 3):
            fail()
        q = args[1]
        limit = 10
        if len(args) == 3:
            limit = parse_limit(args[2])
            if limit is None:
                fail()
        toks = lex_query(q)
        if toks is None:
            fail()
        ast = Parser(toks).parse()
        if ast is None:
            fail()
        n = len(docs)
        if n == 0:
            return
        all_leaves, pos_leaves = set(), set()
        collect_leaves(ast, False, all_leaves, pos_leaves)
        tf_cache = {}
        leaf_matches = {}
        for leaf in all_leaves:
            mset = set()
            tmap = {}
            for doc_id, dtoks in docs.items():
                tf = leaf_tf(dtoks, leaf)
                if tf > 0:
                    mset.add(doc_id)
                    tmap[doc_id] = tf
            leaf_matches[leaf] = mset
            tf_cache[leaf] = tmap

        matched = eval_ast(ast, set(docs.keys()), docs, leaf_matches)
        if not matched:
            return
        avgdl = sum(len(v) for v in docs.values()) / n
        sorted_pos = sorted(pos_leaves, key=lambda lf: (lf[0], lf[1] if lf[0] == "WORD" else " ".join(lf[1])))
        idfs = {}
        for leaf in sorted_pos:
            df = len(leaf_matches[leaf])
            idfs[leaf] = math.log((n - df + 0.5) / (df + 0.5) + 1.0)

        scored = []
        for doc_id in matched:
            dl = len(docs[doc_id])
            score = 0.0
            if avgdl > 0.0:
                denom_base = K1 * (1.0 - B + B * dl / avgdl)
                for leaf in sorted_pos:
                    tf = tf_cache[leaf].get(doc_id, 0)
                    if tf > 0:
                        score += idfs[leaf] * (tf * (K1 + 1.0)) / (tf + denom_base)
            scored.append((doc_id, score))

        # Sort by descending score (tolerance 1e-9), then ascending UTF-8 ID
        from functools import cmp_to_key

        def cmp_doc(a, b):
            if abs(a[1] - b[1]) > 1e-9:
                return -1 if a[1] > b[1] else 1
            ba, bb = a[0].encode("utf-8"), b[0].encode("utf-8")
            return -1 if ba < bb else (1 if ba > bb else 0)

        scored.sort(key=cmp_to_key(cmp_doc))
        for doc_id, _ in scored[:limit]:
            sys.stdout.write(doc_id + "\n")
        return

    fail()


if __name__ == "__main__":
    main()
