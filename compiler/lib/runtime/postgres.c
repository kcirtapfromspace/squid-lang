// link: pq
#include "squid.h"
#include <fcntl.h>
#include <poll.h>

// ---- libpq declarations (no header needed)

typedef unsigned int PgOid;
typedef struct pg_conn PGconn;
typedef struct pg_result PGresult;
typedef struct pgNotify {
    char *relname;
    int be_pid;
    char *extra;
    struct pgNotify *next;
} PGnotify;

enum { PG_CONN_OK = 0, PG_CONN_BAD = 1 };
enum {
    PG_RES_EMPTY_QUERY = 0,
    PG_RES_COMMAND_OK = 1,
    PG_RES_TUPLES_OK = 2,
    PG_RES_COPY_OUT = 3,
    PG_RES_COPY_IN = 4,
    PG_RES_BAD_RESPONSE = 5,
    PG_RES_NONFATAL_ERROR = 6,
    PG_RES_FATAL_ERROR = 7,
    PG_RES_COPY_BOTH = 8
};
enum { PG_TRANS_IDLE = 0, PG_TRANS_ACTIVE = 1, PG_TRANS_INTRANS = 2, PG_TRANS_INERROR = 3, PG_TRANS_UNKNOWN = 4 };
enum { PG_POLL_FAILED = 0, PG_POLL_READING = 1, PG_POLL_WRITING = 2, PG_POLL_OK = 3 };

enum {
    PG_OID_BOOL = 16,
    PG_OID_BYTEA = 17,
    PG_OID_INT8 = 20,
    PG_OID_INT2 = 21,
    PG_OID_INT4 = 23,
    PG_OID_TEXT = 25,
    PG_OID_OID = 26,
    PG_OID_JSON = 114,
    PG_OID_FLOAT4 = 700,
    PG_OID_FLOAT8 = 701,
    PG_OID_NUMERIC = 1700,
    PG_OID_BOOL_ARR = 1000,
    PG_OID_BYTEA_ARR = 1001,
    PG_OID_CHAR_ARR = 1002,
    PG_OID_NAME_ARR = 1003,
    PG_OID_INT2_ARR = 1005,
    PG_OID_INT4_ARR = 1007,
    PG_OID_TEXT_ARR = 1009,
    PG_OID_BPCHAR_ARR = 1014,
    PG_OID_VARCHAR_ARR = 1015,
    PG_OID_INT8_ARR = 1016,
    PG_OID_FLOAT4_ARR = 1021,
    PG_OID_FLOAT8_ARR = 1022,
    PG_OID_OID_ARR = 1028,
    PG_OID_JSON_ARR = 199,
    PG_OID_TIMESTAMP_ARR = 1115,
    PG_OID_DATE_ARR = 1182,
    PG_OID_TIMESTAMPTZ_ARR = 1185,
    PG_OID_NUMERIC_ARR = 1231,
    PG_OID_UUID_ARR = 2951,
    PG_OID_JSONB_ARR = 3807
};

extern PGconn *PQconnectStart(const char *conninfo);
extern int PQconnectPoll(PGconn *conn);
extern void PQfinish(PGconn *conn);
extern int PQstatus(const PGconn *conn);
extern int PQtransactionStatus(const PGconn *conn);
extern char *PQerrorMessage(const PGconn *conn);
extern int PQsocket(const PGconn *conn);
extern int PQsetClientEncoding(PGconn *conn, const char *encoding);
extern void *PQsetNoticeReceiver(PGconn *conn, void (*proc)(void *, const PGresult *), void *arg);
extern PGresult *PQexec(PGconn *conn, const char *query);
extern PGresult *PQexecParams(PGconn *conn, const char *command, int nParams, const PgOid *paramTypes,
                              const char *const *paramValues, const int *paramLengths, const int *paramFormats,
                              int resultFormat);
extern PGresult *PQprepare(PGconn *conn, const char *stmtName, const char *query, int nParams,
                           const PgOid *paramTypes);
extern PGresult *PQexecPrepared(PGconn *conn, const char *stmtName, int nParams, const char *const *paramValues,
                                const int *paramLengths, const int *paramFormats, int resultFormat);
extern int PQresultStatus(const PGresult *res);
extern char *PQresultErrorMessage(const PGresult *res);
extern char *PQresultErrorField(const PGresult *res, int fieldcode);
extern int PQntuples(const PGresult *res);
extern int PQnfields(const PGresult *res);
extern char *PQfname(const PGresult *res, int field_num);
extern PgOid PQftype(const PGresult *res, int field_num);
extern char *PQcmdTuples(PGresult *res);
extern char *PQgetvalue(const PGresult *res, int tup_num, int field_num);
extern int PQgetlength(const PGresult *res, int tup_num, int field_num);
extern int PQgetisnull(const PGresult *res, int tup_num, int field_num);
extern void PQclear(PGresult *res);
extern int PQconsumeInput(PGconn *conn);
extern PGnotify *PQnotifies(PGconn *conn);
extern void PQfreemem(void *ptr);
extern char *PQescapeIdentifier(PGconn *conn, const char *str, size_t len);
extern unsigned char *PQunescapeBytea(const unsigned char *strtext, size_t *retbuflen);

// ---- timing and errors

static void pg_cond_init(pthread_cond_t *c) {
#ifdef __APPLE__
    pthread_cond_init(c, 0);
#else
    pthread_condattr_t a;
    pthread_condattr_init(&a);
    pthread_condattr_setclock(&a, CLOCK_MONOTONIC);
    pthread_cond_init(c, &a);
    pthread_condattr_destroy(&a);
#endif
}

static bool pg_cond_wait(pthread_cond_t *c, pthread_mutex_t *lock, double until) {
#ifdef __APPLE__
    double t = until - sq_seconds();
    if (t <= 0) return false;
#else
    double t = until;
#endif
    struct timespec ts = {(time_t)t, (long)((t - floor(t)) * 1e9)};
#ifdef __APPLE__
    return pthread_cond_timedwait_relative_np(c, lock, &ts) != ETIMEDOUT;
#else
    return pthread_cond_timedwait(c, lock, &ts) != ETIMEDOUT;
#endif
}

static void pg_set_err(SqStr *code, SqStr *msg, const char *sqlstate, const char *why) {
    sq_str_drop(*code);
    sq_str_drop(*msg);
    *code = sqlstate && *sqlstate ? sq_str_lossy(sqlstate, (int64_t)strlen(sqlstate)) : SQ_LIT("");
    size_t n = why ? strlen(why) : 0;
    while (n > 0 && (why[n - 1] == '\n' || why[n - 1] == '\r')) n--;
    *msg = n ? sq_str_lossy(why, (int64_t)n) : SQ_LIT("database error");
}

