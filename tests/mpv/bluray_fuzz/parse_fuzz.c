/* Damages real disc files at random and gives them to libbluray's readers.
 * parse_fuzz <seconds> <seed> <crash dir> <file>...   (ASan + UBSan build) */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <libbluray/bluray.h>
struct mobj_objects; struct bdjo_data;
struct mobj_objects *bd_read_mobj(const char *); void bd_free_mobj(struct mobj_objects *);
struct bdjo_data *bd_read_bdjo(const char *); void bd_free_bdjo(struct bdjo_data *);
static unsigned long long s;
static unsigned r(unsigned n) { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return n ? (s >> 16) % n : 0; }
int main(int c, char **v) {
    int secs = atoi(v[1]); s = strtoull(v[2], 0, 10) * 2654435761u + 1;
    time_t end = time(0) + secs; long runs = 0, ok = 0;
    char out[300];
    bd_set_debug_mask(0);
    while (time(0) < end) {
        const char *f = v[4 + r(c - 4)], *ext = strrchr(f, '.');
        FILE *i = fopen(f, "rb"); if (!i) return 2;
        fseek(i, 0, SEEK_END); long n = ftell(i); rewind(i);
        unsigned char *b = malloc(n + 1); n = fread(b, 1, n, i); fclose(i);
        int k = 1 + r(12);
        while (k-- && n > 8) {
            /* the start holds the counts and lengths: hit it more often */
            unsigned p = r(2) ? r(n) : r(n < 400 ? n : 400);
            switch (r(5)) {
            case 0: b[p] = r(256); break;
            case 1: b[p] ^= 1 << r(8); break;
            case 2: b[p] = 0xff; if (p + 1 < n) b[p + 1] = 0xff; break;
            case 3: b[p] = 0; break;
            case 4: if (!r(6)) n = 8 + r(n - 8); break;
            }
        }
        snprintf(out, sizeof out, "%s/cur-%s%s", v[3], v[2], ext);
        FILE *o = fopen(out, "wb"); fwrite(b, 1, n, o); fclose(o); free(b);
        void *x = 0;
        if (!strcmp(ext, ".mpls")) { if ((x = bd_read_mpls(out))) bd_free_mpls(x); }
        else if (!strcmp(ext, ".clpi")) { if ((x = bd_read_clpi(out))) bd_free_clpi(x); }
        else if (!strcmp(ext, ".bdjo")) { if ((x = bd_read_bdjo(out))) bd_free_bdjo(x); }
        else if (!strcmp(ext, ".bdmv")) { if ((x = bd_read_mobj(out))) bd_free_mobj(x); }
        runs++; ok += !!x;
    }
    unlink(out);
    printf("seed %s: %ld files, %ld still accepted, no fault\n", v[2], runs, ok);
    return 0;
}
