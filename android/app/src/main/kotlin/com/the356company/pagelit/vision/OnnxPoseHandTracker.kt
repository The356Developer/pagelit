package com.the356company.pagelit.vision

import ai.onnxruntime.OnnxJavaType
import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import ai.onnxruntime.TensorInfo
import android.content.Context
import io.flutter.FlutterInjector
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.nio.IntBuffer
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

data class Point2f(
    val x: Float = 0f,
    val y: Float = 0f,
    val valid: Boolean = false,
)

class VisionObservation {
    var timestampMs: Long = 0L
    var personDetected: Boolean = false
    var usingGpu: Boolean = false
    var fps: Double = 0.0
    var frameAspectRatio: Double = 16.0 / 9.0
    var torsoScale: Float = 0f
    var openPalmScore: Float = 0f
    var lShoulder: Point2f = Point2f()
    var rShoulder: Point2f = Point2f()
    var lElbow: Point2f = Point2f()
    var rElbow: Point2f = Point2f()
    var lWrist: Point2f = Point2f()
    var rWrist: Point2f = Point2f()
    var palm: Point2f = Point2f()
    var hasHandLandmarks: Boolean = false
    val handLandmarks: Array<Point2f> = Array(21) { Point2f() }
}

/**
 * Two-stage ONNX Runtime Pose + Hand-ROI Landmarker for Android, matching the
 * Windows C++ pipeline and feeding the shared Dart ClutchSwipeRecognizer.
 */
class OnnxPoseHandTracker {
    private var env: OrtEnvironment? = null
    private var poseSession: OrtSession? = null
    private var handSession: OrtSession? = null

    private var poseInputName: String = ""
    private var poseInputType: OnnxJavaType = OnnxJavaType.INT32
    private var poseNchw: Boolean = false
    private var poseW: Int = 192
    private var poseH: Int = 192
    private var poseOutputNames: List<String> = emptyList()

    private var handInputName: String = ""
    private var handNchw: Boolean = false
    private var handW: Int = 224
    private var handH: Int = 224
    private var handOutputNames: List<String> = emptyList()

    private var poseBufI32: IntBuffer? = null
    private var poseBufU8: ByteBuffer? = null
    private var poseBufF32: FloatBuffer? = null
    private var handBufF32: FloatBuffer? = null

    private var initialized = false
    var isUsingGpu: Boolean = false
        private set

    private var prevFrameTsMs: Long = 0L
    private var smoothedFps: Double = 0.0
    private var activeSide: Int = 0
    private var prevHandCenter: Point2f = Point2f()
    private var prevUpDir: Point2f = Point2f(0f, -1f, false)
    private var prevHandTsMs: Long = 0L
    private var lastHandStageTsMs: Long = 0L

    fun isInitialized(): Boolean = initialized

    @Synchronized
    fun initialize(context: Context): Boolean {
        if (initialized) return true
        shutdown()
        return try {
            val ortEnv = OrtEnvironment.getEnvironment()
            env = ortEnv

            val loader = FlutterInjector.instance().flutterLoader()
            val poseKey = loader.getLookupKeyForAsset("assets/models/movenet_lightning.onnx")
            val handKey = loader.getLookupKeyForAsset("assets/models/hand_landmark.onnx")
            val poseBytes = context.assets.open(poseKey).use { it.readBytes() }
            val handBytes = context.assets.open(handKey).use { it.readBytes() }

            val (pSess, pGpu) = createSessionWithNnapiFallback(ortEnv, poseBytes)
            val (hSess, hGpu) = createSessionWithNnapiFallback(ortEnv, handBytes)
            poseSession = pSess
            handSession = hSess
            isUsingGpu = pGpu || hGpu

            val pIn = pSess.inputInfo.entries.first()
            poseInputName = pIn.key
            val pTensorInfo = pIn.value.info as? TensorInfo
            if (pTensorInfo != null) {
                poseInputType = pTensorInfo.type
                val dims = pTensorInfo.shape
                if (dims.size == 4) {
                    if (dims[1] == 3L) {
                        poseNchw = true
                        if (dims[2] > 0) poseH = dims[2].toInt()
                        if (dims[3] > 0) poseW = dims[3].toInt()
                    } else {
                        poseNchw = false
                        if (dims[1] > 0) poseH = dims[1].toInt()
                        if (dims[2] > 0) poseW = dims[2].toInt()
                    }
                }
            }
            poseOutputNames = pSess.outputNames.toList()

            val hIn = hSess.inputInfo.entries.first()
            handInputName = hIn.key
            val hTensorInfo = hIn.value.info as? TensorInfo
            if (hTensorInfo != null) {
                val dims = hTensorInfo.shape
                if (dims.size == 4) {
                    if (dims[1] == 3L) {
                        handNchw = true
                        if (dims[2] > 0) handH = dims[2].toInt()
                        if (dims[3] > 0) handW = dims[3].toInt()
                    } else {
                        handNchw = false
                        if (dims[1] > 0) handH = dims[1].toInt()
                        if (dims[2] > 0) handW = dims[2].toInt()
                    }
                }
            }
            handOutputNames = hSess.outputNames.toList()

            initialized = true
            true
        } catch (_: Throwable) {
            shutdown()
            false
        }
    }

