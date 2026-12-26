package im.rinagi.telegram_client

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.hardware.Camera
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.TextView
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** 原生相机扫码：扫描 Telegram 桌面端登录二维码，返回原始链接。 */
class QrScanActivity : Activity(), SurfaceHolder.Callback, Camera.PreviewCallback {
    private lateinit var surfaceView: SurfaceView
    private var camera: Camera? = null
    private var previewWidth = 0
    private var previewHeight = 0
    private val handler = Handler(Looper.getMainLooper())
    private val decodeExecutor = Executors.newSingleThreadExecutor()
    private val decoding = AtomicBoolean(false)
    private val reader = QRCodeReader()
    private var found = false
    private var lastDecodeAt = 0L
    private var permissionRequested = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.statusBarColor = Color.BLACK
        window.navigationBarColor = Color.BLACK
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility =
            View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_LAYOUT_STABLE

        val root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        surfaceView = SurfaceView(this)
        surfaceView.holder.addCallback(this)
        root.addView(
            surfaceView,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ),
        )
        root.addView(
            ScannerOverlayView(this),
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ),
        )

        val hint = TextView(this).apply {
            text = "将桌面端 Telegram 的登录二维码放入框内"
            setTextColor(Color.WHITE)
            textSize = 14f
            gravity = Gravity.CENTER
            setShadowLayer(4f, 0f, 1f, Color.BLACK)
        }
        val hintParams = FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT,
        ).apply {
            gravity = Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL
            bottomMargin = dp(42)
        }
        root.addView(hint, hintParams)
        setContentView(root)

        if (checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
            permissionRequested = true
            requestPermissions(arrayOf(Manifest.permission.CAMERA), REQUEST_CAMERA)
        }
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    private fun hasCameraPermission(): Boolean =
        checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_CAMERA) {
            if (grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED &&
                surfaceView.holder.surface?.isValid == true
            ) {
                openCamera()
            } else {
                finishCanceled()
            }
        }
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        if (hasCameraPermission()) openCamera()
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        releaseCamera()
    }

    private fun openCamera() {
        if (camera != null || found) return
        try {
            @Suppress("DEPRECATION")
            val cam = Camera.open()
            camera = cam
            val params = cam.parameters ?: throw IllegalStateException("无法读取相机参数")
            val sizes = params.supportedPreviewSizes
            val target = sizes
                .filter { it.width * it.height <= 1920 * 1080 }
                .minByOrNull { kotlin.math.abs(it.width.toLong() * it.height - 1280L * 720L) }
                ?: sizes.first()
            previewWidth = target.width
            previewHeight = target.height
            params.setPreviewSize(target.width, target.height)
            if (params.supportedFocusModes?.contains(Camera.Parameters.FOCUS_MODE_CONTINUOUS_PICTURE) == true) {
                params.focusMode = Camera.Parameters.FOCUS_MODE_CONTINUOUS_PICTURE
            } else if (params.supportedFocusModes?.contains(Camera.Parameters.FOCUS_MODE_AUTO) == true) {
                params.focusMode = Camera.Parameters.FOCUS_MODE_AUTO
            }
            cam.parameters = params

            val info = Camera.CameraInfo()
            Camera.getCameraInfo(0, info)
            val degrees = when (windowManager.defaultDisplay.rotation) {
                android.view.Surface.ROTATION_90 -> 90
                android.view.Surface.ROTATION_180 -> 180
                android.view.Surface.ROTATION_270 -> 270
                else -> 0
            }
            val displayOrientation = if (info.facing == Camera.CameraInfo.CAMERA_FACING_FRONT) {
                (360 - (info.orientation + degrees) % 360) % 360
            } else {
                (info.orientation - degrees + 360) % 360
            }
            @Suppress("DEPRECATION")
            cam.setDisplayOrientation(displayOrientation)
            cam.setPreviewDisplay(surfaceView.holder)
            cam.setPreviewCallback(this)
            cam.startPreview()
        } catch (_: Throwable) {
            finishCanceled()
        }
    }

    private fun releaseCamera() {
        val cam = camera
        camera = null
        if (cam != null) {
            try {
                cam.setPreviewCallback(null)
                cam.stopPreview()
            } catch (_: Throwable) {}
            try {
                cam.release()
            } catch (_: Throwable) {}
        }
    }

    override fun onPreviewFrame(data: ByteArray?, cam: Camera?) {
        if (data == null || found || previewWidth <= 0 || previewHeight <= 0) return
        val now = SystemClock.elapsedRealtime()
        if (now - lastDecodeAt < 140) return
        if (!decoding.compareAndSet(false, true)) return
        lastDecodeAt = now
        val width = previewWidth
        val height = previewHeight
        val frame = data.copyOf()
        decodeExecutor.execute {
            try {
                if (found) return@execute
                val source = PlanarYUVLuminanceSource(
                    frame, width, height, 0, 0, width, height, false,
                )
                val bitmap = BinaryBitmap(HybridBinarizer(source))
                val hints = mapOf<DecodeHintType, Any>(
                    DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE),
                    DecodeHintType.TRY_HARDER to java.lang.Boolean.TRUE,
                )
                val result = reader.decode(bitmap, hints)
                val text = result?.text?.trim().orEmpty()
                if (text.isNotEmpty()) {
                    handler.post { finishWithResult(text) }
                }
            } catch (_: Throwable) {
                // 当前帧没有可识别二维码，继续下一帧
            } finally {
                decoding.set(false)
            }
        }
    }

    private fun finishWithResult(text: String) {
        if (found) return
        found = true
        releaseCamera()
        setResult(RESULT_OK, Intent().putExtra(EXTRA_RESULT, text))
        finish()
    }

    private fun finishCanceled() {
        if (found) return
        found = true
        releaseCamera()
        setResult(RESULT_CANCELED)
        finish()
    }

    override fun onDestroy() {
        found = true
        releaseCamera()
        decodeExecutor.shutdownNow()
        handler.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    private inner class ScannerOverlayView(context: Context) : View(context) {
        private val dimPaint = Paint().apply {
            color = Color.argb(120, 0, 0, 0)
            style = Paint.Style.FILL
        }
        private val cornerPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE
            style = Paint.Style.STROKE
            strokeWidth = dp(3).toFloat()
            strokeCap = Paint.Cap.ROUND
        }
        private var frameRect = RectF()

        override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
            super.onSizeChanged(w, h, oldw, oldh)
            val side = (minOf(w, h) * 0.68f).coerceAtLeast(dp(200).toFloat())
            val left = (w - side) / 2f
            val top = (h - side) / 2f
            frameRect = RectF(left, top, left + side, top + side)
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            if (frameRect.isEmpty) return
            val w = width.toFloat()
            val h = height.toFloat()
            canvas.drawRect(0f, 0f, w, frameRect.top, dimPaint)
            canvas.drawRect(0f, frameRect.bottom, w, h, dimPaint)
            canvas.drawRect(0f, frameRect.top, frameRect.left, frameRect.bottom, dimPaint)
            canvas.drawRect(frameRect.right, frameRect.top, w, frameRect.bottom, dimPaint)

            val len = dp(26).toFloat()
            val r = dp(18).toFloat()
            val f = frameRect
            // 四角折线
            canvas.drawLine(f.left, f.top + len, f.left, f.top + r, cornerPaint)
            canvas.drawLine(f.left, f.top, f.left + r, f.top, cornerPaint)
            canvas.drawArc(RectF(f.left, f.top, f.left + r * 2, f.top + r * 2), 180f, 90f, false, cornerPaint)
            canvas.drawLine(f.left + len, f.top, f.left + r, f.top, cornerPaint)

            canvas.drawLine(f.right - len, f.top, f.right - r, f.top, cornerPaint)
            canvas.drawLine(f.right, f.top, f.right, f.top + r, cornerPaint)
            canvas.drawArc(RectF(f.right - r * 2, f.top, f.right, f.top + r * 2), 270f, 90f, false, cornerPaint)

            canvas.drawLine(f.right, f.bottom - len, f.right, f.bottom - r, cornerPaint)
            canvas.drawLine(f.right, f.bottom, f.right - r, f.bottom, cornerPaint)
            canvas.drawArc(RectF(f.right - r * 2, f.bottom - r * 2, f.right, f.bottom), 0f, 90f, false, cornerPaint)

            canvas.drawLine(f.left + len, f.bottom, f.left + r, f.bottom, cornerPaint)
            canvas.drawLine(f.left, f.bottom, f.left, f.bottom - r, cornerPaint)
            canvas.drawArc(RectF(f.left, f.bottom - r * 2, f.left + r * 2, f.bottom), 90f, 90f, false, cornerPaint)
        }
    }

    companion object {
        const val EXTRA_RESULT = "qr_result"
        private const val REQUEST_CAMERA = 9007
    }
}