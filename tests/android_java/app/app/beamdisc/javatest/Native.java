package app.beamdisc.javatest;

import android.view.Surface;

final class Native {
    static native void setenv(String k, String v);
    static native void output(String path);
    static native void java(String libjvm, String[] options, String cls);
    static native int mpvCreate(String[] options, Surface s);
    static native int mpvCommand(String[] args);
    static native String mpvGet(String name);
    static native void mpvDestroy();
}