    private fun createSessionWithNnapiFallback(
        ortEnv: OrtEnvironment,
        modelBytes: ByteArray,
    ): Pair<OrtSession, Boolean> {
        // Use optimized multi-threaded CPU/XNNPACK directly rather than NNAPI,
        // because NNAPI partial-delegation on INT32/dynamic ops stalls mobile FPS (~5fps).
        OrtSession.SessionOptions().use { cpuOpts ->
            cpuOpts.setOptimizationLevel(OrtSession.SessionOptions.OptLevel.ALL_OPT)
            cpuOpts.setIntraOpNumThreads(4)
            runCatching { cpuOpts.addConfigEntry("session.intra_op.allow_spinning", "1") }
            return ortEnv.createSession(modelBytes, cpuOpts) to false
        }
    }

    @Synchronized
    fun shutdown() {
        runCatching { poseSession?.close() }
        runCatching { handSession?.close() }
        poseSession = null
        handSession = null
        initialized = false
        isUsingGpu = false
    }

    fun processFrame(
        rgb: ByteArray,
        width: Int,
        height: Int,
        timestampMs: Long,
    ): VisionObservation {
        val obs = VisionObservation()
        obs.timestampMs = timestampMs
        obs.usingGpu = isUsingGpu
        if (width > 0 && height > 0) {
            obs.frameAspectRatio = width.toDouble() / height.toDouble()
        }

        if (prevFrameTsMs > 0L && timestampMs > prevFrameTsMs) {
            val instFps = 1000.0 / (timestampMs - prevFrameTsMs).toDouble()
            smoothedFps = if (smoothedFps == 0.0) instFps else (smoothedFps * 0.85 + instFps * 0.15)
        }
        prevFrameTsMs = timestampMs
        obs.fps = smoothedFps

        if (!initialized || width <= 0 || height <= 0 || rgb.size < width * height * 3) {
            return obs
        }

        if (!runPoseStage(rgb, width, height, obs)) {
            activeSide = 0
            return obs
        }

        val shMidY = when {
            obs.lShoulder.valid && obs.rShoulder.valid -> 0.5f * (obs.lShoulder.y + obs.rShoulder.y)
            obs.lShoulder.valid -> obs.lShoulder.y
            obs.rShoulder.valid -> obs.rShoulder.y
            else -> 0.42f
        }

        val gateBottomY = if (obs.lShoulder.valid || obs.rShoulder.valid) {
            min(0.95f, shMidY + 0.96f * obs.torsoScale)
        } else {
            0.96f
        }
        val lRaised = obs.lWrist.valid && obs.lWrist.y <= gateBottomY
        val rRaised = obs.rWrist.valid && obs.rWrist.y <= gateBottomY

        val chosenSide = when {
            lRaised && rRaised -> when {
                activeSide == 1 && obs.lWrist.y <= obs.rWrist.y + 0.06f -> 1
                activeSide == 2 && obs.rWrist.y <= obs.lWrist.y + 0.06f -> 2
                obs.lWrist.y <= obs.rWrist.y -> 1
                else -> 2
            }
            lRaised -> 1
            rRaised -> 2
            else -> 0
        }
        activeSide = chosenSide

        if (chosenSide != 0) {
            val wrist = if (chosenSide == 1) obs.lWrist else obs.rWrist
            val elbow = if (chosenSide == 1) obs.lElbow else obs.rElbow
            val runHandStage = (timestampMs - lastHandStageTsMs) >= 65L || !prevHandCenter.valid
            if (runHandStage) {
                lastHandStageTsMs = timestampMs
                runHandRoiStage(rgb, width, height, timestampMs, wrist, elbow, obs)
            } else if (prevHandCenter.valid) {
                obs.palm = Point2f(
                    (wrist.x * 0.70f + (prevHandCenter.x / width.toFloat()) * 0.30f).coerceIn(0f, 1f),
                    (wrist.y * 0.70f + (prevHandCenter.y / height.toFloat()) * 0.30f).coerceIn(0f, 1f),
                    true,
                )
            }
        }

        return obs
    }

