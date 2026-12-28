/* Plays a disc folder through libbluray with its Java menus, pressing keys.
 * disc_run <disc> <java home> <seconds> */
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>
#include <libbluray/bluray.h>
#include <libbluray/keys.h>
#include <libbluray/overlay.h>
static int ovl;
static void argb(void *h, const struct bd_argb_overlay_s *o) { (void)h; if (o && o->cmd == BD_ARGB_OVERLAY_DRAW) ovl++; }
int main(int c, char **v) {
    BLURAY *b = bd_init(); static unsigned char buf[6144 * 32]; BD_EVENT e; int film = 0, ev = 0, err = 0, n = 0; long bytes = 0;
    (void)c;
    bd_set_player_setting_str(b, BLURAY_PLAYER_JAVA_HOME, v[2]);
    if (!bd_open_disc(b, v[1], 0)) { puts("RUN refused"); bd_close(b); return 0; }
    const BLURAY_DISC_INFO *i = bd_get_disc_info(b);
    int bdj = i->bdj_detected, ok = i->bdj_handled;
    bd_get_titles(b, TITLES_RELEVANT, 0);
    bd_register_argb_overlay_proc(b, 0, argb, 0);
    int play = bd_play(b); time_t end = time(0) + atoi(v[3]);
    while (time(0) < end) {
        int r = bd_read_ext(b, buf, sizeof buf, &e);
        do { if (e.event) { ev++; if (e.event == BD_EVENT_ERROR) { err++; if (e.param == BD_ERROR_BDJ && err == 1) film = bd_select_title(b, bd_get_main_title(b)); }
             if (e.event == BD_EVENT_STILL || e.event == BD_EVENT_STILL_TIME) { usleep(20000); bd_read_skip_still(b); } }
        } while (bd_get_event(b, &e));
        if (r > 0) bytes += r; else usleep(5000);
        usleep(1000);
        if (++n % 150 == 0) { static const int k[] = { BD_VK_DOWN, BD_VK_ENTER, BD_VK_RIGHT, BD_VK_UP, BD_VK_LEFT, BD_VK_POPUP };
            bd_user_input(b, -1, k[(n / 150) % 6]); }
    }
    printf("RUN bdj=%d handled=%d play=%d events=%d errors=%d overlays=%d film=%d MB=%ld\n", bdj, ok, play, ev, err, ovl, film, bytes >> 20);
    bd_close(b); puts("closed"); return 0;
}
