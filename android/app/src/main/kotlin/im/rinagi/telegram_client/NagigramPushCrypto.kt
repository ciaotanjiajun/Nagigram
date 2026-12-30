package im.rinagi.telegram_client

import android.content.Context
import android.util.Base64
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.SecretKeySpec

/// Telegram Android 加密推送：随机 256 字节 push auth key 存放在本地，
/// account.registerDevice 用同一把 key 作为 secret；服务端随后下发单字段 `p`，
/// 这里按 MTProto 2.0 的 AES-IGE 规则解密出 JSON 文案负载。
object NagigramPushCrypto {
    private const val KEY_PUSH_SECRET_HEX = "push_auth_key_hex"

    fun getOrCreateSecretHex(context: Context): String {
        val prefs = context.getSharedPreferences(NagigramNotifications.PREFS, Context.MODE_PRIVATE)
        val existing = prefs.getString(KEY_PUSH_SECRET_HEX, null)?.trim()?.lowercase().orEmpty()
        if (existing.length == 512 && existing.all { it in '0'..'9' || it in 'a'..'f' }) {
            return existing
        }
        val raw = ByteArray(256)
        SecureRandom().nextBytes(raw)
        val hex = raw.joinToString("") { "%02x".format(it) }
        // 用 commit 确保紧接着 registerDevice 前一定落盘，FCM 进程也能立刻读到同一把 key。
        prefs.edit().putString(KEY_PUSH_SECRET_HEX, hex).commit()
        return hex
    }

    fun decryptPayload(secretHex: String, payload: String): String? {
        return try {
            val authKey = hexToBytes(secretHex)
            if (authKey.size != 256) return null
            val raw = decodeBase64Url(payload)
            if (raw.size < 40 || (raw.size - 24) % 16 != 0) return null

            val authKeyId = sha1(authKey).copyOfRange(12, 20)
            if (!raw.copyOfRange(0, 8).contentEquals(authKeyId)) return null
            val messageKey = raw.copyOfRange(8, 24)
            val encrypted = raw.copyOfRange(24, raw.size)

            val a = sha256(messageKey, authKey.copyOfRange(8, 44))
            val b = sha256(authKey.copyOfRange(48, 84), messageKey)
            val aesKey = a.copyOfRange(0, 8) + b.copyOfRange(8, 24) + a.copyOfRange(24, 32)
            val aesIv = b.copyOfRange(0, 8) + a.copyOfRange(8, 24) + b.copyOfRange(24, 32)
            val decrypted = aesIgeDecrypt(encrypted, aesKey, aesIv)

            val fullHash = sha256(authKey.copyOfRange(96, 128), decrypted)
            if (!messageKey.contentEquals(fullHash.copyOfRange(8, 24))) return null
            if (decrypted.size < 4) return null
            val len = (decrypted[0].toInt() and 0xff) or
                ((decrypted[1].toInt() and 0xff) shl 8) or
                ((decrypted[2].toInt() and 0xff) shl 16) or
                ((decrypted[3].toInt() and 0xff) shl 24)
            if (len <= 0 || 4 + len > decrypted.size) return null
            String(decrypted, 4, len, Charsets.UTF_8)
        } catch (_: Exception) {
            null
        }
    }

    private fun decodeBase64Url(text: String): ByteArray {
        val trimmed = text.trim()
        return try {
            Base64.decode(trimmed, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
        } catch (_: Exception) {
            Base64.decode(trimmed, Base64.URL_SAFE or Base64.NO_WRAP)
        }
    }

    private fun aesIgeDecrypt(cipherBytes: ByteArray, key: ByteArray, iv: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/ECB/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"))
        val out = ByteArray(cipherBytes.size)
        val iv1 = iv.copyOfRange(0, 16)
        var iv2 = iv.copyOfRange(16, 32)
        var offset = 0
        while (offset < cipherBytes.size) {
            val block = cipherBytes.copyOfRange(offset, offset + 16)
            val x = ByteArray(16)
            for (i in 0..15) x[i] = (block[i].toInt() xor iv2[i].toInt()).toByte()
            val dec = cipher.doFinal(x)
            val plain = ByteArray(16)
            for (i in 0..15) plain[i] = (dec[i].toInt() xor iv1[i].toInt()).toByte()
            System.arraycopy(plain, 0, out, offset, 16)
            System.arraycopy(block, 0, iv1, 0, 16)
            iv2 = plain
            offset += 16
        }
        return out
    }

    private fun sha1(data: ByteArray): ByteArray = MessageDigest.getInstance("SHA-1").digest(data)

    private fun sha256(vararg parts: ByteArray): ByteArray {
        val md = MessageDigest.getInstance("SHA-256")
        for (part in parts) md.update(part)
        return md.digest()
    }

    private fun hexToBytes(hex: String): ByteArray {
        if (hex.length % 2 != 0) return ByteArray(0)
        val out = ByteArray(hex.length / 2)
        for (i in out.indices) {
            val hi = Character.digit(hex[i * 2], 16)
            val lo = Character.digit(hex[i * 2 + 1], 16)
            if (hi < 0 || lo < 0) return ByteArray(0)
            out[i] = ((hi shl 4) or lo).toByte()
        }
        return out
    }
}