    private fun runPoseStage(
        rgb: ByteArray,
        frameW: Int,
        frameH: Int,
        obs: VisionObservation,
    ): Boolean {
        val ortEnv = env ?: return false
        val sess = poseSession ?: return false
        if (poseOutputNames.isEmpty()) return false

        val scale = min(poseW.toFloat() / frameW, poseH.toFloat() / frameH)
        val scaledW = max(1, (frameW * scale).roundToInt())
        val scaledH = max(1, (frameH * scale).roundToInt())
        val padX = (poseW - scaledW) / 2
        val padY = (poseH - scaledH) / 2

        val totalElems = poseW * poseH * 3
        val planeSize = poseW * poseH
        val shape = if (poseNchw) {
            longArrayOf(1L, 3L, poseH.toLong(), poseW.toLong())
        } else {
            longArrayOf(1L, poseH.toLong(), poseW.toLong(), 3L)
        }

        val inputTensor: OnnxTensor = when (poseInputType) {
            OnnxJavaType.INT32 -> {
                val buf = poseBufI32?.takeIf { it.capacity() == totalElems }
                    ?: ByteBuffer.allocateDirect(totalElems * 4)
                        .order(ByteOrder.nativeOrder())
                        .asIntBuffer()
                        .also { poseBufI32 = it }
                buf.clear()
                for (y in 0 until poseH) {
                    val inY = y in padY until (padY + scaledH)
                    val sy = if (inY) (((y - padY) / scale).toInt()).coerceIn(0, frameH - 1) else 0
                    for (x in 0 until poseW) {
                        val inX = inY && x in padX until (padX + scaledW)
                        var r = 0
                        var g = 0
                        var b = 0
                        if (inX) {
                            val sx = (((x - padX) / scale).toInt()).coerceIn(0, frameW - 1)
                            val si = (sy * frameW + sx) * 3
                            r = rgb[si].toInt() and 0xFF
                            g = rgb[si + 1].toInt() and 0xFF
                            b = rgb[si + 2].toInt() and 0xFF
                        }
                        val idx = y * poseW + x
                        if (poseNchw) {
                            buf.put(idx, r)
                            buf.put(planeSize + idx, g)
                            buf.put(planeSize * 2 + idx, b)
                        } else {
                            buf.put(idx * 3 + 0, r)
                            buf.put(idx * 3 + 1, g)
                            buf.put(idx * 3 + 2, b)
                        }
                    }
                }
                buf.position(0)
                buf.limit(totalElems)
                OnnxTensor.createTensor(ortEnv, buf, shape)
            }

            OnnxJavaType.UINT8 -> {
                val buf = poseBufU8?.takeIf { it.capacity() == totalElems }
                    ?: ByteBuffer.allocateDirect(totalElems)
                        .order(ByteOrder.nativeOrder())
                        .also { poseBufU8 = it }
                buf.clear()
                for (y in 0 until poseH) {
                    val inY = y in padY until (padY + scaledH)
                    val sy = if (inY) (((y - padY) / scale).toInt()).coerceIn(0, frameH - 1) else 0
                    for (x in 0 until poseW) {
                        val inX = inY && x in padX until (padX + scaledW)
                        var r = 0
                        var g = 0
                        var b = 0
                        if (inX) {
                            val sx = (((x - padX) / scale).toInt()).coerceIn(0, frameW - 1)
                            val si = (sy * frameW + sx) * 3
                            r = rgb[si].toInt() and 0xFF
                            g = rgb[si + 1].toInt() and 0xFF
                            b = rgb[si + 2].toInt() and 0xFF
                        }
                        val idx = y * poseW + x
                        if (poseNchw) {
                            buf.put(idx, r.toByte())
                            buf.put(planeSize + idx, g.toByte())
                            buf.put(planeSize * 2 + idx, b.toByte())
                        } else {
                            buf.put(idx * 3 + 0, r.toByte())
                            buf.put(idx * 3 + 1, g.toByte())
                            buf.put(idx * 3 + 2, b.toByte())
                        }
                    }
                }
                buf.position(0)
                buf.limit(totalElems)
                OnnxTensor.createTensor(ortEnv, buf, shape, OnnxJavaType.UINT8)
            }

            else -> {
                val buf = poseBufF32?.takeIf { it.capacity() == totalElems }
                    ?: ByteBuffer.allocateDirect(totalElems * 4)
                        .order(ByteOrder.nativeOrder())
                        .asFloatBuffer()
                        .also { poseBufF32 = it }
                buf.clear()
                for (y in 0 until poseH) {
                    val inY = y in padY until (padY + scaledH)
                    val sy = if (inY) (((y - padY) / scale).toInt()).coerceIn(0, frameH - 1) else 0
                    for (x in 0 until poseW) {
                        val inX = inY && x in padX until (padX + scaledW)
                        var r = 0f
                        var g = 0f
                        var b = 0f
                        if (inX) {
                            val sx = (((x - padX) / scale).toInt()).coerceIn(0, frameW - 1)
                            val si = (sy * frameW + sx) * 3
                            r = (rgb[si].toInt() and 0xFF).toFloat()
                            g = (rgb[si + 1].toInt() and 0xFF).toFloat()
                            b = (rgb[si + 2].toInt() and 0xFF).toFloat()
                        }
                        val idx = y * poseW + x
                        if (poseNchw) {
                            buf.put(idx, r)
                            buf.put(planeSize + idx, g)
                            buf.put(planeSize * 2 + idx, b)
                        } else {
                            buf.put(idx * 3 + 0, r)
                            buf.put(idx * 3 + 1, g)
                            buf.put(idx * 3 + 2, b)
                        }
                    }
                }
                buf.position(0)
                buf.limit(totalElems)
                OnnxTensor.createTensor(ortEnv, buf, shape)
            }
        }

        val kp = FloatArray(17 * 3)
        try {
            inputTensor.use { tensor ->
                sess.run(mapOf(poseInputName to tensor)).use { results ->
                    val outTensor = results[0] as? OnnxTensor ?: return false
                    val fb = outTensor.floatBuffer
                    if (fb.remaining() < kp.size) return false
                    fb.get(kp)
                }
            }
        } catch (_: Throwable) {
            return false
        }

        fun decodeKp(idx: Int, minConf: Float): Point2f {
            val yn = kp[idx * 3 + 0]
            val xn = kp[idx * 3 + 1]
            val sc = kp[idx * 3 + 2]
            if (sc < minConf) return Point2f()
            val px = (xn * poseW - padX) / scaledW
            val py = (yn * poseH - padY) / scaledH
            return Point2f(px.coerceIn(0f, 1f), py.coerceIn(0f, 1f), true)
        }

        val nose = decodeKp(0, 0.20f)
        obs.lShoulder = decodeKp(5, 0.16f)
        obs.rShoulder = decodeKp(6, 0.16f)
        obs.lElbow = decodeKp(7, 0.14f)
        obs.rElbow = decodeKp(8, 0.14f)
        obs.lWrist = decodeKp(9, 0.14f)
        obs.rWrist = decodeKp(10, 0.14f)
        val lHip = decodeKp(11, 0.18f)
        val rHip = decodeKp(12, 0.18f)

        obs.personDetected = obs.lShoulder.valid ||
            obs.rShoulder.valid ||
            nose.valid ||
            obs.lWrist.valid ||
            obs.rWrist.valid
        if (!obs.personDetected) return false

        var shSpan = 0.22f
        var shMidY = 0.42f
        if (obs.lShoulder.valid && obs.rShoulder.valid) {
            shSpan = hypot((obs.lShoulder.x - obs.rShoulder.x).toDouble(), (obs.lShoulder.y - obs.rShoulder.y).toDouble()).toFloat()
            shMidY = 0.5f * (obs.lShoulder.y + obs.rShoulder.y)
        } else if (obs.lShoulder.valid) {
            shMidY = obs.lShoulder.y
        } else if (obs.rShoulder.valid) {
            shMidY = obs.rShoulder.y
        }

        var torso = shSpan * 1.65f
        if (lHip.valid && rHip.valid) {
            val hipMidY = 0.5f * (lHip.y + rHip.y)
            torso = max(torso, hipMidY - shMidY)
        }
        obs.torsoScale = torso.coerceIn(0.10f, 0.65f)
        return true
    }

