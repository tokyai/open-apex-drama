package com.apex.apexduanju

import android.annotation.TargetApi
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ColorSpace
import android.graphics.ImageDecoder
import android.graphics.Matrix
import android.os.Build
import android.util.Log
import androidx.annotation.VisibleForTesting
import androidx.exifinterface.media.ExifInterface
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.RandomAccessFile
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * HEIC 封面后台解码：把源文件按目标宽度解码成 JPEG 字节。
 *
 * 单独成类，避免 API < 28 在验证 MainActivity 时解析 ImageDecoder 相关类。
 */
object HeicDecoder {
    private const val TAG = "ApexHeicDecoder"
    private const val JPEG_QUALITY = 85
    const val DEFAULT_TARGET_WIDTH = 512

    private val HEIF_BRANDS = setOf(
        "heic", "heix", "heim", "heis", "hevc", "hevx", "hevm", "hevs",
        "mif1", "msf1", "mif2", "avif", "avis",
    )

    /** 测试用：强制跳过 ImageDecoder，验证 API 36 BitmapFactory 回退路径。 */
    @VisibleForTesting
    var forceBitmapFactoryFallback = false

    /** 测试用：模拟 ImageDecoder 失败，验证自动回退 BitmapFactory。 */
    @VisibleForTesting
    var forceImageDecoderFailure = false

    private data class HeifInfo(
        val isHeif: Boolean = false,
        val hasIrot: Boolean = false,
        val irotAngle: Int = 0,
        val hasImir: Boolean = false,
        val imirAxis: Int = 0,
    ) {
        val hasRotation: Boolean get() = hasIrot && irotAngle % 360 != 0
        val hasMirror: Boolean get() = hasImir
    }

    private data class BoxHeader(
        val type: String,
        val dataStart: Long,
        val payloadSize: Long,
    )

    private data class IpcoProperty(
        val type: String,
        val value: Int = 0,
        val hasValue: Boolean = false,
    )

    private data class IprpInfo(
        val properties: List<IpcoProperty>,
        val associations: Map<Long, Set<Int>>?,
    )