static void pg_col_err(SqStr *code, SqStr *msg, const char *why, const char *col) {
    pg_set_err(code, msg, "", why);
    if (col && *col) {
        SqStr name = sq_str_lossy(col, (int64_t)strlen(col));
        sq_str_append(msg, name);
        sq_str_drop(name);
    }
}

static void pg_res_err(PGconn *conn, const PGresult *res, SqStr *code, SqStr *msg) {
    const char *state = res ? PQresultErrorField(res, 'C') : NULL;
    const char *primary = res ? PQresultErrorField(res, 'M') : NULL;
    const char *detail = res ? PQresultErrorField(res, 'D') : NULL;
    if (primary && *primary) {
        pg_set_err(code, msg, state, primary);
        if (detail && *detail) {
            sq_str_append(msg, SQ_LIT(": "));
            SqStr d = sq_str_lossy(detail, (int64_t)strlen(detail));
            sq_str_append(msg, d);
            sq_str_drop(d);
        }
        if (state && (!strcmp(state, "42P18") || !strcmp(state, "42725")))
            sq_str_append(msg, SQ_LIT(" (add a cast such as $1::bigint or $1::text)"));
        return;
    }
    const char *m = res ? PQresultErrorMessage(res) : NULL;
    if (!m || !*m) m = conn ? PQerrorMessage(conn) : "database error";
    pg_set_err(code, msg, state, m);
}

static bool pg_state_broken(const char *state) {
    if (!state) return false;
    return !strncmp(state, "08", 2) || !strncmp(state, "57P0", 4);
}

static bool pg_conn_dead(PGconn *c, const PGresult *res) {
    if (!c || PQstatus(c) != PG_CONN_OK) return true;
    return res && pg_state_broken(PQresultErrorField(res, 'C'));
}

// ---- connections and prepared statement cache

enum { PG_CACHE_MAX = 64 };

typedef struct {
    char *sql;
    PgOid *types;
    int nparams;
    char name[24];
} PgStmt;

typedef struct PgConn {
    PGconn *conn;
    PgStmt cache[PG_CACHE_MAX];
    int ncache;
    // Names evicted during a transaction; deallocated once the connection is idle.
    char **dealloc;
    int ndealloc, cap_dealloc;
    uint64_t next_stmt;
    struct PgConn *next_idle;
} PgConn;

typedef struct PgPool {
    SqHandle h;
    char *url;
    int max_conns;
    double wait;
    bool prepared;
    pthread_mutex_t lock;
    pthread_cond_t avail;
    PgConn *idle;
    int total;
} PgPool;

typedef struct PgTx {
    PgPool *pool;
    PgConn *slot;
    int depth;
    struct PgTx *next;
} PgTx;

static _Thread_local PgTx *pg_tx_head = NULL;

static void pg_no_notice(void *arg SQ_UNUSED, const PGresult *res SQ_UNUSED) {}

static void pg_stmt_free(PgStmt *s) {
    free(s->sql);
    free(s->types);
    memset(s, 0, sizeof *s);
}

static void pg_defer_dealloc(PgConn *slot, const char *name) {
    if (slot->ndealloc == slot->cap_dealloc) {
        int cap = slot->cap_dealloc ? slot->cap_dealloc * 2 : 8;
        slot->dealloc = sq_realloc(slot->dealloc, (size_t)cap * sizeof(char *));
        slot->cap_dealloc = cap;
    }
    size_t n = strlen(name) + 1;
    char *copy = sq_alloc(n);
    memcpy(copy, name, n);
    slot->dealloc[slot->ndealloc++] = copy;
}

static void pg_flush_dealloc(PgConn *slot) {
    if (!slot->ndealloc || !slot->conn || PQstatus(slot->conn) != PG_CONN_OK ||
        PQtransactionStatus(slot->conn) != PG_TRANS_IDLE)
        return;
    for (int i = 0; i < slot->ndealloc; i++) {
        char q[48];
        snprintf(q, sizeof q, "DEALLOCATE %s", slot->dealloc[i]);
        PGresult *r = PQexec(slot->conn, q);
        PQclear(r);
        free(slot->dealloc[i]);
    }
    slot->ndealloc = 0;
}

static PgStmt *pg_cache_find(PgConn *slot, const char *sql, int nparams, const PgOid *types) {
    for (int i = 0; i < slot->ncache; i++) {
        PgStmt *s = &slot->cache[i];
        if (s->nparams == nparams && !strcmp(s->sql, sql) &&
            (nparams == 0 || !memcmp(s->types, types, (size_t)nparams * sizeof(PgOid)))) {
            if (i > 0) {
                PgStmt hit = *s;
                memmove(slot->cache + 1, slot->cache, (size_t)i * sizeof(PgStmt));
                slot->cache[0] = hit;
            }
            return &slot->cache[0];
        }
    }
    return NULL;
}

static void pg_cache_remove(PgConn *slot, int idx, bool dealloc_server) {
    if (dealloc_server) pg_defer_dealloc(slot, slot->cache[idx].name);
    pg_stmt_free(&slot->cache[idx]);
    if (idx + 1 < slot->ncache)
        memmove(slot->cache + idx, slot->cache + idx + 1, (size_t)(slot->ncache - idx - 1) * sizeof(PgStmt));
    slot->ncache--;
    if (dealloc_server) pg_flush_dealloc(slot);
}

static PgStmt *pg_cache_put(PgConn *slot, const char *sql, int nparams, const PgOid *types, const char *name) {
    if (slot->ncache == PG_CACHE_MAX) pg_cache_remove(slot, PG_CACHE_MAX - 1, true);
    if (slot->ncache > 0) memmove(slot->cache + 1, slot->cache, (size_t)slot->ncache * sizeof(PgStmt));
    slot->ncache++;
    PgStmt *s = &slot->cache[0];
    size_t slen = strlen(sql) + 1;
    s->sql = sq_alloc(slen);
    memcpy(s->sql, sql, slen);
    s->nparams = nparams;
    s->types = nparams ? sq_alloc((size_t)nparams * sizeof(PgOid)) : NULL;
    if (nparams) memcpy(s->types, types, (size_t)nparams * sizeof(PgOid));
    snprintf(s->name, sizeof s->name, "%s", name);
    return s;
}

static void pg_conn_free(PgConn *slot) {
    if (!slot) return;
    for (int i = 0; i < slot->ncache; i++) pg_stmt_free(&slot->cache[i]);
    for (int i = 0; i < slot->ndealloc; i++) free(slot->dealloc[i]);
    free(slot->dealloc);
    if (slot->conn) PQfinish(slot->conn);
    free(slot);
}

