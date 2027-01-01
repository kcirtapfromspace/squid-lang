#include "squid.h"

// Preorder, with a jump past each subtree. This lets us resolve duplicate
// fields before applying defaults or checking the final value's type.
typedef struct {
    int64_t at, next;
    union {
        SqStr text;
        int64_t count;
        struct {
            uint64_t digits;
            int64_t len, scale; // -1 for integers, -2 for exponents
        } number;
    };
} JsonToken;

typedef struct {
    SqStr input, message, path;
    int64_t pos, count, cap;
    JsonToken *tokens;
    bool escaped;
    /// The type found to be `json.Value`, so that its names are compared once.
    const SqType *dynamic;
} Json;

static bool json_fail(Json *j, const char *message) {
    j->message = sq_str_z(message);
    return false;
}

static bool json_type_error(Json *j, const SqType *t) {
    sq_str_append(&j->message, SQ_LIT("cannot decode as "));
    sq_str_append(&j->message, sq_str_z(t->name));
    return false;
}

static void json_key_error(Json *j, SqStr key) {
    SqStr path = {0, "", 0};
    sq_str_append(&path, key);
    if (j->path.len && j->path.ptr[0] != '[') sq_str_append(&path, SQ_LIT("."));
    sq_str_append(&path, j->path);
    sq_str_drop(j->path);
    j->path = path;
}

static bool json_index_error(Json *j, int64_t index) {
    SqStr path = {0, "", 0};
    sq_str_append(&path, SQ_LIT("["));
    sq_show_i64(&path, index);
    sq_str_append(&path, SQ_LIT("]"));
    json_key_error(j, path);
    sq_str_drop(path);
    return false;
}

static int json_peek(Json *j) { return j->pos < j->input.len ? (unsigned char)j->input.ptr[j->pos] : -1; }

static bool json_take(Json *j, int c) {
    if (json_peek(j) != c) return false;
    j->pos++;
    return true;
}

static void json_space(Json *j) {
    const char *p = j->input.ptr;
    size_t i = j->pos, n = j->input.len;
    while (i < n && (p[i] == ' ' || p[i] == '\t' || p[i] == '\n' || p[i] == '\r')) i++;
    j->pos = i;
}

// A zero byte after XOR marks a delimiter. The same subtraction test
// with 32 instead of 1 catches controls. Check the final word bytewise.
static int64_t json_plain(SqStr s, int64_t start) {
    const uint64_t ones = UINT64_C(0x0101010101010101);
    size_t i = start, n = s.len;
    while (n - i >= 8) {
        uint64_t x;
        memcpy(&x, s.ptr + i, 8);
        uint64_t q = x ^ (ones * '"'), b = x ^ (ones * '\\');
        if ((((q - ones) & ~q) | ((b - ones) & ~b) | ((x - ones * 32) & ~x)) & (ones * 128)) break;
        i += 8;
    }
    while (i < n && (unsigned char)s.ptr[i] >= 32 && s.ptr[i] != '"' && s.ptr[i] != '\\') i++;
    return i;
}

static int json_hex(Json *j) {
    int n = 0;
    for (int i = 0; i < 4; i++) {
        int c = json_peek(j);
        if (c >= '0' && c <= '9')
            n = n * 16 + c - '0';
        else if (c >= 'a' && c <= 'f')
            n = n * 16 + c - 'a' + 10;
        else if (c >= 'A' && c <= 'F')
            n = n * 16 + c - 'A' + 10;
        else
            return -1;
        j->pos++;
    }
    return n;
}

