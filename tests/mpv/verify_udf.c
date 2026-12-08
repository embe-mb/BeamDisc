// Walk a UDF image served over HTTP with libudfread and print, for every
// file: "<PATH> <size> <hash>". Large files are sampled (start, middle, end).
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <curl/curl.h>
#include <udfread/udfread.h>
#include <udfread/blockinput.h>

static CURL *curl;
static const char *url;
struct sink { uint8_t *p; size_t got, cap; };
static size_t on_data(char *d, size_t s, size_t n, void *u) {
    struct sink *k = u; size_t len = s * n;
    if (k->got + len > k->cap) return 0;
    memcpy(k->p + k->got, d, len); k->got += len; return len;
}
static int bi_read(udfread_block_input *in, uint32_t lba, void *buf, uint32_t nb, int f) {
    char range[64]; struct sink k = { buf, 0, (size_t)nb * 2048 };
    snprintf(range, sizeof range, "%llu-%llu", (unsigned long long)lba * 2048,
             (unsigned long long)(lba + nb) * 2048 - 1);
    curl_easy_setopt(curl, CURLOPT_URL, url);
    curl_easy_setopt(curl, CURLOPT_RANGE, range);
    curl_easy_setopt(curl, CURLOPT_WRITEFUNCTION, on_data);
    curl_easy_setopt(curl, CURLOPT_WRITEDATA, &k);
    if (curl_easy_perform(curl) != CURLE_OK) return 0;
    return (int)(k.got / 2048);
}
static udfread_block_input input = { .read = bi_read };

static uint64_t fnv(uint64_t h, const uint8_t *p, size_t n) {
    for (size_t i = 0; i < n; i++) h = (h ^ p[i]) * 0x100000001b3ULL;
    return h;
}
static uint8_t buf[8 << 20];
static uint64_t hash_range(UDFFILE *f, uint64_t off, uint64_t len, uint64_t h) {
    udfread_file_seek(f, off, UDF_SEEK_SET);
    while (len) {
        size_t n = len < sizeof buf ? len : sizeof buf;
        ssize_t r = udfread_file_read(f, buf, n);
        if (r <= 0) { printf("READ-ERROR\n"); return 0; }
        h = fnv(h, buf, r); len -= r;
    }
    return h;
}
static void walk(udfread *udf, const char *path) {
    UDFDIR *d = udfread_opendir(udf, path[0] ? path : "/");
    if (!d) { printf("%s OPENDIR-ERROR\n", path); return; }
    struct udfread_dirent e;
    while (udfread_readdir(d, &e)) {
        if (!strcmp(e.d_name, ".") || !strcmp(e.d_name, "..")) continue;
        char p[1024]; snprintf(p, sizeof p, "%s/%s", path, e.d_name);
        if (e.d_type == UDF_DT_DIR) { walk(udf, p); continue; }
        UDFFILE *f = udfread_file_open(udf, p);
        if (!f) { printf("%s OPEN-ERROR\n", p); continue; }
        uint64_t size = udfread_file_size(f), h = 0xcbf29ce484222325ULL, S = 8 << 20;
        if (size <= 64ULL << 20) h = hash_range(f, 0, size, h);
        else { h = hash_range(f, 0, S, h); h = hash_range(f, size / 2 - S / 2, S, h); h = hash_range(f, size - S, S, h); }
        printf("%s %llu %016llx\n", p, (unsigned long long)size, (unsigned long long)h);
        udfread_file_close(f);
    }
    udfread_closedir(d);
}
int main(int argc, char **argv) {
    url = argv[1];
    curl_global_init(CURL_GLOBAL_DEFAULT); curl = curl_easy_init();
    udfread *udf = udfread_init();
    if (udfread_open_input(udf, &input) < 0) { printf("UDF-OPEN-ERROR\n"); return 1; }
    fprintf(stderr, "volume id: %s\n", udfread_get_volume_id(udf));
    walk(udf, "");
    udfread_close(udf);
    return 0;
}
