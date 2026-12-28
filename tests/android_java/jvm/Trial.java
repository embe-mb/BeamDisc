import java.io.*;
import java.nio.charset.Charset;
import java.util.*;
import java.util.concurrent.*;
import java.util.concurrent.atomic.*;

/** What a disc's program needs from Java, one thing at a time. */
public class Trial {
    interface Check { Object run() throws Throwable; }

    static void check(String name, Check c) {
        System.out.println("... " + name);
        long t = System.nanoTime();
        try {
            Object r = c.run();
            System.out.println("PASS " + name + " (" + (System.nanoTime() - t) / 1000000 + " ms) " + (r == null ? "" : r));
        } catch (Throwable e) {
            System.out.println("FAIL " + name + ": " + e);
            e.printStackTrace(System.out);
        }
    }

    static String text;
    static int[] none;
    static int zero;

    static int deep(int n) { return deep(n + 1) + 1; }

    static double sums() {
        double s = 0;
        int[] a = new int[4096];
        for (int r = 0; r < 20000; r++)
            for (int i = 0; i < a.length; i++) {
                a[i] += i ^ r;
                s += a[i] * 0.5;
            }
        return s;
    }

    public static void run() {
        for (String k : new String[] {"java.version", "java.vm.info", "java.home", "sun.boot.library.path", "os.arch",
                "file.encoding", "sun.jnu.encoding", "java.io.tmpdir", "user.home"})
            System.out.println("  " + k + " = " + System.getProperty(k));
        check("modules", () -> ModuleLayer.boot().modules().size());
        // These arrive as signals, which Android's own Java handles as well.
        check("null pointers", () -> {
            int n = 0;
            for (int i = 0; i < 200000; i++) try { n += none.length; } catch (NullPointerException e) { n++; }
            for (int i = 0; i < 200000; i++) try { n += text.length(); } catch (NullPointerException e) { n++; }
            if (n != 400000) throw new Error("" + n);
            return null;
        });
        check("division by zero", () -> {
            int n = 0;
            for (int i = 0; i < 100000; i++) try { n += i / zero; } catch (ArithmeticException e) { n++; }
            if (n != 100000) throw new Error("" + n);
            return null;
        });
        check("speed", () -> { sums(); long t = System.nanoTime(); sums(); return (System.nanoTime() - t) / 1000000 + " ms for the second round"; });
        check("memory", () -> {
            List<byte[]> l = new ArrayList<>();
            for (int i = 0; i < 20000; i++) { l.add(new byte[16384]); if (l.size() > 1000) l.clear(); }
            System.gc();
            Runtime r = Runtime.getRuntime();
            return (r.totalMemory() - r.freeMemory() >> 20) + " of " + (r.totalMemory() >> 20) + " MB, at most " + (r.maxMemory() >> 20);
        });
        check("threads", () -> {
            ExecutorService x = Executors.newFixedThreadPool(8);
            AtomicLong n = new AtomicLong();
            Object lock = new Object();
            for (int i = 0; i < 2000; i++) x.submit(() -> { synchronized (lock) { n.incrementAndGet(); lock.notifyAll(); } Thread.sleep(0, 1000); return null; });
            x.shutdown();
            if (!x.awaitTermination(30, TimeUnit.SECONDS) || n.get() != 2000) throw new Error("" + n);
            return null;
        });
        check("timers", () -> { long t = System.nanoTime(); for (int i = 0; i < 20; i++) Thread.sleep(10); return (System.nanoTime() - t) / 1000000 + " ms for 200"; });
        check("files", () -> {
            File d = new File(System.getProperty("java.io.tmpdir"));
            d.mkdirs();
            File f = File.createTempFile("trial", "\u00e9", d);
            try (RandomAccessFile r = new RandomAccessFile(f, "rw")) { r.writeUTF("caf\u00e9"); r.seek(0); if (!r.readUTF().equals("caf\u00e9")) throw new Error("text"); }
            String p = f.getCanonicalPath();
            if (!f.delete() || f.exists()) throw new Error("delete");
            return p;
        });
        check("text encodings", () -> {
            for (String s : new String[] {"Shift_JIS", "EUC-KR", "GB18030", "Big5", "UTF-16", "windows-1252"}) new String(new byte[] {65, 66}, Charset.forName(s));
            return Charset.defaultCharset();
        });
        check("dates", () -> TimeZone.getDefault().getID() + " " + new Date());
        check("signatures", () -> { java.security.KeyPairGenerator.getInstance("EC").generateKeyPair(); return java.security.MessageDigest.getInstance("SHA-1").digest().length; });
        check("xml", () -> javax.xml.parsers.DocumentBuilderFactory.newInstance().newDocumentBuilder()
                .parse(new ByteArrayInputStream("<a><b/></a>".getBytes())).getDocumentElement().getTagName());
        check("reflection", () -> { Object o = Class.forName("java.util.ArrayList").getMethod("size").invoke(new ArrayList<Object>()); return o; });
        check("pictures", () -> {
            java.awt.image.BufferedImage b = new java.awt.image.BufferedImage(1920, 1080, java.awt.image.BufferedImage.TYPE_INT_ARGB);
            for (int i = 0; i < 1080; i++) b.setRGB(i, i, 0xff00ff00);
            return Integer.toHexString(b.getRGB(5, 5));
        });
        // Last: a PC translating ARM code gets this one wrong.
        check("stack overflow", () -> {
            for (int i = 0; i < 5; i++) try { deep(0); throw new Error("none"); } catch (StackOverflowError e) { }
            Thread t = new Thread(null, () -> { try { deep(0); } catch (StackOverflowError e) { zero = 0; } }, "deep", 1 << 20);
            t.start();
            t.join();
            return null;
        });
    }
}