static bool json_string(Json *j, SqStr *out) {
    int64_t start = ++j->pos;
    for (;;) {
        j->pos = json_plain(j->input, start);
        int c = json_peek(j);
        if (c < 32) return json_fail(j, c < 0 ? "unterminated string" : "control byte in string");
        SqStr part = {j->input.buf, j->input.ptr + start, j->pos - start};
        j->pos++;
        if (c == '"' && !out->len) {
            // Borrow until json_read or json_map retains the result.
            *out = part;
            return true;
        }
        j->escaped = true;
        sq_str_append(out, part);
        if (c == '"') return true;
        if (json_take(j, 'u')) {
            int u = json_hex(j);
            if (u >= 0xd800 && u < 0xdc00) {
                if (!json_take(j, '\\') || !json_take(j, 'u')) return json_fail(j, "missing low surrogate");
                int v = json_hex(j);
                if (v < 0xdc00 || v > 0xdfff) return json_fail(j, "expected low surrogate");
                u = 0x10000 + (u - 0xd800) * 1024 + v - 0xdc00;
            }
            if (u < 0 || (u >= 0xdc00 && u <= 0xdfff)) return json_fail(j, "invalid Unicode escape");
            SqStr ch = sqx_str_from_code((uint32_t)u);
            sq_str_append(out, ch);
            sq_str_drop(ch);
        } else {
            const char *esc = "\"\\/bfnrt";
            int e = json_peek(j);
            const char *p = e > 0 ? strchr(esc, e) : NULL;
            if (!p) return json_fail(j, "invalid escape");
            sq_str_append(out, (SqStr){0, "\"\\/\b\f\n\r\t" + (p - esc), 1});
            j->pos++;
        }
        start = j->pos;
    }
}

static bool json_digits(Json *j, uint64_t *digits) {
    const char *p = j->input.ptr;
    size_t i = j->pos, n = j->input.len;
    uint64_t m = *digits;
    while (i < n && (unsigned)(p[i] - '0') < 10) {
        m = m * 10 + (p[i] - '0');
        i++;
    }
    if (i == (size_t)j->pos) return json_fail(j, "expected digit");
    j->pos = i;
    *digits = m;
    return true;
}

static bool json_number(Json *j, JsonToken *a) {
    uint64_t digits = 0;
    int64_t scale = -1;
    json_take(j, '-');
    if (!json_take(j, '0') && !json_digits(j, &digits)) return false;
    if (json_take(j, '.')) {
        int64_t point = j->pos;
        if (!json_digits(j, &digits)) return false;
        scale = j->pos - point;
    }
    if (json_take(j, 'e') || json_take(j, 'E')) {
        if (!json_take(j, '-')) json_take(j, '+');
        if (!json_digits(j, &digits)) return false;
        scale = -2;
    }
    // Unsigned wrap is harmless: use the accumulator only for <= 19 digits.
    a->number.digits = digits;
    a->number.len = j->pos - a->at;
    a->number.scale = scale;
    return true;
}

static int64_t json_token(Json *j) {
    if (j->cap == j->count) {
        // The first guess is only that. A long text can be a single token.
        j->cap = j->cap ? j->cap * 2 : 16 + (j->input.len < 1 << 24 ? j->input.len : 1 << 24) / 16;
        j->tokens = sq_realloc_n(j->tokens, j->cap, sizeof(JsonToken));
    }
    int64_t i = j->count++;
    j->tokens[i] = (JsonToken){.at = j->pos, .next = i + 1};
    return i;
}

static bool json_scan(Json *j, int depth) {
    json_space(j);
    int64_t i = json_token(j);
    int c = json_peek(j);
    if (c == '"') return json_string(j, &j->tokens[i].text);
    if (c == '[' || c == '{') {
        if (depth == 200) return json_fail(j, "nesting exceeds 200");
        j->pos++;
        json_space(j);
        int end = c == '[' ? ']' : '}';
        j->tokens[i].count = 0;
        if (json_take(j, end)) return true;
        int64_t n = 0;
        for (;; n++) {
            if (c == '{') {
                if (json_peek(j) != '"') return json_fail(j, "expected quoted key");
                int64_t key = json_token(j);
                if (!json_string(j, &j->tokens[key].text)) return false;
                json_space(j);
                if (!json_take(j, ':')) return json_fail(j, "expected colon");
                if (!json_scan(j, depth + 1)) {
                    json_key_error(j, j->tokens[key].text);
                    return false;
                }
            } else if (!json_scan(j, depth + 1))
                return json_index_error(j, n);
            json_space(j);
            if (json_take(j, end)) break;
            if (!json_take(j, ',')) return json_fail(j, "expected comma or closing delimiter");
            if (c == '{') json_space(j);
        }
        j->tokens[i].count = n + 1;
        j->tokens[i].next = j->count;
        return true;
    }
    if (c == '-' || (c >= '0' && c <= '9')) {
        return json_number(j, j->tokens + i);
    } else {
        const char *word = c == 'n' ? "null" : c == 't' ? "true" : "false";
        while (*word)
            if (!json_take(j, *word++)) return json_fail(j, "expected JSON value");
    }
    return true;
}

