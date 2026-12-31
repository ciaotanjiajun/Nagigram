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
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs

/// Android 系统 Camera2 摄像头桥接：只采集并原样转交 YUV_420_888 平面，
/// YUV 转 RGBA、旋转、VP8 编码与 WebRTC 发送全部由 Rust 完成。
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

    /// 只做系统平面的原始字节拷贝与桥接头打包，YUV 转 RGBA、旋转与编码全部在 Rust 内完成。
    private fun sendFrame(image: Image) {
        if (!sending.compareAndSet(false, true)) return
        val w = image.width
        val h = image.height
        val planes = image.planes
        if (planes.size < 3) {
            sending.set(false)
            return
        }
        val y = copyPlane(planes[0])
        val u = copyPlane(planes[1])
        val v = copyPlane(planes[2])
        val buf = ByteBuffer.allocate(40 + y.size + u.size + v.size).order(ByteOrder.LITTLE_ENDIAN)
        buf.putInt(90)
        buf.putInt(planes[0].rowStride)
        buf.putInt(planes[0].pixelStride)
        buf.putInt(planes[1].rowStride)
        buf.putInt(planes[1].pixelStride)
        buf.putInt(planes[2].rowStride)
        buf.putInt(planes[2].pixelStride)
        buf.putInt(y.size)
        buf.putInt(u.size)
        buf.putInt(v.size)
        buf.put(y)
        buf.put(u)
        buf.put(v)
        val payload = HashMap<String, Any>()
        payload["width"] = w
        payload["height"] = h
        payload["yuv"] = buf.array()
        mainHandler.post {
            try {
                channel?.invokeMethod("videoFrame", payload)
            } catch (_: Exception) {
            } finally {
                sending.set(false)
            }
        }
    }

    private fun copyPlane(plane: Image.Plane): ByteArray {
        val buffer = plane.buffer
        val out = ByteArray(buffer.remaining())
        buffer.get(out)
        return out
    }
}
