// link: z
#include "squid.h"
#include <zlib.h>

static SqVec *sqx_gzip_compress(SqVec *data) {
    int64_t n = sq_vec_len(data), done = 0;
    z_stream z = {0};
    if (deflateInit2(&z, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY) != Z_OK) sq_trap(0, "out of memory");
    // The bound is for 32-bit sizes on some systems, so ask again as the data goes in.
    size_t cap = (size_t)n + (size_t)(n >> 10) + 64;
    char *out = sq_alloc(cap);
    int rc;
    do {
        int64_t left = n - done;
        z.next_in = left ? (Bytef *)data->data + done : 0;
        z.avail_in = left > 1 << 30 ? 1 << 30 : (uInt)left;
        done += z.avail_in;
        int flush = done == n ? Z_FINISH : Z_NO_FLUSH;
        do {
            if (z.total_out == cap) out = sq_realloc(out, cap *= 2);
            z.next_out = (Bytef *)out + z.total_out;
            size_t room = cap - z.total_out;
            z.avail_out = room > 1 << 30 ? 1 << 30 : (uInt)room;
            rc = deflate(&z, flush);
        } while (rc == Z_OK && (z.avail_in || flush == Z_FINISH));
    } while (rc != Z_STREAM_END);
    SqVec *r = sq_bytes_new(out, (int64_t)z.total_out);
    deflateEnd(&z);
    free(out);
    return r;
}

/// 0 done, 1 more than `limit`, 2 cut short, 3 damaged.
static int64_t sqx_gzip__unpack(SqVec *data, int64_t limit, SqVec **result) {
    int64_t n = sq_vec_len(data), in = 0, len = 0;
    if (limit < 0) limit = 0;
    if (!n) return 2;
    z_stream z = {0};
    if (inflateInit2(&z, 15 + 16) != Z_OK) sq_trap(0, "out of memory");
    // One byte of room past the limit shows that there is more.
    int64_t cap = limit < 65536 ? limit + 1 : 65536;
    char *out = sq_alloc((size_t)cap);
    int64_t why = 0;
    bool whole = false;
    while (in < n || !whole) {
        if (whole) { // Another file follows.
            inflateReset(&z);
            whole = false;
        }
        if (len == cap) {
            cap = cap > limit / 2 ? limit + 1 : cap * 2;
            out = sq_realloc(out, (size_t)cap);
        }
        uInt give = n - in > 1 << 30 ? 1 << 30 : (uInt)(n - in), room = cap - len > 1 << 30 ? 1 << 30 : (uInt)(cap - len);
        z.next_in = (Bytef *)data->data + in;
        z.avail_in = give;
        z.next_out = (Bytef *)out + len;
        z.avail_out = room;
        int rc = inflate(&z, Z_NO_FLUSH);
        in += give - z.avail_in;
        len += room - z.avail_out;
        if (len > limit) {
            why = 1;
            break;
        }
        if (rc == Z_STREAM_END) whole = true;
        else if (rc == Z_BUF_ERROR || (rc == Z_OK && in == n && z.avail_out)) {
            why = 2;
            break;
        } else if (rc == Z_MEM_ERROR)
            sq_trap(0, "out of memory");
        else if (rc != Z_OK) {
            why = 3;
            break;
        }
    }
    inflateEnd(&z);
    if (!why) {
        SqVec *old = *result;
        *result = len ? sq_bytes_new(out, len) : 0;
        sq_vec_drop(old, &sq_t_u8);
    }
    free(out);
    return why;
}
