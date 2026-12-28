package app.beamdisc.beamdisc

import android.content.Context
import android.os.Build
import android.system.Os
import java.io.File
import java.util.zip.ZipInputStream

/**
 * The Java that comes with BeamDisc, for Blu-ray Java menus (build/android/java).
 * Its libraries are where Android put the app's own; the rest is unpacked from
 * assets/java.zip once after each install.
 */
object DiscJava {
    private var home: String? = null

    /** Java's folder, ready for libmpv, or null in a build without it. Not for the main thread. */
    @Synchronized
    fun prepare(c: Context): String? {
        home?.let { return it }
        val libs = c.applicationInfo.nativeLibraryDir
        if (!File(libs, "libjvm.so").exists() || c.assets.list("")?.contains("java.zip") != true) return null
        // Not in filesDir: Android would copy it into the user's backups.
        val root = File(c.noBackupFilesDir, "discjava")
        val stamp = File(root, "stamp")
        val build = "$libs ${c.packageManager.getPackageInfo(c.packageName, 0).lastUpdateTime}"
        if (!stamp.exists() || stamp.readText() != build) {
            delete(root)
            unpack(c, root)
            link(File(root, "java"), libs)
            stamp.writeText(build) // last: half an unpacking is done again
        }
        val java = File(root, "java").path
        // What libbluray and Java read from the environment.
        Os.setenv("JAVA_HOME", java, true)
        Os.setenv("LIBBLURAY_CP", File(root, "jars").path + "/", true)
        Os.setenv("HOME", c.filesDir.path, true)
        Os.setenv("XDG_CACHE_HOME", c.cacheDir.path, true)
        Os.setenv("XDG_DATA_HOME", File(c.filesDir, "data").path, true)
        // A PC running this ARM build by translation reports a made-up size
        // for the processor's cache lines, which Java can't work with.
        if (Build.SUPPORTED_ABIS[0].startsWith("x86") && System.getProperty("os.arch") == "aarch64") {
            Os.setenv("JAVA_TOOL_OPTIONS", "-XX:-UseBlockZeroing", true)
        }
        home = java
        return java
    }

    private fun unpack(c: Context, root: File) {
        root.mkdirs()
        val base = root.canonicalPath + "/"
        ZipInputStream(c.assets.open("java.zip").buffered()).use { z ->
            while (true) {
                val e = z.nextEntry ?: break
                val f = File(root, e.name)
                check(f.canonicalPath.startsWith(base)) { e.name }
                if (e.isDirectory) {
                    f.mkdirs()
                } else {
                    f.parentFile?.mkdirs()
                    f.outputStream().use { z.copyTo(it) }
                }
            }
        }
    }

    private fun link(java: File, libs: String) {
        // libbluray looks for Java's library inside its folder.
        val server = File(java, "lib/server").apply { mkdirs() }
        Os.symlink("$libs/libjvm.so", "$server/libjvm.so")
        // The fonts a disc's program gets when it brings none.
        val fonts = File(java, "lib/fonts").apply { mkdirs() }
        for ((name, styles, files) in listOf(
            Triple("LucidaSans", listOf("Regular", "DemiBold", "Oblique", "DemiOblique"), listOf("Roboto-Regular.ttf", "RobotoStatic-Regular.ttf")),
            Triple("LucidaBright", listOf("Regular", "DemiBold", "Italic", "DemiItalic"), listOf("NotoSerif-Regular.ttf", "Roboto-Regular.ttf")),
            Triple("LucidaTypewriter", listOf("Regular", "Bold", "Oblique", "BoldOblique"), listOf("DroidSansMono.ttf", "CutiveMono.ttf")),
        )) {
            val font = files.map { File("/system/fonts", it) }.firstOrNull { it.exists() } ?: continue
            for (s in styles) Os.symlink(font.path, "$fonts/$name$s.ttf")
        }
    }

    /** Links are removed, not what they lead to. */
    private fun delete(f: File) {
        if (!java.nio.file.Files.isSymbolicLink(f.toPath())) f.listFiles()?.forEach { delete(it) }
        f.delete()
    }
}
