package app.beamdisc.javatest;

import android.app.*;
import android.content.*;
import android.net.Uri;
import android.os.*;
import android.provider.MediaStore;
import android.system.*;
import android.text.InputType;
import android.view.*;
import android.widget.*;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.text.SimpleDateFormat;
import java.util.*;
import java.util.zip.*;

public class MainActivity extends Activity {
    private TextView text;
    private LinearLayout form;
    private Button share, again;
    private Paths p;
    private File log;
    private SharedPreferences prefs;
    private Uri report;
    private final StringBuilder shown = new StringBuilder();
    private long began;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        p = new Paths(this);
        log = new File(p.run, "summary.txt");
        prefs = getSharedPreferences("server", 0);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        LinearLayout l = new LinearLayout(this);
        l.setOrientation(LinearLayout.VERTICAL);
        l.setFitsSystemWindows(true);
        int d = (int) (16 * getResources().getDisplayMetrics().density);
        l.setPadding(d, d, d, d);
        form = new LinearLayout(this);
        form.setOrientation(LinearLayout.VERTICAL);
        form.setVisibility(View.GONE);
        share = new Button(this);
        share.setText("Share the report");
        share.setVisibility(View.GONE);
        share.setOnClickListener(v -> startActivity(Intent.createChooser(new Intent(Intent.ACTION_SEND).setType("application/zip")
                .putExtra(Intent.EXTRA_STREAM, report).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), null)));
        again = new Button(this);
        again.setText("Run everything again");
        again.setVisibility(View.GONE);
        again.setOnClickListener(v -> start());
        text = new TextView(this);
        text.setTextIsSelectable(true);
        text.setTextSize(13);
        ScrollView s = new ScrollView(this);
        s.addView(text);
        l.addView(form);
        l.addView(share);
        l.addView(again);
        l.addView(s, new LinearLayout.LayoutParams(-1, 0, 1));
        setContentView(l);
        start();
    }

    private void start() {
        share.setVisibility(View.GONE);
        again.setVisibility(View.GONE);
        form.setVisibility(View.GONE);
        shown.setLength(0);
        began = System.currentTimeMillis();
        new Thread(() -> {
            try { all(); } catch (Throwable t) { say("FAIL " + t); }
        }).start();
    }

    private void say(String s) {
        Paths.append(log, s);
        show(s);
    }

    private void show(String s) {
        runOnUiThread(() -> { shown.append(s).append('\n'); text.setText(shown); });
    }

    private void all() throws Exception {
        show("Leave this app open until it says ALL DONE. It turns the screen by itself and presses the buttons for you.\n\nUnpacking...");
        p.unpack(this);
        say("BeamDisc Java test 1, " + new Date());
        say(Build.MANUFACTURER + " " + Build.MODEL + ", Android " + Build.VERSION.RELEASE + " (" + Build.VERSION.SDK_INT + "), " + Build.DISPLAY + ", " + Arrays.toString(Build.SUPPORTED_ABIS));
        ActivityManager.MemoryInfo m = new ActivityManager.MemoryInfo();
        am().getMemoryInfo(m);
        say("page size " + Os.sysconf(OsConstants._SC_PAGESIZE) + ", kernel " + Os.uname().release + ", memory " + (m.totalMem >> 20) + " MB, free " + (m.availMem >> 20));
        if (prefs.getBoolean("discs_only", false)) say("(only the discs)");
        else for (Class<?> c : new Class<?>[] {Jvm.Normal.class, Jvm.Interpreted.class, Jvm.Disc.class}) jvm(c);
        String token = prefs.getString("token", null);
        if (token == null) {
            say("Not signed in: the discs weren't tested.");
            save();
            show("\nNOT DONE YET: sign in above to test real discs. Send the report that comes after that.");
            runOnUiThread(this::askSignIn);
        } else {
            discs(token);
            save();
            show("\nALL DONE. Press Share, or find the report in Downloads.");
        }
        runOnUiThread(() -> again.setVisibility(View.VISIBLE));
    }

    private ActivityManager am() { return (ActivityManager) getSystemService(ACTIVITY_SERVICE); }

    private boolean alive(String process) {
        List<ActivityManager.RunningAppProcessInfo> l = am().getRunningAppProcesses();
        if (l != null) for (ActivityManager.RunningAppProcessInfo i : l) if (i.processName.equals(getPackageName() + ":" + process)) return true;
        return false;
    }

    private void jvm(Class<?> c) {
        String name = c == Jvm.Normal.class ? "java-normal" : c == Jvm.Interpreted.class ? "java-interpreted" : "java-sandbox";
        String process = c == Jvm.Normal.class ? "normal" : c == Jvm.Interpreted.class ? "interpreted" : "disc";
        show("Running " + name + "...");
        ServiceConnection sc = new ServiceConnection() {
            public void onServiceConnected(ComponentName n, IBinder b) { }
            public void onServiceDisconnected(ComponentName n) { try { unbindService(this); } catch (IllegalArgumentException e) { } }
        };
        bindService(new Intent(this, c), sc, BIND_AUTO_CREATE);
        finish(name, process, 150);
        try { unbindService(sc); } catch (IllegalArgumentException e) { }
    }

    /** Waits until a test has finished or its process is gone, then sums up its log. */
    private void finish(String name, String process, int secs) {
        File f = new File(p.run, name + ".txt");
        long end = SystemClock.elapsedRealtime() + secs * 1000L;
        boolean seen = false;
        int gone = 0;
        while (SystemClock.elapsedRealtime() < end && !Paths.read(f).contains("FINISHED")) {
            SystemClock.sleep(500);
            if (alive(process)) { seen = true; gone = 0; } else if ((seen || f.exists()) && ++gone > 3) break;
        }
        String s = Paths.read(f);
        int ok = 0;
        StringBuilder bad = new StringBuilder();
        for (String line : s.split("\n")) {
            if (line.contains("PASS ")) ok++;
            if (line.contains("FAIL ")) bad.append("\n    ").append(line.trim());
        }
        String how = s.contains("FINISHED") ? "finished" : f.exists() ? "STOPPED HALFWAY (crashed or stuck)" : "NEVER STARTED";
        say(name + ": " + how + ", " + ok + " passed" + bad);
        SystemClock.sleep(1500);
    }

    private void discs(String token) {
        List<Server.Disc> l;
        try {
            show("Looking for discs with Java menus...");
            l = new Server(prefs.getString("base", ""), token).javaDiscs();
        } catch (Exception e) {
            say("FAIL the server: " + e.getMessage());
            if (String.valueOf(e.getMessage()).startsWith("401")) { prefs.edit().remove("token").apply(); runOnUiThread(this::askSignIn); }
            return;
        }
        say("discs with Java menus: " + l.size());
        if (l.isEmpty()) return;
        play(Play.A.class, "play_a", l.get(0), 3, false, token);
        if (l.size() > 1) play(Play.B.class, "play_b", l.get(1), 2, false, token);
        play(Play.C.class, "play_c", l.get(0), 1, true, token);
    }

    private void play(Class<?> c, String name, Server.Disc d, int rounds, boolean interpreted, String token) {
        String only = prefs.getString("only", null);
        if (only != null && !only.equals(name)) return;
        show("Playing: " + name + " (" + rounds + " rounds)...");
        runOnUiThread(() -> startActivity(new Intent(this, c).putExtra("name", name).putExtra("url", d.url).putExtra("label", d.label)
                .putExtra("token", token).putExtra("rounds", rounds).putExtra("interpreted", interpreted)));
        finish(name, name, 60 + rounds * 540);
    }

    private void askSignIn() {
        form.removeAllViews();
        TextView t = new TextView(this);
        t.setText("Sign in to your BeamDisc server to test real discs. This is the only thing the app ever sends that is kept there. Everything else only reads.");
        form.addView(t);
        EditText a = field("Server address (IP:18080)", InputType.TYPE_TEXT_VARIATION_URI), n = field("Name", InputType.TYPE_CLASS_TEXT),
                w = field("Password", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        a.setText(prefs.getString("base", ""));
        Button go = new Button(this);
        go.setText("Sign in and test the discs");
        form.addView(go);
        go.setOnClickListener(v -> {
            go.setEnabled(false);
            String base = Server.address(a.getText().toString()), name = n.getText().toString().trim(), pw = w.getText().toString();
            new Thread(() -> {
                try {
                    String token = Server.signIn(base, name, pw);
                    prefs.edit().putString("base", base).putString("token", token).apply();
                    runOnUiThread(() -> { form.setVisibility(View.GONE); share.setVisibility(View.GONE); again.setVisibility(View.GONE); });
                    discs(token);
                    save();
                    show("\nALL DONE. Press Share, or find the report in Downloads.");
                    runOnUiThread(() -> again.setVisibility(View.VISIBLE));
                } catch (Exception e) {
                    runOnUiThread(() -> { go.setEnabled(true); t.setText("Signing in failed: " + e.getMessage()); });
                }
            }).start();
        });
        form.setVisibility(View.VISIBLE);
    }

    private EditText field(String hint, int type) {
        EditText e = new EditText(this);
        e.setHint(hint);
        e.setInputType(type);
        e.setSingleLine(true);
        form.addView(e);
        return e;
    }

    /** Why Android says each process ended, with the crash report it kept. */
    private void exits() {
        if (Build.VERSION.SDK_INT < 30) return;
        int i = 0;
        for (ApplicationExitInfo x : am().getHistoricalProcessExitReasons(getPackageName(), 0, 30)) {
            if (x.getTimestamp() < began) continue;
            Paths.append(new File(p.run, "exits.txt"), x.toString());
            try (InputStream in = x.getTraceInputStream()) {
                if (in == null) continue;
                try (OutputStream o = new FileOutputStream(new File(p.run, "crash-" + i++ + x.getProcessName().replace(getPackageName(), "").replace(':', '-') + ".bin"))) { o.write(Paths.all(in)); }
            } catch (IOException e) { }
        }
    }

    private void save() {
        try {
            exits();
            try (InputStream in = new ProcessBuilder("logcat", "-d", "-v", "threadtime", "-t", "6000").redirectErrorStream(true).start().getInputStream();
                 OutputStream o = new FileOutputStream(new File(p.run, "logcat.txt"))) { o.write(Paths.all(in)); }
            String name = "BeamDisc-java-test-" + new SimpleDateFormat("yyyyMMdd-HHmmss", Locale.ROOT).format(new Date()) + ".zip";
            String token = prefs.getString("token", null);
            OutputStream out;
            if (Build.VERSION.SDK_INT >= 29) {
                ContentValues v = new ContentValues();
                v.put(MediaStore.MediaColumns.DISPLAY_NAME, name);
                v.put(MediaStore.MediaColumns.MIME_TYPE, "application/zip");
                v.put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS);
                report = getContentResolver().insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, v);
                out = getContentResolver().openOutputStream(report);
            } else {
                report = null;
                out = new FileOutputStream(new File(getExternalFilesDir(null), name));
            }
            try (ZipOutputStream z = new ZipOutputStream(out)) {
                File[] l = p.run.listFiles();
                if (l != null) for (File f : l) {
                    if (!f.isFile()) continue;
                    z.putNextEntry(new ZipEntry(f.getName()));
                    byte[] b;
                    try (InputStream in = new FileInputStream(f)) { b = Paths.all(in); }
                    // The sign-in never leaves the phone.
                    if (token != null && !f.getName().endsWith(".jpg"))
                        b = new String(b, StandardCharsets.ISO_8859_1).replace(token, "(token)").getBytes(StandardCharsets.ISO_8859_1);
                    z.write(b);
                    z.closeEntry();
                }
            }
            show("\nReport saved: " + (Build.VERSION.SDK_INT >= 29 ? "Downloads/" : "Android/data/" + getPackageName() + "/files/") + name);
            runOnUiThread(() -> share.setVisibility(report != null ? View.VISIBLE : View.GONE));
        } catch (Exception e) {
            show("FAIL the report: " + e);
        }
    }
}