static PGconn *pg_dial(const char *url, double until, SqStr *code, SqStr *msg) {
    PGconn *c = PQconnectStart(url);
    if (!c) {
        pg_set_err(code, msg, "", "out of memory");
        return NULL;
    }
    if (PQstatus(c) == PG_CONN_BAD) {
        pg_set_err(code, msg, "", PQerrorMessage(c));
        PQfinish(c);
        return NULL;
    }
    int status = PG_POLL_WRITING;
    while (status != PG_POLL_OK && status != PG_POLL_FAILED) {
        int fd = PQsocket(c);
        if (fd >= 0) {
            double left = until - sq_seconds();
            if (left <= 0) {
                pg_set_err(code, msg, "", "timed out connecting to PostgreSQL");
                PQfinish(c);
                return NULL;
            }
            int ms = left > 1e6 ? 1000000 : (int)ceil(left * 1000);
            struct pollfd pfd = {fd, (short)(status == PG_POLL_READING ? POLLIN : POLLOUT), 0};
            int r = poll(&pfd, 1, ms);
            if (r < 0 && errno == EINTR) continue;
            if (r == 0) {
                pg_set_err(code, msg, "", "timed out connecting to PostgreSQL");
                PQfinish(c);
                return NULL;
            }
            if (r < 0) {
                pg_set_err(code, msg, "", strerror(errno));
                PQfinish(c);
                return NULL;
            }
        }
        status = PQconnectPoll(c);
    }
    if (status != PG_POLL_OK || PQstatus(c) != PG_CONN_OK) {
        pg_set_err(code, msg, "", PQerrorMessage(c));
        PQfinish(c);
        return NULL;
    }
    int fd = PQsocket(c);
    if (fd >= 0) fcntl(fd, F_SETFD, FD_CLOEXEC);
    PQsetNoticeReceiver(c, pg_no_notice, NULL);
    if (PQsetClientEncoding(c, "UTF8") != 0) {
        pg_set_err(code, msg, "", PQerrorMessage(c));
        PQfinish(c);
        return NULL;
    }
    return c;
}

static PgConn *pg_connect(const char *url, double until, SqStr *code, SqStr *msg) {
    PGconn *c = pg_dial(url, until, code, msg);
    if (!c) return NULL;
    PgConn *slot = calloc(1, sizeof *slot);
    if (!slot) {
        PQfinish(c);
        sq_trap(0, "out of memory");
    }
    slot->conn = c;
    return slot;
}

/// Checks whether a pooled idle connection is still open before sending a query on it.
static bool pg_conn_alive(PgConn *slot) {
    PGconn *c = slot->conn;
    if (!c || PQstatus(c) != PG_CONN_OK || PQtransactionStatus(c) != PG_TRANS_IDLE) return false;
    int fd = PQsocket(c);
    if (fd < 0) return false;
    struct pollfd pfd = {fd, POLLIN | POLLERR | POLLHUP, 0};
    int r;
    do r = poll(&pfd, 1, 0);
    while (r < 0 && errno == EINTR);
    if (r < 0) return false;
    if (r == 0) return true;
    if (!PQconsumeInput(c) || PQstatus(c) != PG_CONN_OK) return false;
    PGresult *res = PQexec(c, "");
    bool ok = res && PQresultStatus(res) == PG_RES_EMPTY_QUERY && PQstatus(c) == PG_CONN_OK;
    PQclear(res);
    return ok;
}

// ---- pool

static void pg_pool_drop(SqHandle *h) {
    PgPool *p = (PgPool *)h;
    PgConn *c = p->idle;
    while (c) {
        PgConn *next = c->next_idle;
        pg_conn_free(c);
        c = next;
    }
    free(p->url);
    pthread_cond_destroy(&p->avail);
    pthread_mutex_destroy(&p->lock);
    free(p);
}

static void pg_return(PgPool *p, PgConn *slot, bool healthy) {
    if (healthy) {
        pg_flush_dealloc(slot);
        healthy = slot->conn && PQstatus(slot->conn) == PG_CONN_OK &&
                  PQtransactionStatus(slot->conn) == PG_TRANS_IDLE;
    }
    if (!healthy) {
        pg_conn_free(slot);
        pthread_mutex_lock(&p->lock);
        p->total--;
        pthread_cond_signal(&p->avail);
        pthread_mutex_unlock(&p->lock);
        return;
    }
    pthread_mutex_lock(&p->lock);
    slot->next_idle = p->idle;
    p->idle = slot;
    pthread_cond_signal(&p->avail);
    pthread_mutex_unlock(&p->lock);
}

static bool pg_borrow(PgPool *p, PgConn **out, bool *is_fresh, SqStr *code, SqStr *msg) {
    double now = sq_seconds();
    double until = now + (p->wait < 3e7 ? p->wait : 3e7);
    double dial_until = p->wait > 0 ? until : now + 30.0;
    pthread_mutex_lock(&p->lock);
    for (;;) {
        if (p->idle) {
            PgConn *slot = p->idle;
            p->idle = slot->next_idle;
            slot->next_idle = NULL;
            pthread_mutex_unlock(&p->lock);
            if (pg_conn_alive(slot)) {
                *out = slot;
                *is_fresh = false;
                return true;
            }
            pg_conn_free(slot);
            pthread_mutex_lock(&p->lock);
            p->total--;
            pthread_cond_signal(&p->avail);
            continue;
        }
        if (p->total < p->max_conns) {
            p->total++;
            pthread_mutex_unlock(&p->lock);
            PgConn *slot = pg_connect(p->url, dial_until, code, msg);
            if (!slot) {
                pthread_mutex_lock(&p->lock);
                p->total--;
                pthread_cond_signal(&p->avail);
                pthread_mutex_unlock(&p->lock);
                return false;
            }
            *out = slot;
            *is_fresh = true;
            return true;
        }
        if (!pg_cond_wait(&p->avail, &p->lock, until)) {
            pthread_mutex_unlock(&p->lock);
            pg_set_err(code, msg, "", "timed out waiting for a database connection");
            return false;
        }
    }
}

static PgTx *pg_tx_find(PgPool *p) {
    for (PgTx *tx = pg_tx_head; tx; tx = tx->next)
        if (tx->pool == p) return tx;
    return NULL;
}

static void pg_tx_pop(PgPool *p, PgTx *target) {
    PgTx **cur = &pg_tx_head;
    while (*cur) {
        if (*cur == target && (*cur)->pool == p) {
            *cur = target->next;
            free(target);
            return;
        }
        cur = &(*cur)->next;
    }
}

