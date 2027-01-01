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

typedef struct _PQconninfoOption {
    char *keyword;
    char *envvar;
    char *compiled;
    char *val;
    char *label;
    char *dispchar;
    int dispsize;
} PQconninfoOption;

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
    PG_OID_FLOAT4 = 700,
    PG_OID_FLOAT8 = 701,
    PG_OID_NUMERIC = 1700
};

extern PGconn *PQconnectStartParams(const char *const *keywords, const char *const *values, int expand_dbname);
extern int PQconnectPoll(PGconn *conn);
extern PQconninfoOption *PQconninfoParse(const char *conninfo, char **errmsg);
extern void PQconninfoFree(PQconninfoOption *connOptions);
extern void PQfinish(PGconn *conn);
extern int PQstatus(const PGconn *conn);
extern int PQtransactionStatus(const PGconn *conn);
extern int PQserverVersion(const PGconn *conn);
extern char *PQerrorMessage(const PGconn *conn);
extern int PQsocket(const PGconn *conn);
extern int PQsetnonblocking(PGconn *conn, int arg);
extern int PQflush(PGconn *conn);
extern int PQisBusy(PGconn *conn);
extern void *PQsetNoticeReceiver(PGconn *conn, void (*proc)(void *, const PGresult *), void *arg);
extern int PQsendQuery(PGconn *conn, const char *query);
extern int PQsendQueryParams(PGconn *conn, const char *command, int nParams, const PgOid *paramTypes,
                             const char *const *paramValues, const int *paramLengths, const int *paramFormats,
                             int resultFormat);
extern int PQsendPrepare(PGconn *conn, const char *stmtName, const char *query, int nParams, const PgOid *paramTypes);
extern int PQsendQueryPrepared(PGconn *conn, const char *stmtName, int nParams, const char *const *paramValues,
                               const int *paramLengths, const int *paramFormats, int resultFormat);
extern PGresult *PQgetResult(PGconn *conn);
extern int PQresultStatus(const PGresult *res);
extern char *PQresultErrorMessage(const PGresult *res);
extern char *PQresultErrorField(const PGresult *res, int fieldcode);
extern int PQntuples(const PGresult *res);
extern int PQnfields(const PGresult *res);
extern char *PQfname(const PGresult *res, int field_num);
extern PgOid PQftype(const PGresult *res, int field_num);
extern char *PQcmdStatus(PGresult *res);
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
    if (sq_stopping()) return false;
    if (!sq_group && isinf(until)) {
        pthread_cond_wait(c, lock);
        return true;
    }
    double left = until - sq_seconds();
    if (left <= 0) return false;
    double step = fmin(left, sq_group ? SQ_SLICE_MS * .001 : 1000.0);
#ifdef __APPLE__
    struct timespec ts = {(time_t)step, (long)((step - floor(step)) * 1e9)};
    int rc = pthread_cond_timedwait_relative_np(c, lock, &ts);
#else
    double target = sq_seconds() + step;
    struct timespec ts = {(time_t)target, (long)((target - floor(target)) * 1e9)};
    int rc = pthread_cond_timedwait(c, lock, &ts);
#endif
    return rc != ETIMEDOUT || sq_seconds() < until;
}

/// Polls `fd` for `events` until monotonic deadline `until` (`INFINITY` for no limit).
/// Returns 1 when ready, 0 on timeout, -1 on poll error.
static int pg_poll_fd(int fd, short events, double until, short *revents) {
    sq_settle();
    for (;;) {
        int ms = -1;
        if (!isinf(until)) {
            double left = until - sq_seconds();
            if (left <= 0) return 0;
            ms = left >= 1000.0 ? 1000000 : (int)ceil(left * 1000.0);
            if (ms < 1) ms = 1;
        }
        struct pollfd pfd = {fd, events, 0};
        if (sq_stopping()) return 0;
        int r = poll(&pfd, 1, sq_slice(ms));
        if (r < 0 && errno == EINTR) continue;
        if (r < 0) return -1;
        if (r > 0) {
            if (revents) *revents = pfd.revents;
            return 1;
        }
    }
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

static void pg_res_err(PGconn *conn, const PGresult *res, bool has_int, SqStr *code, SqStr *msg) {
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
        else if (has_int && state && !strcmp(state, "42883"))
            sq_str_append(msg, SQ_LIT(" (a whole number goes as bigint; write $1::int where an int is wanted)"));
        return;
    }
    const char *m = res ? PQresultErrorMessage(res) : NULL;
    if (!m || !*m) m = conn ? PQerrorMessage(conn) : "database error";
    pg_set_err(code, msg, state, m);
}

static bool pg_state_broken(const char *state) {
    if (!state || !strcmp(state, "08P01")) return false;
    return !strncmp(state, "08", 2) || !strncmp(state, "57P0", 4);
}

static bool pg_conn_dead(PGconn *c, const PGresult *res) {
    if (!c || PQstatus(c) != PG_CONN_OK) return true;
    return res && pg_state_broken(PQresultErrorField(res, 'C'));
}

/// Whether the last statements took back settings, or all prepared statements. Their text would not tell:
/// it can hold several, and the words in names and strings.
static _Thread_local bool pg_saw_reset, pg_saw_forget;

/// Drains ready results without blocking. Returns a COPY result immediately, else NULL.
static PGresult *pg_drain(PGconn *conn, PGresult **last, PGresult **err) {
    while (!PQisBusy(conn)) {
        PGresult *r = PQgetResult(conn);
        if (!r) return NULL;
        const char *tag = PQcmdStatus(r);
        bool all = !strcmp(tag, "DISCARD ALL");
        if (all || !strcmp(tag, "RESET")) pg_saw_reset = true;
        if (all || !strcmp(tag, "DEALLOCATE ALL")) pg_saw_forget = true;
        int st = PQresultStatus(r);
        if (st == PG_RES_COPY_IN || st == PG_RES_COPY_OUT || st == PG_RES_COPY_BOTH) {
            PQclear(*err);
            PQclear(*last);
            return r;
        }
        if (st == PG_RES_FATAL_ERROR || st == PG_RES_BAD_RESPONSE) {
            if (!*err) *err = r;
            else PQclear(r);
        } else {
            PQclear(*last);
            *last = r;
        }
    }
    return NULL;
}