static bool json_option(const SqType *t) {
    return t->kind == SQ_ENUM && t->n == 2 && !strncmp(t->name, "Option(", 7) && t->variants[0].n == 1 &&
           !t->variants[1].n;
}

static bool json_set(const SqType *t) {
    return t->kind == SQ_STRUCT && t->n == 1 && !strncmp(t->name, "HashSet(", 8) && !strcmp(t->fields[0].name, "_map") &&
           t->fields[0].type->kind == SQ_MAP && t->fields[0].type->value->kind == SQ_BOOL;
}

static bool json_dynamic(const SqType *t) {
    if (t->kind != SQ_ENUM || t->n != 7 || strcmp(t->name, "Value")) return false;
    const char *names[] = {"null", "bool", "int", "float", "str", "list", "object"};
    int kinds[] = {0, SQ_BOOL, SQ_I64, SQ_F64, SQ_STR, SQ_VEC, SQ_MAP};
    for (int i = 0; i < 7; i++) {
        const SqVariant *v = t->variants + i;
        if (strcmp(v->name, names[i]) || v->n != (i != 0) || (i && v->fields->type->kind != kinds[i]))
            return false;
    }
    return t->variants[5].fields->type->elem == t && t->variants[6].fields->type->value == t &&
           t->variants[6].fields->type->elem->kind == SQ_STR;
}

static SqStr json_name(const SqField *f) {
    SqStr name = sq_str_z(f->name);
    if (name.len && name.ptr[name.len - 1] == '_') name.len--;
    return name;
}

static bool json_integer(SqStr s, void *p, const SqType *t) {
    int64_t a;
    uint64_t b;
    if (t->kind <= SQ_I64) {
        if (!sq_parse_i(s, &a)) return false;
    } else if (!sq_parse_u(s, &b))
        return false;
    switch (t->kind) {
    case SQ_I8: return !__builtin_add_overflow(a, 0, (int8_t *)p);
    case SQ_I16: return !__builtin_add_overflow(a, 0, (int16_t *)p);
    case SQ_I32: return !__builtin_add_overflow(a, 0, (int32_t *)p);
    case SQ_I64: *(int64_t *)p = a; return true;
    case SQ_U8: return !__builtin_add_overflow(b, 0, (uint8_t *)p);
    case SQ_U16: return !__builtin_add_overflow(b, 0, (uint16_t *)p);
    case SQ_U32: return !__builtin_add_overflow(b, 0, (uint32_t *)p);
    case SQ_U64: *(uint64_t *)p = b; return true;
    default: return false;
    }
}

static void *json_slot(void *p, const SqField *f) {
    char *at = (char *)p + f->offset;
    if (!f->boxed) return at;
    SqHdr *box = sq_block(sq_box_size(f->type));
    box->rc = 1;
    memcpy(at, &box, sizeof box);
    return memset(box + 1, 0, f->type->size);
}

static bool json_read(Json *, int64_t, void *, const SqType *);

static bool json_struct(Json *j, int64_t i, void *p, const SqType *t) {
    // Where each field's value is, and after those a bit for each that has one.
    size_t words = ((size_t)t->n + 63) / 64, room = ((size_t)t->n + words) * sizeof(int64_t);
    int64_t local[66], *fields = t->n <= 64 ? local : sq_alloc(room);
    memset(fields, 0, room);
    uint64_t *given = (uint64_t *)fields + t->n;
    JsonToken *a = j->tokens;
    for (int64_t k = i + 1; k < a[i].next; k = a[k + 1].next) {
        for (int n = 0; n < t->n; n++) {
            const SqField *f = t->fields + n;
            if (*f->name != '_' && sq_str_eq(a[k].text, json_name(f))) {
                fields[n] = k + 1;
                break;
            }
        }
    }
    bool ok = true;
    for (int n = 0; n < t->n; n++) {
        const SqField *f = t->fields + n;
        if (fields[n]) {
            given[n / 64] |= UINT64_C(1) << n % 64;
            ok = json_read(j, fields[n], json_slot(p, f), f->type);
        }
        if (!ok) {
            json_key_error(j, json_name(f));
            break;
        }
    }
    int32_t lack = -1;
    bool whole = ok && t->defaults(p, given, &lack);
    if (fields != local) free(fields);
    if (!ok) return false;
    if (!whole) {
        j->pos = a[i].at;
        json_key_error(j, json_name(t->fields + lack));
        return json_fail(j, "missing required field");
    }
    return true;
}