static SqHandle *sqx_postgres__open(SqStr url, int64_t connections, double wait, bool prepared, SqStr *code,
                                    SqStr *msg) {
    if (connections < 1 || connections > 10000) {
        pg_set_err(code, msg, "", "connections must be between 1 and 10000");
        return NULL;
    }
    if (isnan(wait) || isinf(wait) || wait < 0) {
        pg_set_err(code, msg, "", "wait must be a non-negative finite number");
        return NULL;
    }
    char *u = sq_cstr(url);
    if (!u) {
        pg_set_err(code, msg, "", "NUL byte in URL");
        return NULL;
    }
    double dial_until = sq_seconds() + (wait > 0 && wait < 3e7 ? wait : 30.0);
    PgConn *first = pg_connect(u, dial_until, code, msg);
    if (!first) {
        free(u);
        return NULL;
    }
    PgPool *p = sq_handle_new(sizeof *p, pg_pool_drop);
    p->url = u;
    p->max_conns = (int)connections;
    p->wait = wait;
    p->prepared = prepared;
    pthread_mutex_init(&p->lock, NULL);
    pg_cond_init(&p->avail);
    p->idle = first;
    p->total = 1;
    return &p->h;
}

// ---- parameters

typedef struct {
    int n;
    PgOid *types;
    const char **vals;
    int *lens;
    int *fmts;
    char **owned;
    int nowned;
} PgParams;

static void pg_params_free(PgParams *pp) {
    for (int i = 0; i < pp->nowned; i++) free(pp->owned[i]);
    free(pp->owned);
    free(pp->types);
    free(pp->vals);
    free(pp->lens);
    free(pp->fmts);
}

static bool pg_params_build(SqVec *params, const SqType *pt, PgParams *pp, SqStr *code, SqStr *msg) {
    memset(pp, 0, sizeof *pp);
    int64_t n = sq_vec_len(params);
    if (n == 0) return true;
    if (n > 65535) {
        pg_set_err(code, msg, "", "too many parameters");
        return false;
    }
    pp->n = (int)n;
    pp->types = calloc((size_t)n, sizeof(PgOid));
    pp->vals = calloc((size_t)n, sizeof(const char *));
    pp->lens = calloc((size_t)n, sizeof(int));
    pp->fmts = calloc((size_t)n, sizeof(int));
    pp->owned = calloc((size_t)n, sizeof(char *));
    if (!pp->types || !pp->vals || !pp->lens || !pp->fmts || !pp->owned) sq_trap(0, "out of memory");
    for (int64_t i = 0; i < n; i++) {
        char *v = params->data + i * pt->size;
        int tag = *(int32_t *)v;
        void *p = tag ? v + pt->variants[tag].fields[0].offset : NULL;
        switch (tag) {
        case 0: // null
            break;
        case 1: // bool
            pp->types[i] = PG_OID_BOOL;
            pp->vals[i] = *(bool *)p ? "true" : "false";
            break;
        case 2: { // int
            char *buf = sq_alloc(32);
            snprintf(buf, 32, "%" PRId64, *(int64_t *)p);
            pp->owned[pp->nowned++] = buf;
            pp->vals[i] = buf;
            break;
        }
        case 3: { // float
            double x = *(double *)p;
            if (isnan(x)) pp->vals[i] = "NaN";
            else if (isinf(x)) pp->vals[i] = x < 0 ? "-Infinity" : "Infinity";
            else {
                char *buf = sq_alloc(48);
                snprintf(buf, 48, "%.17g", x);
                pp->owned[pp->nowned++] = buf;
                pp->vals[i] = buf;
            }
            break;
        }
        case 4: { // text
            SqStr s = *(SqStr *)p;
            char *cstr = sq_cstr(s);
            if (!cstr) {
                pg_set_err(code, msg, "", "NUL byte in text parameter");
                pg_params_free(pp);
                return false;
            }
            pp->owned[pp->nowned++] = cstr;
            pp->vals[i] = cstr;
            break;
        }
        default: { // bytes
            SqVec *b = *(SqVec **)p;
            int64_t blen = sq_vec_len(b);
            if (blen > INT_MAX) {
                pg_set_err(code, msg, "", "bytes parameter too large");
                pg_params_free(pp);
                return false;
            }
            pp->types[i] = PG_OID_BYTEA;
            pp->vals[i] = b ? b->data : "";
            pp->lens[i] = (int)blen;
            pp->fmts[i] = 1;
            break;
        }
        }
    }
    return true;
}

// ---- result decoding

static bool pg_is_option(const SqType *t) {
    return t->kind == SQ_ENUM && !strncmp(t->name, "Option(", 7) && t->n == 2 && t->variants[0].n == 1 &&
           !t->variants[0].fields->boxed;
}

static bool pg_is_int(int kind) { return kind >= SQ_I8 && kind <= SQ_U64; }

static bool pg_supported_scalar(const SqType *t) {
    return t->kind == SQ_BOOL || pg_is_int(t->kind) || t->kind == SQ_F64 || t->kind == SQ_STR ||
           (t->kind == SQ_VEC && t->elem->kind == SQ_U8);
}

static bool pg_supported(const SqType *t) {
    if (pg_is_option(t)) t = t->variants[0].fields->type;
    if (pg_supported_scalar(t)) return true;
    if (t->kind == SQ_VEC) {
        const SqType *e = t->elem;
        if (pg_is_option(e)) e = e->variants[0].fields->type;
        return pg_supported_scalar(e);
    }
    return false;
}

static bool pg_oid_is_int(PgOid oid) {
    return oid == PG_OID_INT2 || oid == PG_OID_INT4 || oid == PG_OID_INT8 || oid == PG_OID_OID ||
           oid == PG_OID_NUMERIC;
}

static bool pg_oid_is_float(PgOid oid) {
    return oid == PG_OID_FLOAT4 || oid == PG_OID_FLOAT8 || pg_oid_is_int(oid);
}

