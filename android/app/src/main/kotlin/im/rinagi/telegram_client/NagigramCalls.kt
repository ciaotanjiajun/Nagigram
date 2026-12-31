package im.rinagi.telegram_client

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.github.pytgcalls.NTgCalls
import io.github.pytgcalls.media.AudioDescription
import io.github.pytgcalls.media.MediaDescription
import io.github.pytgcalls.media.MediaSource
import io.github.pytgcalls.media.StreamDevice
import io.github.pytgcalls.media.StreamMode
import io.github.pytgcalls.media.VideoDescription
import io.github.pytgcalls.models.Codec
import io.github.pytgcalls.p2p.DhConfig
import io.github.pytgcalls.p2p.RTCServer
import org.webrtc.ContextUtils
import android.os.SystemClock

/// Android 端通话媒体引擎桥接：Flutter 通过 nagigram/calls 调用，
/// 媒体与加密信令全部交给 ntgcalls 的 JNI 实现，Rust 只负责 MTProto 电话 RPC。
object NagigramCalls {
    @Volatile
    var listener: ((Map<String, Any?>) -> Unit)? = null

    private val mainHandler by lazy { Handler(Looper.getMainLooper()) }
    private var ntg: NTgCalls? = null
    @Volatile
    private var lastFrameAt: Long = 0L

    fun initContext(context: Context) {
        ContextUtils.initialize(context.applicationContext)
    }

    @Synchronized
    private fun engine(): NTgCalls {
        val existing = ntg
        if (existing != null) return existing
        val created = NTgCalls()
        created.onSignalingData { chatId, data ->
            emit(
                mapOf(
                    "event" to "signaling",
                    "user_id" to chatId,
                    "data_hex" to toHex(data),
                )
            )
        }
        created.onConnectionChange { chatId, info ->
            emit(
                mapOf(
                    "event" to "connection",
                    "user_id" to chatId,
                    "state" to info.state.ordinal,
                    "kind" to info.kind.ordinal,
                )
            )
        }
        created.onFrames { chatId, mode, device, frames ->
            if (mode != StreamMode.PLAYBACK || device != StreamDevice.CAMERA) {
                return@onFrames
            }
            val now = SystemClock.elapsedRealtime()
            if (now - lastFrameAt < 130) {
                return@onFrames
            }
            val frame = frames.firstOrNull() ?: return@onFrames
            val fd = frame.frame_data
            if (fd.codec != Codec.I420) {
                return@onFrames
            }
            val rgba = i420ToRgba(
                frame.data,
                fd.width,
                fd.height,
                fd.rotation.ordinal,
            ) ?: return@onFrames
            lastFrameAt = now
            emit(
                mapOf(
                    "event" to "frame",
                    "user_id" to chatId,
                    "width" to rgba.width,
                    "height" to rgba.height,
                    "pixels" to rgba.pixels,
                )
            )
        }
        ntg = created
        return created
    }

    private fun emit(event: Map<String, Any?>) {
        mainHandler.post { listener?.invoke(event) }
    }

    @Synchronized
    fun handle(method: String, args: Map<String, Any?>): Map<String, Any?> {
        return try {
            val n = engine()
            when (method) {
                "callEngineStatus" -> mapOf(
                    "available" to true,
                    "versions" to NTgCalls.getProtocol().library_versions,
                )
                "callEngineCreateCall" -> {
                    n.createP2pCall(longArg(args, "user_id"))
                    emptyMap()
                }
                "callEngineInitExchange" -> {
                    val userId = longArg(args, "user_id")
                    val cfg = DhConfig(
                        intArg(args, "g"),
                        fromHex(strArg(args, "p_hex")),
                        fromHex(strArg(args, "random_hex")),
                    )
                    val hashHex = strArg(args, "g_a_hash_hex")
                    val out = n.initExchange(
                        userId,
                        cfg,
                        if (hashHex.isEmpty()) null else fromHex(hashHex),
                    )
                    mapOf("key_hex" to toHex(out))
                }
                "callEngineExchangeKeys" -> {
                    val auth = n.exchangeKeys(
                        longArg(args, "user_id"),
                        fromHex(strArg(args, "g_a_or_b_hex")),
                        longArg(args, "key_fingerprint"),
                    )
                    mapOf(
                        "key_fingerprint" to auth.key_fingerprint,
                        "g_a_or_b_hex" to toHex(auth.g_a_or_b),
                    )
                }
                "callEngineSetAudio" -> {
                    val userId = longArg(args, "user_id")
                    val video = args["video"] == true
                    val devices = NTgCalls.getMediaDevices()
                    val mic = devices.microphone.firstOrNull()?.metadata
                        ?: throw IllegalStateException("未找到可用的麦克风")
                    val speaker = devices.speaker.firstOrNull()?.metadata
                        ?: throw IllegalStateException("未找到可用的扬声器")
                    val micDesc = AudioDescription(MediaSource.DEVICE, 48000, 2, mic, true)
                    val speakerDesc = AudioDescription(MediaSource.DEVICE, 48000, 2, speaker, true)
                    val cameraMeta = if (video) {
                        devices.camera.firstOrNull()?.metadata
                            ?: throw IllegalStateException("未找到可用的摄像头")
                    } else {
                        null
                    }
                    val camDesc = if (video) {
                        VideoDescription(MediaSource.DEVICE, 640, 480, 30, cameraMeta, true)
                    } else {
                        null
                    }
                    // 远端摄像头以 External 接收，ntgcalls 缩放为 240×180 后回调给 Flutter。
                    val camExt = if (video) {
                        VideoDescription(MediaSource.EXTERNAL, 240, 180, 30, null, true)
                    } else {
                        null
                    }
                    n.setStreamSources(
                        userId,
                        StreamMode.CAPTURE,
                        MediaDescription(micDesc, null, camDesc, null),
                    )
                    n.setStreamSources(
                        userId,
                        StreamMode.PLAYBACK,
                        MediaDescription(null, speakerDesc, camExt, null),
                    )
                    emptyMap()
                }
                "callEngineConnect" -> {
                    val userId = longArg(args, "user_id")
                    val rawList = args["connections"] as? List<*> ?: emptyList<Any>()
                    val servers = rawList.mapNotNull { raw ->
                        val m = raw as? Map<*, *> ?: return@mapNotNull null
                        val ip = (m["ip"] as? String).orEmpty()
                        val ipv6 = (m["ipv6"] as? String).orEmpty()
                        if (ip.isEmpty() && ipv6.isEmpty()) return@mapNotNull null
                        RTCServer(
                            (m["id"] as? Number)?.toLong() ?: 0L,
                            ip,
                            ipv6,
                            (m["port"] as? Number)?.toInt() ?: 0,
                            (m["username"] as? String).orEmpty(),
                            (m["password"] as? String).orEmpty(),
                            m["turn"] == true,
                            m["stun"] == true,
                            m["tcp"] == true,
                            fromHex((m["peer_tag"] as? String).orEmpty()),
                        )
                    }
                    if (servers.isEmpty()) throw IllegalStateException("通话连接列表为空")
                    val versions = NTgCalls.getProtocol().library_versions
                    n.connectP2p(userId, servers, versions, args["p2p_allowed"] != false, null)
                    emptyMap()
                }
                "callEngineSendSignaling" -> {
                    n.sendSignalingData(
                        longArg(args, "user_id"),
                        fromHex(strArg(args, "data_hex")),
                    )
                    emptyMap()
                }
                "callEngineMute" -> {
                    n.mute(longArg(args, "user_id"))
                    emptyMap()
                }
                "callEngineUnmute" -> {
                    n.unmute(longArg(args, "user_id"))
                    emptyMap()
                }
                "callEngineStop" -> {
                    n.stop(longArg(args, "user_id"))
                    emptyMap()
                }
                else -> mapOf("error" to "未知通话引擎操作：$method")
            }
        } catch (t: Throwable) {
            mapOf("error" to (t.message?.takeIf { it.isNotBlank() } ?: t.javaClass.simpleName))
        }
    }

