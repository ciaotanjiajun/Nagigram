package im.rinagi.telegram_client

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.ImageFormat
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.media.Image
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs

/// Android 系统 Camera2 摄像头桥接：采集 YUV_420_888 帧，转为 RGBA 后经 MethodChannel 交给 Dart，
/// 再由 Dart FFI 送入 Rust 通话引擎完成 VP8 编码与 WebRTC 发送。
object NagigramCamera {
    private var channel: MethodChannel? = null
    private var thread: HandlerThread? = null
    private var handler: Handler? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var reader: ImageReader? = null
    private var device: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private val sending = AtomicBoolean(false)

    fun attach(c: MethodChannel) {
        channel = c
    }

    @Synchronized
    fun start(context: Context): Boolean {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            return false
        }
        stopLocked()
        val manager = context.getSystemService(Context.CAMERA_SERVICE) as? CameraManager ?: return false
        val ids = try { manager.cameraIdList } catch (_: Exception) { emptyArray() }
        if (ids.isEmpty()) return false
        var cameraId = ids[0]
        for (id in ids) {
            try {
                val facing = manager.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING)
                if (facing == CameraCharacteristics.LENS_FACING_FRONT) {
                    cameraId = id
                    break
                }
            } catch (_: Exception) {}
        }
        val chars = try { manager.getCameraCharacteristics(cameraId) } catch (_: Exception) { return false }
        val map = chars.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP) ?: return false
        val sizes = map.getOutputSizes(ImageFormat.YUV_420_888) ?: return false
        if (sizes.isEmpty()) return false
        var best = sizes[0]
        var bestScore = Int.MAX_VALUE
        for (s in sizes) {
            if (s.width < 160 || s.height < 120) continue
            val score = abs(s.width - 320) + abs(s.height - 240)
            if (score < bestScore) {
                bestScore = score
                best = s
            }
        }
        val t = HandlerThread("nagigram-camera")
        t.start()
        val h = Handler(t.looper)
        thread = t
        handler = h
        val imgReader = ImageReader.newInstance(best.width, best.height, ImageFormat.YUV_420_888, 2)
        reader = imgReader
        imgReader.setOnImageAvailableListener({ r ->
            val image = try { r.acquireLatestImage() } catch (_: Exception) { null } ?: return@setOnImageAvailableListener
            try {
                sendFrame(image)
            } catch (_: Exception) {
            } finally {
                image.close()
            }
        }, h)
        val stateCallback = object : CameraDevice.StateCallback() {
            override fun onOpened(camera: CameraDevice) {
                synchronized(this@NagigramCamera) {
                    if (device != null && device !== camera) {
                        camera.close()
                        return
                    }
                    device = camera
                    try {
                        val surface = imgReader.surface
                        val request = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW)
                        request.addTarget(surface)
                        @Suppress("DEPRECATION")
                        camera.createCaptureSession(listOf(surface), object : CameraCaptureSession.StateCallback() {
                            override fun onConfigured(s: CameraCaptureSession) {
                                synchronized(this@NagigramCamera) {
                                    if (device !== camera) return
                                    session = s
                                    try {
                                        s.setRepeatingRequest(request.build(), null, h)
                                    } catch (_: Exception) {}
                                }
                            }
                            override fun onConfigureFailed(s: CameraCaptureSession) {}
                        }, h)
                    } catch (_: Exception) {
                    }
                }
            }
            override fun onDisconnected(camera: CameraDevice) {
                camera.close()
            }
            override fun onError(camera: CameraDevice, error: Int) {
                camera.close()
            }
        }
        return try {
            manager.openCamera(cameraId, stateCallback, h)
            true
        } catch (_: Exception) {
            stopLocked()
            false
        }
    }

    @Synchronized
    fun stop() {
        stopLocked()
    }

    private fun stopLocked() {
        try { session?.close() } catch (_: Exception) {}
        session = null
        try { device?.close() } catch (_: Exception) {}
        device = null
        try { reader?.close() } catch (_: Exception) {}
        reader = null
        try { thread?.quitSafely() } catch (_: Exception) {}
        thread = null
        handler = null
        sending.set(false)
    }

    private fun sendFrame(image: Image) {
        if (!sending.compareAndSet(false, true)) return
        val w = image.width
        val h = image.height
        val planes = image.planes
        if (planes.size < 3) {
            sending.set(false)
            return
        }
        val yBuf = planes[0].buffer
        val uBuf = planes[1].buffer
        val vBuf = planes[2].buffer
        val yRow = planes[0].rowStride
        val yPix = planes[0].pixelStride
        val uRow = planes[1].rowStride
        val vRow = planes[2].rowStride
        val uvPix = planes[1].pixelStride
        val dw = h
        val dh = w
        val out = ByteArray(dw * dh * 4)
        for (sy in 0 until h) {
            val yBase = sy * yRow
            val uvIndexBase = (sy / 2) * uRow
            val vIndexBase = (sy / 2) * vRow
            for (sx in 0 until w) {
                val y = (yBuf.get(yBase + sx * yPix).toInt()) and 0xFF
                val uvIndex = uvIndexBase + (sx / 2) * uvPix
                val u = (uBuf.get(uvIndex).toInt() and 0xFF) - 128
                val v = (vBuf.get(vIndexBase + (sx / 2) * uvPix).toInt() and 0xFF) - 128
                val r = (y + ((1436 * v) shr 10)).coerceIn(0, 255)
                val g = (y - ((352 * u + 731 * v) shr 10)).coerceIn(0, 255)
                val b = (y + ((1815 * u) shr 10)).coerceIn(0, 255)
                val dx = h - 1 - sy
                val dy = sx
                val oi = (dy * dw + dx) * 4
                out[oi] = r.toByte()
                out[oi + 1] = g.toByte()
                out[oi + 2] = b.toByte()
                out[oi + 3] = 0xFF.toByte()
            }
        }
        val payload = HashMap<String, Any>()
        payload["width"] = dw
        payload["height"] = dh
        payload["bytes"] = out
        mainHandler.post {
            try {
                channel?.invokeMethod("videoFrame", payload)
            } catch (_: Exception) {
            } finally {
                sending.set(false)
            }
        }
    }
}
