package app.beamdisc.javatest;

import android.app.Service;
import android.content.Intent;
import android.os.IBinder;
import android.os.Process;
import java.io.File;
import java.util.*;

/** Java by itself, one process for each way of starting it. */
public abstract class Jvm extends Service {
    abstract String name();
    abstract List<String> options(Paths p);
    abstract String main();

    @Override public IBinder onBind(Intent i) {
        Paths p = new Paths(this);
        File log = new File(p.run, name() + ".txt");
        // Android starts a service again after a crash: once is enough.
        if (log.exists()) Process.killProcess(Process.myPid());
        new Thread(() -> {
            Paths.append(log, "=== " + name());
            System.loadLibrary("trial");
            Native.output(log.getPath());
            p.environment(null);
            List<String> o = new ArrayList<>(options(p));
            o.add("-Djava.io.tmpdir=" + p.cache + "/tmp");
            o.add("-XX:ErrorFile=" + p.run + "/" + name() + "-hs_err.txt");
            o.add("-XX:-UsePerfData");
            o.add("-Xrs");
            o.addAll(Paths.emulator());
            Native.java(p.libs + "/libjvm.so", o.toArray(new String[0]), main());
            Paths.append(log, "  " + Play.memory());
            Paths.append(log, "FINISHED");
            Process.killProcess(Process.myPid());
        }).start();
        return new android.os.Binder();
    }

    public static class Normal extends Jvm {
        String name() { return "java-normal"; }
        String main() { return "Trial"; }
        List<String> options(Paths p) { return Arrays.asList("-Djava.class.path=" + p.jars + "/trial.jar", "-Xmx256M", "-Xms16M", "-XX:+UseSerialGC", "-Xss2048k"); }
    }

    public static class Interpreted extends Jvm {
        String name() { return "java-interpreted"; }
        String main() { return "Trial"; }
        List<String> options(Paths p) { return Arrays.asList("-Djava.class.path=" + p.jars + "/trial.jar", "-Xmx256M", "-Xms16M", "-XX:+UseSerialGC", "-Xss2048k", "-Xint"); }
    }

    /** With what libbluray gives it (bdj.c), as far as it matters here. */
    public static class Disc extends Jvm {
        String name() { return "java-sandbox"; }
        String main() { return "org/videolan/TrialSandbox"; }
        List<String> options(Paths p) {
            return Arrays.asList("-Xmx256M", "-Xms16M", "-XX:+UseSerialGC", "-Xss2048k",
                "--patch-module=java.base=" + p.jars + "/libbluray-j2se-1.5.2.jar:" + p.jars + "/sandbox.jar",
                "--patch-module=java.desktop=" + p.jars + "/libbluray-awt-j2se-1.5.2.jar",
                "--add-reads=java.base=java.desktop", "--add-reads=java.base=java.rmi", "--add-reads=java.base=java.xml",
                "--add-opens=java.base/org.videolan=java.desktop", "--add-exports=java.base/org.dvb.ui=java.desktop",
                "--add-exports=java.desktop/sun.awt.image=java.base", "-Djava.security.manager=allow");
        }
    }
}
