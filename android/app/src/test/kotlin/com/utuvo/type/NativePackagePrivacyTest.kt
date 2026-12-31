package com.utuvo.type

import java.io.File
import java.util.zip.ZipFile
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class NativePackagePrivacyTest {
    @Test fun localRerankerCannotShipBuildAccountPaths() {
        val runtime = File("../ort").listFiles().orEmpty().single { it.name.endsWith("-zc-minimal.aar") }
        ZipFile(runtime).use { aar ->
            val library = aar.getEntry("jni/arm64-v8a/libonnxruntime.so")
            assertTrue(library.size > 0)
            val data = aar.getInputStream(library).use { it.readBytes().toString(Charsets.ISO_8859_1) }
            assertFalse("自編執行庫含建置帳號路徑", data.contains("/Users/") || data.contains("/home/"))
        }
    }
}
