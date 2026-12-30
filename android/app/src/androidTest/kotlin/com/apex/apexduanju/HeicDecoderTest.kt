package com.apex.apexduanju

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.os.Build
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import kotlin.math.abs

@RunWith(AndroidJUnit4::class)
class HeicDecoderTest {
    private lateinit var dir: File

    @Before
    fun setUp() {
        dir = File(
            InstrumentationRegistry.getInstrumentation().targetContext.cacheDir,
            "heic_decoder_test",
        )
        dir.mkdirs()
        HeicDecoder.forceBitmapFactoryFallback = false
        HeicDecoder.forceImageDecoderFailure = false
    }

    @After
    fun tearDown() {
        HeicDecoder.forceBitmapFactoryFallback = false
        HeicDecoder.forceImageDecoderFailure = false
        dir.deleteRecursively()
    }

    private fun assetFile(name: String): File {
        val file = File(dir, name)
        if (!file.exists()) {
            InstrumentationRegistry.getInstrumentation().context.assets
                .open("heic/$name")
                .use { input -> file.outputStream().use { input.copyTo(it) } }
        }
        return file
    }

    private fun decode(name: String, targetWidth: Int): Bitmap {
        val bytes = HeicDecoder.decodeToJpeg(assetFile(name).path, targetWidth)
        assertNotNull("decode $name returned null", bytes)
        val bitmap = BitmapFactory.decodeByteArray(bytes, 0, bytes!!.size)
        assertNotNull("decode $name produced invalid JPEG", bitmap)
        return bitmap!!
    }

    private fun decode(name: String): Bitmap = decode(name, 256)

    private fun assertColor(expected: Int, actual: Int, message: String) {
        val dr = abs(Color.red(expected) - Color.red(actual))
        val dg = abs(Color.green(expected) - Color.green(actual))
        val db = abs(Color.blue(expected) - Color.blue(actual))
        assertTrue(
            "$message: expected #${Integer.toHexString(expected)} actual #${Integer.toHexString(actual)}",
            dr <= 40 && dg <= 40 && db <= 40,
        )
    }

    private fun assertQuadrants(bitmap: Bitmap, tl: Int, tr: Int, bl: Int, br: Int) {
        val w = bitmap.width
        val h = bitmap.height
        assertColor(tl, bitmap.getPixel(w / 4, h / 4), "top-left")
        assertColor(tr, bitmap.getPixel(w * 3 / 4, h / 4), "top-right")
        assertColor(bl, bitmap.getPixel(w / 4, h * 3 / 4), "bottom-left")
        assertColor(br, bitmap.getPixel(w * 3 / 4, h * 3 / 4), "bottom-right")
    }

    private val red = Color.rgb(255, 0, 0)
    private val green = Color.rgb(0, 255, 0)
    private val blue = Color.rgb(0, 0, 255)
    private val yellow = Color.rgb(255, 255, 0)

    private fun assertOrientation(bitmap: Bitmap, orientation: Int) {
        when (orientation) {
            1 -> {
                assertEquals(128, bitmap.width)
                assertEquals(64, bitmap.height)
                assertQuadrants(bitmap, red, green, blue, yellow)
            }
            2 -> {
                assertEquals(128, bitmap.width)
                assertEquals(64, bitmap.height)
                assertQuadrants(bitmap, green, red, yellow, blue)
            }
            3 -> {
                assertEquals(128, bitmap.width)
                assertEquals(64, bitmap.height)
                assertQuadrants(bitmap, yellow, blue, green, red)
            }
            4 -> {
                assertEquals(128, bitmap.width)
                assertEquals(64, bitmap.height)
                assertQuadrants(bitmap, blue, yellow, red, green)
            }
            5 -> {
                assertEquals(64, bitmap.width)
                assertEquals(128, bitmap.height)
                assertQuadrants(bitmap, red, blue, green, yellow)
            }
            6 -> {
                assertEquals(64, bitmap.width)
                assertEquals(128, bitmap.height)
                assertQuadrants(bitmap, blue, red, yellow, green)
            }
            7 -> {
                assertEquals(64, bitmap.width)
                assertEquals(128, bitmap.height)
                assertQuadrants(bitmap, yellow, green, blue, red)
            }
            8 -> {
                assertEquals(64, bitmap.width)
                assertEquals(128, bitmap.height)
                assertQuadrants(bitmap, green, yellow, red, blue)
            }
        }
    }

