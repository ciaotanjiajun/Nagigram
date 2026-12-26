package im.rinagi.telegram_client

import android.app.Activity
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.graphics.Color
import android.media.MediaPlayer
import android.net.Uri
import android.os.Bundle
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import android.widget.MediaController
import android.widget.ProgressBar
import android.widget.Toast
import android.widget.VideoView
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/// 应用内全屏视频播放器：接收 FileProvider 授权的本地视频 URI 或本地流媒体 HTTP 地址，
/// 按视频真实宽高比居中缩放（默认完整显示，可切换铺满裁切），横竖屏切换时重算布局。
class VideoPlayerActivity : Activity() {
    private var root: FrameLayout? = null
    private var videoView: VideoView? = null
    private var videoWidth = 0
    private var videoHeight = 0
    private var fillScreen = false
    private var toggleButton: Button? = null
    private var orientationButton: Button? = null
    private var loadingView: ProgressBar? = null
    private var wasPlaying = false
    private var resumePosition = 0

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val uri: Uri? = intent?.data
        if (uri == null) {
            finish()
            return
        }

        val container = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
            clipChildren = true
            layoutParams = ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            )
            addOnLayoutChangeListener { _, l, t, r, b, ol, ot, or, ob ->
                if (r - l != or - ol || b - t != ob - ot) {
                    post { applyLayout() }
                }
            }
        }
        val player = VideoView(this)
        val controller = MediaController(this)
        controller.setAnchorView(player)
        player.setMediaController(controller)
        player.setVideoURI(uri)
        player.setOnPreparedListener { mp: MediaPlayer ->
            mp.setVideoScalingMode(MediaPlayer.VIDEO_SCALING_MODE_SCALE_TO_FIT)
            if (mp.videoWidth > 0 && mp.videoHeight > 0) {
                videoWidth = mp.videoWidth
                videoHeight = mp.videoHeight
            }
            if (resumePosition > 0) {
                player.seekTo(resumePosition)
            }
            applyLayout()
            setLoading(false)
            player.start()
        }
        player.setOnInfoListener { _, what, _ ->
            when (what) {
                MediaPlayer.MEDIA_INFO_BUFFERING_START -> setLoading(true)
                MediaPlayer.MEDIA_INFO_BUFFERING_END,
                MediaPlayer.MEDIA_INFO_VIDEO_RENDERING_START -> setLoading(false)
            }
            false
        }
        player.setOnErrorListener { _, what, extra ->
            setLoading(false)
            Toast.makeText(this, "无法播放该视频（$what/$extra）", Toast.LENGTH_LONG).show()
            finish()
            true
        }
        player.setOnCompletionListener { finish() }
        container.addView(
            player,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
                Gravity.CENTER,
            ),
        )

        val loading = ProgressBar(this).apply {
            isIndeterminate = true
            visibility = View.VISIBLE
        }
        container.addView(
            loading,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER,
            ),
        )
        loadingView = loading

        val toggle = Button(this).apply {
            text = "铺满"
            textSize = 14f
            alpha = 0.78f
            setOnClickListener {
                fillScreen = !fillScreen
                text = if (fillScreen) "适应" else "铺满"
                applyLayout()
            }
        }
        val margin = (16 * resources.displayMetrics.density).roundToInt()
        container.addView(
            toggle,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.TOP or Gravity.END,
            ).apply {
                setMargins(margin, margin, margin, margin)
            },
        )
        toggleButton = toggle

        val orient = Button(this).apply {
            textSize = 14f
            alpha = 0.78f
            setOnClickListener {
                val isLandscape = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
                requestedOrientation = if (isLandscape) {
                    ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
                } else {
                    ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                }
                post { updateOrientationButton() }
            }
        }
        container.addView(
            orient,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.TOP or Gravity.START,
            ).apply {
                setMargins(margin, margin, margin, margin)
            },
        )
        orientationButton = orient
        updateOrientationButton()

        setContentView(container)
        root = container
        videoView = player
        player.requestFocus()
    }

    private fun setLoading(visible: Boolean) {
        loadingView?.visibility = if (visible) View.VISIBLE else View.GONE
    }

    private fun updateOrientationButton() {
        val isLandscape = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
        orientationButton?.text = if (isLandscape) "竖屏" else "横屏"
    }

    private fun applyLayout() {
        val container = root ?: return
        val player = videoView ?: return
        if (videoWidth <= 0 || videoHeight <= 0) return
        val rw = if (container.width > 0) container.width else resources.displayMetrics.widthPixels
        val rh = if (container.height > 0) container.height else resources.displayMetrics.heightPixels
        if (rw <= 0 || rh <= 0) return
        val scale = if (fillScreen) {
            max(rw.toFloat() / videoWidth, rh.toFloat() / videoHeight)
        } else {
            min(rw.toFloat() / videoWidth, rh.toFloat() / videoHeight)
        }
        val targetW = (videoWidth * scale).roundToInt().coerceAtLeast(1)
        val targetH = (videoHeight * scale).roundToInt().coerceAtLeast(1)
        val lp = player.layoutParams as? FrameLayout.LayoutParams
        if (lp != null && lp.width == targetW && lp.height == targetH) return
        player.layoutParams = FrameLayout.LayoutParams(targetW, targetH, Gravity.CENTER)
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        updateOrientationButton()
        root?.post {
            // 旋转后根容器尺寸通常要等下一帧才更新。
            root?.post {
                updateOrientationButton()
                applyLayout()
            }
        }
    }

    override fun onPause() {
        super.onPause()
        val player = videoView ?: return
        wasPlaying = player.isPlaying
        resumePosition = player.currentPosition
        player.pause()
    }

    override fun onResume() {
        super.onResume()
        if (wasPlaying) {
            videoView?.start()
        }
    }

    override fun onDestroy() {
        videoView?.stopPlayback()
        videoView = null
        root = null
        toggleButton = null
        orientationButton = null
        loadingView = null
        super.onDestroy()
    }
}