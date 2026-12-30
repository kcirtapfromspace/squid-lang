#include <openssl/evp.h>
#include <stdio.h>

int main(void) {
    unsigned char data[65536], digest[EVP_MAX_MD_SIZE];
    unsigned len;
    size_t n;
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    if (!ctx || !EVP_DigestInit_ex(ctx, EVP_sha256(), NULL)) return 1;
    while ((n = fread(data, 1, sizeof data, stdin)))
        if (!EVP_DigestUpdate(ctx, data, n)) return 1;
    if (ferror(stdin) || !EVP_DigestFinal_ex(ctx, digest, &len)) return 1;
    EVP_MD_CTX_free(ctx);
    for (unsigned i = 0; i < len; ++i) printf("%02x", digest[i]);
    puts("");
    return ferror(stdout);
}
