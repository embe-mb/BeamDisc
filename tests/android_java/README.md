# Test app: Blu-ray Java menus on Android

An app of its own (`app.beamdisc.javatest`), only for testing. Opening it runs
everything by itself and saves a report (a zip) in Downloads.

1. Java 21 alone, in three processes: as usual, interpreted, and with
   libbluray's settings and sandbox.
2. After signing in to a BeamDisc server: a UHD and a Blu-ray with Java menus,
   through BeamDisc's own libmpv: menu, buttons, film, pop-up menu, back to the
   menu, close and open again.

It only ever reads from the server. Signing in is the one exception.

Build: `build/android/java/build_in_docker.sh`, the Android app's libmpv
(`build/android/build_in_docker.sh`), then `tests/android_java/build_in_docker.sh`.
