static bool sqx_rand__word(uint64_t *seed) { return sq_random(seed, sizeof *seed); }

static SqVec *sqx_rand_bytes(int64_t n) {
    if (n <= 0 || n > INT_MAX) return NULL;
    SqVec *v = sq_vec_with(n, &sq_t_u8);
    v->len = n;
    if (!sq_random(v->data, n)) { sq_vec_drop(v, &sq_t_u8); return NULL; }
    return v;
}
