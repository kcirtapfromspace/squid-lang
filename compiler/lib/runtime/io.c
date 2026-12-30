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
    if (!line && sq_in.at == sq_in.end && sq_read_bulk(0, max, out, &sq_t_u8)) {
        funlockfile(stdin);
        return false;
    }
    bool any = sq_vec_len(*out) > 0;
    while (sq_vec_len(*out) < max && sq_in_more()) {
        any = true;
        uint8_t *from = sq_in.data + sq_in.at;
        size_t n = sq_in.end - sq_in.at;
        if ((uint64_t)n > (uint64_t)(max - sq_vec_len(*out))) n = (size_t)(max - sq_vec_len(*out));
        uint8_t *stop = line ? memchr(from, '\n', n) : NULL;
        if (stop) n = (size_t)(stop - from);
        sq_vec_own(out, n, &sq_t_u8);
        if (n) { // an empty line leaves an empty list, which has no memory
            memcpy((*out)->data + (*out)->len, from, n);
            (*out)->len += n;
        }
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

static bool sq_io_write(FILE *stream, SqVec *v) {
    if (!sq_vec_len(v)) return true;
    flockfile(stream);
    size_t n = 0;
    while (n < (size_t)v->len) {
        errno = 0;
        n += fwrite(v->data + n, 1, v->len - n, stream);
        if (!ferror(stream) || errno != EINTR) break;
        clearerr(stream);
    }
    bool ok = n == (size_t)v->len && !ferror(stream);
    funlockfile(stream);
    return ok;
}

static bool sqx_io_write_bytes(SqVec *v) { return sq_io_write(stdout, v); }
static bool sqx_io_write_error(SqVec *v) { return sq_io_write(stderr, v); }

static bool sqx_io_flush(void) {
    while (fflush(stdout)) if (errno != EINTR) return false;
    return true;
}

// A closed reader is expected here. Keep EPIPE out of stdout's sticky
// error flag, which would otherwise change the program's exit code.
static bool sqx_io_write_pipe(SqVec *v) {
    flockfile(stdout);
    bool ok = sqx_io_flush();
    for (int64_t i = 0; ok && i < sq_vec_len(v);) {
        ssize_t n = write(STDOUT_FILENO, v->data + i, v->len - i);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { ok = n < 0 && errno == EPIPE; break; }
        i += n;
    }
    funlockfile(stdout);
    return ok;
}

static bool sqx_io_is_terminal(void) { return isatty(STDOUT_FILENO); }