static bool json_read_set(Json *j, int64_t i, SqMap **out, const SqType *t) {
    const SqType *key = t->elem, *value = t->value;
    JsonToken *a = j->tokens;
    int64_t n = a[i].count;
    if (!n) return true;
    char local[256];
    void *elem = key->size <= sizeof local ? local : sq_alloc(key->size);
    bool ok = true;
    int64_t idx = 0;
    for (int64_t k = i + 1; k < a[i].next; k = a[k].next, idx++) {
        memset(elem, 0, key->size);
        if (!json_read(j, k, elem, key)) {
            sq_drop_as(key, elem);
            ok = json_index_error(j, idx);
            break;
        }
        int64_t at = sq_map_get_or_zero(out, elem, key, value, n);
        *(bool *)sq_map_value(*out, at) = true;
        sq_drop_as(key, elem);
    }
    if (elem != local) free(elem);
    return ok;
}

static bool json_map(Json *j, int64_t i, SqMap **out, const SqType *t) {
    const SqType *key = t->elem, *value = t->value;
    if (key->kind != SQ_STR && (key->kind < SQ_I8 || key->kind > SQ_U64)) return json_type_error(j, key);
    JsonToken *a = j->tokens;
    int64_t n = a[i].count;
    if (!n) return true;
    int64_t local[32], *last = n <= 32 ? local : sq_alloc_n(n, sizeof(int64_t));
    bool ok = true;
    for (int64_t k = i + 1; k < a[i].next; k = a[k + 1].next) {
        SqStr name = a[k].text;
        union {
            int64_t s;
            uint64_t u;
        } number;
        void *slot = &number;
        if (key->kind == SQ_STR)
            slot = &name;
        else if (!json_integer(name, slot, key)) {
            j->pos = a[k].at;
            json_key_error(j, name);
            ok = json_type_error(j, key);
            break;
        }
        int64_t at = sq_map_get_or_zero(out, slot, key, value, n);
        last[at] = k;
    }
    for (int64_t k = 0; ok && k < sq_map_len(*out); k++) {
        ok = json_read(j, last[k] + 1, sq_map_value(*out, k), value);
        if (!ok) json_key_error(j, a[last[k]].text);
    }
    if (last != local) free(last);
    return ok;
}

static bool json_enum(Json *j, int64_t i, void *p, const SqType *t, int c) {
    JsonToken *a = j->tokens;
    if (json_option(t)) {
        if (c == 'n') {
            *(int32_t *)p = 1;
            return true;
        }
        const SqField *f = t->variants->fields;
        return json_read(j, i, json_slot(p, f), f->type);
    }
    bool obj = c == '{';
    if (obj ? a[i].next == i + 1 : c != '"') return json_type_error(j, t);
    SqStr name = a[i + obj].text;
    int64_t k = i + 2;
    if (obj)
        while (a[k].next < a[i].next) {
            k = a[k].next + 1;
            if (!sq_str_eq(name, a[k - 1].text)) return json_fail(j, "expected one variant");
        }
    for (int n = 0; n < t->n; n++) {
        const SqVariant *v = t->variants + n;
        if (!sq_str_eq(name, sq_str_z(v->name)) || obj != (v->n != 0)) continue;
        *(int32_t *)p = n;
        if (!obj) return true;
        if (v->n > 1) {
            if (j->input.ptr[a[k].at] != '[') return json_fail(j, "expected variant array");
            k++;
        }
        for (int z = 0; z < v->n; z++) {
            if (k >= a[i].next) return json_fail(j, "missing variant argument");
            const SqField *f = v->fields + z;
            if (!json_read(j, k, json_slot(p, f), f->type)) {
                if (v->n > 1) json_index_error(j, z);
                json_key_error(j, name);
                return false;
            }
            k = a[k].next;
        }
        return k == a[i].next || json_fail(j, "extra variant argument");
    }
    return json_type_error(j, t);
}

