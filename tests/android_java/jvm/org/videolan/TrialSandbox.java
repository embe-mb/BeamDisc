package org.videolan;

import java.io.FilePermission;
import java.security.*;

/** Whether libbluray's sandbox is on and says no to what it should. */
public class TrialSandbox {
    interface Ask { void ask(); }

    static void refused(String what, Ask a) {
        try {
            a.ask();
        } catch (SecurityException e) {
            System.out.println("PASS refused: " + what);
            return;
        } catch (Throwable t) {
            System.out.println("FAIL " + what + ": " + t);
            return;
        }
        System.out.println("FAIL ALLOWED: " + what);
    }

    public static void run() throws Exception {
        String home = System.getProperty("java.io.tmpdir");
        final BDJSecurityManager sm = new BDJSecurityManager(home + "/disc", home + "/persistent", home + "/buda", Libbluray.getJavaMajor());
        refused("connecting", () -> sm.checkConnect("192.0.2.1", 80));
        refused("looking up a name", () -> sm.checkConnect("example.invalid", -1));
        refused("listening", () -> sm.checkListen(8080));
        refused("running a program", () -> sm.checkExec("/system/bin/ls"));
        refused("ending the app", () -> sm.checkExit(0));
        refused("writing outside its folders", () -> sm.checkWrite("/sdcard/trial"));
        // The rest depends on who asks: ask as a program from a disc would.
        final AccessControlContext disc = new AccessControlContext(new ProtectionDomain[] {new ProtectionDomain(null, new Permissions())});
        for (final String f : new String[] {"/proc/self/maps", "/system/build.prop", home + "/other"})
            refused("reading " + f, () -> AccessController.doPrivileged((PrivilegedAction<Object>) () -> {
                sm.checkPermission(new FilePermission(f, "read"));
                return null;
            }, disc));
        refused("loading a library", () -> AccessController.doPrivileged((PrivilegedAction<Object>) () -> {
            sm.checkLink("x");
            return null;
        }, disc));
        System.setSecurityManager(new SecurityManager() { public void checkPermission(Permission p) { } });
        System.out.println((System.getSecurityManager() != null ? "PASS" : "FAIL") + " a security manager can be set");
    }
}