    fun decodeToJpeg(path: String, targetWidth: Int): ByteArray? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            return null
        }
        val source = File(path)
        if (!source.isFile || !source.canRead()) {
            return null
        }
        val width = if (targetWidth > 0) targetWidth else DEFAULT_TARGET_WIDTH
        val bitmap = decodeBitmap(source, width) ?: return null
        try {
            val out = ByteArrayOutputStream()
            if (!bitmap.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, out)) {
                return null
            }
            return out.toByteArray()
        } finally {
            bitmap.recycle()
        }
    }

    /**
     * API 28+ 优先 ImageDecoder（自动处理方向、按目标尺寸缩放）；
     * Android 16 上带 gain map 的 HEIC 可能因缺少对应 HEVC 解码器而失败，
     * 失败时回退 BitmapFactory（Flutter 上游同样以此兼容 API 36）。
     *
     * 方向处理：
     * - 非 HEIF（如 .heic URL 实际返回 JPEG/WebP）：ImageDecoder 已按 EXIF 处理，
     *   不再手动应用；BitmapFactory 回退时手动应用 EXIF。
     * - HEIF 有 irot：pre-36 ImageDecoder 只应用旋转、不应用 imir，按容器 imir
     *   补镜像（无 imir 时沿用 Flutter 的 EXIF flip 兜底）；API 36 信任 ImageDecoder；
     *   BitmapFactory 回退按 irot 旋转 + imir/EXIF flip。
     * - HEIF 只有 imir（或 irot=0）：容器不提供旋转，按 EXIF 补旋转；pre-36 与
     *   BitmapFactory 再补 imir 镜像。
     * - HEIF 无 irot/imir：Android 的 ImageDecoder/BitmapFactory 会忽略 EXIF
     *   orientation，按 EXIF 完整应用旋转与翻转。
     */
    private fun decodeBitmap(source: File, targetWidth: Int): Bitmap? {
        val info = readHeifInfo(source)
        val orientation = readExifOrientation(source)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && !forceBitmapFactoryFallback) {
            try {
                val decoded = if (forceImageDecoderFailure) {
                    null
                } else {
                    decodeWithImageDecoder(source, targetWidth)
                }
                if (decoded != null) {
                    return applyDecodedOrientation(decoded, orientation, info)
                }
            } catch (error: OutOfMemoryError) {
                Log.w(TAG, "ImageDecoder OOM: ${source.path}")
            } catch (error: Exception) {
                Log.w(TAG, "ImageDecoder failed, fallback BitmapFactory: ${source.path}", error)
            }
        }
        val rotation = if (info.hasRotation) (360 - info.irotAngle) % 360 else 0
        return decodeWithBitmapFactory(
            source,
            targetWidth,
            orientation,
            rotation,
            info,
        )
    }

    private fun applyDecodedOrientation(
        decoded: Bitmap,
        orientation: Int,
        info: HeifInfo,
    ): Bitmap? {
        if (!info.isHeif) {
            // ImageDecoder 已按 JPEG/WebP 等格式的 EXIF 方向处理，不能再手动应用一次。
            return decoded
        }
        if (info.hasRotation) {
            // HEIF 容器有 irot：pre-36 ImageDecoder 只应用旋转、不应用 imir；
            // API 36 已同时应用 irot/imir，直接信任。
            return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA) {
                decoded
            } else if (info.hasMirror) {
                applyHeifMirrorIfNeeded(decoded, info)
            } else {
                applyFlipIfNeeded(decoded, orientation)
            }
        }
        if (info.hasMirror) {
            // 只有 imir、没有 irot：容器不提供旋转，按 EXIF 补旋转。
            return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA) {
                applyExifRotationOnly(decoded, orientation, info.imirAxis, mirrorFirst = true)
            } else {
                val rotated = applyExifRotationOnly(
                    decoded,
                    orientation,
                    info.imirAxis,
                    mirrorFirst = false,
                )
                applyHeifMirrorIfNeeded(rotated, info)
            }
        }
        // 没有 HEIF 方向元数据（或 irot=0）：Android 的 ImageDecoder 会忽略 HEIF 的
        // EXIF orientation，按 EXIF 完整应用旋转与翻转。
        return applyExifOrientation(decoded, orientation)
    }

    @TargetApi(Build.VERSION_CODES.P)
    private fun decodeWithImageDecoder(source: File, targetWidth: Int): Bitmap? {
        val imageSource = ImageDecoder.createSource(source)
        return ImageDecoder.decodeBitmap(imageSource) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.setTargetColorSpace(ColorSpace.get(ColorSpace.Named.SRGB))
            val width = info.size.width
            val height = info.size.height
            // 用短边对齐目标宽度：HEIC 可能带旋转元数据，info.size 是旋转前还是
            // 旋转后在不同版本上不一致；封面基本是竖图，短边对齐后旋转前后都能
            // 保证显示宽度约等于 targetWidth。
            val shortSide = min(width, height)
            if (width > 0 && height > 0 && targetWidth > 0 && targetWidth < shortSide) {
                val scale = targetWidth.toDouble() / shortSide
                val targetW = max(1, (width * scale).roundToInt())
                val targetH = max(1, (height * scale).roundToInt())
                decoder.setTargetSize(targetW, targetH)
            }
        }
    }

    /**
     * 读取 HEIF 容器信息：ftyp 品牌、meta/iprp/ipco 里的 irot/imir。
     *
     * 完整遍历顶层 box（不因 mdat 提前结束），支持 32/64 位 box size 与
     * size=0（延伸到文件尾）；只解析 ipco 内的真实属性盒，不做字符串扫描。
     */
    private fun readHeifInfo(source: File): HeifInfo {
        return try {
            RandomAccessFile(source, "r").use { raf ->
                val length = raf.length()
                var isHeif = false
                var hasIrot = false
                var irotAngle = 0
                var hasImir = false
                var imirAxis = 0
                var pos = 0L
                while (pos + 8 <= length) {
                    val header = readBoxHeader(raf, pos, length) ?: break
                    when (header.type) {
                        "ftyp" -> if (isHeifFtyp(raf, header)) {
                            isHeif = true
                        }
                        "meta" -> {
                            val meta = readMetaOrientation(raf, header)
                            if (meta != null) {
                                hasIrot = meta.hasIrot
                                irotAngle = meta.irotAngle
                                hasImir = meta.hasImir
                                imirAxis = meta.imirAxis
                            }
                        }
                    }
                    val next = header.dataStart + header.payloadSize
                    if (next <= pos) {
                        break
                    }
                    pos = next
                }
                HeifInfo(isHeif, hasIrot, irotAngle, hasImir, imirAxis)
            }
        } catch (error: Exception) {
            Log.w(TAG, "readHeifInfo failed: ${source.path}", error)
            HeifInfo()
        }
    }

    private fun readBoxHeader(
        raf: RandomAccessFile,
        pos: Long,
        limit: Long,
    ): BoxHeader? {
        if (pos < 0 || pos + 8 > limit) {
            return null
        }
        raf.seek(pos)
        val size32 = raf.readInt().toLong() and 0xFFFFFFFFL
        val typeBytes = ByteArray(4)
        raf.readFully(typeBytes)
        val type = String(typeBytes, Charsets.US_ASCII)
        var headerSize = 8L
        var size = size32
        if (size == 1L) {
            if (pos + 16 > limit) {
                return null
            }
            size = raf.readLong()
            headerSize = 16L
        } else if (size == 0L) {
            size = limit - pos
        }
        if (size < headerSize) {
            return null
        }
        val maxSize = limit - pos
        if (size > maxSize) {
            size = maxSize
        }
        if (size < headerSize) {
            return null
        }
        return BoxHeader(type, pos + headerSize, size - headerSize)
    }

    private fun isHeifFtyp(raf: RandomAccessFile, header: BoxHeader): Boolean {
        if (header.payloadSize < 8) {
            return false
        }
        val end = header.dataStart + header.payloadSize
        raf.seek(header.dataStart)
        val major = ByteArray(4)
        raf.readFully(major)
        if (String(major, Charsets.US_ASCII) in HEIF_BRANDS) {
            return true
        }
        val brand = ByteArray(4)
        var pos = header.dataStart + 8
        val scanEnd = min(end, header.dataStart + 1024)
        while (pos + 4 <= scanEnd) {
            raf.seek(pos)
            raf.readFully(brand)
            if (String(brand, Charsets.US_ASCII) in HEIF_BRANDS) {
                return true
            }
            pos += 4
        }
        return false
    }

    private fun readMetaOrientation(
        raf: RandomAccessFile,
        meta: BoxHeader,
    ): HeifInfo? {
        if (meta.payloadSize < 4) {
            return null
        }
        val end = meta.dataStart + meta.payloadSize
        var pos = meta.dataStart + 4
        var primaryItemId: Long? = null
        var iprpInfo: IprpInfo? = null
        while (pos + 8 <= end) {
            val child = readBoxHeader(raf, pos, end) ?: break
            when (child.type) {
                "pitm" -> primaryItemId = readPitm(raf, child)
                "iprp" -> iprpInfo = readIprp(raf, child)
            }
            val next = child.dataStart + child.payloadSize
            if (next <= pos) {
                break
            }
            pos = next
        }
        val properties = iprpInfo?.properties ?: return null
        val associations = iprpInfo.associations
        val selected = if (
            primaryItemId != null &&
            associations != null &&
            associations.isNotEmpty()
        ) {
            val indices = associations[primaryItemId] ?: emptySet()
            indices.sorted().mapNotNull { index -> properties.getOrNull(index - 1) }
        } else {
            properties
        }
        var hasIrot = false
        var irotAngle = 0
        var hasImir = false
        var imirAxis = 0
        for (property in selected) {
            when (property.type) {
                "irot" -> if (property.hasValue) {
                    hasIrot = true
                    irotAngle = property.value
                }
                "imir" -> if (property.hasValue) {
                    hasImir = true
                    imirAxis = property.value
                }
            }
        }
        return HeifInfo(
            hasIrot = hasIrot,
            irotAngle = irotAngle,
            hasImir = hasImir,
            imirAxis = imirAxis,
        )
    }

    private fun readPitm(raf: RandomAccessFile, pitm: BoxHeader): Long? {
        if (pitm.payloadSize < 4) {
            return null
        }
        val end = pitm.dataStart + pitm.payloadSize
        raf.seek(pitm.dataStart)
        val full = raf.readInt()
        val version = (full ushr 24) and 0xFF
        return when (version) {
            0 -> if (raf.filePointer + 2 <= end) {
                raf.readUnsignedShort().toLong()
            } else {
                null
            }
            1 -> if (raf.filePointer + 4 <= end) {
                raf.readInt().toLong() and 0xFFFFFFFFL
            } else {
                null
            }
            else -> null
        }
    }

    private fun readIprp(raf: RandomAccessFile, iprp: BoxHeader): IprpInfo? {
        val end = iprp.dataStart + iprp.payloadSize
        var pos = iprp.dataStart
        var properties: List<IpcoProperty>? = null
        var associations: Map<Long, Set<Int>>? = null
        while (pos + 8 <= end) {
            val child = readBoxHeader(raf, pos, end) ?: break
            when (child.type) {
                "ipco" -> properties = readIpco(raf, child)
                "ipma" -> associations = readIpma(raf, child)
            }
            val next = child.dataStart + child.payloadSize
            if (next <= pos) {
                break
            }
            pos = next
        }
        val resolved = properties ?: return null
        return IprpInfo(resolved, associations)
    }

    private fun readIpco(raf: RandomAccessFile, ipco: BoxHeader): List<IpcoProperty> {
        val end = ipco.dataStart + ipco.payloadSize
        var pos = ipco.dataStart
        val properties = mutableListOf<IpcoProperty>()
        while (pos + 8 <= end) {
            val child = readBoxHeader(raf, pos, end) ?: break
            val property = when (child.type) {
                "irot" -> if (child.payloadSize >= 1) {
                    raf.seek(child.dataStart)
                    val value = raf.readUnsignedByte()
                    IpcoProperty("irot", (value and 0x03) * 90, true)
                } else {
                    IpcoProperty("irot")
                }
                "imir" -> if (child.payloadSize >= 1) {
                    raf.seek(child.dataStart)
                    val value = raf.readUnsignedByte()
                    IpcoProperty("imir", value and 0x01, true)
                } else {
                    IpcoProperty("imir")
                }
                else -> IpcoProperty(child.type)
            }
            properties.add(property)
            val next = child.dataStart + child.payloadSize
            if (next <= pos) {
                break
            }
            pos = next
        }
        return properties
    }

    private fun readIpma(
        raf: RandomAccessFile,
        ipma: BoxHeader,
    ): Map<Long, Set<Int>>? {
        if (ipma.payloadSize < 8) {
            return null
        }
        val end = ipma.dataStart + ipma.payloadSize
        raf.seek(ipma.dataStart)
        val full = raf.readInt()
        val version = (full ushr 24) and 0xFF
        val flags = full and 0xFFFFFF
        val entryCount = raf.readInt().toLong() and 0xFFFFFFFFL
        if (entryCount > 100_000L) {
            return null
        }
        val result = mutableMapOf<Long, MutableSet<Int>>()
        var entry = 0L
        while (entry < entryCount) {
            val itemId: Long
            if (version < 1) {
                if (raf.filePointer + 2 > end) {
                    break
                }
                itemId = raf.readUnsignedShort().toLong()
            } else {
                if (raf.filePointer + 4 > end) {
                    break
                }
                itemId = raf.readInt().toLong() and 0xFFFFFFFFL
            }
            if (raf.filePointer + 1 > end) {
                break
            }
            val associationCount = raf.readUnsignedByte()
            val indices = result.getOrPut(itemId) { mutableSetOf() }
            var association = 0
            while (association < associationCount) {
                val index: Int
                if ((flags and 1) != 0) {
                    if (raf.filePointer + 2 > end) {
                        break
                    }
                    index = raf.readUnsignedShort() and 0x7FFF
                } else {
                    if (raf.filePointer + 1 > end) {
                        break
                    }
                    index = raf.readUnsignedByte() and 0x7F
                }
                if (index > 0) {
                    indices.add(index)
                }
                association++
            }
            entry++
        }
        return result
    }

    private fun readExifOrientation(source: File): Int {
        return try {
            ExifInterface(source.path).getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL,
            )
        } catch (error: Exception) {
            Log.w(TAG, "readExifOrientation failed: ${source.path}", error)
            ExifInterface.ORIENTATION_NORMAL
        }
    }

    private fun decodeWithBitmapFactory(
        source: File,
        targetWidth: Int,
        orientation: Int,
        rotation: Int,
        info: HeifInfo,
    ): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(source.path, bounds)
        val srcWidth = bounds.outWidth
        val srcHeight = bounds.outHeight
        if (srcWidth <= 0 || srcHeight <= 0) {
            return null
        }
        val exifSwaps = !info.hasRotation && (
            orientation == ExifInterface.ORIENTATION_TRANSPOSE ||
                orientation == ExifInterface.ORIENTATION_ROTATE_90 ||
                orientation == ExifInterface.ORIENTATION_TRANSVERSE ||
                orientation == ExifInterface.ORIENTATION_ROTATE_270
            )
        val swapsDimensions = rotation == 90 || rotation == 270 || exifSwaps
        val orientedWidth = if (swapsDimensions) srcHeight else srcWidth
        var sampleSize = 1
        if (targetWidth > 0 && targetWidth < orientedWidth) {
            while (orientedWidth / (sampleSize * 2) >= targetWidth) {
                sampleSize *= 2
            }
        }
        val options = BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                inPreferredColorSpace = ColorSpace.get(ColorSpace.Named.SRGB)
            }
        }
        var decoded = BitmapFactory.decodeFile(source.path, options) ?: return null
        if (info.hasRotation) {
            if (rotation != 0) {
                decoded = rotateBitmap(decoded, rotation) ?: return null
            }
            decoded = if (info.hasMirror) {
                applyHeifMirrorIfNeeded(decoded, info) ?: return null
            } else {
                applyFlipIfNeeded(decoded, orientation) ?: return null
            }
        } else if (info.hasMirror) {
            val exifRotation = exifRotationOnly(
                orientation,
                info.imirAxis,
                mirrorFirst = false,
            )
            if (exifRotation != 0) {
                decoded = rotateBitmap(decoded, exifRotation) ?: return null
            }
            decoded = applyHeifMirrorIfNeeded(decoded, info) ?: return null
        } else {
            decoded = applyExifOrientation(decoded, orientation) ?: return null
        }
        if (targetWidth <= 0 || decoded.width <= targetWidth) {
            return decoded
        }
        val targetHeight = max(
            1,
            (decoded.height * targetWidth.toDouble() / decoded.width).roundToInt(),
        )
        return try {
            val scaled = Bitmap.createScaledBitmap(decoded, targetWidth, targetHeight, true)
            if (scaled !== decoded) {
                decoded.recycle()
            }
            scaled
        } catch (error: OutOfMemoryError) {
            Log.w(TAG, "BitmapFactory scale OOM: ${source.path}")
            decoded.recycle()
            null
        } catch (error: Exception) {
            Log.w(TAG, "BitmapFactory scale failed: ${source.path}", error)
            decoded.recycle()
            null
        }
    }

    private fun rotateBitmap(decoded: Bitmap, degrees: Int): Bitmap? {
        if (degrees % 360 == 0) {
            return decoded
        }
        val matrix = Matrix().apply { postRotate(degrees.toFloat()) }
        return try {
            val rotated = Bitmap.createBitmap(
                decoded,
                0,
                0,
                decoded.width,
                decoded.height,
                matrix,
                true,
            )
            if (rotated !== decoded) {
                decoded.recycle()
            }
            rotated
        } catch (error: OutOfMemoryError) {
            Log.w(TAG, "BitmapFactory rotate OOM")
            decoded.recycle()
            null
        } catch (error: Exception) {
            Log.w(TAG, "BitmapFactory rotate failed", error)
            decoded.recycle()
            null
        }
    }

    private fun applyExifOrientation(decoded: Bitmap?, orientation: Int): Bitmap? {
        if (decoded == null || orientation == ExifInterface.ORIENTATION_NORMAL) {
            return decoded
        }
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.setScale(-1f, 1f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.setRotate(180f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.setScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> {
                matrix.setRotate(90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.setRotate(90f)
            ExifInterface.ORIENTATION_TRANSVERSE -> {
                matrix.setRotate(-90f)
                matrix.postScale(-1f, 1f)
            }
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.setRotate(-90f)
            else -> return decoded
        }
        return transformBitmap(decoded, matrix, "applyExifOrientation")
    }

    private fun applyExifRotationOnly(
        decoded: Bitmap?,
        orientation: Int,
        imirAxis: Int,
        mirrorFirst: Boolean,
    ): Bitmap? {
        val degrees = exifRotationOnly(orientation, imirAxis, mirrorFirst)
        return applyRotation(decoded, degrees)
    }

    private fun exifRotationOnly(
        orientation: Int,
        imirAxis: Int,
        mirrorFirst: Boolean,
    ): Int {
        return when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_180 -> 180
            ExifInterface.ORIENTATION_ROTATE_90 -> if (mirrorFirst) 270 else 90
            ExifInterface.ORIENTATION_ROTATE_270 -> if (mirrorFirst) 90 else 270
            ExifInterface.ORIENTATION_TRANSPOSE -> when {
                mirrorFirst && imirAxis == 1 -> 270
                mirrorFirst -> 90
                imirAxis == 1 -> 90
                else -> 270
            }
            ExifInterface.ORIENTATION_TRANSVERSE -> when {
                mirrorFirst && imirAxis == 1 -> 90
                mirrorFirst -> 270
                imirAxis == 1 -> 270
                else -> 90
            }
            else -> 0
        }
    }

    private fun applyRotation(decoded: Bitmap?, degrees: Int): Bitmap? {
        if (decoded == null || degrees % 360 == 0) {
            return decoded
        }
        val matrix = Matrix().apply { postRotate(degrees.toFloat()) }
        return transformBitmap(decoded, matrix, "applyRotation")
    }

    private fun applyHeifMirrorIfNeeded(decoded: Bitmap?, info: HeifInfo): Bitmap? {
        if (decoded == null || !info.hasMirror) {
            return decoded
        }
        val w = decoded.width
        val h = decoded.height
        val matrix = Matrix()
        if (info.imirAxis == 1) {
            matrix.setScale(-1f, 1f, w / 2f, h / 2f)
        } else {
            matrix.setScale(1f, -1f, w / 2f, h / 2f)
        }
        return transformBitmap(decoded, matrix, "applyHeifMirror")
    }

    private fun transformBitmap(decoded: Bitmap, matrix: Matrix, label: String): Bitmap {
        return try {
            val transformed = Bitmap.createBitmap(
                decoded,
                0,
                0,
                decoded.width,
                decoded.height,
                matrix,
                true,
            )
            if (transformed !== decoded) {
                decoded.recycle()
            }
            transformed
        } catch (error: OutOfMemoryError) {
            Log.w(TAG, "$label OOM")
            decoded
        } catch (error: Exception) {
            Log.w(TAG, "$label failed", error)
            decoded
        }
    }

    private fun isFlipCase(orientation: Int): Boolean = when (orientation) {
        ExifInterface.ORIENTATION_FLIP_HORIZONTAL,
        ExifInterface.ORIENTATION_FLIP_VERTICAL,
        ExifInterface.ORIENTATION_TRANSPOSE,
        ExifInterface.ORIENTATION_TRANSVERSE -> true
        else -> false
    }

    private fun applyFlipIfNeeded(decoded: Bitmap?, orientation: Int): Bitmap? {
        if (decoded == null || !isFlipCase(orientation)) {
            return decoded
        }
        val w = decoded.width
        val h = decoded.height
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL ->
                matrix.setScale(-1f, 1f, w / 2f, h / 2f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL ->
                matrix.setScale(1f, -1f, w / 2f, h / 2f)
            ExifInterface.ORIENTATION_TRANSPOSE ->
                matrix.setScale(1f, -1f, w / 2f, h / 2f)
            ExifInterface.ORIENTATION_TRANSVERSE ->
                matrix.setScale(-1f, 1f, w / 2f, h / 2f)
            else -> return decoded
        }
        return transformBitmap(decoded, matrix, "applyFlip")
    }
}
