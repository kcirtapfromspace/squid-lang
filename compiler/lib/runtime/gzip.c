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

typedef struct {
    char *buf;
    int64_t len;
} SqGzChunk;

/// 0 done, 1 more than `limit`, 2 cut short, 3 damaged.
static int64_t sqx_gzip__unpack(SqVec *data, int64_t limit, SqVec **result) {
    int64_t n = sq_vec_len(data), in = 0, len = 0;
    if (limit < 0) limit = 0;
    if (!n) return 2;
    z_stream z = {0};
    if (inflateInit2(&z, 15 + 16) != Z_OK) sq_trap(0, "out of memory");
    // Inflate into bounded chunks (64 KiB up to 4 MiB) so oversized inputs are rejected at ~limit bytes without realloc doubling.
    int64_t chunk_cap = 65536;
    size_t parts_cap = 16, parts_len = 0;
    SqGzChunk *parts = sq_alloc(parts_cap * sizeof(SqGzChunk));
    int64_t cur_cap = limit < chunk_cap ? limit + 1 : chunk_cap;
    char *cur = sq_alloc((size_t)cur_cap);
    int64_t cur_len = 0;
    int64_t why = 0;
    bool whole = false;
    while (in < n || !whole) {
        if (whole) { // Another file follows.
            inflateReset(&z);
            whole = false;
        }
        if (cur_len == cur_cap) {
            if (parts_len == parts_cap) {
                parts_cap *= 2;
                parts = sq_realloc(parts, parts_cap * sizeof(SqGzChunk));
            }
            parts[parts_len++] = (SqGzChunk){cur, cur_len};
            if (chunk_cap < (4 << 20)) chunk_cap *= 2;
            int64_t left = limit - len;
            cur_cap = left >= chunk_cap ? chunk_cap : left + 1;
            cur = sq_alloc((size_t)cur_cap);
            cur_len = 0;
        }
        uInt give = n - in > 1 << 30 ? 1 << 30 : (uInt)(n - in);
        uInt room = cur_cap - cur_len > 1 << 30 ? 1 << 30 : (uInt)(cur_cap - cur_len);
        z.next_in = (Bytef *)data->data + in;
        z.avail_in = give;
        z.next_out = (Bytef *)cur + cur_len;
        z.avail_out = room;
        int rc = inflate(&z, Z_NO_FLUSH);
        in += give - z.avail_in;
        int64_t got = (int64_t)(room - z.avail_out);
        cur_len += got;
        len += got;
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
        if (!len) {
            *result = 0;
        } else {
            SqVec *v = sq_vec_with(len, &sq_t_u8);
            int64_t at = 0;
            for (size_t i = 0; i < parts_len; i++) {
                memcpy(v->data + at, parts[i].buf, (size_t)parts[i].len);
                at += parts[i].len;
            }
            if (cur_len) memcpy(v->data + at, cur, (size_t)cur_len);
            v->len = len;
            *result = v;
        }
        sq_vec_drop(old, &sq_t_u8);
    }
    for (size_t i = 0; i < parts_len; i++) free(parts[i].buf);
    free(parts);
    free(cur);
    return why;
}
