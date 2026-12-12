package com.apex.apexduanju

import java.io.File
import java.security.KeyFactory
import java.security.MessageDigest
import java.security.Signature
import java.security.spec.X509EncodedKeySpec

/** 核心包的信任锚来自安装包，和 APK 安装签名分开管理。SHIXIAOYANG，2026/12/12。 */
internal object CoreTrust {
    /** 以安装包指定的公钥验证原始清单字节，不能重新序列化清单。 */
    fun verify(key: ByteArray, payload: ByteArray, signature: ByteArray): Boolean {
        // 只接受本项目独立签名用的 X.509 公钥，不兼容其他项目的核心签名。
        val publicKey = KeyFactory.getInstance("EC").generatePublic(X509EncodedKeySpec(key))
        val verifier = Signature.getInstance("SHA256withECDSA")
        verifier.initVerify(publicKey)
        verifier.update(payload)
        return verifier.verify(signature)
    }

    /** 分块计算已下载文件的摘要，大文件不进入 Flutter 消息通道。 */
    fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(64 * 1024)
        // use 在读取失败时也会关闭文件流。
        file.inputStream().use { input ->
            var size = input.read(buffer)
            while (size > 0) {
                digest.update(buffer, 0, size)
                size = input.read(buffer)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }
}
