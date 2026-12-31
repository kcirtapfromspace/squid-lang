// Resolve TLS on every access, including in task workers.
static void sq_set_site(const SqSite *s) { sq_site = s; }
static const SqSite **sq_site_addr(void) { return &sq_site; }
static SqPool **sq_thread_pool_addr(void) { return &sq_thread_pool; }
static void sq_main_error(const char *p, int64_t n) { fprintf(stderr, "error: %.*s\n", (int)n, p); }
