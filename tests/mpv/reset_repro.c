// Opens a DVD image through dvdnav_open_stream() (as the mpv patch does),
// reads some blocks, restarts the VM with dvdnav_reset() - the same
// vm_reset(vm, NULL, NULL, NULL) path vm_start() takes after a disc's Exit
// command - then reads again.
#define _FILE_OFFSET_BITS 64
#include <stdio.h>
#include <stdint.h>
#include <dvdnav/dvdnav.h>
static FILE *f;
static int sk(void *p, uint64_t pos) { return fseeko(f, pos, SEEK_SET) ? -1 : 0; }
static int rd(void *p, void *b, int n) { return (int)fread(b, 1, n, f); }
int main(int argc, char **argv)
{
    f = fopen(argv[1], "rb");
    dvdnav_t *d;
    dvdnav_stream_cb cb = { sk, rd, NULL };
    if (!f || dvdnav_open_stream(&d, (void *)1, &cb) != DVDNAV_STATUS_OK)
        return 2;
    uint8_t buf[2048]; int ev, len;
    for (int i = 0; i < 200; i++)
        dvdnav_get_next_block(d, buf, &ev, &len);
    printf("before reset: ok\n"); fflush(stdout);
    dvdnav_reset(d);
    for (int i = 0; i < 200; i++) {
        if (dvdnav_get_next_block(d, buf, &ev, &len) != DVDNAV_STATUS_OK) {
            printf("after reset: error (%s)\n", dvdnav_err_to_string(d));
            return 1;
        }
    }
    printf("after reset: ok\n");
    return 0;
}
