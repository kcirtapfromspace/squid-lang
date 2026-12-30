static bool sqx_rand__word(uint64_t *seed) { return sq_random(seed, sizeof *seed); }

static SqVec *sqx_rand_bytes(int64_t n) {
    if (n <= 0 || n > INT_MAX) return NULL;
    sq_profile_note(SQ_ALLOC, (int64_t)sizeof(SqVec) + n, 1 << 18);
    SqVec *v = malloc(sizeof *v + (size_t)n);
    if (!v || !sq_random(v->data, n)) { free(v); return NULL; }
    v->h.rc = 1;
    v->cap = v->len = n;
    return v;
}
