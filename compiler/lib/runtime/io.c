static bool sqx_io__read(bool line, SqVec **out) {
    flockfile(stdin);
    bool ok = true;
    for (;;) {
        errno = 0;
        int c = getc_unlocked(stdin);
        if (c == EOF) {
            if (ferror(stdin) && errno == EINTR) { clearerr(stdin); continue; }
            ok = !ferror(stdin) && sq_vec_len(*out) > 0;
            break;
        }
        if (line && c == '\n') {
            if (sq_vec_len(*out) && (*out)->data[(*out)->len - 1] == '\r') (*out)->len--;
            break;
        }
        uint8_t b = c;
        sq_vec_push(out, &b, &sq_t_u8);
    }
    funlockfile(stdin);
    return ok;
}

static bool sqx_io_write_bytes(SqVec *v) {
    if (!sq_vec_len(v)) return true;
    flockfile(stdout);
    size_t n = 0;
    while (n < (size_t)v->len) {
        errno = 0;
        n += fwrite(v->data + n, 1, v->len - n, stdout);
        if (!ferror(stdout) || errno != EINTR) break;
        clearerr(stdout);
    }
    bool ok = n == (size_t)v->len && !ferror(stdout);
    funlockfile(stdout);
    return ok;
}

static bool sqx_io_flush(void) {
    while (fflush(stdout)) if (errno != EINTR) return false;
    return true;
}

static bool sqx_io_is_terminal(void) { return isatty(STDOUT_FILENO); }