static PgOid pg_array_elem_oid(PgOid oid) {
    switch (oid) {
    case PG_OID_BOOL_ARR: return PG_OID_BOOL;
    case PG_OID_BYTEA_ARR: return PG_OID_BYTEA;
    case PG_OID_INT2_ARR: return PG_OID_INT2;
    case PG_OID_INT4_ARR: return PG_OID_INT4;
    case PG_OID_INT8_ARR: return PG_OID_INT8;
    case PG_OID_OID_ARR: return PG_OID_OID;
    case PG_OID_FLOAT4_ARR: return PG_OID_FLOAT4;
    case PG_OID_FLOAT8_ARR: return PG_OID_FLOAT8;
    case PG_OID_NUMERIC_ARR: return PG_OID_NUMERIC;
    case PG_OID_TEXT_ARR:
    case PG_OID_VARCHAR_ARR:
    case PG_OID_BPCHAR_ARR:
    case PG_OID_CHAR_ARR:
    case PG_OID_NAME_ARR:
    case PG_OID_UUID_ARR:
    case PG_OID_JSON_ARR:
    case PG_OID_JSONB_ARR:
    case PG_OID_DATE_ARR:
    case PG_OID_TIMESTAMP_ARR:
    case PG_OID_TIMESTAMPTZ_ARR: return PG_OID_TEXT;
    default: return oid >= 16384 ? PG_OID_TEXT : 0;
    }
}

/// Decodes one non-null scalar value from NUL-terminated text `val` of byte length `len`.
static bool pg_parse_scalar(PgOid oid, const char *val, int len, const SqType *t, void *p) {
    if (t->kind == SQ_STR) {
        *(SqStr *)p = sq_str_lossy(val, len);
        return true;
    }
    if (t->kind == SQ_BOOL) {
        if (oid != PG_OID_BOOL || len != 1 || (val[0] != 't' && val[0] != 'f')) return false;
        *(bool *)p = val[0] == 't';
        return true;
    }
    if (t->kind == SQ_VEC && t->elem->kind == SQ_U8) {
        if (oid != PG_OID_BYTEA) return false;
        size_t out_len = 0;
        unsigned char *raw = PQunescapeBytea((const unsigned char *)val, &out_len);
        if (!raw) return false;
        *(SqVec **)p = sq_bytes_new(raw, (int64_t)out_len);
        PQfreemem(raw);
        return true;
    }
    if (t->kind == SQ_F64) {
        if (!pg_oid_is_float(oid) || len == 0) return false;
        if (len == 3 && !memcmp(val, "NaN", 3)) {
            *(double *)p = NAN;
            return true;
        }
        if (len == 8 && !memcmp(val, "Infinity", 8)) {
            *(double *)p = INFINITY;
            return true;
        }
        if (len == 9 && !memcmp(val, "-Infinity", 9)) {
            *(double *)p = -INFINITY;
            return true;
        }
        if (val[0] == ' ' || val[0] == '\t' || val[len - 1] == ' ' || val[len - 1] == '\t') return false;
        errno = 0;
        char *end = NULL;
        double x = strtod(val, &end);
        if (end != val + len || (errno == ERANGE && isinf(x))) return false;
        *(double *)p = x;
        return true;
    }
    if (pg_is_int(t->kind)) {
        if (!pg_oid_is_int(oid)) return false;
        SqStr s = {0, val, len};
        if (t->kind >= SQ_I8 && t->kind <= SQ_I64) {
            int64_t x = 0;
            if (!sq_parse_i(s, &x)) return false;
            switch (t->kind) {
#define PG_SINT(K, T)                                                                                                  \
    case K: return !__builtin_add_overflow(x, 0, (T *)p)
                PG_SINT(SQ_I8, int8_t);
                PG_SINT(SQ_I16, int16_t);
                PG_SINT(SQ_I32, int32_t);
                PG_SINT(SQ_I64, int64_t);
#undef PG_SINT
            default: return false;
            }
        } else {
            uint64_t u = 0;
            if (!sq_parse_u(s, &u)) return false;
            switch (t->kind) {
#define PG_UINT(K, T)                                                                                                  \
    case K: return !__builtin_add_overflow(u, 0u, (T *)p)
                PG_UINT(SQ_U8, uint8_t);
                PG_UINT(SQ_U16, uint16_t);
                PG_UINT(SQ_U32, uint32_t);
                PG_UINT(SQ_U64, uint64_t);
#undef PG_UINT
            default: return false;
            }
        }
    }
    return false;
}

static bool pg_parse_array(PgOid col_oid, const char *s, int len, const SqType *vec_t, SqVec **out) {
    PgOid elem_oid = pg_array_elem_oid(col_oid);
    if (!elem_oid) return false;
    const SqType *et = vec_t->elem;
    bool opt = pg_is_option(et);
    const SqType *inner = opt ? et->variants[0].fields->type : et;
    // User-defined array OIDs (>= 16384, such as enum[]) decode only into text.
    if (col_oid >= 16384 && inner->kind != SQ_STR) return false;
    int pos = 0;
    // Optional 1D lower:upper bound prefix `[lo:hi]=`; reject `[...][...]=` (multi-dimensional).
    if (pos < len && s[pos] == '[') {
        while (pos < len && s[pos] != ']') pos++;
        if (pos + 1 >= len || s[pos] != ']' || s[pos + 1] != '=') return false;
        pos += 2;
    }
    if (pos >= len || s[pos] != '{') return false;
    pos++;
    if (pos < len && s[pos] == '}') {
        if (pos + 1 != len) return false;
        *out = NULL;
        return true;
    }
    SqVec *v = NULL;
    char *buf = NULL;
    size_t bcap = 0;
    for (;;) {
        if (pos >= len || s[pos] == '{') goto fail;
        bool is_null = false;
        int blen = 0;
        if (s[pos] == '"') {
            pos++;
            for (;;) {
                if (pos >= len) goto fail;
                char c = s[pos++];
                if (c == '"') break;
                if (c == '\\') {
                    if (pos >= len) goto fail;
                    c = s[pos++];
                }
                if ((size_t)blen + 2 > bcap) {
                    bcap = bcap ? bcap * 2 : 64;
                    buf = sq_realloc(buf, bcap);
                }
                buf[blen++] = c;
            }
            if ((size_t)blen + 1 > bcap) {
                bcap = bcap ? bcap * 2 : 64;
                buf = sq_realloc(buf, bcap);
            }
            buf[blen] = 0;
        } else {
            int start = pos;
            while (pos < len && s[pos] != ',' && s[pos] != '}') {
                if (s[pos] == '{' || s[pos] == '"') goto fail;
                pos++;
            }
            blen = pos - start;
            if (blen == 0) goto fail;
            if (blen == 4 && !memcmp(s + start, "NULL", 4)) {
                is_null = true;
            } else {
                if ((size_t)blen + 1 > bcap) {
                    bcap = (size_t)blen + 1;
                    if (bcap < 64) bcap = 64;
                    buf = sq_realloc(buf, bcap);
                }
                memcpy(buf, s + start, (size_t)blen);
                buf[blen] = 0;
            }
        }
        sq_vec_own(&v, 1, et);
        char *slot = v->data + v->len * et->size;
        memset(slot, 0, et->size);
        if (is_null) {
            if (!opt) goto fail;
            *(int32_t *)slot = 1;
        } else {
            void *dst = opt ? slot + et->variants[0].fields->offset : slot;
            if (!pg_parse_scalar(elem_oid, buf, blen, inner, dst)) goto fail;
        }
        v->len++;
        if (pos < len && s[pos] == ',') {
            pos++;
            continue;
        }
        if (pos + 1 == len && s[pos] == '}') break;
        goto fail;
    }
    free(buf);
    *out = v;
    return true;
fail:
    free(buf);
    sq_vec_drop(v, et);
    return false;
}