/// Flushes, polls with a deadline, consumes input, and collects results like PQexec
/// (last result, first error wins, stops immediately at COPY).
static PGresult *pg_wait_result(PGconn *conn, double until, bool *timed_out) {
    if (timed_out) *timed_out = false;
    PGresult *last = NULL, *err = NULL;
    for (;;) {
        int flushed = PQflush(conn);
        if (flushed < 0) {
            (void)PQconsumeInput(conn);
            break;
        }
        if (!PQisBusy(conn)) {
            PGresult *copy = pg_drain(conn, &last, &err);
            if (copy) return copy;
            if (!PQisBusy(conn)) break;
        }
        int fd = PQsocket(conn);
        if (fd < 0) break;
        short revents = 0;
        int pr = pg_poll_fd(fd, (short)(POLLIN | (flushed > 0 ? POLLOUT : 0)), until, &revents);
        if (pr == 0) {
            if (timed_out) *timed_out = true;
            PQclear(err);
            PQclear(last);
            return NULL;
        }
        if (pr < 0 || ((revents & (POLLIN | POLLERR | POLLHUP)) && !PQconsumeInput(conn))) break;
    }
    PGresult *copy = pg_drain(conn, &last, &err);
    if (copy) return copy;
    if (err) {
        PQclear(last);
        return err;
    }
    return last;
}

static PGresult *pg_run_simple(PGconn *conn, const char *sql, double until, bool *timed_out) {
    if (timed_out) *timed_out = false;
    if (!PQsendQuery(conn, sql)) return NULL;
    return pg_wait_result(conn, until, timed_out);
}

static bool pg_exec_simple(PGconn *conn, const char *sql, double until, SqStr *code, SqStr *msg, bool *dead,
                           bool *timed_out) {
    bool to = false;
    PGresult *res = pg_run_simple(conn, sql, until, &to);
    if (timed_out) *timed_out = to;
    if (to || !res) {
        if (dead) *dead = true;
        if (code && msg) pg_set_err(code, msg, "", to ? "database command timed out" : PQerrorMessage(conn));
        return false;
    }
    int st = PQresultStatus(res);
    bool ok = st == PG_RES_COMMAND_OK || st == PG_RES_TUPLES_OK;
    if (dead) *dead = pg_conn_dead(conn, res);
    if (!ok && code && msg) pg_res_err(conn, res, false, code, msg);
    PQclear(res);
    return ok;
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
    // Types that the database does not come with, and what separates their elements, or 0 if they are no arrays.
    struct PgType {
        PgOid oid;
        char by;
    } *types;
    int ntypes, cap_types;
    struct PgConn *next_idle;
} PgConn;

