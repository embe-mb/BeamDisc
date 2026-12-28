package app.beamdisc.javatest;

import android.app.Activity;
import android.content.Intent;
import android.graphics.Bitmap;
import android.os.*;
import android.view.*;
import java.io.*;
import java.util.*;

/**
 * Discs from the server through BeamDisc's own player, as a viewer would:
 * menu, buttons, film, pop-up menu, back to the menu, close.
 */
public abstract class Play extends Activity implements SurfaceHolder.Callback {
    /** UHD, a Blu-ray, and the UHD again with Java not compiling anything. */
    public static class A extends Play { }
    public static class B extends Play { }
    public static class C extends Play { }

    private SurfaceView view;
    private File log;
    private Paths paths;
    private String name;
    private boolean started;
    private long t0;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        paths = new Paths(this);
        name = getIntent().getStringExtra("name");
        log = new File(paths.run, name + ".txt");
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        view = new SurfaceView(this);
        setContentView(view);
        view.setSystemUiVisibility(View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY | View.SYSTEM_UI_FLAG_FULLSCREEN | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);
        view.getHolder().addCallback(this);
        if (log.exists()) { finish(); started = true; } // it ran before: Android brought it back after a crash
    }

    @Override public void surfaceCreated(SurfaceHolder h) { }
    @Override public void surfaceDestroyed(SurfaceHolder h) { if (started) say("the picture's surface went away: was the app left?"); }
    @Override public void surfaceChanged(SurfaceHolder h, int f, int w, int hh) {
        if (started || w < hh) return;
        started = true;
        new Thread(() -> {
            try { test(h.getSurface(), w, hh); } catch (Throwable t) { say("FAIL " + t); android.util.Log.e("javatest", "play", t); }
            say("FINISHED");
            runOnUiThread(this::finish);
            SystemClock.sleep(1500);
            android.os.Process.killProcess(android.os.Process.myPid());
        }).start();
    }

    @Override public void onBackPressed() { } // it ends by itself

    private void say(String s) {
        Paths.append(log, String.format(Locale.ROOT, "%7.1f %s", t0 == 0 ? 0.0 : (SystemClock.elapsedRealtime() - t0) / 1000.0, s));
    }

    private static String get(String p) { String v = Native.mpvGet(p); return v == null ? "-" : v; }
    private static boolean yes(String p) { return "yes".equals(Native.mpvGet(p)); }
    private static int num(String p) { try { return (int) Double.parseDouble(get(p)); } catch (NumberFormatException e) { return 0; } }

    static String memory() {
        Debug.MemoryInfo m = new Debug.MemoryInfo();
        Debug.getMemoryInfo(m);
        return "memory " + m.getTotalPss() / 1024 + " MB (native " + m.getMemoryStat("summary.native-heap") + ", graphics " + m.getMemoryStat("summary.graphics")
                + ", other " + m.getMemoryStat("summary.private-other") + " kB)";
    }

    private String state() {
        return "menu=" + get("disc-menu-active") + " buttons=" + get("disc-menu-buttons") + " title=" + get("current-edition") + " at=" + get("time-pos")
                + " waiting=" + get("paused-for-cache") + " drops=" + get("frame-drop-count") + "/" + get("decoder-frame-drop-count") + " avsync=" + get("avsync");
    }

    interface Test { boolean ok(); }

    /** Waits for something, noting what goes on every 10 s. */
    private boolean until(int secs, Test t) {
        long end = SystemClock.elapsedRealtime() + secs * 1000L, note = SystemClock.elapsedRealtime() + 10000;
        while (SystemClock.elapsedRealtime() < end) {
            if (t.ok()) return true;
            if (SystemClock.elapsedRealtime() > note) { say("  " + state()); note += 10000; }
            SystemClock.sleep(100);
        }
        return false;
    }

    private void wait(int secs) { until(secs, () -> false); }

    private void nav(String key) {
        say("key " + key + ": " + Native.mpvCommand(new String[] {"discnav", key}));
    }

    private int shots;

    private void picture(String what) throws Exception {
        Bitmap b = Bitmap.createBitmap(960, 960 * view.getHeight() / view.getWidth(), Bitmap.Config.ARGB_8888);
        int[] r = {-1};
        Object lock = new Object();
        synchronized (lock) {
            PixelCopy.request(view, b, c -> { synchronized (lock) { r[0] = c; lock.notify(); } }, new Handler(Looper.getMainLooper()));
            lock.wait(3000);
        }
        String f = name + "-" + String.format(Locale.ROOT, "%02d", ++shots) + "-" + what + ".jpg";
        if (r[0] == 0) try (OutputStream o = new FileOutputStream(new File(paths.run, f))) { b.compress(Bitmap.CompressFormat.JPEG, 80, o); }
        say("picture " + f + " (" + r[0] + ")");
    }

    private void smooth(String what, int secs) {
        int a = num("frame-drop-count"), d = num("decoder-frame-drop-count");
        double p = pos();
        wait(secs);
        say(String.format(Locale.ROOT, "%s for %d s: %d + %d dropped, played %.1f s, %s", what, secs, num("frame-drop-count") - a, num("decoder-frame-drop-count") - d, pos() - p, state()));
    }

    private static double pos() { try { return Double.parseDouble(get("time-pos")); } catch (NumberFormatException e) { return 0; } }

    private boolean menuUp() { return yes("disc-menu-active") && yes("disc-menu-buttons"); }

    /** The film itself: long, moving, and no menu over it. */
    private boolean filmOn() {
        if (yes("disc-menu-active") || num("duration") < 2400) return false;
        double p = pos();
        SystemClock.sleep(3000);
        return !yes("disc-menu-active") && num("duration") >= 2400 && pos() > p;
    }

    private void test(Surface s, int w, int h) throws Exception {
        t0 = SystemClock.elapsedRealtime();
        Intent in = getIntent();
        String url = in.getStringExtra("url"), token = in.getStringExtra("token");
        int rounds = in.getIntExtra("rounds", 1);
        System.loadLibrary("mpv");
        System.loadLibrary("trial");
        Native.output(new File(paths.run, name + "-output.txt").getPath());
        String java = "-XX:ErrorFile=" + paths.run + "/" + name + "-hs_err.txt -XX:-UsePerfData";
        if (in.getBooleanExtra("interpreted", false)) java += " -Xint";
        for (String o : Paths.emulator()) java += " " + o;
        paths.environment(java);
        say("=== " + name + ", " + in.getStringExtra("label") + ", " + w + "x" + h + ", " + memory());
        int r = Native.mpvCreate(new String[] {
            "config", "no", "idle", "yes", "log-file", new File(paths.run, name + "-mpv.txt").getPath(), "msg-level", "all=v",
            "vo", "gpu", "gpu-context", "android", "opengl-es", "yes", "android-surface-size", w + "x" + h, "hwdec", Paths.PC ? "mediacodec-copy" : "mediacodec,mediacodec-copy",
            "ao", "aaudio,audiotrack,opensles", "mute", "yes",
            "stream-lavf-o", "initial_request_size=131072,short_seek_size=131072", "disc-menu", "yes", "bluray-java-home", paths.java.getPath(),
            "sub-visibility", "yes", "subs-fallback", "no", "video-aspect-method", "bitstream"}, s);
        if (r < 0) { say("FAIL the player doesn't start: " + r); return; }
        Native.mpvCommand(new String[] {"change-list", "http-header-fields", "append", "Authorization: Bearer " + token});
        for (int i = 1; i <= rounds; i++) {
            say("--- round " + i + " of " + rounds);
            round(url);
            Native.mpvCommand(new String[] {"stop"});
            say((until(20, () -> yes("idle-active")) ? "PASS" : "FAIL") + " closed");
            wait(3);
            say(memory());
        }
        Native.mpvDestroy();
        say("PASS the player ended");
    }

    private void round(String url) throws Exception {
        long t = SystemClock.elapsedRealtime();
        say("open: " + Native.mpvCommand(new String[] {"loadfile", url, "replace"}));
        boolean up = until(240, () -> menuUp() || yes("disc-menus-failed"));
        if (yes("disc-menus-failed")) { say("FAIL the disc's menus can't run"); wait(10); picture("nomenus"); return; }
        say((up ? "PASS menu after " : "FAIL no menu in ") + (SystemClock.elapsedRealtime() - t) / 1000 + " s");
        wait(3);
        picture("menu");
        say(memory());
        if (!up) return;
        for (String k : new String[] {"right", "down", "left", "up"}) { nav(k); wait(2); picture(k); }
        smooth("menu", 15);
        String title = get("current-edition");
        boolean film = filmOn();
        // A disc can ask for a language first and show cards before the film.
        for (int i = 0; i < 8 && !film; i++) {
            String now = get("current-edition");
            if (menuUp()) nav("select");
            until(8, () -> !now.equals(get("current-edition")));
            wait(2);
            picture("selected");
            until(60, () -> filmOn() || menuUp());
            film = filmOn();
        }
        say((film ? "PASS" : "FAIL") + " the film plays from the menu, title " + title + " -> " + get("current-edition"));
        say("decoder " + get("hwdec-current") + ", " + get("video-params/w") + "x" + get("video-params/h") + ", " + get("container-fps") + " fps");
        smooth("film", 25);
        picture("film");
        say(memory());
        nav("popup");
        boolean pop = until(12, this::menuUp);
        wait(1);
        picture("popup");
        say((pop ? "PASS" : "NOTE no") + " pop-up menu");
        if (pop) { nav("popup"); say((until(8, () -> !yes("disc-menu-active")) ? "PASS" : "NOTE not") + " closed again"); }
        t = SystemClock.elapsedRealtime();
        nav("menu");
        boolean back = until(90, this::menuUp);
        say((back ? "PASS" : "FAIL") + " back to the menu, " + (SystemClock.elapsedRealtime() - t) / 1000 + " s");
        wait(2);
        picture("back");
    }
}