/// Returns 0 on success, 1 on null into non-Option, 2 on type/range error.
static int pg_cell(const PGresult *res, int row, int col, const SqType *t, void *p) {
    bool is_null = PQgetisnull(res, row, col) != 0;
    if (pg_is_option(t)) {
        const SqField *f = t->variants[0].fields;
        if (is_null) {
            *(int32_t *)p = 1;
            return 0;
        }
        t = f->type;
        p = (char *)p + f->offset;
    } else if (is_null) {
        return 1;
    }
    PgOid oid = PQftype(res, col);
    const char *val = PQgetvalue(res, row, col);
    int len = PQgetlength(res, row, col);
    if (t->kind == SQ_VEC) {
        if (t->elem->kind == SQ_U8 && oid == PG_OID_BYTEA) return pg_parse_scalar(oid, val, len, t, p) ? 0 : 2;
        return pg_parse_array(oid, val, len, t, (SqVec **)p) ? 0 : 2;
    }
    return pg_parse_scalar(oid, val, len, t, p) ? 0 : 2;
}

static bool pg_rows(const PGresult *res, const SqType *t, SqVec **rows, bool one, SqStr *code, SqStr *msg) {
    bool record = t->kind == SQ_STRUCT;
    int ncols = PQnfields(res);
    int nrows = PQntuples(res);
    if (!record) {
        if (ncols != 1) {
            pg_set_err(code, msg, "", "expected a single column");
            return false;
        }
        if (!pg_supported(t)) {
            pg_set_err(code, msg, "", "expected a struct or supported column type");
            return false;
        }
        int limit = one && nrows > 1 ? 1 : nrows;
        for (int r = 0; r < limit; r++) {
            sq_vec_own(rows, 1, t);
            char *p = (*rows)->data + (*rows)->len * t->size;
            memset(p, 0, t->size);
            int err = pg_cell(res, r, 0, t, p);
            if (err) {
                const char *cname = PQfname(res, 0);
                pg_col_err(code, msg, err == 1 ? "null value for column: " : "wrong type or range for column: ", cname);
                return false;
            }
            (*rows)->len++;
        }
        return true;
    }
    int cols_stack[64];
    uint64_t given_stack[1] = {0};
    int nwords = (t->n + 63) / 64;
    if (nwords < 1) nwords = 1;
    int *cols = t->n <= 64 ? cols_stack : sq_alloc((size_t)t->n * sizeof(int));
    uint64_t *given = nwords == 1 ? given_stack : calloc((size_t)nwords, sizeof(uint64_t));
    if (!given) sq_trap(0, "out of memory");
    bool ok = true;
    for (int i = 0; i < t->n; i++) {
        cols[i] = -1;
        for (int j = 0; j < ncols; j++) {
            const char *name = PQfname(res, j);
            if (name && !strcmp(name, t->fields[i].name)) {
                if (!pg_supported(t->fields[i].type)) {
                    pg_col_err(code, msg, "unsupported field type: ", t->fields[i].name);
                    ok = false;
                    goto done;
                }
                cols[i] = j;
                given[i / 64] |= UINT64_C(1) << (i % 64);
                break;
            }
        }
    }
    int limit = one && nrows > 1 ? 1 : nrows;
    // Validate required columns even when zero rows came back.
    int iters = limit == 0 ? 1 : limit;
    for (int r = 0; r < iters; r++) {
        sq_vec_own(rows, 1, t);
        char *p = (*rows)->data + (*rows)->len * t->size;
        memset(p, 0, t->size);
        int32_t lack = 0;
        if (!t->defaults(p, given, &lack)) {
            for (int i = 0; i < lack; i++)
                if (cols[i] < 0) sq_drop_as(t->fields[i].type, p + t->fields[i].offset);
            pg_col_err(code, msg, "missing column: ", t->fields[lack].name);
            ok = false;
            goto done;
        }
        if (limit == 0) {
            for (int i = 0; i < t->n; i++)
                if (cols[i] < 0) sq_drop_as(t->fields[i].type, p + t->fields[i].offset);
            break;
        }
        for (int i = 0; i < t->n; i++) {
            const SqField *f = t->fields + i;
            if (cols[i] < 0) continue;
            int err = pg_cell(res, r, cols[i], f->type, p + f->offset);
            if (err) {
                for (int j = 0; j < t->n; j++)
                    if (cols[j] < 0 || j < i) sq_drop_as(t->fields[j].type, p + t->fields[j].offset);
                pg_col_err(code, msg, err == 1 ? "null value for column: " : "wrong type or range for column: ",
                           f->name);
                ok = false;
                goto done;
            }
        }
        (*rows)->len++;
    }
done:
    if (cols != cols_stack) free(cols);
    if (given != given_stack) free(given);
    return ok;
}

// ---- query execution

