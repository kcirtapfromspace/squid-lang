// Last step of the compiler, separate so older bootstrap compilers need
// no new std/native primitive. Only the image travels through the cache.
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 4) return 126;
    char *end;
    long may = strtol(argv[3], &end, 10);
    if (!*argv[3] || *end || may < 0 || may > 63) return 126;
    uint64_t policy[] = {0x31594c4f505153ULL, (uint64_t)may};
    int stream[2];
    if (pipe(stream) || write(stream[1], policy, sizeof policy) != sizeof policy ||
        close(stream[1])) { perror("native policy"); return 126; }
    int image = open(argv[2], O_RDONLY | O_NOFOLLOW);
    if (image < 0 || unlink(argv[2])) { perror("native image"); return 126; }
    char p[32], f[32];
    snprintf(p, sizeof p, "%d", stream[0]);
    snprintf(f, sizeof f, "%d", image);
    argv[0] = argv[1];
    argv[3] = argv[2];
    argv[1] = p;
    argv[2] = f;
    execv(argv[0], argv);
    perror("native runner");
    return 126;
}
