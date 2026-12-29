#ifdef __APPLE__
#include <crt_externs.h>
#define SQ_ENV (*_NSGetEnviron())
#else
extern char **environ;
#define SQ_ENV environ
#endif

static SqVec *sqx_env_args(void) {
    SqVec *args = NULL;
    for (int i = 1; i < sq_argc; i++) {
        SqStr s = sq_str_lossy(sq_argv[i], strlen(sq_argv[i]));
        sq_vec_push(&args, &s, &sq_t_str);
    }
    return args;
}

static SqStr sqx_env_program(void) {
    return sq_argc ? sq_str_lossy(sq_argv[0], strlen(sq_argv[0])) : SQ_LIT("");
}

static SqMap *sqx_env_all(void) {
    SqMap *m = NULL;
    for (char **p = SQ_ENV; p && *p; p++) {
        char *eq = strchr(*p, '=');
        if (!eq || eq == *p) continue;
        SqStr k = sq_str_lossy(*p, eq - *p);
        SqStr v = sq_str_lossy(eq + 1, strlen(eq + 1));
        sq_map_insert(&m, &k, &v, &sq_t_str, &sq_t_str);
    }
    return m;
}

static bool sqx_env__get(SqStr name, SqStr *out) {
    char *s = sq_cstr(name);
    const char *v = s && *s && !strchr(s, '=') ? getenv(s) : NULL;
    free(s);
    if (!v) return false;
    sq_str_drop(*out);
    *out = sq_str_lossy(v, strlen(v));
    return true;
}

static SqStr sqx_env__cwd(void) {
    for (size_t n = 256; n <= INT_MAX; n *= 2) {
        char *p = sq_alloc(n);
        while (!getcwd(p, n)) {
            if (errno == EINTR) continue;
            int e = errno;
            free(p);
            if (e != ERANGE) return SQ_LIT("");
            p = NULL;
            break;
        }
        if (p) {
            size_t len = strlen(p);
            SqStr s = sq_utf8_ok((uint8_t *)p, len) ? sq_str_new(p, len) : SQ_LIT("");
            free(p);
            return s;
        }
    }
    return SQ_LIT("");
}
