#!/bin/bash
# Runs inside the image of build/android/java.
set -euo pipefail
TC=$ANDROID_NDK/toolchains/llvm/prebuilt/linux-x86_64; BT=$ANDROID_HOME/build-tools/36.0.0; AJ=$ANDROID_HOME/platforms/android-36/android.jar
case $ABI in arm64-v8a) CC=aarch64-linux-android26-clang;; armeabi-v7a) CC=armv7a-linux-androideabi26-clang;; x86_64) CC=x86_64-linux-android26-clang;; esac
J=/b/android/out/java/$ABI; JDK=/work/boot/bin
W=/tmp/w; mkdir -p $W/lib/$ABI $W/z/jars $W/assets $W/cls $W/t $W/s
cp $J/lib/*.so $W/lib/$ABI/
unzip -q -j "/b/android/out/jars/beamdisc-libmpv-$ABI.jar" "lib/$ABI/libmpv.so" -d $W/lib/$ABI
"$TC/bin/$CC" -shared -fPIC -O2 -Wall -Wno-unused-parameter -I/b/vendor/mpv-src/include -o $W/lib/$ABI/libtrial.so /t/native/trial.c \
  -L$W/lib/$ABI -lmpv -llog -Wl,-z,max-page-size=16384 -Wl,--unresolved-symbols=ignore-in-shared-libs
# What runs in our Java: plain classes, and one inside libbluray's package.
$JDK/javac --release 21 -d $W/t /t/jvm/Trial.java && $JDK/jar cf $W/z/jars/trial.jar -C $W/t .
$JDK/javac -nowarn -d $W/s --patch-module java.base=/b/jars/libbluray-j2se-1.5.2.jar:/t/jvm --patch-module java.desktop=/b/jars/libbluray-awt-j2se-1.5.2.jar \
  --add-reads java.base=java.desktop,java.rmi,java.xml /t/jvm/org/videolan/TrialSandbox.java
$JDK/jar cf $W/z/jars/sandbox.jar -C $W/s org
cp /b/jars/libbluray*.jar $W/z/jars/
cp -rL $J/home $W/z/java
(cd $W/z && zip -q -r -0 $W/assets/java.zip .)
# The app itself.
/usr/lib/jvm/java-17-openjdk-amd64/bin/javac -nowarn -source 11 -target 11 -classpath $AJ -d $W/cls $(find /t/app -name '*.java')
$BT/d8 --release --lib $AJ --min-api 26 --output $W $(find $W/cls -name '*.class')
$BT/aapt2 link -o $W/app.apk -I $AJ --manifest /t/AndroidManifest.xml -A $W/assets
(cd $W && zip -q -r app.apk classes.dex lib)
$BT/zipalign -P 16 -f 4 $W/app.apk $W/aligned.apk
$BT/apksigner sign --ks /b/android/keystore/debug.keystore --ks-pass pass:android --out /t/out/beamdisc-java-test-$ABI.apk $W/aligned.apk
rm -f /t/out/*.idsig; ls -la /t/out /t/out/*.apk; unzip -l /t/out/beamdisc-java-test-$ABI.apk | tail -40