// Plain decimals with at most 19 digits fit in the scanner's accumulator.
// Use the same normalized powers of ten as sq_shortest. Leave ambiguous
// rounding, exponents and longer inputs to the general parser.
static bool json_decimal(const JsonToken *a, bool neg, double *out) {
    int64_t scale = a->number.scale;
    if (scale < 1 || a->number.len - neg - 1 > 19) return false;
    uint64_t m = a->number.digits;
    if (!m) {
        *out = neg ? -0.0 : 0.0;
        return true;
    }
    // ceil(log2(10^scale)), for scale 0..18 (at least one whole digit).
    static const int bits[] = {0, 4, 7, 10, 14, 17, 20, 24, 27, 30, 34, 37, 40, 44, 47, 50, 54, 57, 60};
    int shift = __builtin_clzll(m);
    uint64_t x = sq_decimal_product(m << shift, (int)scale);
    // Both factors are normalized, so x has 63 or 64 bits. Truncating
    // the reciprocal and product costs < 2 units total. A double discards
    // 10 or 11 bits: every rounding midpoint is a multiple of 512.
    if (((x + 2) & 511) <= 4) return false;
    // The reciprocal represents 10^-scale * 2^(63 + bits[scale]).
    double y = ldexp((double)x, 1 - shift - bits[scale]);
    *out = neg ? -y : y;
    return true;
}

static bool json_read(Json *j, int64_t i, void *p, const SqType *t) {
    JsonToken *a = j->tokens;
    j->pos = a[i].at;
    int c = j->input.ptr[j->pos];
    if (t == j->dynamic || json_dynamic(t)) {
        j->dynamic = t;
        int tag = c == 'n' ? 0 : c == 't' || c == 'f' ? 1 : c == '"' ? 4 : c == '[' ? 5 : c == '{' ? 6 : 3;
        if (!tag) return true;
        if (tag == 3 && a[i].number.scale == -1) {
            bool neg = c == '-';
            uint64_t m = a[i].number.digits;
            if (a[i].number.len - neg <= 19 && m <= (uint64_t)INT64_MAX + neg) {
                *(int32_t *)p = 2;
                *(int64_t *)json_slot(p, t->variants[2].fields) = neg ? (int64_t)(0 - m) : (int64_t)m;
                return true;
            }
        }
        *(int32_t *)p = tag;
        const SqField *f = t->variants[tag].fields;
        p = json_slot(p, f);
        t = f->type;
    }
    SqStr s = {0};
    bool number = c == '-' || (c >= '0' && c <= '9');
    if (number) s = (SqStr){0, j->input.ptr + j->pos, a[i].number.len};
    if (t->kind >= SQ_I8 && t->kind <= SQ_U64 && number && json_integer(s, p, t)) return true;
    switch (t->kind) {
    case SQ_UNIT:
        if (c == 'n') return true;
        break;
    case SQ_STR:
        if (c != '"') break;
        s = a[i].text;
        sq_str_retain(s);
        *(SqStr *)p = s;
        return true;
    case SQ_BOOL:
        if (c != 't' && c != 'f') break;
        *(bool *)p = c == 't';
        return true;
    case SQ_F64:
        if (!number) break;
        if (json_decimal(a + i, c == '-', p)) return true;
        if (s.len < 512) {
            if (sq_parse_f(s, p)) return true;
        } else {
            char *buf = sq_cstr(s);
            double x = strtod(buf, NULL);
            free(buf);
            if (isfinite(x)) {
                *(double *)p = x;
                return true;
            }
        }
        break;
    case SQ_VEC: {
        if (c != '[') break;
        SqVec *v = sq_vec_with(a[i].count, t->elem);
        *(SqVec **)p = v;
        for (int64_t k = i + 1; k < a[i].next; k = a[k].next) {
            void *at = v->data + v->len++ * t->elem->size;
            memset(at, 0, t->elem->size);
            if (!json_read(j, k, at, t->elem)) return json_index_error(j, v->len - 1);
        }
        return true;
    }
    case SQ_ARRAY: {
        if (c != '[') break;
        if (a[i].count != t->n) {
            sq_str_append(&j->message, SQ_LIT("expected "));
            sq_show_i64(&j->message, t->n);
            sq_str_append(&j->message, t->n == 1 ? SQ_LIT(" element, found ") : SQ_LIT(" elements, found "));
            sq_show_i64(&j->message, a[i].count);
            return false;
        }
        int64_t n = 0;
        for (int64_t k = i + 1; k < a[i].next; k = a[k].next, n++)
            if (!json_read(j, k, (char *)p + n * t->elem->size, t->elem)) return json_index_error(j, n);
        return true;
    }
    case SQ_MAP:
        if (c == '{') return json_map(j, i, p, t);
        break;
    case SQ_STRUCT:
        if (json_set(t)) {
            if (c == '[') return json_read_set(j, i, (SqMap **)((char *)p + t->fields[0].offset), t->fields[0].type);
            break;
        }
        if (c == '{') return json_struct(j, i, p, t);
        break;
    case SQ_ENUM: return json_enum(j, i, p, t, c);
    }
    return json_type_error(j, t);
}