typedef struct PgPool {
    SqHandle h;
    char *url;
    int max_conns;
    double wait;
    double timeout;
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

static double pg_ctrl_deadline(const PgPool *p) { return sq_seconds() + (p->timeout > 30.0 ? p->timeout : 30.0); }

static void pg_stmt_free(PgStmt *s) {
    free(s->sql);
    free(s->types);
    memset(s, 0, sizeof *s);
}

static void pg_cache_clear(PgConn *slot) {
    for (int i = 0; i < slot->ncache; i++) pg_stmt_free(&slot->cache[i]);
    slot->ncache = 0;
    for (int i = 0; i < slot->ndealloc; i++) free(slot->dealloc[i]);
    slot->ndealloc = 0;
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

static void pg_close_conn(PgConn *slot) {
    if (slot && slot->conn) {
        PQfinish(slot->conn);
        slot->conn = NULL;
    }
}

static void pg_flush_dealloc(PgPool *p, PgConn *slot) {
    if (!slot->ndealloc || !slot->conn || PQstatus(slot->conn) != PG_CONN_OK ||
        PQtransactionStatus(slot->conn) != PG_TRANS_IDLE)
        return;
    double until = pg_ctrl_deadline(p);
    for (int i = 0; i < slot->ndealloc; i++) {
        if (slot->conn) {
            char q[48];
            snprintf(q, sizeof q, "DEALLOCATE %s", slot->dealloc[i]);
            bool to = false;
            PGresult *r = pg_run_simple(slot->conn, q, until, &to);
            bool dead = to || pg_conn_dead(slot->conn, r);
            PQclear(r);
            if (dead) pg_close_conn(slot);
        }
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

static void pg_cache_remove(PgPool *p, PgConn *slot, int idx, bool dealloc_server) {
    if (dealloc_server) pg_defer_dealloc(slot, slot->cache[idx].name);
    pg_stmt_free(&slot->cache[idx]);
    if (idx + 1 < slot->ncache)
        memmove(slot->cache + idx, slot->cache + idx + 1, (size_t)(slot->ncache - idx - 1) * sizeof(PgStmt));
    slot->ncache--;
    if (dealloc_server) pg_flush_dealloc(p, slot);
}

static PgStmt *pg_cache_put(PgPool *p, PgConn *slot, const char *sql, int nparams, const PgOid *types,
                            const char *name) {
    if (slot->ncache == PG_CACHE_MAX) pg_cache_remove(p, slot, PG_CACHE_MAX - 1, true);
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
    free(slot->types);
    if (slot->conn) PQfinish(slot->conn);
    free(slot);
}

static bool pg_check_url(const char *url, SqStr *code, SqStr *msg) {
    char *err = NULL;
    PQconninfoOption *opts = PQconninfoParse(url, &err);
    if (!opts) {
        if (!err) {
            pg_set_err(code, msg, "", "invalid connection URL");
            return false;
        }
        SqStr out = SQ_LIT("");
        size_t len = strlen(err);
        while (len > 0 && (err[len - 1] == '\n' || err[len - 1] == '\r')) len--;
        for (size_t i = 0; i < len;) {
            if (err[i] == '"') {
                if (i + 2 < len && err[i + 1] == '=' && err[i + 2] == '"') {
                    sq_str_append(&out, SQ_LIT("\"=\""));
                    i += 3;
                } else {
                    sq_str_append(&out, SQ_LIT("\"...\""));
                    size_t j = len;
                    while (j > i + 1 && err[j - 1] != '"') j--;
                    i = j > i + 1 ? j : len;
                }
            } else {
                size_t start = i;
                while (i < len && err[i] != '"') i++;
                SqStr chunk = sq_str_lossy(err + start, (int64_t)(i - start));
                sq_str_append(&out, chunk);
                sq_str_drop(chunk);
            }
        }
        PQfreemem(err);
        sq_str_drop(*code);
        sq_str_drop(*msg);
        *code = SQ_LIT("");
        *msg = out.len ? out : SQ_LIT("invalid connection URL");
        return false;
    }
    bool ok = true;
    for (PQconninfoOption *o = opts; o->keyword && ok; o++) {
        if (!o->val) continue;
        if (!strcmp(o->keyword, "host") && strchr(o->val, '@')) {
            pg_set_err(code, msg, "", "an @ in the user name or password must be written as %40");
            ok = false;
        } else if (!strcmp(o->keyword, "port")) {
            for (const char *p = o->val; *p; p++)
                if ((*p < '0' || *p > '9') && *p != ',') {
                    pg_set_err(code, msg, "", "invalid port in connection URL");
                    ok = false;
                    break;
                }
        }
    }
    PQconninfoFree(opts);
    return ok;
}

#ifdef __linux__
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sys/socket.h>
#include <sys/syscall.h>
/// libpq cannot be given a socket. So in a program with a limited network it is told that its hosts have the addresses 127.0.0.1, 127.0.0.2
/// and so on, and the `connect` that it calls is this one, which asks the gate for the host that is meant.
static _Thread_local struct { int n; char *names[16]; double until; } pg_hosts;
__attribute__((used, visibility("default"))) int pg_wire(int fd, const void *to, socklen_t n) __asm__("connect");
int pg_wire(int fd, const void *to, socklen_t n) {
    const struct sockaddr_in *a = to;
    const int i = pg_hosts.n && n >= sizeof *a && a->sin_family == AF_INET ? (int)(ntohl(a->sin_addr.s_addr) & 0xff) - 1 : -1;
    if (i < 0 || i >= pg_hosts.n) return (int)syscall(SYS_connect, fd, to, n);
    int port = ntohs(a->sin_port), got = -1;
    const double left = pg_hosts.until - sq_seconds();
    const int e = sq_dial(pg_hosts.names[i], &port, isinf(left) ? -1 : left > 2e6 ? INT_MAX : left > 0 ? (int)(left * 1000) + 1 : 1, true, false, &got);
    if (e) { errno = e == SQ_LIMITED ? EACCES : e < 0 ? EHOSTUNREACH : e; return -1; }
    // What libpq has set by now goes over to the socket that takes this one's place.
    static const int kept[][2] = {{IPPROTO_TCP, TCP_NODELAY}, {SOL_SOCKET, SO_KEEPALIVE}, {IPPROTO_TCP, TCP_KEEPIDLE}, {IPPROTO_TCP, TCP_KEEPINTVL}, {IPPROTO_TCP, TCP_KEEPCNT}, {IPPROTO_TCP, TCP_USER_TIMEOUT}};
    for (size_t k = 0; k < sizeof kept / sizeof *kept; k++) {
        int v;
        socklen_t len = sizeof v;
        if (!getsockopt(fd, kept[k][0], kept[k][1], &v, &len)) setsockopt(got, kept[k][0], kept[k][1], &v, len);
    }
    const int put = dup3(got, fd, O_CLOEXEC);
    close(got);
    return put < 0 ? -1 : 0;
}
/// The addresses that stand for the hosts in `url`, or why not.
static const char *pg_stand_ins(const char *url, char out[256]) {
    const char *hosts = getenv("PGHOST"), *wrong = NULL;
    char *addresses = NULL;
    PQconninfoOption *opts = PQconninfoParse(url, NULL);
    for (PQconninfoOption *o = opts; o && o->keyword; o++) {
        if (o->val && *o->val && !strcmp(o->keyword, "host")) hosts = o->val;
        if (o->val && *o->val && !strcmp(o->keyword, "hostaddr")) addresses = o->val;
    }
    char *all = strdup(addresses ? addresses : hosts ? hosts : "");
    PQconninfoFree(opts);
    size_t n = 0;
    for (char *at = all, *one; !wrong && (one = strsep(&at, ","));) {
        if (!*one || *one == '/' || *one == '@') wrong = "a program with a limited network has no sockets with a path: name the host of PostgreSQL";
        else if (pg_hosts.n == 16) wrong = "too many hosts";
        else {
            pg_hosts.names[pg_hosts.n++] = strdup(one);
            n += (size_t)snprintf(out + n, 256 - n, "%s127.0.0.%d", n ? "," : "", pg_hosts.n);
        }
    }
    free(all);
    return wrong;
}
static void pg_hosts_done(void) { while (pg_hosts.n) free(pg_hosts.names[--pg_hosts.n]); }
#endif

static PGconn *pg_dial_plainly(const char *url, const char *address, double until, SqStr *code, SqStr *msg) {
    const char *kws[] = {"fallback_application_name", "keepalives_idle", "keepalives_interval", "keepalives_count",
                         "tcp_user_timeout",          "dbname",          "client_encoding",     address ? "hostaddr" : NULL, NULL};
    const char *vals[] = {"squid", "30", "10", "3", "60000", url, "UTF8", address, NULL};
    sq_settle(); // It may look a name up before it returns.
    PGconn *c = PQconnectStartParams(kws, vals, 1);
    if (!c) { pg_set_err(code, msg, "", "out of memory"); return NULL; }
    const char *err = NULL;
    char errbuf[256];
    if (PQstatus(c) == PG_CONN_BAD) goto fail;
    int status = PG_POLL_WRITING;
    while (status != PG_POLL_OK && status != PG_POLL_FAILED) {
        int fd = PQsocket(c);
        if (fd >= 0) {
            int pr = pg_poll_fd(fd, (short)(status == PG_POLL_READING ? POLLIN : POLLOUT), until, NULL);
            if (pr <= 0) {
                err = pr == 0 ? "timed out connecting to PostgreSQL" : sq_errno_text(errno, errbuf, sizeof errbuf);
                goto fail;
            }
        }
        status = PQconnectPoll(c);
    }
    if (status != PG_POLL_OK || PQstatus(c) != PG_CONN_OK || PQsetnonblocking(c, 1) != 0) goto fail;
    int fd = PQsocket(c);
    if (fd >= 0) fcntl(fd, F_SETFD, FD_CLOEXEC);
    PQsetNoticeReceiver(c, pg_no_notice, NULL);
    return c;
fail:
    pg_set_err(code, msg, "", err ? err : PQerrorMessage(c));
    PQfinish(c);
    return NULL;
}

static PGconn *pg_dial(const char *url, double until, SqStr *code, SqStr *msg) {
#ifdef __linux__
    if (sq_gated()) {
        char addresses[256];
        PGconn *c = NULL;
        pg_hosts.until = until;
        const char *wrong = pg_stand_ins(url, addresses);
        if (wrong) pg_set_err(code, msg, "", wrong);
        else c = pg_dial_plainly(url, addresses, until, code, msg);
        pg_hosts_done();
        return c;
    }
#endif
    PGconn *c = pg_dial_plainly(url, NULL, until, code, msg);
    if (!c && sq_gated()) sq_str_append(msg, SQ_LIT("\nOn a Mac, a program with a limited network reaches PostgreSQL only at `localhost`, named in its squid.toml."));
    return c;
}

static int pg_ms(double timeout) {
    double ms = ceil(timeout * 1000.0);
    return ms >= INT_MAX ? INT_MAX : ms < 1.0 ? 1 : (int)ms;
}

static PgConn *pg_connect(const char *url, double until, bool prepared, double timeout, SqStr *code, SqStr *msg) {
    PGconn *c = pg_dial(url, until, code, msg);
    if (!c) return NULL;
    if (prepared) {
        int ver = PQserverVersion(c);
        if (ver > 0 && ver < 120000 && !pg_exec_simple(c, "SET extra_float_digits = 3", until, code, msg, NULL, NULL))
            goto fail;
        if (timeout > 0) {
            char q[64];
            snprintf(q, sizeof q, "SET statement_timeout = %d", pg_ms(timeout));
            if (!pg_exec_simple(c, q, until, code, msg, NULL, NULL)) goto fail;
        }
    }
    PgConn *slot = calloc(1, sizeof *slot);
    if (!slot) { PQfinish(c); sq_trap(0, "out of memory"); }
    slot->conn = c;
    return slot;
fail:
    PQfinish(c);
    return NULL;
}
/// Sets again what a RESET has taken back, but nothing that the program has set. False if the connection is lost.
static bool pg_set_again(PgPool *p, PgConn *slot) {
    if (!p->prepared || PQtransactionStatus(slot->conn) == PG_TRANS_INERROR) return true;
    char q[256];
    int n = snprintf(q, sizeof q,
                     "SELECT set_config(name, CASE name WHEN 'extra_float_digits' THEN '3' ELSE '%d' END, false) "
                     "FROM pg_catalog.pg_settings WHERE source <> 'session' AND name IN (''",
                     p->timeout > 0 ? pg_ms(p->timeout) : 0);
    if (p->timeout > 0) n += snprintf(q + n, sizeof q - n, ",'statement_timeout'");
    if (PQserverVersion(slot->conn) < 120000) n += snprintf(q + n, sizeof q - n, ",'extra_float_digits'");
    snprintf(q + n, sizeof q - n, ")");
    bool dead = false;
    pg_exec_simple(slot->conn, q, pg_ctrl_deadline(p), NULL, NULL, &dead, NULL);
    return !dead;
}

/// Checks whether a pooled idle connection is still open before sending a query on it.
static bool pg_conn_alive(PgConn *slot, double until) {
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
    bool to = false;
    PGresult *res = pg_run_simple(c, "", until, &to);
    bool ok = !to && res && PQresultStatus(res) == PG_RES_EMPTY_QUERY && PQstatus(c) == PG_CONN_OK;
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
        // After a LISTEN of the program's own they would pile up. `Db.listen` is there to get them.
        for (PGnotify *n; slot->conn && (n = PQnotifies(slot->conn));) PQfreemem(n);
        pg_flush_dealloc(p, slot);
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
    double until = sq_seconds() + p->wait;
    bool settled = false;
    pthread_mutex_lock(&p->lock);
    for (;;) {
        if (p->idle) {
            PgConn *slot = p->idle;
            p->idle = slot->next_idle;
            slot->next_idle = NULL;
            pthread_mutex_unlock(&p->lock);
            if (pg_conn_alive(slot, until)) {
                *out = slot;
                *is_fresh = false;
                return true;
            }
            pg_conn_free(slot);
            pthread_mutex_lock(&p->lock);
            p->total--;
            pthread_cond_signal(&p->avail);
            if (sq_seconds() >= until) goto timed_out;
            continue;
        }
        if (p->total < p->max_conns) {
            if (sq_seconds() >= until) goto timed_out;
            p->total++;
            pthread_mutex_unlock(&p->lock);
            PgConn *slot = pg_connect(p->url, until, p->prepared, p->timeout, code, msg);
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
        // All connections are out. What was printed does not wait for one; once, and without the lock.
        if (!settled && atomic_load_explicit(&sq_out.held, memory_order_relaxed)) {
            settled = true;
            pthread_mutex_unlock(&p->lock);
            sq_out_send();
            pthread_mutex_lock(&p->lock);
            continue;
        }
        if (!pg_cond_wait(&p->avail, &p->lock, until)) goto timed_out;
    }
timed_out:
    pthread_mutex_unlock(&p->lock);
    pg_set_err(code, msg, "", "timed out waiting for a database connection");
    return false;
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

static SqHandle *sqx_postgres__open(SqStr url, int64_t connections, double wait, double timeout, bool prepared,
                                    SqStr *code, SqStr *msg) {
    if (connections < 1 || connections > 10000) {
        pg_set_err(code, msg, "", "connections must be between 1 and 10000");
        return NULL;
    }
    if (isnan(wait) || isinf(wait) || wait <= 0) {
        pg_set_err(code, msg, "", "wait must be a positive finite number");
        return NULL;
    }
    if (isnan(timeout) || isinf(timeout) || timeout < 0) {
        pg_set_err(code, msg, "", "timeout must be a non-negative finite number");
        return NULL;
    }
    char *u = sq_cstr(url);
    if (!u) { pg_set_err(code, msg, "", "NUL byte in URL"); return NULL; }
    PgConn *first = pg_check_url(u, code, msg) ? pg_connect(u, sq_seconds() + wait, prepared, timeout, code, msg) : NULL;
    if (!first) { free(u); return NULL; }
    PgPool *p = sq_handle_new(sizeof *p, pg_pool_drop);
    p->url = u;
    p->max_conns = (int)connections;
    p->wait = wait;
    p->timeout = timeout;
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
    bool has_int;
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
    memset(pp, 0, sizeof *pp);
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
            pp->types[i] = PG_OID_INT8;
            pp->has_int = true;
            pp->vals[i] = buf;
            break;
        }
        case 3: { // float
            double x = *(double *)p;
            pp->types[i] = PG_OID_FLOAT8;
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

static bool pg_is_vec(const SqType *t) {
    if (pg_is_option(t)) t = t->variants[0].fields->type;
    return t->kind == SQ_VEC && t->elem->kind != SQ_U8;
}
static const struct PgType *pg_type(const PgConn *slot, PgOid oid) {
    for (int i = 0; i < slot->ntypes; i++)
        if (slot->types[i].oid == oid) return slot->types + i;
    return NULL;
}
/// Asks about the types in `res` that are not built in, if arrays are wanted. False if that failed.
static bool pg_learn(PgPool *p, PgConn *slot, const PGresult *res, const SqType *t, SqStr *code, SqStr *msg) {
    bool wanted = pg_is_vec(t);
    for (int i = 0; t->kind == SQ_STRUCT && i < t->n; i++) wanted |= pg_is_vec(t->fields[i].type);
    int n = wanted ? PQnfields(res) : 0, more = 0;
    for (int i = 0; i < n; i++) more += PQftype(res, i) >= 16384 && !pg_type(slot, PQftype(res, i));
    // It forgets before it learns, not in between: all that this result has must be known together.
    if (more && slot->ntypes + more > 64) slot->ntypes = 0;
    for (int i = 0; i < n; i++) {
        PgOid oid = PQftype(res, i);
        if (oid < 16384 || pg_type(slot, oid)) continue;
        char q[160];
        snprintf(q, sizeof q,
                 "SELECT typdelim FROM pg_catalog.pg_type WHERE oid = %u AND typoutput = 'pg_catalog.array_out'::regproc",
                 oid);
        bool late = false;
        PGresult *r = pg_run_simple(slot->conn, q, pg_ctrl_deadline(p), &late);
        if (!r || PQresultStatus(r) != PG_RES_TUPLES_OK) {
            if (late || !r) pg_set_err(code, msg, "", late ? "database command timed out" : PQerrorMessage(slot->conn));
            else pg_res_err(slot->conn, r, false, code, msg);
            if (late || pg_conn_dead(slot->conn, r)) pg_close_conn(slot);
            PQclear(r);
            return false;
        }
        if (slot->ntypes == slot->cap_types) {
            slot->cap_types = slot->cap_types ? slot->cap_types * 2 : 8;
            slot->types = sq_realloc(slot->types, (size_t)slot->cap_types * sizeof *slot->types);
        }
        slot->types[slot->ntypes].oid = oid;
        const char *v = PQntuples(r) > 0 && PQnfields(r) > 0 ? PQgetvalue(r, 0, 0) : NULL;
        slot->types[slot->ntypes++].by = v ? *v : 0;
        PQclear(r);
    }
    return true;
}

static PgOid pg_array_elem_oid(const PgConn *slot, PgOid oid, char *by) {
    *by = ',';
    const struct PgType *own = pg_type(slot, oid);
    if (own) {
        *by = own->by;
        return *by ? PG_OID_TEXT : 0;
    }
    switch (oid) {
    case 1000: return PG_OID_BOOL;
    case 1001: return PG_OID_BYTEA;
    case 1005: return PG_OID_INT2;
    case 1007: return PG_OID_INT4;
    case 1016: return PG_OID_INT8;
    case 1028: return PG_OID_OID;
    case 1021: return PG_OID_FLOAT4;
    case 1022: return PG_OID_FLOAT8;
    case 1231: return PG_OID_NUMERIC;
    default: break;
    }
    // Built-in comma-delimited array types (pg_type where typcategory='A' and oid<10000 and typdelim=',' and array_out).
    static const PgOid text_arrs[] = {
        143,  199,  210,  270,  271,  272,  273,  629,  651,  719,  775,  791,  1002, 1003, 1006, 1008, 1009, 1010,
        1011, 1012, 1013, 1014, 1015, 1017, 1018, 1019, 1027, 1034, 1040, 1041, 1115, 1182, 1183, 1185, 1187, 1263,
        1270, 1561, 1563, 2201, 2207, 2208, 2209, 2210, 2211, 2949, 2951, 3221, 3643, 3644, 3645, 3735, 3770, 3807,
        3905, 3907, 3909, 3911, 3913, 3927, 4073, 4090, 4097, 4192, 5039, 6150, 6151, 6152, 6153, 6155, 6157};
    for (size_t i = 0; i < sizeof text_arrs / sizeof text_arrs[0]; i++)
        if (text_arrs[i] == oid) return PG_OID_TEXT;
    return 0;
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

static bool pg_parse_array(const PgConn *slot_of, PgOid col_oid, const char *s, int len, const SqType *vec_t, SqVec **out) {
    char by;
    PgOid elem_oid = pg_array_elem_oid(slot_of, col_oid, &by);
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
            while (pos < len && s[pos] != by && s[pos] != '}') {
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
        if (pos < len && s[pos] == by) {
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
static int pg_cell(const PgConn *slot, const PGresult *res, int row, int col, const SqType *t, void *p) {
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
        return pg_parse_array(slot, oid, val, len, t, (SqVec **)p) ? 0 : 2;
    }
    return pg_parse_scalar(oid, val, len, t, p) ? 0 : 2;
}

static bool pg_rows(const PgConn *slot, const PGresult *res, const SqType *t, SqVec **rows, bool one, SqStr *code, SqStr *msg) {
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
            int err = pg_cell(slot, res, r, 0, t, p);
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
                    pg_col_err(code, msg, t->fields[i].type->kind == SQ_ARRAY ? "a `Vec` is needed, not an array of fixed size, for column: " : "unsupported field type: ", t->fields[i].name);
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
            int err = pg_cell(slot, res, r, cols[i], f->type, p + f->offset);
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

static bool pg_ident_char(unsigned char c) {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

static bool pg_quotes(char c) { return (unsigned char)c >= 128 || c == '"' || c == '\'' || c == '`' || c == ' '; }

static bool pg_name_char(char c) { return (unsigned char)c >= 128 || pg_ident_char((unsigned char)c); }

/// The message has `name` between quotes, which look different in each language.
static bool pg_mentions_stmt(const char *primary, const char *name) {
    if (!primary || !name || !*name) return false;
    size_t n = strlen(name);
    for (const char *p = primary; (p = strstr(p, name)) != NULL; p += n)
        if (p > primary && pg_quotes(p[-1]) && pg_quotes(p[n])) return true;
    return false;
}

/// A string goes on with the next quote if only a line break is between them. Gives that quote, or NULL.
static const char *pg_goes_on(const char *p) {
    bool line = false;
    for (;; p++) {
        if (p[0] == '-' && p[1] == '-') p += strcspn(p, "\r\n");
        if (*p == '\n' || *p == '\r') line = true;
        else if (*p != ' ' && *p != '\t' && *p != '\f' && *p != '\v') return line && *p == '\'' ? p : NULL;
    }
}
/// Where the comment, string or quoted name that begins at `p` ends, or `p` if none does.
static const char *pg_skip(const char *p, bool in_name) {
    if (p[0] == '-' && p[1] == '-') return p + strcspn(p, "\r\n");
    if (p[0] == '/' && p[1] == '*') {
        int depth = 1;
        for (p += 2; *p && depth; p++) {
            if (p[0] == '*' && p[1] == '/') depth--, p++;
            else if (p[0] == '/' && p[1] == '*') depth++, p++;
        }
        return p;
    }
    // A doubled quote ends one and begins the next, which comes to the same.
    if (*p == '"' || *p == '\'') {
        const char *end = strchr(p + 1, *p);
        return end ? end + 1 : p + strlen(p);
    }
    if ((*p == 'e' || *p == 'E') && p[1] == '\'' && !in_name) {
        for (p += 2; *p; p++) {
            if (*p == '\\' && p[1]) p++;
            else if (*p == '\'' && p[1] == '\'') p++;
            else if (*p == '\'') {
                const char *more = pg_goes_on(p + 1);
                if (!more) return p + 1;
                p = more;
            }
        }
        return p;
    }
    if (*p == '$' && !in_name && !(p[1] >= '0' && p[1] <= '9')) {
        size_t n = 1;
        while (pg_name_char(p[n])) n++;
        if (p[n++] != '$') return p;
        for (const char *q = p + n; (q = strchr(q, '$')); q++)
            if (!strncmp(q, p, n)) return q + n;
        return p + strlen(p);
    }
    return p;
}

static bool pg_check_params(const char *sql, int n, SqStr *code, SqStr *msg) {
    if (n == 0) return true;
    bool stack[64] = {0};
    bool *seen = n <= 64 ? stack : calloc((size_t)n, sizeof(bool));
    if (!seen) sq_trap(0, "out of memory");
    for (const char *p = sql; *p; p++) {
        bool in_name = p > sql && pg_name_char(p[-1]);
        const char *after = pg_skip(p, in_name);
        if (after != p) {
            p = after - 1;
            continue;
        }
        if (*p == '$' && !in_name && p[1] >= '1' && p[1] <= '9') {
            int num = 0;
            const char *d = p + 1;
            while (*d >= '0' && *d <= '9') {
                if (num <= n) num = num * 10 + (*d - '0');
                d++;
            }
            if (num >= 1 && num <= n) seen[num - 1] = true;
            p = d - 1;
        }
    }
    bool ok = true;
    for (int i = 0; i < n; i++) {
        if (!seen[i]) {
            char buf[96];
            snprintf(buf, sizeof buf, "there %s %d %s but no $%d", n == 1 ? "is" : "are", n,
                     n == 1 ? "value" : "values", i + 1);
            pg_set_err(code, msg, "", buf);
            ok = false;
            break;
        }
    }
    if (seen != stack) free(seen);
    return ok;
}

static bool pg_is_dml_tag(const char *tag) {
    return tag && (!strncmp(tag, "INSERT ", 7) || !strncmp(tag, "UPDATE ", 7) || !strncmp(tag, "DELETE ", 7) ||
                   !strncmp(tag, "MERGE ", 6));
}

static int64_t pg_cmd_tuples(PGresult *res) {
    const char *ct = PQcmdTuples(res);
    int64_t n = 0;
    if (ct && *ct) sq_parse_i((SqStr){0, ct, (int64_t)strlen(ct)}, &n);
    return n;
}

static bool sqx_postgres__run(SqHandle *h, SqStr sql, SqVec *params, int64_t mode, SqVec **rows, int64_t *changed,
                              SqStr *code, SqStr *msg, const SqType *param_t, const SqType *row_t) {
    PgPool *pool = (PgPool *)h;
    char *q = sq_cstr(sql);
    if (!q) { pg_set_err(code, msg, "", "NUL byte in SQL"); return false; }
    PgParams pp = {0};
    if (mode != 1 && (!pg_params_build(params, param_t, &pp, code, msg) || !pg_check_params(q, pp.n, code, msg))) {
        pg_params_free(&pp);
        free(q);
        return false;
    }
    PgTx *tx = pg_tx_find(pool);
    bool in_tx = tx != NULL, is_fresh = false, ok = false, healthy = true, retried_conn = false, retried_prep = false;
    PgConn *slot = NULL;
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
    double until = pool->timeout > 0 ? sq_seconds() + pool->timeout + (pool->prepared ? 5.0 : 0.0) : INFINITY;
    PGresult *res = NULL;
    bool timed_out = false, was_cached = false;
    pg_saw_reset = pg_saw_forget = false;
    if (mode == 1) {
        res = pg_run_simple(slot->conn, q, until, &timed_out);
    } else if (!pool->prepared) {
        if (PQsendQueryParams(slot->conn, q, pp.n, pp.types, pp.vals, pp.lens, pp.fmts, 0))
            res = pg_wait_result(slot->conn, until, &timed_out);
    } else {
        PgStmt *st = pg_cache_find(slot, q, pp.n, pp.types);
        if (st) {
            was_cached = true;
        } else {
            char name[24];
            snprintf(name, sizeof name, "sq_%" PRIu64, ++slot->next_stmt);
            PGresult *pr = PQsendPrepare(slot->conn, name, q, pp.n, pp.types) ? pg_wait_result(slot->conn, until, &timed_out) : NULL;
            if (timed_out) { PQclear(pr); goto timed_out_err; }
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
                pg_res_err(slot->conn, pr, pp.has_int, code, msg);
                healthy = !dead;
                PQclear(pr);
                goto finish;
            }
            PQclear(pr);
            st = pg_cache_put(pool, slot, q, pp.n, pp.types, name);
            if (!slot->conn) { pg_set_err(code, msg, "", "connection closed"); healthy = false; goto finish; }
        }
        if (PQsendQueryPrepared(slot->conn, st->name, pp.n, pp.vals, pp.lens, pp.fmts, 0))
            res = pg_wait_result(slot->conn, until, &timed_out);
        if (!timed_out && was_cached && res && PQresultStatus(res) == PG_RES_FATAL_ERROR) {
            const char *state = PQresultErrorField(res, 'C');
            const char *routine = PQresultErrorField(res, 'R');
            const char *primary = PQresultErrorField(res, 'M');
            // Only if this statement did not begin. An error inside a function that it calls has a context, and what
            // was done before that must not be done twice.
            bool outer = !PQresultErrorField(res, 'W');
            bool reval = outer && state && !strcmp(state, "0A000") && routine && !strcmp(routine, "RevalidateCachedQuery");
            bool missing = outer && state && !strcmp(state, "26000") && pg_mentions_stmt(primary, st->name) &&
                           (!routine || !strcmp(routine, "FetchPreparedStatement"));
            if (reval || missing) {
                pg_cache_remove(pool, slot, 0, reval);
                if (!in_tx && !retried_prep && slot->conn && PQstatus(slot->conn) == PG_CONN_OK) {
                    PQclear(res);
                    retried_prep = true;
                    goto again;
                }
            } else if (state && (!strncmp(state, "22", 2) || !strncmp(state, "42", 2))) {
                pg_cache_remove(pool, slot, 0, true);
            }
        }
    }

    if (timed_out) {
    timed_out_err:
        pg_set_err(code, msg, "", "statement timed out");
        healthy = false;
        goto finish;
    }
    if (!res) { pg_set_err(code, msg, "", PQerrorMessage(slot->conn)); healthy = false; goto finish; }
    int st = PQresultStatus(res);
    if (st == PG_RES_COPY_IN || st == PG_RES_COPY_OUT || st == PG_RES_COPY_BOTH) {
        pg_set_err(code, msg, "", "COPY streaming is not supported");
        healthy = false;
    } else if (mode == 1) {
        if (st == PG_RES_COMMAND_OK || st == PG_RES_TUPLES_OK || st == PG_RES_EMPTY_QUERY) ok = true;
        else { pg_res_err(slot->conn, res, false, code, msg); healthy = !pg_conn_dead(slot->conn, res); }
    } else if (st == PG_RES_EMPTY_QUERY) {
        pg_set_err(code, msg, "", "expected one statement");
    } else if (st == PG_RES_COMMAND_OK) {
        if (mode == 0) { *changed = pg_cmd_tuples(res); ok = true; }
        else pg_set_err(code, msg, "", "query returned no columns");
    } else if (st == PG_RES_TUPLES_OK) {
        if (mode == 0) { *changed = pg_is_dml_tag(PQcmdStatus(res)) ? pg_cmd_tuples(res) : 0; ok = true; }
        else if (pg_learn(pool, slot, res, row_t, code, msg)) ok = pg_rows(slot, res, row_t, rows, mode == 3, code, msg);
        else healthy = slot->conn != NULL;
    } else {
        pg_res_err(slot->conn, res, pp.has_int, code, msg);
        healthy = !pg_conn_dead(slot->conn, res);
    }
    PQclear(res);
    if (pg_saw_forget) pg_cache_clear(slot);
    if (pg_saw_reset && healthy) healthy = pg_set_again(pool, slot);

finish:
    if (in_tx) { if (!healthy) pg_close_conn(slot); }
    else if (slot) pg_return(pool, slot, healthy);
cleanup:
    pg_params_free(&pp);
    free(q);
    return ok;
}

// ---- transactions

static void pg_sp_rollback(PgConn *slot, int64_t depth, double until) {
    if (!slot || !slot->conn || PQstatus(slot->conn) != PG_CONN_OK) return;
    char sql[96];
    snprintf(sql, sizeof sql, "ROLLBACK TO SAVEPOINT squid_sp_%" PRId64 "; RELEASE SAVEPOINT squid_sp_%" PRId64, depth,
             depth);
    bool to = false;
    if (!pg_exec_simple(slot->conn, sql, until, NULL, NULL, NULL, &to) && to) pg_close_conn(slot);
}

static int64_t sqx_postgres__tx_begin(SqHandle *h, SqStr *sql_out, SqStr *code, SqStr *msg) {
    PgPool *pool = (PgPool *)h;
    PgTx *tx = pg_tx_find(pool);
    double until = pg_ctrl_deadline(pool);
    if (tx) {
        if (!tx->slot || !tx->slot->conn || PQstatus(tx->slot->conn) != PG_CONN_OK) {
            pg_set_err(code, msg, "", "connection closed");
            return 0;
        }
        int next = tx->depth + 1;
        char sql[48];
        snprintf(sql, sizeof sql, "SAVEPOINT squid_sp_%d", next);
        bool to = false;
        if (!pg_exec_simple(tx->slot->conn, sql, until, code, msg, NULL, &to)) {
            if (to) pg_close_conn(tx->slot);
            sq_str_drop(*sql_out);
            *sql_out = sq_str_lossy(sql, (int64_t)strlen(sql));
            return 0;
        }
        tx->depth = next;
        return next;
    }
    PgConn *slot = NULL;
    bool is_fresh = false;
    if (!pg_borrow(pool, &slot, &is_fresh, code, msg)) return 0;
    bool dead = false, to = false;
    if (!pg_exec_simple(slot->conn, "BEGIN", until, code, msg, &dead, &to)) {
        pg_return(pool, slot, !dead);
        if (to || !dead || is_fresh) {
            sq_str_drop(*sql_out);
            *sql_out = SQ_LIT("BEGIN");
            return 0;
        }
        if (!pg_borrow(pool, &slot, &is_fresh, code, msg)) return 0;
        dead = false;
        if (!pg_exec_simple(slot->conn, "BEGIN", pg_ctrl_deadline(pool), code, msg, &dead, NULL)) {
            pg_return(pool, slot, !dead);
            sq_str_drop(*sql_out);
            *sql_out = SQ_LIT("BEGIN");
            return 0;
        }
    }
    tx = sq_alloc(sizeof *tx);
    *tx = (PgTx){pool, slot, 1, pg_tx_head};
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
    double until = pg_ctrl_deadline(pool);
    if (depth == 1) {
        PgConn *slot = tx->slot;
        pg_tx_pop(pool, tx);
        bool dead = false, ok = false;
        const char *aborted = "a statement in this transaction failed, so nothing was saved";
        if (!slot || !slot->conn || PQstatus(slot->conn) != PG_CONN_OK) {
            pg_set_err(code, msg, "", "connection closed");
            dead = true;
        } else if (PQtransactionStatus(slot->conn) == PG_TRANS_INERROR) {
            pg_exec_simple(slot->conn, "ROLLBACK", until, NULL, NULL, &dead, NULL);
            pg_set_err(code, msg, "25P02", aborted);
        } else {
            bool to = false;
            PGresult *res = pg_run_simple(slot->conn, "COMMIT", until, &to);
            if (to || !res) {
                dead = true;
                pg_set_err(code, msg, "", to ? "COMMIT timed out" : PQerrorMessage(slot->conn));
            } else {
                dead = pg_conn_dead(slot->conn, res);
                if (PQresultStatus(res) == PG_RES_COMMAND_OK) {
                    const char *tag = PQcmdStatus(res);
                    if (tag && !strcmp(tag, "COMMIT")) ok = true;
                    else if (tag && !strcmp(tag, "ROLLBACK")) pg_set_err(code, msg, "25P02", aborted);
                    else pg_set_err(code, msg, "", "COMMIT did not commit");
                } else {
                    pg_res_err(slot->conn, res, false, code, msg);
                }
                PQclear(res);
            }
        }
        bool healthy = !dead && slot && slot->conn && PQstatus(slot->conn) == PG_CONN_OK &&
                       PQtransactionStatus(slot->conn) == PG_TRANS_IDLE;
        if (slot) pg_return(pool, slot, healthy);
        return ok;
    }
    if (!tx->slot || !tx->slot->conn || PQstatus(tx->slot->conn) != PG_CONN_OK) {
        pg_set_err(code, msg, "", "connection closed");
        tx->depth = (int)depth - 1;
        return false;
    }
    char sql[64];
    snprintf(sql, sizeof sql, "RELEASE SAVEPOINT squid_sp_%" PRId64, depth);
    bool to = false;
    bool ok = pg_exec_simple(tx->slot->conn, sql, until, code, msg, NULL, &to);
    if (to) pg_close_conn(tx->slot);
    else if (!ok) pg_sp_rollback(tx->slot, depth, until);
    tx->depth = (int)depth - 1;
    return ok;
}

static void sqx_postgres__tx_rollback(SqHandle *h, int64_t depth) {
    PgPool *pool = (PgPool *)h;
    PgTx *tx = pg_tx_find(pool);
    if (!tx) return;
    double until = pg_ctrl_deadline(pool);
    if (depth == 1) {
        PgConn *slot = tx->slot;
        pg_tx_pop(pool, tx);
        bool dead = false;
        if (slot && slot->conn && PQstatus(slot->conn) == PG_CONN_OK)
            pg_exec_simple(slot->conn, "ROLLBACK", until, NULL, NULL, &dead, NULL);
        bool healthy = !dead && slot && slot->conn && PQstatus(slot->conn) == PG_CONN_OK &&
                       PQtransactionStatus(slot->conn) == PG_TRANS_IDLE;
        if (slot) pg_return(pool, slot, healthy);
        return;
    }
    pg_sp_rollback(tx->slot, depth, until);
    tx->depth = (int)depth - 1;
}

// ---- LISTEN / NOTIFY

typedef struct {
    SqHandle h;
    pthread_mutex_t lock;
    pthread_cond_t cond;
    PGconn *conn;
    bool polling;
} PgListener;

static void pg_listener_drop(SqHandle *h) {
    PgListener *l = (PgListener *)h;
    if (l->conn) PQfinish(l->conn);
    pthread_cond_destroy(&l->cond);
    pthread_mutex_destroy(&l->lock);
    free(l);
}

static SqHandle *sqx_postgres__listen(SqHandle *h, SqStr channel, SqStr *code, SqStr *msg) {
    PgPool *pool = (PgPool *)h;
    if (channel.len == 0) { pg_set_err(code, msg, "", "channel name cannot be empty"); return NULL; }
    if (channel.len > 63) { pg_set_err(code, msg, "", "channel name cannot be longer than 63 bytes"); return NULL; }
    if (memchr(channel.ptr, 0, (size_t)channel.len)) { pg_set_err(code, msg, "", "NUL byte in channel name"); return NULL; }
    double until = sq_seconds() + pool->wait;
    PGconn *c = pg_dial(pool->url, until, code, msg);
    if (!c) return NULL;
    char *ident = PQescapeIdentifier(c, channel.ptr, (size_t)channel.len);
    if (!ident) { pg_set_err(code, msg, "", PQerrorMessage(c)); PQfinish(c); return NULL; }
    size_t qlen = strlen(ident) + 8;
    char *q = sq_alloc(qlen);
    snprintf(q, qlen, "LISTEN %s", ident);
    PQfreemem(ident);
    bool ok = pg_exec_simple(c, q, until, code, msg, NULL, NULL);
    free(q);
    if (!ok) { PQfinish(c); return NULL; }
    PgListener *l = sq_handle_new(sizeof *l, pg_listener_drop);
    pthread_mutex_init(&l->lock, NULL);
    pg_cond_init(&l->cond);
    l->conn = c;
    l->polling = false;
    return &l->h;
}

/// Returns 1 with a notification, 0 on timeout, -1 on error.
static int64_t sqx_postgres__next(SqHandle *h, double seconds, SqStr *payload, SqStr *code, SqStr *msg) {
    if (isnan(seconds) || seconds < 0) { pg_set_err(code, msg, "", "seconds must be non-negative"); return -1; }
    double until = isinf(seconds) ? INFINITY : sq_seconds() + seconds;
    PgListener *l = (PgListener *)h;
    bool polled = false, settled = false;
    int64_t ret = 0;
    pthread_mutex_lock(&l->lock);
    for (;;) {
        if (l->polling) {
            // Another thread waits for the server with this listener. What was printed does not wait with us;
            // once, and without the lock.
            if (!settled && until > sq_seconds() && atomic_load_explicit(&sq_out.held, memory_order_relaxed)) {
                settled = true;
                pthread_mutex_unlock(&l->lock);
                sq_out_send();
                pthread_mutex_lock(&l->lock);
                continue;
            }
            if (!pg_cond_wait(&l->cond, &l->lock, until)) break;
            continue;
        }
        int fd = l->conn && PQstatus(l->conn) == PG_CONN_OK ? PQsocket(l->conn) : -1;
        if (fd < 0) { pg_set_err(code, msg, "", "listener connection closed"); ret = -1; break; }
        PGnotify *n = PQnotifies(l->conn);
        if (n) {
            sq_str_drop(*payload);
            *payload = n->extra ? sq_str_lossy(n->extra, (int64_t)strlen(n->extra)) : SQ_LIT("");
            PQfreemem(n);
            ret = 1;
            break;
        }
        if (!isinf(until) && until - sq_seconds() <= 0 && polled) break;
        l->polling = true;
        pthread_mutex_unlock(&l->lock);
        int r;
        if (!polled && !isinf(until) && until - sq_seconds() <= 0) {
            struct pollfd pfd = {fd, POLLIN, 0};
            do r = poll(&pfd, 1, 0); while (r < 0 && errno == EINTR);
        } else {
            r = pg_poll_fd(fd, POLLIN, until, NULL);
        }
        int err = r < 0 ? errno : 0;
        pthread_mutex_lock(&l->lock);
        polled = true;
        bool ok = r > 0 && PQconsumeInput(l->conn) && PQstatus(l->conn) == PG_CONN_OK;
        l->polling = false;
        if (r == 0) break;
        if (r < 0 || !ok) {
            char errbuf[256];
            pg_set_err(code, msg, "", r < 0 ? sq_errno_text(err, errbuf, sizeof errbuf) : PQerrorMessage(l->conn));
            ret = -1;
            break;
        }
    }
    if (ret < 0) pthread_cond_broadcast(&l->cond);
    else pthread_cond_signal(&l->cond);
    pthread_mutex_unlock(&l->lock);
    return ret;
}