static bool sqx_postgres__run(SqHandle *h, SqStr sql, SqVec *params, int64_t mode, SqVec **rows, int64_t *changed,
                              SqStr *code, SqStr *msg, const SqType *param_t, const SqType *row_t) {
    PgPool *pool = (PgPool *)h;
    char *q = sq_cstr(sql);
    if (!q) {
        pg_set_err(code, msg, "", "NUL byte in SQL");
        return false;
    }
    PgParams pp = {0};
    if (mode != 1 && !pg_params_build(params, param_t, &pp, code, msg)) {
        free(q);
        return false;
    }
    PgTx *tx = pg_tx_find(pool);
    bool in_tx = tx != NULL;
    PgConn *slot = NULL;
    bool is_fresh = false;
    bool ok = false;
    bool healthy = true;
    bool retried_conn = false;
    bool retried_prep = false;

    if (in_tx) {
        slot = tx->slot;
        if (!slot || !slot->conn || PQstatus(slot->conn) != PG_CONN_OK) {
            pg_set_err(code, msg, "", "connection closed");
            goto cleanup;
        }
    } else if (!pg_borrow(pool, &slot, &is_fresh, code, msg)) {
        goto cleanup;
    }

again:;
    PGresult *res = NULL;
    bool was_cached = false;
    if (mode == 1) {
        res = PQexec(slot->conn, q);
    } else if (!pool->prepared) {
        res = PQexecParams(slot->conn, q, pp.n, pp.types, pp.vals, pp.lens, pp.fmts, 0);
    } else {
        PgStmt *st = pg_cache_find(slot, q, pp.n, pp.types);
        if (st) {
            was_cached = true;
        } else {
            char name[24];
            snprintf(name, sizeof name, "sq_%" PRIu64, ++slot->next_stmt);
            PGresult *pr = PQprepare(slot->conn, name, q, pp.n, pp.types);
            if (!pr || PQresultStatus(pr) != PG_RES_COMMAND_OK) {
                bool dead = pg_conn_dead(slot->conn, pr);
                if (dead && !in_tx && !is_fresh && !retried_conn) {
                    PQclear(pr);
                    pg_return(pool, slot, false);
                    slot = NULL;
                    retried_conn = true;
                    if (!pg_borrow(pool, &slot, &is_fresh, code, msg)) goto cleanup;
                    goto again;
                }
                pg_res_err(slot->conn, pr, code, msg);
                healthy = !dead;
                PQclear(pr);
                goto finish;
            }
            PQclear(pr);
            st = pg_cache_put(slot, q, pp.n, pp.types, name);
        }
        res = PQexecPrepared(slot->conn, st->name, pp.n, pp.vals, pp.lens, pp.fmts, 0);
        if (was_cached && res && PQresultStatus(res) == PG_RES_FATAL_ERROR) {
            const char *state = PQresultErrorField(res, 'C');
            if (state && (!strcmp(state, "0A000") || !strcmp(state, "26000"))) {
                bool dealloc_server = !strcmp(state, "0A000");
                pg_cache_remove(slot, 0, dealloc_server);
                if (!in_tx && !retried_prep && PQstatus(slot->conn) == PG_CONN_OK) {
                    PQclear(res);
                    retried_prep = true;
                    goto again;
                }
            }
        }
    }

    if (!res) {
        pg_set_err(code, msg, "", PQerrorMessage(slot->conn));
        healthy = false;
        goto finish;
    }
    int st = PQresultStatus(res);
    if (st == PG_RES_COPY_IN || st == PG_RES_COPY_OUT || st == PG_RES_COPY_BOTH) {
        pg_set_err(code, msg, "", "COPY streaming is not supported");
        healthy = false;
    } else if (mode == 1) {
        if (st == PG_RES_COMMAND_OK || st == PG_RES_TUPLES_OK || st == PG_RES_EMPTY_QUERY) ok = true;
        else {
            pg_res_err(slot->conn, res, code, msg);
            healthy = !pg_conn_dead(slot->conn, res);
        }
    } else if (st == PG_RES_EMPTY_QUERY) {
        pg_set_err(code, msg, "", "expected one statement");
    } else if (st == PG_RES_COMMAND_OK) {
        if (mode == 0) {
            const char *ct = PQcmdTuples(res);
            int64_t n = 0;
            if (ct && *ct) sq_parse_i((SqStr){0, ct, (int64_t)strlen(ct)}, &n);
            *changed = n;
            ok = true;
        } else {
            pg_set_err(code, msg, "", "query returned no columns");
        }
    } else if (st == PG_RES_TUPLES_OK) {
        if (mode == 0) {
            const char *ct = PQcmdTuples(res);
            int64_t n = 0;
            if (ct && *ct) sq_parse_i((SqStr){0, ct, (int64_t)strlen(ct)}, &n);
            *changed = n;
            ok = true;
        } else {
            ok = pg_rows(res, row_t, rows, mode == 3, code, msg);
        }
    } else {
        pg_res_err(slot->conn, res, code, msg);
        healthy = !pg_conn_dead(slot->conn, res);
    }
    PQclear(res);

finish:
    if (!in_tx && slot) pg_return(pool, slot, healthy);
cleanup:
    pg_params_free(&pp);
    free(q);
    return ok;
}

// ---- transactions

static bool pg_exec_simple(PGconn *conn, const char *sql, SqStr *code, SqStr *msg, bool *dead) {
    PGresult *res = PQexec(conn, sql);
    if (!res) {
        if (dead) *dead = true;
        if (code && msg) pg_set_err(code, msg, "", PQerrorMessage(conn));
        return false;
    }
    int st = PQresultStatus(res);
    bool ok = st == PG_RES_COMMAND_OK || st == PG_RES_TUPLES_OK;
    if (dead) *dead = pg_conn_dead(conn, res);
    if (!ok && code && msg) pg_res_err(conn, res, code, msg);
    PQclear(res);
    return ok;
}

static int64_t sqx_postgres__tx_begin(SqHandle *h, SqStr *code, SqStr *msg) {
    PgPool *pool = (PgPool *)h;
    PgTx *tx = pg_tx_find(pool);
    if (tx) {
        if (!tx->slot || !tx->slot->conn || PQstatus(tx->slot->conn) != PG_CONN_OK) {
            pg_set_err(code, msg, "", "connection closed");
            return 0;
        }
        int next = tx->depth + 1;
        char sql[48];
        snprintf(sql, sizeof sql, "SAVEPOINT squid_sp_%d", next);
        if (!pg_exec_simple(tx->slot->conn, sql, code, msg, NULL)) return 0;
        tx->depth = next;
        return next;
    }
    PgConn *slot = NULL;
    bool is_fresh = false;
    if (!pg_borrow(pool, &slot, &is_fresh, code, msg)) return 0;
    bool dead = false;
    if (!pg_exec_simple(slot->conn, "BEGIN", code, msg, &dead)) {
        pg_return(pool, slot, !dead);
        if (!dead || is_fresh) return 0;
        // Dead idle connection before BEGIN ran: retry once on a fresh connection.
        if (!pg_borrow(pool, &slot, &is_fresh, code, msg)) return 0;
        dead = false;
        if (!pg_exec_simple(slot->conn, "BEGIN", code, msg, &dead)) {
            pg_return(pool, slot, !dead);
            return 0;
        }
    }
    tx = sq_alloc(sizeof *tx);
    tx->pool = pool;
    tx->slot = slot;
    tx->depth = 1;
    tx->next = pg_tx_head;
    pg_tx_head = tx;
    return 1;
}