    @Test
    fun exifOrientationIsRead() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        for (orientation in 1..8) {
            val exif = androidx.exifinterface.media.ExifInterface(
                assetFile("exif_orient$orientation.heic").path,
            )
            assertEquals(
                orientation,
                exif.getAttributeInt(
                    androidx.exifinterface.media.ExifInterface.TAG_ORIENTATION,
                    androidx.exifinterface.media.ExifInterface.ORIENTATION_NORMAL,
                ),
            )
        }
    }

    @Test
    fun decodeWithImageDecoderHandlesAllOrientations() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        HeicDecoder.forceBitmapFactoryFallback = false
        for (orientation in 1..8) {
            val bitmap = decode("exif_orient$orientation.heic")
            assertOrientation(bitmap, orientation)
            bitmap.recycle()
        }
    }

    @Test
    fun decodeWithBitmapFactoryFallbackHandlesAllOrientations() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        HeicDecoder.forceBitmapFactoryFallback = true
        for (orientation in 1..8) {
            val bitmap = decode("exif_orient$orientation.heic")
            assertOrientation(bitmap, orientation)
            bitmap.recycle()
        }
    }

    @Test
    fun decodeHeifIrotImirWithImageDecoderHandlesAllOrientations() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        HeicDecoder.forceBitmapFactoryFallback = false
        for (orientation in 1..8) {
            val bitmap = decode("heif_irot_imir_orient$orientation.heic")
            assertOrientation(bitmap, orientation)
            bitmap.recycle()
        }
    }

    @Test
    fun decodeHeifIrotImirWithBitmapFactoryFallbackHandlesAllOrientations() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        HeicDecoder.forceBitmapFactoryFallback = true
        for (orientation in 1..8) {
            val bitmap = decode("heif_irot_imir_orient$orientation.heic")
            assertOrientation(bitmap, orientation)
            bitmap.recycle()
        }
    }

    @Test
    fun decodeToJpegRespectsApiSupport() {
        val bytes = HeicDecoder.decodeToJpeg(assetFile("exif_orient1.heic").path, 256)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            assertNull("API < 28 must return null", bytes)
        } else {
            assertNotNull("API >= 28 must decode", bytes)
        }
    }

    @Test
    fun decodeScalesToTargetWidth() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        for (fallback in listOf(false, true)) {
            HeicDecoder.forceBitmapFactoryFallback = fallback
            for (targetWidth in listOf(32, 16)) {
                val bitmap = decode("portrait_64x128.heic", targetWidth)
                assertEquals("fallback=$fallback width", targetWidth, bitmap.width)
                assertEquals("fallback=$fallback height", targetWidth * 2, bitmap.height)
                bitmap.recycle()
            }
        }
    }

    @Test
    fun decodeFallsBackWhenImageDecoderFails() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        HeicDecoder.forceImageDecoderFailure = true
        val bitmap = decode("heif_irot_imir_orient6.heic")
        assertOrientation(bitmap, 6)
        bitmap.recycle()
    }

    @Test
    fun nonHeifJpegWithExifOrientationIsNotDoubleApplied() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        for (fallback in listOf(false, true)) {
            HeicDecoder.forceBitmapFactoryFallback = fallback
            val bitmap = decode("jpeg_exif_orient6.jpg")
            assertOrientation(bitmap, 6)
            bitmap.recycle()
        }
    }

    @Test
    fun heifIrotZeroFallsBackToExifOrientation() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        for (fallback in listOf(false, true)) {
            HeicDecoder.forceBitmapFactoryFallback = fallback
            val bitmap = decode("heif_irot0_exif_orient6.heic")
            assertOrientation(bitmap, 6)
            bitmap.recycle()
        }
    }

    @Test
    fun heifMetaAfterMdatIsParsed() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        for (fallback in listOf(false, true)) {
            HeicDecoder.forceBitmapFactoryFallback = fallback
            val bitmap = decode("heif_meta_after_mdat_orient6.heic")
            assertOrientation(bitmap, 6)
            bitmap.recycle()
        }
    }

    @Test
    fun heifContainerAndExifOrientationAgree() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        for (fallback in listOf(false, true)) {
            HeicDecoder.forceBitmapFactoryFallback = fallback
            val bitmap = decode("heif_irot_imir_orient5_exif5.heic")
            assertOrientation(bitmap, 5)
            bitmap.recycle()
        }
    }

    @Test
    fun heifImirOnlyWithExifRotationIsConsistent() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        val cases = listOf(
            "heif_imir_axis1_exif6.heic" to 5,
            "heif_imir_axis0_exif6.heic" to 7,
            "heif_imir_axis1_exif8.heic" to 7,
        )
        for (fallback in listOf(false, true)) {
            HeicDecoder.forceBitmapFactoryFallback = fallback
            for ((name, expected) in cases) {
                val bitmap = decode(name)
                assertOrientation(bitmap, expected)
                bitmap.recycle()
            }
        }
    }

    @Test
    fun heifMultiItemUsesPrimaryItemOrientation() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        for (fallback in listOf(false, true)) {
            HeicDecoder.forceBitmapFactoryFallback = fallback
            val bitmap = decode("heif_multi_item_primary_orient6.heic")
            assertOrientation(bitmap, 6)
            bitmap.recycle()
        }
    }

    @Test
    fun heif64BitMetaBoxIsParsed() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        for (fallback in listOf(false, true)) {
            HeicDecoder.forceBitmapFactoryFallback = fallback
            val bitmap = decode("heif_64bit_meta_orient6.heic")
            assertOrientation(bitmap, 6)
            bitmap.recycle()
        }
    }

    @Test
    fun heifSizeZeroMdatIsParsed() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        for (fallback in listOf(false, true)) {
            HeicDecoder.forceBitmapFactoryFallback = fallback
            val bitmap = decode("heif_size0_mdat_orient6.heic")
            assertOrientation(bitmap, 6)
            bitmap.recycle()
        }
    }

    @Test
    fun heifCompatibleBrandOnlyIsParsed() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        for (fallback in listOf(false, true)) {
            HeicDecoder.forceBitmapFactoryFallback = fallback
            val bitmap = decode("heif_compat_brand_orient6.heic")
            assertOrientation(bitmap, 6)
            bitmap.recycle()
        }
    }

    @Test
    fun decodeScalesRotatedImage() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return
        }
        for (fallback in listOf(false, true)) {
            HeicDecoder.forceBitmapFactoryFallback = fallback
            val bitmap = decode("heif_irot_imir_orient6.heic", 32)
            assertEquals("fallback=$fallback width", 32, bitmap.width)
            assertEquals("fallback=$fallback height", 64, bitmap.height)
            bitmap.recycle()
        }
    }

    @Test
    fun decodeReturnsNullForMissingOrInvalidFile() {
        assertNull(HeicDecoder.decodeToJpeg("${dir.path}/missing.heic", 256))
        val invalid = File(dir, "not_an_image.txt")
        invalid.writeText("not an image")
        assertNull(HeicDecoder.decodeToJpeg(invalid.path, 256))
    }
}