static int64_t sqx_json__decode(SqStr text, SqVec **out, SqStr *msg, SqStr *path, const SqType *t) {
    Json j = {.input = text};
    if (json_scan(&j, 0)) {
        json_space(&j);
        if (j.pos != text.len)
            json_fail(&j, "trailing input");
        else {
            sq_vec_own(out, 1, t);
            void *p = (*out)->data + (*out)->len * t->size;
            memset(p, 0, t->size);
            if (json_read(&j, 0, p, t)) {
                (*out)->len++;
                j.pos = -1;
            } else
                sq_drop_as(t, p);
        }
    }
    if (j.escaped) {
        for (int64_t i = 0; i < j.count; i++) {
            int64_t at = j.tokens[i].at;
            if (at < text.len && text.ptr[at] == '"' && j.tokens[i].text.buf != text.buf)
                sq_str_drop(j.tokens[i].text);
        }
    }
    free(j.tokens);
    sq_str_drop(*msg);
    sq_str_drop(*path);
    *msg = j.message;
    *path = j.path;
    return j.pos;
}

typedef struct {
    SqStr out;
    bool pretty;
    const char *error;
    const SqType *dynamic;
} JsonWriter;

static void json_char(JsonWriter *w, char c) {
    SqStrBuf *b = (SqStrBuf *)w->out.buf;
    if (b && w->out.len < b->cap)
        sq_str_data(b)[w->out.len] = c;
    else
        *sq_str_grow(&w->out, 1) = c;
    w->out.len++;
}

static void json_quote(JsonWriter *w, SqStr s) {
    int64_t i = json_plain(s, 0);
    if (i == s.len && i <= INT64_MAX - 2) {
        char *dst = sq_str_grow(&w->out, i + 2);
        dst[0] = '"';
        if (i) memcpy(dst + 1, s.ptr, (size_t)i);
        dst[i + 1] = '"';
        w->out.len += i + 2;
        return;
    }
    json_char(w, '"');
    int64_t start = 0;
    while (i < s.len) {
        unsigned char c = s.ptr[i];
        sq_str_append(&w->out, (SqStr){0, s.ptr + start, i - start});
        start = i + 1;
        json_char(w, '\\');
        static const char brief[32] = {['\b'] = 'b', ['\t'] = 't', ['\n'] = 'n', ['\f'] = 'f', ['\r'] = 'r'};
        if (c >= 32)
            json_char(w, c);
        else if (brief[c])
            json_char(w, brief[c]);
        else {
            const char *hex = "0123456789abcdef";
            sq_str_append(&w->out, SQ_LIT("u00"));
            json_char(w, hex[c >> 4]);
            json_char(w, hex[c & 15]);
        }
        i = json_plain(s, start);
    }
    if (start < s.len) sq_str_append(&w->out, (SqStr){0, s.ptr + start, s.len - start});
    json_char(w, '"');
}

static void json_line(JsonWriter *w, int depth, bool comma) {
    if (comma) json_char(w, ',');
    if (!w->pretty) return;
    json_char(w, '\n');
    if (depth) {
        memset(sq_str_grow(&w->out, depth * 2), ' ', depth * 2);
        w->out.len += depth * 2;
    }
}

static void json_colon(JsonWriter *w) {
    json_char(w, ':');
    if (w->pretty) json_char(w, ' ');
}

