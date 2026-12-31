// link: sqlite3
#include "squid.h"
#include <sqlite3.h>

typedef struct {
    SqHandle h;
    SqLock lock;
    /// How often its holder has locked it: a transaction does so once, and the queries in it again.
    int depth;
    sqlite3 *db;
    sqlite3_stmt *cache[64];
} SqlDb;

static void sql_drop(SqHandle *h) {
    SqlDb *d = (void *)h;
    for (int i = 0; i < 64; i++) sqlite3_finalize(d->cache[i]);
    sqlite3_close(d->db);
    sq_lock_end(&d->lock);
    free(d);
}
static int sql_error(SqStr *msg, int code, const char *why) {
    sq_str_drop(*msg);
    *msg = sq_str_lossy(why, strlen(why));
    return code;
}
static SqHandle *sqx_sqlite__open(SqStr path, int64_t *code, SqStr *msg) {
    SqlDb *d = sq_handle_new(sizeof *d, sql_drop);
    sq_lock_init(&d->lock);
    char *p = sq_cstr(path);
    if (!p) {
        *code = sql_error(msg, SQLITE_CANTOPEN, "NUL in path");
        return &d->h;
    }
    // `lock` is enough: SQLite needs none of its own around each call.
    int rc = sqlite3_open_v2(p, &d->db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, NULL);
    free(p);
    if (!rc) rc = sqlite3_busy_timeout(d->db, 5000);
    if (!rc)
        rc = sqlite3_exec(d->db, "PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA synchronous=NORMAL", NULL,
                          NULL, NULL);
    if (rc) *code = sql_error(msg, rc, sqlite3_errmsg(d->db));
    return &d->h;
}
static void sqx_sqlite__lock(SqHandle *h) {
    sq_lock(&((SqlDb *)h)->lock);
    ((SqlDb *)h)->depth++;
}
static void sqx_sqlite__unlock(SqHandle *h) {
    if (!--((SqlDb *)h)->depth) sq_unlock(&((SqlDb *)h)->lock);
}
static int64_t sqx_sqlite__id(SqHandle *h) {
    sqx_sqlite__lock(h);
    int64_t id = sqlite3_last_insert_rowid(((SqlDb *)h)->db);
    sqx_sqlite__unlock(h);
    return id;
}
// Most recently used first. Statements own their SQL text.
static int sql_prepare(SqlDb *d, const char *sql, sqlite3_stmt **out, SqStr *msg) {
    int i = 0;
    sqlite3_stmt *s = NULL;
    for (; i < 64 && d->cache[i]; i++)
        if (!strcmp(sqlite3_sql(d->cache[i]), sql)) {
            s = d->cache[i];
            break;
        }
    if (!s) {
        const char *tail;
        int rc = sqlite3_prepare_v2(d->db, sql, -1, &s, &tail);
        if (rc) return rc;
        // Spaces and comments may follow.
        sqlite3_stmt *more = NULL;
        while (s && *tail && !more && !rc) rc = sqlite3_prepare_v2(d->db, tail, -1, &more, &tail);
        sqlite3_finalize(more);
        if (!s || more || rc) {
            sqlite3_finalize(s);
            return sql_error(msg, SQLITE_MISUSE, "expected one statement");
        }
        if (i == 64) sqlite3_finalize(d->cache[--i]);
    }
    memmove(d->cache + 1, d->cache, i * sizeof s);
    d->cache[0] = s;
    *out = s;
    return 0;
}
static int sql_bind(sqlite3_stmt *s, SqVec *params, const SqType *t) {
    if (sqlite3_bind_parameter_count(s) != sq_vec_len(params)) return SQLITE_RANGE;
    for (int64_t i = 0; i < sq_vec_len(params); i++) {
        char *v = params->data + i * t->size;
        int tag = *(int32_t *)v, j = (int)i + 1, rc;
        void *p = tag ? v + t->variants[tag].fields[0].offset : NULL;
        switch (tag) {
        case 0: rc = sqlite3_bind_null(s, j); break;
        case 1: rc = sqlite3_bind_int64(s, j, *(int64_t *)p); break;
        case 2: rc = sqlite3_bind_double(s, j, *(double *)p); break;
        case 3: {
            SqStr x = *(SqStr *)p;
            rc = sqlite3_bind_text64(s, j, x.ptr ? x.ptr : "", x.len, SQLITE_STATIC, SQLITE_UTF8);
            break;
        }
        default: {
            SqVec *x = *(SqVec **)p;
            rc = sqlite3_bind_blob64(s, j, x ? x->data : "", sq_vec_len(x), SQLITE_STATIC);
        }
        }
        if (rc) return rc;
    }
    return 0;
}
static bool sql_option(const SqType *t) {
    return t->kind == SQ_ENUM && !strncmp(t->name, "Option(", 7) && t->n == 2 && t->variants[0].n == 1 &&
           !t->variants[0].fields->boxed;
}
static bool sql_supported(const SqType *t, bool field) {
    if (sql_option(t)) t = t->variants[0].fields->type;
    if (t->kind == SQ_I64 || t->kind == SQ_F64 || t->kind == SQ_BOOL || t->kind == SQ_STR) return true;
    return field && ((t->kind >= SQ_I8 && t->kind <= SQ_U64) || (t->kind == SQ_VEC && t->elem->kind == SQ_U8));
}
static bool sql_cell(sqlite3_stmt *s, int i, const SqType *t, void *p) {
    int kind = sqlite3_column_type(s, i);
    if (sql_option(t)) {
        const SqField *f = t->variants[0].fields;

        if (kind == SQLITE_NULL) {
            *(int32_t *)p = 1;
            return true;
        }
        t = f->type;
        p = (char *)p + f->offset;
    }
    if (kind == SQLITE_TEXT && t->kind == SQ_STR) {
        const char *x = (const char *)sqlite3_column_text(s, i);
        if (!x) return false;
        int n = sqlite3_column_bytes(s, i);
        if (!memchr(x, 0, n)) {
            *(SqStr *)p = sq_str_lossy(x, n);
            return true;
        }
        SqStr b = SQ_LIT("");
        while (n) {
            const char *end = memchr(x, 0, n);
            int len = end ? (int)(end - x) : n;
            SqStr part = sq_str_lossy(x, len);
            sq_str_append(&b, part);
            sq_str_drop(part);
            if (!end) break;
            sq_str_append(&b, SQ_LIT("�"));
            x = end + 1;
            n -= len + 1;
        }
        *(SqStr *)p = b;
        return true;
    }
    if (kind == SQLITE_BLOB && t->kind == SQ_VEC && t->elem->kind == SQ_U8) {
        const void *x = sqlite3_column_blob(s, i);
        int n = sqlite3_column_bytes(s, i);
        if (!x && n) return false;
        *(SqVec **)p = sq_bytes_new(x, n);
        return true;
    }
    if ((kind == SQLITE_FLOAT || kind == SQLITE_INTEGER) && t->kind == SQ_F64) {
        *(double *)p = sqlite3_column_double(s, i);
        return true;
    }
    if (kind != SQLITE_INTEGER) return false;
    int64_t x = sqlite3_column_int64(s, i);
    switch (t->kind) {
    case SQ_BOOL: *(bool *)p = x != 0; return x == 0 || x == 1;
#define SQL_INT(K, T)                                                                                                \
    case K: return !__builtin_add_overflow(x, 0, (T *)p)
        SQL_INT(SQ_I8, int8_t);
        SQL_INT(SQ_I16, int16_t);
        SQL_INT(SQ_I32, int32_t);
        SQL_INT(SQ_I64, int64_t);
        SQL_INT(SQ_U8, uint8_t);
        SQL_INT(SQ_U16, uint16_t);
        SQL_INT(SQ_U32, uint32_t);
        SQL_INT(SQ_U64, uint64_t);
#undef SQL_INT
    default: return false;
    }
}
static int sql_field_error(SqStr *msg, const char *why, const char *field) {
    sql_error(msg, SQLITE_MISMATCH, why);
    sq_str_append(msg, (SqStr){0, field, (int64_t)strlen(field)});
    return SQLITE_MISMATCH;
}
static int sql_rows(sqlite3_stmt *s, const SqType *t, SqVec **rows, bool one, SqStr *msg) {
    bool record = t->kind == SQ_STRUCT;
    int cols[64], rc = sqlite3_step(s);
    if (rc != SQLITE_ROW && rc != SQLITE_DONE) return rc;
    int n = sqlite3_column_count(s);
    if (!record && n != 1) return sql_error(msg, SQLITE_MISMATCH, "expected a single column");
    if (!record && !sql_supported(t, false)) return sql_error(msg, SQLITE_MISMATCH, "expected a struct or scalar");
    if (record && t->n > 64) return sql_error(msg, SQLITE_TOOBIG, "at most 64 fields");
    uint64_t given = 0;
    if (record)
        for (int i = 0; i < t->n; i++) {
            cols[i] = -1;
            for (int j = 0; j < n; j++) {
                const char *name = sqlite3_column_name(s, j);
                if (!name) return SQLITE_NOMEM;
                if (!strcmp(name, t->fields[i].name)) {
                    if (!sql_supported(t->fields[i].type, true))
                        return sql_field_error(msg, t->fields[i].type->kind == SQ_ARRAY ? "a column needs a `Vec(u8)`, not an array: " : "unsupported field: ", t->fields[i].name);
                    cols[i] = j;
                    given |= UINT64_C(1) << i;
                    break;
                }
            }
        }
    do {
        sq_vec_own(rows, 1, t);
        char *p = (*rows)->data + (*rows)->len * t->size;
        memset(p, 0, t->size);
        if (record) {
            int32_t lack;
            if (!t->defaults(p, &given, &lack)) {
                for (int i = 0; i < lack; i++)
                    if (cols[i] < 0) sq_drop_as(t->fields[i].type, p + t->fields[i].offset);
                return sql_field_error(msg, "missing column: ", t->fields[lack].name);
            }
            for (int i = 0; i < t->n; i++) {
                const SqField *f = t->fields + i;
                if (cols[i] >= 0 && rc == SQLITE_ROW && !sql_cell(s, cols[i], f->type, p + f->offset)) {
                    for (int j = 0; j < t->n; j++)
                        if (cols[j] < 0 || j < i) sq_drop_as(t->fields[j].type, p + t->fields[j].offset);
                    return sql_field_error(msg, "wrong type or range: ", f->name);
                }
            }
            if (rc == SQLITE_DONE)
                for (int i = 0; i < t->n; i++)
                    if (cols[i] < 0) sq_drop_as(t->fields[i].type, p + t->fields[i].offset);
        } else if (rc == SQLITE_ROW && !sql_cell(s, 0, t, p))
            return sql_error(msg, SQLITE_MISMATCH, "wrong column type or range");
        if (rc == SQLITE_DONE) return 0;
        (*rows)->len++;
        if (one) return 0;
    } while ((rc = sqlite3_step(s)) == SQLITE_ROW);
    return rc == SQLITE_DONE ? 0 : rc;
}
static int64_t sqx_sqlite__run(SqHandle *h, SqStr sql, SqVec *params, int64_t mode, SqVec **rows, int64_t *changed,
                               SqStr *msg, const SqType *param, const SqType *t) {
    SqlDb *d = (void *)h;
    char *q = sq_cstr(sql);
    if (!q) return sql_error(msg, SQLITE_MISUSE, "NUL in SQL");
    sqx_sqlite__lock(h);
    sqlite3_stmt *s = NULL;
    int rc = mode == 1 ? sqlite3_exec(d->db, q, NULL, NULL, NULL) : sql_prepare(d, q, &s, msg);
    if (s) {
        rc = sql_bind(s, params, param);
        if (!rc && mode == 0) {
            int before = sqlite3_total_changes(d->db);
            do rc = sqlite3_step(s);
            while (rc == SQLITE_ROW);
            if (rc == SQLITE_DONE) {
                rc = 0;
                if (before != sqlite3_total_changes(d->db)) *changed = sqlite3_changes(d->db);
            }
        } else if (!rc)
            rc = sql_rows(s, t, rows, mode == 3, msg);
        int reset = sqlite3_reset(s);
        if (!rc) rc = reset;
        sqlite3_clear_bindings(s);
    }
    if (rc && !msg->len)
        sql_error(msg, rc, sqlite3_errcode(d->db) == rc ? sqlite3_errmsg(d->db) : sqlite3_errstr(rc));
    sqx_sqlite__unlock(h);
    free(q);
    return rc;
}
