package id.jamcoder.face_check

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.util.Size
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.face.Face
import com.google.mlkit.vision.face.FaceDetection
import com.google.mlkit.vision.face.FaceDetector
import com.google.mlkit.vision.face.FaceDetectorOptions
import com.google.mlkit.vision.face.FaceLandmark
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import io.flutter.view.TextureRegistry
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Native camera + face pipeline.
 *
 * CameraX ImageAnalysis hands the camera's own YUV buffer to ML Kit
 * (InputImage.fromMediaImage: zero copies, no Dart round trip). Only a compact
 * DoubleArray per face crosses to Flutter. KEEP_ONLY_LATEST drops frames while
 * ML Kit is busy, so latency never builds up. Preview goes straight to a
 * Flutter texture.
 */
class FaceCameraPlugin :
    FlutterPlugin,
    ActivityAware,
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler,
    PluginRegistry.RequestPermissionsResultListener {

    private lateinit var methods: MethodChannel
    private lateinit var events: EventChannel
    private lateinit var textures: TextureRegistry
    private var sink: EventChannel.EventSink? = null
    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null

    private var provider: ProcessCameraProvider? = null
    private var producer: TextureRegistry.SurfaceProducer? = null
    private var preview: Preview? = null
    private var analysis: ImageAnalysis? = null
    private var detector: FaceDetector? = null
    private var pendingStart: MethodChannel.Result? = null
    private var exec: ExecutorService? = null
    private val main = Handler(Looper.getMainLooper())

    @Volatile private var analyzing = false

    // ---------------------------------------------------------------- wiring

    override fun onAttachedToEngine(b: FlutterPlugin.FlutterPluginBinding) {
        methods = MethodChannel(b.binaryMessenger, "face_check/camera")
        events = EventChannel(b.binaryMessenger, "face_check/faces")
        methods.setMethodCallHandler(this)
        events.setStreamHandler(this)
        textures = b.textureRegistry
    }

    override fun onDetachedFromEngine(b: FlutterPlugin.FlutterPluginBinding) {
        methods.setMethodCallHandler(null)
        events.setStreamHandler(null)
        stopCamera()
    }

    override fun onAttachedToActivity(b: ActivityPluginBinding) {
        activity = b.activity
        activityBinding = b
        b.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivity() {
        stopCamera()
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(b: ActivityPluginBinding) = onAttachedToActivity(b)
    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    // --------------------------------------------------------------- methods

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> {
                val act = activity ?: return result.error("no_activity", null, null)
                if (ContextCompat.checkSelfPermission(act, Manifest.permission.CAMERA) ==
                    PackageManager.PERMISSION_GRANTED
                ) {
                    startCamera(result)
                } else {
                    pendingStart = result
                    ActivityCompat.requestPermissions(act, arrayOf(Manifest.permission.CAMERA), REQ)
                }
            }
            "stop" -> {
                stopCamera()
                result.success(null)
            }
            "pause" -> { // freeze: last preview frame stays on the texture
                analyzing = false
                preview?.let { provider?.unbind(it) }
                result.success(null)
            }
            "resume" -> {
                rebindPreview()
                analyzing = true
                result.success(null)
            }
            "analyze" -> {
                analyzing = call.arguments as? Boolean ?: true
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQ) return false
        val r = pendingStart ?: return true
        pendingStart = null
        if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            startCamera(r)
        } else {
            r.error("denied", "Camera permission denied", null)
        }
        return true
    }

    // ---------------------------------------------------------------- camera

    private val selector by lazy {
        ResolutionSelector.Builder()
            .setAspectRatioStrategy(AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY)
            .setResolutionStrategy(
                ResolutionStrategy(
                    Size(640, 480),
                    ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER,
                ),
            )
            .build()
    }

    private fun startCamera(result: MethodChannel.Result) {
        val act = activity ?: return result.error("no_activity", null, null)
        val future = ProcessCameraProvider.getInstance(act)
        future.addListener({
            try {
                val prov = future.get()
                provider = prov
                prov.unbindAll()
                if (exec == null) exec = Executors.newSingleThreadExecutor()
                if (detector == null) {
                    detector = FaceDetection.getClient(
                        FaceDetectorOptions.Builder()
                            .setPerformanceMode(FaceDetectorOptions.PERFORMANCE_MODE_FAST)
                            .setLandmarkMode(FaceDetectorOptions.LANDMARK_MODE_ALL)
                            .setClassificationMode(FaceDetectorOptions.CLASSIFICATION_MODE_ALL)
                            .setMinFaceSize(0.2f)
                            .build(),
                    )
                }
                val prod = producer ?: textures.createSurfaceProducer().also { producer = it }
                prod.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
                    override fun onSurfaceAvailable() = rebindPreview()
                    override fun onSurfaceCleanup() {}
                })

                val pv = buildPreview(prod)
                val an = ImageAnalysis.Builder()
                    .setResolutionSelector(selector)
                    .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                    .setOutputImageFormat(ImageAnalysis.OUTPUT_IMAGE_FORMAT_YUV_420_888)
                    .build()
                an.setAnalyzer(exec!!) { analyze(it) }
                preview = pv
                analysis = an
                val cam = prov.bindToLifecycle(
                    act as LifecycleOwner,
                    CameraSelector.DEFAULT_FRONT_CAMERA,
                    pv,
                    an,
                )
                analyzing = true
                result.success(
                    mapOf(
                        "textureId" to prod.id(),
                        "handlesCropAndRotation" to prod.handlesCropAndRotation(),
                        "sensor" to cam.cameraInfo.sensorRotationDegrees,
                    ),
                )
            } catch (e: Exception) {
                Log.e(TAG, "start failed", e)
                result.error("camera", e.toString(), null)
            }
        }, ContextCompat.getMainExecutor(act))
    }

    private fun buildPreview(prod: TextureRegistry.SurfaceProducer): Preview {
        val act = activity!!
        val mainExec = ContextCompat.getMainExecutor(act)
        val pv = Preview.Builder().setResolutionSelector(selector).build()
        pv.setSurfaceProvider(mainExec) { req ->
            val res = req.resolution
            prod.setSize(res.width, res.height)
            req.setTransformationInfoListener(mainExec) { info ->
                send(
                    mapOf(
                        "type" to "transform",
                        "rotation" to info.rotationDegrees,
                        "hasCameraTransform" to info.hasCameraTransform(),
                        "mirroring" to info.isMirroring,
                    ),
                )
            }
            send(mapOf("type" to "preview", "width" to res.width, "height" to res.height))
            req.provideSurface(prod.surface, mainExec) { }
        }
        return pv
    }

    private fun rebindPreview() {
        val act = activity ?: return
        val prov = provider ?: return
        val prod = producer ?: return
        val an = analysis ?: return
        try {
            preview?.let { prov.unbind(it) }
            val pv = buildPreview(prod)
            preview = pv
            prov.bindToLifecycle(act as LifecycleOwner, CameraSelector.DEFAULT_FRONT_CAMERA, pv, an)
        } catch (e: Exception) {
            Log.e(TAG, "rebind failed", e)
        }
    }

    private fun stopCamera() {
        analyzing = false
        try {
            provider?.unbindAll()
        } catch (_: Exception) {}
        preview = null
        analysis?.clearAnalyzer()
        analysis = null
        producer?.release()
        producer = null
    }

    // -------------------------------------------------------------- analysis

    @androidx.annotation.OptIn(androidx.camera.core.ExperimentalGetImage::class)
    private fun analyze(proxy: ImageProxy) {
        val det = detector
        val media = proxy.image
        if (!analyzing || det == null || media == null) {
            proxy.close()
            return
        }
        // True capture time: sensor timestamp (elapsedRealtime base) mapped to
        // epoch µs, so Flutter's motion prediction covers the whole pipeline
        // (exposure + ISP + detection), not just detection.
        val nowEpochUs = System.currentTimeMillis() * 1000L
        val sensorNs = proxy.imageInfo.timestamp
        val ageUs = (android.os.SystemClock.elapsedRealtimeNanos() - sensorNs) / 1000L
        val t = if (ageUs in 0..500_000) nowEpochUs - ageUs else nowEpochUs
        val rot = proxy.imageInfo.rotationDegrees
        val upright = rot % 180 != 0
        val w = if (upright) proxy.height else proxy.width
        val h = if (upright) proxy.width else proxy.height
        val luma = centerLuma(proxy)
        val ex = exec!!
        det.process(InputImage.fromMediaImage(media, rot))
            .addOnSuccessListener(ex) { faces ->
                val list = ArrayList<DoubleArray>(faces.size)
                for (f in faces) list.add(encode(f))
                send(
                    mapOf(
                        "type" to "frame",
                        "t" to t,
                        "w" to w,
                        "h" to h,
                        "luma" to luma,
                        "faces" to list,
                    ),
                )
            }
            .addOnFailureListener(ex) { e -> Log.w(TAG, "detect: $e") }
            .addOnCompleteListener(ex) { proxy.close() }
    }

    /** [l,t,r,b, yaw,pitch,roll, leftEyeOpen,rightEyeOpen,smile, ptsValid, 10 pts] */
    private fun encode(f: Face): DoubleArray {
        val a = DoubleArray(21) { Double.NaN }
        val b = f.boundingBox
        a[0] = b.left.toDouble(); a[1] = b.top.toDouble()
        a[2] = b.right.toDouble(); a[3] = b.bottom.toDouble()
        a[4] = f.headEulerAngleY.toDouble()
        a[5] = f.headEulerAngleX.toDouble()
        a[6] = f.headEulerAngleZ.toDouble()
        f.leftEyeOpenProbability?.let { a[7] = it.toDouble() }
        f.rightEyeOpenProbability?.let { a[8] = it.toDouble() }
        f.smilingProbability?.let { a[9] = it.toDouble() }
        val types = intArrayOf(
            FaceLandmark.LEFT_EYE, FaceLandmark.RIGHT_EYE,
            FaceLandmark.MOUTH_LEFT, FaceLandmark.MOUTH_RIGHT, FaceLandmark.NOSE_BASE,
        )
        var ok = true
        for ((i, ty) in types.withIndex()) {
            val p = f.getLandmark(ty)?.position
            if (p == null) {
                ok = false
            } else {
                a[11 + i * 2] = p.x.toDouble()
                a[12 + i * 2] = p.y.toDouble()
            }
        }
        a[10] = if (ok) 1.0 else 0.0
        return a
    }

    /** Mean of the central 50 % of the Y plane, 16×16 samples. */
    private fun centerLuma(p: ImageProxy): Double {
        val y = p.planes[0]
        val buf = y.buffer
        val rs = y.rowStride
        val ps = y.pixelStride
        val w = p.width
        val h = p.height
        var sum = 0L
        var n = 0
        for (j in 0 until 16) {
            val yy = h / 4 + (h / 2) * j / 16
            for (i in 0 until 16) {
                val xx = w / 4 + (w / 2) * i / 16
                val o = yy * rs + xx * ps
                if (o < buf.limit()) {
                    sum += (buf.get(o).toInt() and 0xff)
                    n++
                }
            }
        }
        return if (n == 0) 255.0 else sum.toDouble() / n
    }

    private fun send(m: Map<String, Any?>) {
        main.post { sink?.success(m) }
    }

    companion object {
        private const val TAG = "FaceCamera"
        private const val REQ = 4711
    }
}