static bool sqx_postgres__tx_commit(SqHandle *h, int64_t depth, SqStr *code, SqStr *msg) {
    PgPool *pool = (PgPool *)h;
    PgTx *tx = pg_tx_find(pool);
    if (!tx) {
        pg_set_err(code, msg, "", "no active transaction");
        return false;
    }
    if (depth == 1) {
        PgConn *slot = tx->slot;
        pg_tx_pop(pool, tx);
        bool dead = false;
        bool ok = pg_exec_simple(slot->conn, "COMMIT", code, msg, &dead);
        bool healthy = !dead && PQstatus(slot->conn) == PG_CONN_OK &&
                       PQtransactionStatus(slot->conn) == PG_TRANS_IDLE;
        pg_return(pool, slot, healthy);
        return ok;
    }
    char sql[96];
    snprintf(sql, sizeof sql, "RELEASE SAVEPOINT squid_sp_%" PRId64, depth);
    bool ok = pg_exec_simple(tx->slot->conn, sql, code, msg, NULL);
    if (!ok && PQstatus(tx->slot->conn) == PG_CONN_OK) {
        snprintf(sql, sizeof sql, "ROLLBACK TO SAVEPOINT squid_sp_%" PRId64 "; RELEASE SAVEPOINT squid_sp_%" PRId64,
                 depth, depth);
        pg_exec_simple(tx->slot->conn, sql, NULL, NULL, NULL);
    }
    tx->depth = (int)depth - 1;
    return ok;
}

static void sqx_postgres__tx_rollback(SqHandle *h, int64_t depth) {
    PgPool *pool = (PgPool *)h;
    PgTx *tx = pg_tx_find(pool);
    if (!tx) return;
    if (depth == 1) {
        PgConn *slot = tx->slot;
        pg_tx_pop(pool, tx);
        bool dead = false;
        if (PQstatus(slot->conn) == PG_CONN_OK) pg_exec_simple(slot->conn, "ROLLBACK", NULL, NULL, &dead);
        bool healthy = !dead && PQstatus(slot->conn) == PG_CONN_OK &&
                       PQtransactionStatus(slot->conn) == PG_TRANS_IDLE;
        pg_return(pool, slot, healthy);
        return;
    }
    if (PQstatus(tx->slot->conn) == PG_CONN_OK) {
        char sql[96];
        snprintf(sql, sizeof sql, "ROLLBACK TO SAVEPOINT squid_sp_%" PRId64 "; RELEASE SAVEPOINT squid_sp_%" PRId64,
                 depth, depth);
        pg_exec_simple(tx->slot->conn, sql, NULL, NULL, NULL);
    }
    tx->depth = (int)depth - 1;
}

// ---- LISTEN / NOTIFY

typedef struct {
    SqHandle h;
    pthread_mutex_t lock;
    PGconn *conn;
} PgListener;

static void pg_listener_drop(SqHandle *h) {
    PgListener *l = (PgListener *)h;
    if (l->conn) PQfinish(l->conn);
    pthread_mutex_destroy(&l->lock);
    free(l);
}

static SqHandle *sqx_postgres__listen(SqHandle *h, SqStr channel, SqStr *code, SqStr *msg) {
    PgPool *pool = (PgPool *)h;
    if (channel.len == 0) {
        pg_set_err(code, msg, "", "channel name cannot be empty");
        return NULL;
    }
    if (memchr(channel.ptr, 0, (size_t)channel.len)) {
        pg_set_err(code, msg, "", "NUL byte in channel name");
        return NULL;
    }
    double dial_until = sq_seconds() + (pool->wait > 0 && pool->wait < 3e7 ? pool->wait : 30.0);
    PGconn *c = pg_dial(pool->url, dial_until, code, msg);
    if (!c) return NULL;
    char *ident = PQescapeIdentifier(c, channel.ptr, (size_t)channel.len);
    if (!ident) {
        pg_set_err(code, msg, "", PQerrorMessage(c));
        PQfinish(c);
        return NULL;
    }
    size_t qlen = strlen(ident) + 8;
    char *q = sq_alloc(qlen);
    snprintf(q, qlen, "LISTEN %s", ident);
    PQfreemem(ident);
    bool ok = pg_exec_simple(c, q, code, msg, NULL);
    free(q);
    if (!ok) {
        PQfinish(c);
        return NULL;
    }
    PgListener *l = sq_handle_new(sizeof *l, pg_listener_drop);
    pthread_mutex_init(&l->lock, NULL);
    l->conn = c;
    return &l->h;
}

/// Returns 1 with a notification, 0 on timeout, -1 on error.
static int64_t sqx_postgres__next(SqHandle *h, double seconds, SqStr *payload, SqStr *code, SqStr *msg) {
    if (isnan(seconds) || seconds < 0) {
        pg_set_err(code, msg, "", "seconds must be non-negative");
        return -1;
    }
    PgListener *l = (PgListener *)h;
    pthread_mutex_lock(&l->lock);
    if (!l->conn || PQstatus(l->conn) != PG_CONN_OK) {
        pg_set_err(code, msg, "", "listener connection closed");
        pthread_mutex_unlock(&l->lock);
        return -1;
    }
    double until = sq_seconds() + (seconds < 3e7 ? seconds : 3e7);
    bool polled = false;
    for (;;) {
        PGnotify *n = PQnotifies(l->conn);
        if (n) {
            sq_str_drop(*payload);
            *payload = n->extra ? sq_str_lossy(n->extra, (int64_t)strlen(n->extra)) : SQ_LIT("");
            PQfreemem(n);
            pthread_mutex_unlock(&l->lock);
            return 1;
        }
        int fd = PQsocket(l->conn);
        if (fd < 0) {
            pg_set_err(code, msg, "", "listener connection closed");
            pthread_mutex_unlock(&l->lock);
            return -1;
        }
        double left = until - sq_seconds();
        if (left <= 0 && polled) {
            pthread_mutex_unlock(&l->lock);
            return 0;
        }
        int ms = left <= 0 ? 0 : (left > 1e6 ? 1000000 : (int)ceil(left * 1000));
        struct pollfd pfd = {fd, POLLIN, 0};
        int r = poll(&pfd, 1, ms);
        if (r < 0 && errno == EINTR) continue;
        polled = true;
        if (r == 0) {
            pthread_mutex_unlock(&l->lock);
            return 0;
        }
        if (r < 0) {
            pg_set_err(code, msg, "", strerror(errno));
            pthread_mutex_unlock(&l->lock);
            return -1;
        }
        if (!PQconsumeInput(l->conn) || PQstatus(l->conn) != PG_CONN_OK) {
            pg_set_err(code, msg, "", PQerrorMessage(l->conn));
            pthread_mutex_unlock(&l->lock);
            return -1;
        }
    }
}
