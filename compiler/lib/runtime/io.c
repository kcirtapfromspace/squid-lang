#include <poll.h>

// Not stdio's buffer, as nobody could tell whether there is something in it.
static struct { uint8_t data[1 << 16]; size_t at, end; } sq_in;

// Whether there is a byte at `sq_in.at`; waits for one.
static bool sq_in_more(void) {
    while (sq_in.at == sq_in.end) {
        ssize_t n = read(0, sq_in.data, sizeof sq_in.data);
        if (n < 0 && errno == EINTR) continue;
        sq_in.at = 0;
        sq_in.end = n > 0 ? (size_t)n : 0;
        if (n <= 0) return false;
    }
    return true;
}

// Until a line's end, or `max` bytes. False when there was nothing any more.
static bool sqx_io__read(bool line, int64_t max, SqVec **out) {
    flockfile(stdin);
    bool any = false;
    while (sq_vec_len(*out) < max && sq_in_more()) {
        any = true;
        uint8_t *from = sq_in.data + sq_in.at;
        size_t n = sq_in.end - sq_in.at;
        if ((uint64_t)n > (uint64_t)(max - sq_vec_len(*out))) n = (size_t)(max - sq_vec_len(*out));
        uint8_t *stop = line ? memchr(from, '\n', n) : NULL;
        if (stop) n = (size_t)(stop - from);
        sq_vec_own(out, n, &sq_t_u8);
        memcpy((*out)->data + (*out)->len, from, n);
        (*out)->len += n;
        sq_in.at += n + (stop != NULL);
        if (stop) {
            if (sq_vec_len(*out) && (*out)->data[(*out)->len - 1] == '\r') (*out)->len--;
            break;
        }
    }
    funlockfile(stdin);
    return any;
}

static bool sqx_io_is_ready(void) {
    flockfile(stdin);
    struct pollfd p = {.fd = 0, .events = POLLIN};
    bool ready = sq_in.at < sq_in.end || poll(&p, 1, 0) > 0;
    funlockfile(stdin);
    return ready;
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
