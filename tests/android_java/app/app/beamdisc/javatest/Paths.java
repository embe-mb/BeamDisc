package app.beamdisc.javatest;

import android.content.Context;
import android.system.Os;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.*;
import java.util.zip.*;

/** Where everything is. Java's libraries are where Android put them, the rest is unpacked here. */
final class Paths {
    final File files, java, jars, run, cache;
    final String libs;

    Paths(Context c) {
        files = c.getFilesDir();
        java = new File(files, "java");
        jars = new File(files, "jars");
        run = new File(files, "run");
        cache = c.getCacheDir();
        libs = c.getApplicationInfo().nativeLibraryDir;
    }

    void unpack(Context c) throws Exception {
        delete(java);
        delete(jars);
        delete(run);
        run.mkdirs();
        new File(cache, "tmp").mkdirs();
        try (ZipInputStream z = new ZipInputStream(new BufferedInputStream(c.getAssets().open("java.zip")))) {
            byte[] b = new byte[1 << 16];
            for (ZipEntry e; (e = z.getNextEntry()) != null; ) {
                File f = new File(files, e.getName());
                if (!f.getCanonicalPath().startsWith(files.getCanonicalPath() + "/")) throw new IOException(e.getName());
                if (e.isDirectory()) { f.mkdirs(); continue; }
                f.getParentFile().mkdirs();
                try (OutputStream o = new FileOutputStream(f)) { for (int n; (n = z.read(b)) > 0; ) o.write(b, 0, n); }
            }
        }
        // libbluray looks for Java's library inside its folder.
        File s = new File(java, "lib/server");
        s.mkdirs();
        Os.symlink(libs + "/libjvm.so", s + "/libjvm.so");
        // The fonts a disc's program gets when it brings none.
        File fonts = new File(java, "lib/fonts");
        fonts.mkdirs();
        String[][] want = {
            {"LucidaSans", "Roboto-Regular.ttf", "RobotoStatic-Regular.ttf"},
            {"LucidaBright", "NotoSerif-Regular.ttf", "Roboto-Regular.ttf"},
            {"LucidaTypewriter", "DroidSansMono.ttf", "CutiveMono.ttf"}};
        String[][] styles = {{"Regular", "DemiBold", "Oblique", "DemiOblique"}, {"Regular", "DemiBold", "Italic", "DemiItalic"}, {"Regular", "Bold", "Oblique", "BoldOblique"}};
        for (int i = 0; i < want.length; i++)
            for (int k = 1; k < 3; k++) {
                File f = new File("/system/fonts/" + want[i][k]);
                if (!f.exists()) continue;
                for (String st : styles[i]) Os.symlink(f.getPath(), new File(fonts, want[i][0] + st + ".ttf").getPath());
                break;
            }
    }

    /** What libjvm and libbluray read from the environment. */
    void environment(String javaOptions) {
        Native.setenv("JAVA_HOME", java.getPath());
        Native.setenv("LIBBLURAY_CP", jars.getPath() + "/");
        Native.setenv("HOME", files.getPath());
        Native.setenv("XDG_CACHE_HOME", cache.getPath());
        Native.setenv("XDG_DATA_HOME", files.getPath() + "/data");
        Native.setenv("BD_DEBUG_MASK", "0x2800");
        if (javaOptions != null) Native.setenv("JAVA_TOOL_OPTIONS", javaOptions);
    }

    /** Whether this is ARM code on a PC's emulator. */
    static final boolean PC = android.os.Build.SUPPORTED_ABIS[0].startsWith("x86") && System.getProperty("os.arch", "").startsWith("a");

    /** It gives a made-up size for the cache's lines, which only 64-bit Java looks at. */
    static List<String> emulator() {
        return PC && System.getProperty("os.arch").equals("aarch64") ? Arrays.asList("-XX:-UseBlockZeroing") : Collections.emptyList();
    }

    static void delete(File f) {
        if (!Files.isSymbolicLink(f.toPath())) {
            File[] l = f.listFiles();
            if (l != null) for (File x : l) delete(x);
        }
        f.delete();
    }

    static String read(File f) {
        try (InputStream in = new FileInputStream(f)) {
            return new String(all(in), StandardCharsets.UTF_8);
        } catch (IOException e) {
            return "";
        }
    }

    static byte[] all(InputStream in) throws IOException {
        ByteArrayOutputStream o = new ByteArrayOutputStream();
        byte[] b = new byte[1 << 16];
        for (int n; (n = in.read(b)) > 0; ) o.write(b, 0, n);
        return o.toByteArray();
    }

    static synchronized void append(File f, String line) {
        try (OutputStream o = new FileOutputStream(f, true)) {
            o.write((line + "\n").getBytes(StandardCharsets.UTF_8));
        } catch (IOException e) {
            android.util.Log.e("javatest", "log", e);
        }
    }
}