static void json_write(JsonWriter *w, const void *p, const SqType *t, int depth) {
    if (w->error) return;
    while (t->kind == SQ_ENUM) {
        const SqVariant *v = t->variants + *(const int32_t *)p;
        bool dynamic = t == w->dynamic || json_dynamic(t);
        if (dynamic) w->dynamic = t;
        if (dynamic || json_option(t)) {
            if (!v->n) return sq_str_append(&w->out, SQ_LIT("null"));
            p = sq_field(p, v->fields);
            t = v->fields->type;
            continue;
        }
        if (!v->n) return json_quote(w, sq_str_z(v->name));
        break;
    }
    if (t->kind == SQ_UNIT || (t->kind == SQ_F64 && !isfinite(*(const double *)p)))
        return sq_str_append(&w->out, SQ_LIT("null"));
    if (t->kind <= SQ_F64) return sq_show(&w->out, p, t, false);
    if (t->kind == SQ_STR) return json_quote(w, *(const SqStr *)p);
    if (depth >= 200) {
        w->error = "nesting exceeds 200";
        return;
    }
    bool is_set = json_set(t);
    bool array = t->kind == SQ_VEC || t->kind == SQ_ARRAY || is_set;
    json_char(w, array ? '[' : '{');
    int64_t count = 0;
    if (is_set) {
        const SqType *mt = t->fields[0].type;
        SqMap *m = *(SqMap *const *)sq_field(p, t->fields);
        for (int64_t i = 0; i < sq_map_len(m); i++) {
            json_line(w, depth + 1, count++ != 0);
            json_write(w, sq_map_key(m, i), mt->elem, depth + 1);
        }
    } else if (array) {
        const SqVec *v = t->kind == SQ_VEC ? *(SqVec *const *)p : NULL;
        const char *data = v ? v->data : p;
        int64_t n = v ? v->len : t->n;
        for (int64_t i = 0; i < n; i++) {
            json_line(w, depth + 1, count++ != 0);
            json_write(w, data + i * t->elem->size, t->elem, depth + 1);
        }
    } else if (t->kind == SQ_MAP) {
        SqMap *m = *(SqMap *const *)p;
        if (t->elem->kind != SQ_STR && (t->elem->kind < SQ_I8 || t->elem->kind > SQ_U64)) {
            w->error = t->elem->name;
            return;
        }
        for (int64_t i = 0; i < sq_map_len(m); i++) {
            json_line(w, depth + 1, count++ != 0);
            if (t->elem->kind == SQ_STR)
                json_quote(w, *(SqStr *)sq_map_key(m, i));
            else {
                json_char(w, '"');
                sq_show(&w->out, sq_map_key(m, i), t->elem, false);
                json_char(w, '"');
            }
            json_colon(w);
            json_write(w, sq_map_value(m, i), t->value, depth + 1);
        }
    } else if (t->kind == SQ_STRUCT) {
        for (int n = 0; n < t->n; n++) {
            const SqField *f = t->fields + n;
            if (*f->name == '_') continue;
            json_line(w, depth + 1, count++ != 0);
            json_quote(w, json_name(f));
            json_colon(w);
            json_write(w, sq_field(p, f), f->type, depth + 1);
        }
    } else if (t->kind == SQ_ENUM) {
        const SqVariant *v = t->variants + *(const int32_t *)p;
        count = 1;
        json_line(w, depth + 1, false);
        json_quote(w, sq_str_z(v->name));
        json_colon(w);
        bool many = v->n > 1;
        if (many && depth == 199) {
            w->error = "nesting exceeds 200";
            return;
        }
        if (many) json_char(w, '[');
        for (int n = 0; n < v->n; n++) {
            if (many) json_line(w, depth + 2, n != 0);
            const SqField *f = v->fields + n;
            json_write(w, sq_field(p, f), f->type, depth + 1 + many);
        }
        if (many) {
            json_line(w, depth + 1, false);
            json_char(w, ']');
        }
    } else
        w->error = t->name;
    if (count) json_line(w, depth, false);
    json_char(w, array ? ']' : '}');
}

static SqStr sqx_json__encode(const void *p, bool pretty, const SqType *t) {
    JsonWriter w = {.pretty = pretty};
    json_write(&w, p, t, 0);
    if (!w.error) return w.out;
    sq_str_drop(w.out);
    return sq_str_concat(SQ_LIT("cannot encode JSON: "), sq_str_z(w.error));
}