    private fun strArg(args: Map<String, Any?>, key: String): String =
        (args[key] as? String).orEmpty().trim()

    private fun longArg(args: Map<String, Any?>, key: String): Long =
        (args[key] as? Number)?.toLong() ?: strArg(args, key).toLongOrNull() ?: 0L

    private fun intArg(args: Map<String, Any?>, key: String): Int =
        (args[key] as? Number)?.toInt() ?: strArg(args, key).toIntOrNull() ?: 0

    private class RgbaFrame(val pixels: ByteArray, val width: Int, val height: Int)

    private fun clampByte(v: Int): Int = when {
        v < 0 -> 0
        v > 255 -> 255
        else -> v
    }

    private fun i420ToRgba(
        data: ByteArray,
        width: Int,
        height: Int,
        rotation: Int,
    ): RgbaFrame? {
        if (width <= 0 || height <= 0) return null
        val ySize = width * height
        val chromaW = (width + 1) / 2
        val chromaH = (height + 1) / 2
        val uvSize = chromaW * chromaH
        if (data.size < ySize + uvSize * 2) return null
        val rotated = rotation == 1 || rotation == 3
        val outW = if (rotated) height else width
        val outH = if (rotated) width else height
        val out = ByteArray(outW * outH * 4)
        var idx = 0
        for (oy in 0 until outH) {
            for (ox in 0 until outW) {
                val sx: Int
                val sy: Int
                when (rotation) {
                    1 -> {
                        sx = oy
                        sy = height - 1 - ox
                    }
                    2 -> {
                        sx = width - 1 - ox
                        sy = height - 1 - oy
                    }
                    3 -> {
                        sx = width - 1 - oy
                        sy = ox
                    }
                    else -> {
                        sx = ox
                        sy = oy
                    }
                }
                val y = data[sy * width + sx].toInt() and 0xff
                val cx = sx / 2
                val cy = sy / 2
                val u = data[ySize + cy * chromaW + cx].toInt() and 0xff
                val v = data[ySize + uvSize + cy * chromaW + cx].toInt() and 0xff
                val c = y - 16
                val d = u - 128
                val e = v - 128
                out[idx++] = clampByte((298 * c + 409 * e + 128) shr 8).toByte()
                out[idx++] = clampByte((298 * c - 100 * d - 208 * e + 128) shr 8).toByte()
                out[idx++] = clampByte((298 * c + 516 * d + 128) shr 8).toByte()
                out[idx++] = 255.toByte()
            }
        }
        return RgbaFrame(out, outW, outH)
    }

    private fun toHex(bytes: ByteArray): String {
        val sb = StringBuilder(bytes.size * 2)
        for (b in bytes) {
            sb.append(String.format("%02x", b.toInt() and 0xff))
        }
        return sb.toString()
    }

    private fun fromHex(hex: String): ByteArray {
        val clean = hex.filter { it.isDigit() || it.lowercaseChar() in 'a'..'f' }
        val out = ByteArray(clean.length / 2)
        var i = 0
        while (i + 1 < clean.length) {
            out[i / 2] = clean.substring(i, i + 2).toInt(16).toByte()
            i += 2
        }
        return out
    }
}
