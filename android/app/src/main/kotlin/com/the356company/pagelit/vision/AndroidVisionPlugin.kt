package com.the356company.pagelit.vision

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Size
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.min

data class AndroidCameraDescriptor(
    val index: Int,
    val id: String,
    val name: String,
    val lensFacing: Int,
)

/**
 * High-FPS Android CameraX + ONNX Runtime vision backend implementing the
 * shared `pagelit/vision` MethodChannel and `pagelit/vision_events` EventChannel.
 * Runs headless without rendering a camera feed preview for maximum mobile FPS.
 */
class AndroidVisionPlugin(
    private val activity: Activity,
    private val flutterEngine: FlutterEngine,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CAMERA_PERMISSION_REQUEST_CODE = 4209
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val visionExecutor = Executors.newSingleThreadExecutor()
    private val tracker = OnnxPoseHandTracker()

    private val methodChannel = MethodChannel(
        flutterEngine.dartExecutor.binaryMessenger,
        "pagelit/vision",
    )
    private val eventChannel = EventChannel(
        flutterEngine.dartExecutor.binaryMessenger,
        "pagelit/vision_events",
    )

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    private var srcScratch: ByteArray = ByteArray(0)
    private var rgbScratch: ByteArray = ByteArray(0)

    private var cameraProvider: androidx.camera.lifecycle.ProcessCameraProvider? = null
    private var activeAnalysis: ImageAnalysis? = null

    private val startEpoch = AtomicInteger(0)
    private val isActive = AtomicBoolean(false)

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingCameraIndex: Int = 0

    init {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                eventSink = events
            }

            override fun onCancel(arguments: Any?) {
                eventSink = null
            }
        })
    }

    fun dispose() {
        stopInternal()
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        visionExecutor.execute { tracker.shutdown() }
        visionExecutor.shutdown()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "listCameras" -> {
                val list = enumerateCameras().map { cam ->
                    mapOf(
                        "index" to cam.index,
                        "id" to cam.id,
                        "name" to cam.name,
                    )
                }
                result.success(list)
            }

            "start" -> {
                val camIndex = (call.argument<Number>("cameraIndex"))?.toInt() ?: 0
                handleStart(camIndex, result)
            }

            "stop" -> {
                stopInternal()
                result.success(null)
            }

            else -> result.notImplemented()
        }
    }

    fun onRequestPermissionsResult(
        requestCode: Int,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != CAMERA_PERMISSION_REQUEST_CODE) return false
        val result = pendingPermissionResult ?: return true
        val camIdx = pendingCameraIndex
        pendingPermissionResult = null

        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        if (!granted) {
            result.success(
                mapOf(
                    "ok" to false,
                    "error" to "Camera permission is required for hand gestures.",
                ),
            )
            return true
        }
        startWithPermission(camIdx, result)
        return true
    }

    private fun enumerateCameras(): List<AndroidCameraDescriptor> {
        val manager = activity.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
            ?: return emptyList()

        val front = mutableListOf<Pair<String, String>>()
        val back = mutableListOf<Pair<String, String>>()

        runCatching {
            for (id in manager.cameraIdList) {
                val chars = manager.getCameraCharacteristics(id)
                when (chars.get(CameraCharacteristics.LENS_FACING)) {
                    CameraCharacteristics.LENS_FACING_FRONT -> {
                        val label = if (front.isEmpty()) "Front Camera" else "Front Camera (${front.size + 1})"
                        front.add(id to label)
                    }
                    CameraCharacteristics.LENS_FACING_BACK -> {
                        val label = if (back.isEmpty()) "Back Camera" else "Back Camera (${back.size + 1})"
                        back.add(id to label)
                    }
                }
            }
        }

        val out = mutableListOf<AndroidCameraDescriptor>()
        front.firstOrNull()?.let { (id, name) ->
            out.add(AndroidCameraDescriptor(out.size, "front_$id", name, CameraSelector.LENS_FACING_FRONT))
        }
        back.firstOrNull()?.let { (id, name) ->
            out.add(AndroidCameraDescriptor(out.size, "back_$id", name, CameraSelector.LENS_FACING_BACK))
        }
        return out
    }

    private fun handleStart(cameraIndex: Int, result: MethodChannel.Result) {
        val perm = ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA)
        if (perm != PackageManager.PERMISSION_GRANTED) {
            if (pendingPermissionResult != null) {
                result.success(
                    mapOf("ok" to false, "error" to "Camera permission prompt is already open."),
                )
                return
            }
            pendingPermissionResult = result
            pendingCameraIndex = cameraIndex
            ActivityCompat.requestPermissions(
                activity,
                arrayOf(Manifest.permission.CAMERA),
                CAMERA_PERMISSION_REQUEST_CODE,
            )
            return
        }
        startWithPermission(cameraIndex, result)
    }

    private fun startWithPermission(cameraIndex: Int, result: MethodChannel.Result) {
        stopInternal()
        val epoch = startEpoch.incrementAndGet()

        val cameras = enumerateCameras()
        if (cameras.isEmpty()) {
            result.success(mapOf("ok" to false, "error" to "No camera detected on this device."))
            return
        }
        val chosen = cameras.getOrElse(cameraIndex.coerceIn(0, cameras.lastIndex)) { cameras.first() }
        val isFrontCamera = chosen.lensFacing == CameraSelector.LENS_FACING_FRONT

        visionExecutor.execute {
            val onnxOk = tracker.initialize(activity.applicationContext)
            if (epoch != startEpoch.get()) return@execute

            if (!onnxOk) {
                mainHandler.post {
                    if (epoch == startEpoch.get()) {
                        stopInternal()
                        result.success(
                            mapOf("ok" to false, "error" to "Failed to load ONNX hand-tracking models."),
                        )
                    }
                }
                return@execute
            }

            mainHandler.post {
                if (epoch != startEpoch.get()) return@post
                val providerFuture = androidx.camera.lifecycle.ProcessCameraProvider.getInstance(activity)
                providerFuture.addListener(
                    {
                        if (epoch != startEpoch.get()) return@addListener
                        try {
                            val provider = providerFuture.get()
                            cameraProvider = provider
                            val lifecycleOwner = activity as? LifecycleOwner
                            if (lifecycleOwner == null) {
                                stopInternal()
                                result.success(
                                    mapOf("ok" to false, "error" to "Android LifecycleOwner unavailable."),
                                )
                                return@addListener
                            }

                            val selector = CameraSelector.Builder()
                                .requireLensFacing(chosen.lensFacing)
                                .build()

                            // 320x240 is 4x fewer pixels than 640x480 while still exceeding
                            // MoveNet's 192x192 input, dramatically improving mobile FPS.
                            @Suppress("DEPRECATION")
                            val analysis = ImageAnalysis.Builder()
                                .setTargetResolution(Size(320, 240))
                                .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_RGBA_8888)
                                .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                                .build()

                            analysis.setAnalyzer(visionExecutor) { imageProxy ->
                                processImageProxy(imageProxy, isFrontCamera, epoch)
                            }
                            activeAnalysis = analysis

                            provider.unbindAll()
                            provider.bindToLifecycle(lifecycleOwner, selector, analysis)
                            isActive.set(true)

                            result.success(
                                mapOf(
                                    "ok" to true,
                                    "usingGpu" to tracker.isUsingGpu,
                                ),
                            )
                        } catch (t: Throwable) {
                            stopInternal()
                            result.success(
                                mapOf(
                                    "ok" to false,
                                    "error" to (t.message ?: "Could not start Android camera."),
                                ),
                            )
                        }
                    },
                    ContextCompat.getMainExecutor(activity),
                )
            }
        }
    }

    private fun stopInternal() {
        startEpoch.incrementAndGet()
        isActive.set(false)
        runCatching { activeAnalysis?.clearAnalyzer() }
        activeAnalysis = null
        runCatching { cameraProvider?.unbindAll() }
    }

    private fun processImageProxy(
        imageProxy: ImageProxy,
        mirrorHorizontal: Boolean,
        epoch: Int,
    ) {
        try {
            if (!isActive.get() || epoch != startEpoch.get()) return
            val planes = imageProxy.planes
            if (planes.isEmpty()) return

            val plane = planes[0]
            val buffer = plane.buffer
            val rowStride = plane.rowStride
            val pixelStride = plane.pixelStride
            val srcW = imageProxy.width
            val srcH = imageProxy.height
            val rot = imageProxy.imageInfo.rotationDegrees
            if (srcW <= 0 || srcH <= 0) return

            // Single bulk native->JVM copy instead of hundreds of thousands of JNI .get(idx) calls
            buffer.rewind()
            val byteCount = buffer.remaining()
            if (srcScratch.size < byteCount) {
                srcScratch = ByteArray(byteCount)
            }
            buffer.get(srcScratch, 0, byteCount)
            val src = srcScratch

            val outW = if (rot == 90 || rot == 270) srcH else srcW
            val outH = if (rot == 90 || rot == 270) srcW else srcH
            val neededRgb = outW * outH * 3
            if (rgbScratch.size < neededRgb) {
                rgbScratch = ByteArray(neededRgb)
            }
            val rgb = rgbScratch

            var lumaSum = 0L
            var sampleCount = 0L

            for (y in 0 until outH) {
                val rowBase = y * outW * 3
                for (x in 0 until outW) {
                    val mx = if (mirrorHorizontal) (outW - 1 - x) else x
                    val sx: Int
                    val sy: Int
                    when (rot) {
                        90 -> {
                            sx = y
                            sy = srcH - 1 - mx
                        }
                        180 -> {
                            sx = srcW - 1 - mx
                            sy = srcH - 1 - y
                        }
                        270 -> {
                            sx = srcW - 1 - y
                            sy = mx
                        }
                        else -> {
                            sx = mx
                            sy = y
                        }
                    }

                    val srcIdx = sy * rowStride + sx * pixelStride
                    val r = src[srcIdx].toInt() and 0xFF
                    val g = src[srcIdx + 1].toInt() and 0xFF
                    val b = src[srcIdx + 2].toInt() and 0xFF

                    val di = rowBase + x * 3
                    rgb[di] = r.toByte()
                    rgb[di + 1] = g.toByte()
                    rgb[di + 2] = b.toByte()

                    if ((x and 7) == 0 && (y and 7) == 0) {
                        lumaSum += (r + (g shl 1) + b) shr 2
                        sampleCount++
                    }
                }
            }

            if (sampleCount > 0L) {
                val meanLuma = lumaSum.toDouble() / sampleCount.toDouble()
                if (meanLuma > 4.0 && meanLuma < 72.0) {
                    val gainQ8 = min(512, ((90.0 / meanLuma) * 256.0).toInt())
                    val lut = ByteArray(256)
                    for (i in 0 until 256) {
                        lut[i] = ((i * gainQ8) shr 8).coerceIn(0, 255).toByte()
                    }
                    for (i in 0 until neededRgb) {
                        rgb[i] = lut[rgb[i].toInt() and 0xFF]
                    }
                }
            }

            if (!isActive.get() || epoch != startEpoch.get()) return
            val obs = tracker.processFrame(rgb, outW, outH, SystemClock.elapsedRealtime())
            if (!isActive.get() || epoch != startEpoch.get()) return

            val payload = observationToMap(obs)
            mainHandler.post {
                if (isActive.get() && epoch == startEpoch.get()) {
                    eventSink?.success(payload)
                }
            }
        } finally {
            imageProxy.close()
        }
    }

    private fun pointToList(pt: Point2f): List<Double>? {
        if (!pt.valid) return null
        return listOf(pt.x.toDouble(), pt.y.toDouble())
    }

    private fun observationToMap(obs: VisionObservation): Map<String, Any> {
        val map = HashMap<String, Any>(16)
        map["timestampMs"] = obs.timestampMs
        map["personDetected"] = obs.personDetected
        map["usingGpu"] = obs.usingGpu
        map["fps"] = obs.fps
        map["frameAspectRatio"] = obs.frameAspectRatio
        map["torsoScale"] = obs.torsoScale.toDouble()
        map["openPalmScore"] = obs.openPalmScore.toDouble()

        pointToList(obs.lShoulder)?.let { map["lShoulder"] = it }
        pointToList(obs.rShoulder)?.let { map["rShoulder"] = it }
        pointToList(obs.lElbow)?.let { map["lElbow"] = it }
        pointToList(obs.rElbow)?.let { map["rElbow"] = it }
        pointToList(obs.lWrist)?.let { map["lWrist"] = it }
        pointToList(obs.rWrist)?.let { map["rWrist"] = it }
        pointToList(obs.palm)?.let { map["palm"] = it }

        if (obs.hasHandLandmarks) {
            val lmFlat = ArrayList<Double>(42)
            for (lm in obs.handLandmarks) {
                lmFlat.add(lm.x.toDouble())
                lmFlat.add(lm.y.toDouble())
            }
            map["handLandmarks"] = lmFlat
        }
        return map
    }
}