    private fun runHandRoiStage(
        rgb: ByteArray,
        frameW: Int,
        frameH: Int,
        timestampMs: Long,
        wrist: Point2f,
        elbow: Point2f,
        obs: VisionObservation,
    ) {
        val ortEnv = env ?: return
        val sess = handSession ?: return
        if (handOutputNames.isEmpty()) return

        val fw = frameW.toFloat()
        val fh = frameH.toFloat()
        val wx = wrist.x * fw
        val wy = wrist.y * fh

        var upX = 0f
        var upY = -1f
        if (elbow.valid) {
            val vx = wx - elbow.x * fw
            val vy = wy - elbow.y * fh
            val vlen = sqrt(vx * vx + vy * vy)
            if (vlen > 6f) {
                upX = vx / vlen
                upY = vy / vlen
            }
        }

        val recentLock = prevHandCenter.valid && (timestampMs - prevHandTsMs < 160L)
        if (recentLock && prevUpDir.valid) {
            val bx = upX * 0.65f + prevUpDir.x * 0.35f
            val by = upY * 0.65f + prevUpDir.y * 0.35f
            val blen = sqrt(bx * bx + by * by)
            if (blen > 1e-3f) {
                upX = bx / blen
                upY = by / blen
            }
        }

        val cropSide = (obs.torsoScale * fh * 1.12f).coerceIn(112f, fh * 0.85f)
        var cx = wx + upX * (cropSide * 0.24f)
        var cy = wy + upY * (cropSide * 0.24f)
        if (recentLock) {
            val dist = hypot((cx - prevHandCenter.x).toDouble(), (cy - prevHandCenter.y).toDouble()).toFloat()
            if (dist < cropSide * 0.45f) {
                cx = cx * 0.60f + prevHandCenter.x * 0.40f
                cy = cy * 0.60f + prevHandCenter.y * 0.40f
            }
        }

        val rightX = -upY
        val rightY = upX
        val totalElems = handW * handH * 3
        val planeSize = handW * handH
        val inv255 = 1f / 255f

        val buf = handBufF32?.takeIf { it.capacity() == totalElems }
            ?: ByteBuffer.allocateDirect(totalElems * 4)
                .order(ByteOrder.nativeOrder())
                .asFloatBuffer()
                .also { handBufF32 = it }
        buf.clear()

        for (v in 0 until handH) {
            val dy = (v.toFloat() - handH * 0.5f) / handH.toFloat()
            for (u in 0 until handW) {
                val dx = (u.toFloat() - handW * 0.5f) / handW.toFloat()
                val sx = cx + cropSide * (dx * rightX - dy * upX)
                val sy = cy + cropSide * (dx * rightY - dy * upY)

                var r = 0f
                var g = 0f
                var b = 0f
                if (sx >= 0f && sy >= 0f && sx <= (frameW - 1).toFloat() && sy <= (frameH - 1).toFloat()) {
                    val x0 = sx.toInt()
                    val y0 = sy.toInt()
                    val x1 = min(x0 + 1, frameW - 1)
                    val y1 = min(y0 + 1, frameH - 1)
                    val fx = sx - x0.toFloat()
                    val fy = sy - y0.toFloat()
                    val w00 = (1f - fx) * (1f - fy)
                    val w10 = fx * (1f - fy)
                    val w01 = (1f - fx) * fy
                    val w11 = fx * fy

                    val i00 = (y0 * frameW + x0) * 3
                    val i10 = (y0 * frameW + x1) * 3
                    val i01 = (y1 * frameW + x0) * 3
                    val i11 = (y1 * frameW + x1) * 3

                    r = (rgb[i00].toInt() and 0xFF) * w00 +
                        (rgb[i10].toInt() and 0xFF) * w10 +
                        (rgb[i01].toInt() and 0xFF) * w01 +
                        (rgb[i11].toInt() and 0xFF) * w11
                    g = (rgb[i00 + 1].toInt() and 0xFF) * w00 +
                        (rgb[i10 + 1].toInt() and 0xFF) * w10 +
                        (rgb[i01 + 1].toInt() and 0xFF) * w01 +
                        (rgb[i11 + 1].toInt() and 0xFF) * w11
                    b = (rgb[i00 + 2].toInt() and 0xFF) * w00 +
                        (rgb[i10 + 2].toInt() and 0xFF) * w10 +
                        (rgb[i01 + 2].toInt() and 0xFF) * w01 +
                        (rgb[i11 + 2].toInt() and 0xFF) * w11
                }

                val idx = v * handW + u
                if (handNchw) {
                    buf.put(idx, r * inv255)
                    buf.put(planeSize + idx, g * inv255)
                    buf.put(planeSize * 2 + idx, b * inv255)
                } else {
                    buf.put(idx * 3 + 0, r * inv255)
                    buf.put(idx * 3 + 1, g * inv255)
                    buf.put(idx * 3 + 2, b * inv255)
                }
            }
        }
        buf.position(0)
        buf.limit(totalElems)

        val shape = if (handNchw) {
            longArrayOf(1L, 3L, handH.toLong(), handW.toLong())
        } else {
            longArrayOf(1L, handH.toLong(), handW.toLong(), 3L)
        }

        var screenLm: FloatArray? = null
        var handConf = 0f

        try {
            OnnxTensor.createTensor(ortEnv, buf, shape).use { inputTensor ->
                sess.run(mapOf(handInputName to inputTensor)).use { results ->
                    for (entry in results) {
                        val tensor = entry.value as? OnnxTensor ?: continue
                        val fb = tensor.floatBuffer
                        val count = fb.remaining()
                        if (count == 63 && screenLm == null) {
                            val arr = FloatArray(63)
                            fb.get(arr)
                            var maxAbs = 0f
                            for (k in 0 until 21) {
                                maxAbs = max(maxAbs, abs(arr[k * 3]))
                            }
                            if (maxAbs > 4f) {
                                screenLm = arr
                            }
                        } else if (count == 1 && handConf == 0f) {
                            handConf = fb.get(0)
                        }
                    }
                }
            }
        } catch (_: Throwable) {
            return
        }

        val lmArr = screenLm
        if (lmArr != null && handConf >= 0.22f) {
            obs.hasHandLandmarks = true
            for (k in 0 until 21) {
                val lx = lmArr[k * 3 + 0]
                val ly = lmArr[k * 3 + 1]
                val dx = (lx - handW * 0.5f) / handW.toFloat()
                val dy = (ly - handH * 0.5f) / handH.toFloat()
                val imgX = (cx + cropSide * (dx * rightX - dy * upX)) / fw
                val imgY = (cy + cropSide * (dx * rightY - dy * upY)) / fh
                obs.handLandmarks[k] = Point2f(imgX.coerceIn(0f, 1f), imgY.coerceIn(0f, 1f), true)
            }

            val lm0 = obs.handLandmarks[0]
            val lm9 = obs.handLandmarks[9]
            obs.palm = Point2f(0.5f * (lm0.x + lm9.x), 0.5f * (lm0.y + lm9.y), true)

            prevHandCenter = Point2f(obs.palm.x * fw, obs.palm.y * fh, true)
            val ux = (lm9.x - lm0.x) * fw
            val uy = (lm9.y - lm0.y) * fh
            val ulen = hypot(ux.toDouble(), uy.toDouble()).toFloat()
            if (ulen > 4f) {
                prevUpDir = Point2f(ux / ulen, uy / ulen, true)
            }
            prevHandTsMs = timestampMs
        } else {
            obs.palm = Point2f((cx / fw).coerceIn(0f, 1f), (cy / fh).coerceIn(0f, 1f), true)
        }
    }
}
