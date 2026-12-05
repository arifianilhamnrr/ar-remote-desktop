package com.arremote.ar_client

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ImageFormat
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.PorterDuff
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.Image
import android.media.ImageReader
import android.media.MediaRecorder
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.view.Surface
import android.view.View
import android.view.WindowManager
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.segmentation.Segmentation
import com.google.mlkit.vision.segmentation.Segmenter
import com.google.mlkit.vision.segmentation.selfie.SelfieSegmenterOptions
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.view.TextureRegistry
import java.net.Inet4Address
import java.nio.ByteBuffer
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "ar.remote/system"
        private const val CHAT_WEBVIEW_TYPE = "ar.remote/chat_webview"
        private const val REQ_RECORD_AUDIO = 4101
        private const val REQ_CAMERA = 4102
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val micMeter = AndroidMicLevelMonitor()
    private var segmentedCamera: AndroidSegmentedCamera? = null
    private var activeNsdScanner: AndroidNsdScanner? = null

    private var pendingMicResult: MethodChannel.Result? = null
    private var pendingCameraStart: (() -> Unit)? = null
    private var pendingCameraResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        segmentedCamera = AndroidSegmentedCamera(this, flutterEngine.renderer)

        flutterEngine.platformViewsController.registry.registerViewFactory(
            CHAT_WEBVIEW_TYPE,
            AndroidChatWebViewFactory()
        )

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "configureReplayKitAudio" -> {
                        result.success(configureStreamingAudio())
                    }
                    "setWakelock" -> {
                        val enabled = (call.arguments as? Boolean) ?: false
                        runOnUiThread {
                            if (enabled) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(true)
                    }
                    "getMicGainStatus" -> {
                        // Android does not expose per-app hardware mic gain; report honestly.
                        result.success(mapOf("settable" to false, "gain" to 1.0))
                    }
                    "setMicGain" -> {
                        val req = (call.arguments as? Double) ?: 1.0
                        result.success(mapOf("ok" to false, "settable" to false, "gain" to req))
                    }
                    "startMicMeter" -> {
                        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO)
                            == PackageManager.PERMISSION_GRANTED
                        ) {
                            result.success(micMeter.start())
                        } else {
                            pendingMicResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.RECORD_AUDIO),
                                REQ_RECORD_AUDIO
                            )
                        }
                    }
                    "getMicLevel" -> {
                        result.success(micMeter.snapshot())
                    }
                    "stopMicMeter" -> {
                        micMeter.stop()
                        result.success(true)
                    }
                    "startSegmentedCamera" -> {
                        val args = (call.arguments as? Map<*, *>) ?: emptyMap<String, Any>()
                        val front = (args["front"] as? Boolean) ?: true
                        val mirrored = (args["mirrored"] as? Boolean) ?: true
                        val bgMode = (args["bgMode"] as? String) ?: "transparent"

                        val runStart = {
                            segmentedCamera?.start(front, mirrored, bgMode) { info ->
                                mainHandler.post { result.success(info) }
                            } ?: result.success(mapOf("ok" to false, "reason" to "Camera unavailable"))
                        }

                        if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA)
                            == PackageManager.PERMISSION_GRANTED
                        ) {
                            runStart()
                        } else {
                            pendingCameraStart = runStart
                            pendingCameraResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.CAMERA),
                                REQ_CAMERA
                            )
                        }
                    }
                    "updateSegmentedCamera" -> {
                        val args = (call.arguments as? Map<*, *>) ?: emptyMap<String, Any>()
                        val front = args["front"] as? Boolean
                        val mirrored = args["mirrored"] as? Boolean
                        val bgMode = args["bgMode"] as? String
                        segmentedCamera?.update(front, mirrored, bgMode)
                        result.success(true)
                    }
                    "stopSegmentedCamera" -> {
                        segmentedCamera?.stop()
                        result.success(true)
                    }
                    "setCameraTorch" -> {
                        val args = (call.arguments as? Map<*, *>) ?: emptyMap<String, Any>()
                        val enabled = (args["enabled"] as? Boolean) ?: false
                        val level = ((args["level"] as? Double) ?: 0.85).toFloat()
                        result.success(setRearTorch(enabled, level))
                    }
                    "getSupportDir" -> {
                        result.success(applicationContext.filesDir.absolutePath)
                    }
                    "discoverBonjourHosts" -> {
                        val timeoutMs = ((call.arguments as? Number)?.toLong() ?: 2500L)
                            .coerceIn(800L, 6000L)
                        activeNsdScanner?.cancel()
                        val scanner = AndroidNsdScanner(applicationContext, mainHandler)
                        activeNsdScanner = scanner
                        scanner.scan(timeoutMs) { hosts ->
                            activeNsdScanner = null
                            result.success(hosts)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        when (requestCode) {
            REQ_RECORD_AUDIO -> {
                val res = pendingMicResult
                pendingMicResult = null
                res?.success(if (granted) micMeter.start() else false)
            }
            REQ_CAMERA -> {
                val action = pendingCameraStart
                val res = pendingCameraResult
                pendingCameraStart = null
                pendingCameraResult = null
                if (granted && action != null) {
                    action()
                } else {
                    res?.success(mapOf("ok" to false, "reason" to "Izin kamera ditolak"))
                }
            }
        }
    }

    override fun onDestroy() {
        micMeter.stop()
        segmentedCamera?.stop()
        activeNsdScanner?.cancel()
        super.onDestroy()
    }

    private fun configureStreamingAudio(): Boolean {
        return try {
            val am = getSystemService(Context.AUDIO_SERVICE) as AudioManager
            am.mode = AudioManager.MODE_NORMAL
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun setRearTorch(enabled: Boolean, level: Float): Map<String, Any> {
        return try {
            val cm = getSystemService(Context.CAMERA_SERVICE) as CameraManager
            val backId = cm.cameraIdList.firstOrNull { id ->
                val chars = cm.getCameraCharacteristics(id)
                val facing = chars.get(CameraCharacteristics.LENS_FACING)
                val hasFlash = chars.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
                facing == CameraCharacteristics.LENS_FACING_BACK && hasFlash
            } ?: return mapOf("ok" to false, "hasTorch" to false)

            if (enabled && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val chars = cm.getCameraCharacteristics(backId)
                val maxLevel = chars.get(CameraCharacteristics.FLASH_INFO_STRENGTH_MAXIMUM_LEVEL) ?: 1
                if (maxLevel > 1) {
                    val target = (level.coerceIn(0.05f, 1.0f) * maxLevel).toInt().coerceIn(1, maxLevel)
                    cm.turnOnTorchWithStrengthLevel(backId, target)
                    return mapOf("ok" to true, "hasTorch" to true, "enabled" to true)
                }
            }
            cm.setTorchMode(backId, enabled)
            mapOf("ok" to true, "hasTorch" to true, "enabled" to enabled)
        } catch (e: Throwable) {
            mapOf("ok" to false, "hasTorch" to true, "error" to (e.message ?: "torch error"))
        }
    }
}

/**
 * Lightweight real-time Android microphone VU meter (`AudioRecord`), started
 * ONLY while Audio Mixer is open and stopped immediately on close.
 */
private class AndroidMicLevelMonitor {
    private val running = AtomicBoolean(false)
    private var worker: Thread? = null
    @Volatile private var level: Double = 0.0
    @Volatile private var db: Double = -60.0

    @SuppressLint("MissingPermission")
    fun start(): Boolean {
        stop()
        val sampleRate = 48_000
        val minBuf = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        if (minBuf <= 0) return false

        val recorder = try {
            AudioRecord(
                MediaRecorder.AudioSource.MIC,
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                max(minBuf, 2048)
            )
        } catch (_: Throwable) {
            return false
        }
        if (recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder.release()
            return false
        }

        running.set(true)
        worker = Thread({
            val buf = ShortArray(1024)
            try {
                recorder.startRecording()
                while (running.get()) {
                    val read = recorder.read(buf, 0, buf.size)
                    if (read <= 0) continue
                    var sumSq = 0.0
                    for (i in 0 until read) {
                        val s = buf[i] / 32768.0
                        sumSq += s * s
                    }
                    val rms = sqrt(sumSq / read)
                    val rawDb = 20.0 * log10(max(rms, 1e-5))
                    val clampedDb = max(-60.0, min(0.0, rawDb))
                    val normalized = max(0.0, min(1.0, (clampedDb + 54.0) / 51.0))
                    level = if (normalized > level) {
                        level * 0.25 + normalized * 0.75
                    } else {
                        level * 0.65 + normalized * 0.35
                    }
                    db = clampedDb
                }
            } catch (_: Throwable) {
            } finally {
                try { recorder.stop() } catch (_: Throwable) {}
                recorder.release()
            }
        }, "ar-mic-vu").apply { start() }
        return true
    }

    fun stop() {
        running.set(false)
        worker?.join(200)
        worker = null
        level = 0.0
        db = -60.0
    }

    fun snapshot(): Map<String, Any> = mapOf(
        "level" to level,
        "db" to db,
        "active" to running.get()
    )
}

/**
 * Native Android NSD / mDNS scanner for `_ar-remote._tcp.` hosts on Wi-Fi LAN.
 */
private class AndroidNsdScanner(
    private val context: Context,
    private val mainHandler: Handler
) {
    private val nsdManager = context.getSystemService(Context.NSD_SERVICE) as NsdManager
    private val wifiManager = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
    private val hosts = ConcurrentHashMap<String, Map<String, Any>>()
    private val finished = AtomicBoolean(false)

    private var multicastLock: WifiManager.MulticastLock? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null
    private var timeoutRunnable: Runnable? = null

    fun scan(timeoutMs: Long, onDone: (List<Map<String, Any>>) -> Unit) {
        try {
            multicastLock = wifiManager?.createMulticastLock("ar-remote-nsd")?.apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (_: Throwable) {}

        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}
            override fun onServiceFound(service: NsdServiceInfo) {
                if (finished.get()) return
                resolveServiceCompat(service)
            }
            override fun onServiceLost(service: NsdServiceInfo) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                finish(onDone)
            }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }
        discoveryListener = listener

        try {
            nsdManager.discoverServices("_ar-remote._tcp.", NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (_: Throwable) {
            finish(onDone)
            return
        }

        val runnable = Runnable { finish(onDone) }
        timeoutRunnable = runnable
        mainHandler.postDelayed(runnable, timeoutMs)
    }

    @Suppress("DEPRECATION")
    private fun resolveServiceCompat(service: NsdServiceInfo) {
        try {
            nsdManager.resolveService(service, object : NsdManager.ResolveListener {
                override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {}
                override fun onServiceResolved(info: NsdServiceInfo) {
                    val hostAddr = info.host ?: return
                    if (hostAddr !is Inet4Address) return
                    val ip = hostAddr.hostAddress ?: return
                    if (ip.startsWith("127.") || ip.startsWith("169.254.")) return
                    val port = info.port
                    if (port <= 0) return

                    val attrs = info.attributes
                    val deviceId = attrs["device_id"]?.let { String(it, Charsets.UTF_8) } ?: info.serviceName
                    val name = attrs["name"]?.let { String(it, Charsets.UTF_8) } ?: info.serviceName
                    val osBadge = attrs["os"]?.let { String(it, Charsets.UTF_8) } ?: "HOST"

                    hosts[deviceId] = mapOf(
                        "device_id" to deviceId,
                        "name" to name,
                        "os_badge" to osBadge,
                        "addresses" to listOf(ip),
                        "port" to port
                    )
                }
            })
        } catch (_: Throwable) {}
    }

    fun cancel() {
        finished.set(true)
        timeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        timeoutRunnable = null
        discoveryListener?.let {
            try { nsdManager.stopServiceDiscovery(it) } catch (_: Throwable) {}
        }
        discoveryListener = null
        try {
            if (multicastLock?.isHeld == true) multicastLock?.release()
        } catch (_: Throwable) {}
        multicastLock = null
    }

    private fun finish(onDone: (List<Map<String, Any>>) -> Unit) {
        if (!finished.compareAndSet(false, true)) return
        val snapshot = hosts.values.toList()
        cancel()
        mainHandler.post { onDone(snapshot) }
    }
}

/**
 * On-device Android AI Remove Background using Camera2 + Google ML Kit Selfie
 * Segmentation (`STREAM_MODE`) composited onto a Flutter `SurfaceTextureEntry`
 * with true alpha transparency for `CUTOUT` mode over gameplay.
 */
private class AndroidSegmentedCamera(
    private val context: Context,
    private val textureRegistry: TextureRegistry
) {
    private val cameraManager = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
    private val processing = AtomicBoolean(false)
    private val running = AtomicBoolean(false)

    private var bgThread: HandlerThread? = null
    private var bgHandler: Handler? = null
    private var cameraDevice: CameraDevice? = null
    private var captureSession: CameraCaptureSession? = null
    private var imageReader: ImageReader? = null
    private var textureEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var outputSurface: Surface? = null
    private var segmenter: Segmenter? = null

    @Volatile private var isFront: Boolean = true
    @Volatile private var isMirrored: Boolean = true
    @Volatile private var bgMode: String = "transparent"
    @Volatile private var sensorOrientation: Int = 270

    private val outW = 480
    private val outH = 640
    private val drawPaint = Paint(Paint.FILTER_BITMAP_FLAG)

    @SuppressLint("MissingPermission")
    fun start(
        front: Boolean,
        mirrored: Boolean,
        bgMode: String,
        onReady: (Map<String, Any>) -> Unit
    ) {
        stop()
        this.isFront = front
        this.isMirrored = mirrored
        this.bgMode = bgMode

        val entry = textureRegistry.createSurfaceTexture()
        entry.surfaceTexture().setDefaultBufferSize(outW, outH)
        val surface = Surface(entry.surfaceTexture())
        textureEntry = entry
        outputSurface = surface

        val options = SelfieSegmenterOptions.Builder()
            .setDetectorMode(SelfieSegmenterOptions.STREAM_MODE)
            .enableRawSizeMask()
            .build()
        segmenter = Segmentation.getClient(options)

        val thread = HandlerThread("ar-android-segcam").apply { start() }
        val handler = Handler(thread.looper)
        bgThread = thread
        bgHandler = handler

        val cameraId = findCameraId(front)
        if (cameraId == null) {
            stop()
            onReady(mapOf("ok" to false, "reason" to "Kamera tidak ditemukan"))
            return
        }

        val chars = cameraManager.getCameraCharacteristics(cameraId)
        sensorOrientation = chars.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: if (front) 270 else 90

        val reader = ImageReader.newInstance(640, 480, ImageFormat.YUV_420_888, 2)
        reader.setOnImageAvailableListener({ r ->
            val img = r.acquireLatestImage() ?: return@setOnImageAvailableListener
            if (!running.get() || !processing.compareAndSet(false, true)) {
                img.close()
                return@setOnImageAvailableListener
            }
            processFrame(img)
        }, handler)
        imageReader = reader

        running.set(true)
        try {
            cameraManager.openCamera(cameraId, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    if (!running.get()) {
                        camera.close()
                        return
                    }
                    cameraDevice = camera
                    createSession(camera, reader.surface, handler, entry.id(), onReady)
                }

                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    running.set(false)
                }

                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    running.set(false)
                    onReady(mapOf("ok" to false, "reason" to "Camera2 error $error"))
                }
            }, handler)
        } catch (e: Throwable) {
            stop()
            onReady(mapOf("ok" to false, "reason" to (e.message ?: "openCamera failed")))
        }
    }

    @Suppress("DEPRECATION")
    private fun createSession(
        camera: CameraDevice,
        readerSurface: Surface,
        handler: Handler,
        textureId: Long,
        onReady: (Map<String, Any>) -> Unit
    ) {
        try {
            val req = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                addTarget(readerSurface)
            }
            camera.createCaptureSession(
                listOf(readerSurface),
                object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(session: CameraCaptureSession) {
                        if (!running.get()) return
                        captureSession = session
                        try {
                            session.setRepeatingRequest(req.build(), null, handler)
                            onReady(
                                mapOf(
                                    "ok" to true,
                                    "textureId" to textureId,
                                    "width" to outW.toDouble(),
                                    "height" to outH.toDouble()
                                )
                            )
                        } catch (e: Throwable) {
                            onReady(mapOf("ok" to false, "reason" to (e.message ?: "capture failed")))
                        }
                    }

                    override fun onConfigureFailed(session: CameraCaptureSession) {
                        onReady(mapOf("ok" to false, "reason" to "Camera session configure failed"))
                    }
                },
                handler
            )
        } catch (e: Throwable) {
            onReady(mapOf("ok" to false, "reason" to (e.message ?: "session failed")))
        }
    }

    fun update(front: Boolean?, mirrored: Boolean?, bgMode: String?) {
        val prevFront = isFront
        if (front != null) isFront = front
        if (mirrored != null) isMirrored = mirrored
        if (bgMode != null) this.bgMode = bgMode
        if (running.get() && front != null && front != prevFront) {
            start(isFront, isMirrored, this.bgMode) {}
        }
    }

    fun stop() {
        running.set(false)
        try { captureSession?.close() } catch (_: Throwable) {}
        captureSession = null
        try { cameraDevice?.close() } catch (_: Throwable) {}
        cameraDevice = null
        try { imageReader?.close() } catch (_: Throwable) {}
        imageReader = null
        try { segmenter?.close() } catch (_: Throwable) {}
        segmenter = null
        try { outputSurface?.release() } catch (_: Throwable) {}
        outputSurface = null
        try { textureEntry?.release() } catch (_: Throwable) {}
        textureEntry = null
        bgThread?.quitSafely()
        bgThread = null
        bgHandler = null
        processing.set(false)
    }

    private fun findCameraId(front: Boolean): String? {
        val wanted = if (front) CameraCharacteristics.LENS_FACING_FRONT else CameraCharacteristics.LENS_FACING_BACK
        return cameraManager.cameraIdList.firstOrNull { id ->
            cameraManager.getCameraCharacteristics(id).get(CameraCharacteristics.LENS_FACING) == wanted
        } ?: cameraManager.cameraIdList.firstOrNull()
    }

    private fun processFrame(image: Image) {
        val seg = segmenter
        if (seg == null) {
            image.close()
            processing.set(false)
            return
        }
        val rgbBitmap = yuv420ToRotatedBitmap(image, sensorOrientation, isFront && isMirrored)
        image.close()
        if (rgbBitmap == null) {
            processing.set(false)
            return
        }

        val input = InputImage.fromBitmap(rgbBitmap, 0)
        seg.process(input)
            .addOnSuccessListener { mask ->
                try {
                    val composed = composeMask(rgbBitmap, mask.buffer, mask.width, mask.height, bgMode)
                    renderToSurface(composed)
                    composed.recycle()
                } catch (_: Throwable) {
                } finally {
                    rgbBitmap.recycle()
                    processing.set(false)
                }
            }
            .addOnFailureListener {
                rgbBitmap.recycle()
                processing.set(false)
            }
    }

    private fun composeMask(
        src: Bitmap,
        maskBuf: ByteBuffer,
        maskW: Int,
        maskH: Int,
        mode: String
    ): Bitmap {
        val w = src.width
        val h = src.height
        val pixels = IntArray(w * h)
        src.getPixels(pixels, 0, w, 0, 0, w, h)

        val bgInt = when (mode) {
            "green" -> Color.rgb(0, 217, 64)
            "dark" -> Color.rgb(14, 14, 18)
            "paper" -> Color.rgb(255, 253, 245)
            "yellow" -> Color.rgb(255, 229, 0)
            "mint" -> Color.rgb(0, 229, 153)
            else -> Color.TRANSPARENT
        }
        val transparent = mode == "transparent"
        val bgR = Color.red(bgInt)
        val bgG = Color.green(bgInt)
        val bgB = Color.blue(bgInt)

        maskBuf.rewind()
        val floats = FloatArray(maskW * maskH)
        maskBuf.asFloatBuffer().get(floats)

        for (y in 0 until h) {
            val my = (y * maskH) / h
            val maskRow = my * maskW
            val rowOff = y * w
            for (x in 0 until w) {
                val mx = (x * maskW) / w
                val conf = floats[maskRow + mx].coerceIn(0f, 1f)
                val fg = pixels[rowOff + x]
                if (transparent) {
                    val alpha = (conf * 255f).toInt().coerceIn(0, 255)
                    pixels[rowOff + x] = (alpha shl 24) or (fg and 0x00FFFFFF)
                } else {
                    val inv = 1f - conf
                    val r = (((fg shr 16) and 0xFF) * conf + bgR * inv).toInt().coerceIn(0, 255)
                    val g = (((fg shr 8) and 0xFF) * conf + bgG * inv).toInt().coerceIn(0, 255)
                    val b = ((fg and 0xFF) * conf + bgB * inv).toInt().coerceIn(0, 255)
                    pixels[rowOff + x] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
                }
            }
        }

        return Bitmap.createBitmap(pixels, w, h, Bitmap.Config.ARGB_8888)
    }

    private fun renderToSurface(bitmap: Bitmap) {
        val surface = outputSurface ?: return
        if (!surface.isValid) return
        val canvas: Canvas = surface.lockCanvas(null) ?: return
        try {
            canvas.drawColor(Color.TRANSPARENT, PorterDuff.Mode.CLEAR)
            val dst = android.graphics.Rect(0, 0, canvas.width, canvas.height)
            canvas.drawBitmap(bitmap, null, dst, drawPaint)
        } finally {
            surface.unlockCanvasAndPost(canvas)
        }
    }

    private fun yuv420ToRotatedBitmap(image: Image, rotationDeg: Int, mirror: Boolean): Bitmap? {
        val w = image.width
        val h = image.height
        val yPlane = image.planes[0]
        val uPlane = image.planes[1]
        val vPlane = image.planes[2]

        val yBuf = yPlane.buffer
        val uBuf = uPlane.buffer
        val vBuf = vPlane.buffer

        val yRowStride = yPlane.rowStride
        val uvRowStride = uPlane.rowStride
        val uvPixelStride = uPlane.pixelStride

        // Downsample 2x (320x240) for fast 30fps on-device ML Kit segmentation on any Android phone.
        val dw = w / 2
        val dh = h / 2
        val argb = IntArray(dw * dh)
        for (y in 0 until dh) {
            val sy = y * 2
            val yRow = sy * yRowStride
            val uvRow = (sy / 2) * uvRowStride
            for (x in 0 until dw) {
                val sx = x * 2
                val yVal = (yBuf.get(yRow + sx).toInt() and 0xFF)
                val uvIdx = uvRow + (sx / 2) * uvPixelStride
                val uVal = (uBuf.get(uvIdx).toInt() and 0xFF) - 128
                val vVal = (vBuf.get(uvIdx).toInt() and 0xFF) - 128

                val r = (yVal + 1.370705f * vVal).toInt().coerceIn(0, 255)
                val g = (yVal - 0.337633f * uVal - 0.698001f * vVal).toInt().coerceIn(0, 255)
                val b = (yVal + 1.732446f * uVal).toInt().coerceIn(0, 255)
                argb[y * dw + x] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
            }
        }
        val raw = Bitmap.createBitmap(argb, dw, dh, Bitmap.Config.ARGB_8888)
        val matrix = Matrix().apply {
            postRotate(rotationDeg.toFloat())
            if (mirror) postScale(-1f, 1f)
        }
        val rotated = Bitmap.createBitmap(raw, 0, 0, raw.width, raw.height, matrix, true)
        if (rotated !== raw) raw.recycle()
        return rotated
    }
}

/**
 * Transparent native Android WebView PlatformView for Live Chat Widgets
 * (TikFinity TikTok Live chat overlay, StreamElements, Streamlabs, etc.).
 */
private class AndroidChatWebViewFactory : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = (args as? Map<*, *>) ?: emptyMap<String, Any>()
        val url = (params["url"] as? String) ?: ""
        return AndroidChatWebView(context, url)
    }
}

private class AndroidChatWebView(context: Context, url: String) : PlatformView {
    private val webView: WebView = WebView(context).apply {
        setBackgroundColor(Color.TRANSPARENT)
        setLayerType(View.LAYER_TYPE_HARDWARE, null)
        webViewClient = WebViewClient()
        settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            mediaPlaybackRequiresUserGesture = false
            cacheMode = WebSettings.LOAD_DEFAULT
        }
        if (url.startsWith("https://") || url.startsWith("http://")) {
            loadUrl(url)
        }
    }

    override fun getView(): View = webView

    override fun dispose() {
        webView.stopLoading()
        webView.destroy()
    }
}
