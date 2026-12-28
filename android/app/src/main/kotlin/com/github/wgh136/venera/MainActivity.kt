package com.github.wgh136.venera

import android.Manifest
import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Color
import android.net.Uri
import android.graphics.Rect
import android.view.View
import android.view.ViewGroup
import io.flutter.embedding.android.FlutterView
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.Settings
import android.util.Log
import android.view.KeyEvent
import androidx.activity.result.ActivityResultCallback
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContract
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.documentfile.provider.DocumentFile
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.LifecycleOwner
import dev.flutter.packages.file_selector_android.FileUtils
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

class MainActivity : FlutterFragmentActivity() {
    companion object {
        private const val MAX_NATIVE_ENCODE_PIXELS = 8_000_000L
    }
    var volumeListen = VolumeListen()
    var listening = false

    private val storageRequestCode = 0x10
    private var storagePermissionRequest: ((Boolean) -> Unit)? = null

    private val nextLocalRequestCode = AtomicInteger()

    private val sharedTexts = ArrayList<String>()

    private var textShareHandler: ((String) -> Unit)? = null

    private val imageEncodeExecutor = Executors.newSingleThreadExecutor()
    private val isActivityDestroyed = AtomicBoolean(false)

    override fun onDestroy() {
        isActivityDestroyed.set(true)
        imageEncodeExecutor.shutdown()
        super.onDestroy()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        if (intent?.action == Intent.ACTION_SEND) {
            if (intent.type == "text/plain") {
                val text = intent.getStringExtra(Intent.EXTRA_TEXT)
                if (text != null)
                    handleSharedText(text)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action == Intent.ACTION_SEND) {
            if (intent.type == "text/plain") {
                val text = intent.getStringExtra(Intent.EXTRA_TEXT)
                if (text != null)
                    handleSharedText(text)
            }
        }
    }

    private fun handleSharedText(text: String) {
        if (textShareHandler != null) {
            textShareHandler?.invoke(text)
        } else {
            sharedTexts.add(text)
        }
    }

    private fun <I, O> startContractForResult(
        contract: ActivityResultContract<I, O>,
        input: I,
        callback: ActivityResultCallback<O>
    ) {
        val key = "activity_rq_for_result#${nextLocalRequestCode.getAndIncrement()}"
        val registry = activityResultRegistry
        var launcher: ActivityResultLauncher<I>? = null
        val observer = object : LifecycleEventObserver {
            override fun onStateChanged(source: LifecycleOwner, event: Lifecycle.Event) {
                if (Lifecycle.Event.ON_DESTROY == event) {
                    launcher?.unregister()
                    lifecycle.removeObserver(this)
                }
            }
        }
        lifecycle.addObserver(observer)
        val newCallback = ActivityResultCallback<O> {
            launcher?.unregister()
            lifecycle.removeObserver(observer)
            callback.onActivityResult(it)
        }
        launcher = registry.register(key, contract, newCallback)
        launcher.launch(input)
    }

    private fun findFlutterView(view: View): FlutterView? {
        if (view is FlutterView) return view
        if (view is ViewGroup) {
            for (index in 0 until view.childCount) {
                findFlutterView(view.getChildAt(index))?.let { return it }
            }
        }
        return null
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        GeneratedPluginRegistrant.registerWith(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "venera/method_channel"
        ).setMethodCallHandler { call, res ->
            when (call.method) {
                "getProxy" -> res.success(getProxy())
                "setTaskButtonGestureExclusion" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                        val view = findFlutterView(window.decorView)
                        val bounds = call.argument<List<Int>>("rect")
                        val rect = if (bounds?.size == 4) {
                            Rect(bounds[0], bounds[1], bounds[2], bounds[3])
                        } else null
                        // Only this small floating control owns the edge gesture;
                        // the rest of the screen keeps the system Back gesture.
                        if (view != null) {
                            view.systemGestureExclusionRects =
                                if (rect != null && rect.intersect(0, 0, view.width, view.height)) {
                                    listOf(rect)
                                } else emptyList()
                        }
                    }
                    res.success(null)
                }
                "getSupportedAbis" -> res.success(Build.SUPPORTED_ABIS.toList())
                "validateUpdate" -> Thread {
                    try {
                        validateUpdate(call.argument<String>("path"))
                        runOnUiThread { res.success(null) }
                    } catch (e: Exception) {
                        runOnUiThread { res.error("invalid_update", e.message, null) }
                    }
                }.start()
                "installUpdate" -> installUpdate(call.argument<String>("path"), res)
                "setScreenOn" -> {
                    val set = call.argument<Boolean>("set") ?: false
                    if (set) {
                        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    } else {
                        window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                    res.success(null)
                }

                "getDirectoryPath" -> {
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                    intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    startContractForResult(ActivityResultContracts.StartActivityForResult(), intent) { activityResult ->
                        if (activityResult.resultCode != Activity.RESULT_OK) {
                            res.success(null)
                            return@startContractForResult
                        }
                        val pickedDirectoryUri = activityResult.data?.data
                        if (pickedDirectoryUri == null) {
                            res.success(null)
                            return@startContractForResult
                        }
                        onPickedDirectory(pickedDirectoryUri, res)
                    }
                }

                else -> res.notImplemented()
            }
        }

        val channel = EventChannel(flutterEngine.dartExecutor.binaryMessenger, "venera/volume")
        channel.setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    listening = true
                    volumeListen.onUp = {
                        events.success(1)
                    }
                    volumeListen.onDown = {
                        events.success(2)
                    }
                }

                override fun onCancel(arguments: Any?) {
                    listening = false
                }
            })

        val storageChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "venera/storage")
        storageChannel.setMethodCallHandler { _, res ->
            requestStoragePermission { result ->
                res.success(result)
            }
        }

        val selectFileChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "venera/select_file")
        selectFileChannel.setMethodCallHandler { req, res ->
            val mimeType = req.arguments<String>()
            openFile(res, mimeType!!)
        }

        val imageEncodeChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "venera/image_encode")
        imageEncodeChannel.setMethodCallHandler { req, res ->
            val pixels = req.argument<ByteArray>("pixels")
            val width = req.argument<Int>("width")
            val height = req.argument<Int>("height")
            val format = req.argument<String>("format")
            val quality = (req.argument<Int>("quality") ?: 92).coerceIn(1, 100)
            if (pixels == null || width == null || height == null || format == null || width <= 0 || height <= 0) {
                res.error("invalid_args", "Invalid image encode arguments", null)
                return@setMethodCallHandler
            }
            val pixelCount = width.toLong() * height.toLong()
            if (pixelCount > MAX_NATIVE_ENCODE_PIXELS) {
                res.error("too_large", "Image too large for native encode buffer", null)
                return@setMethodCallHandler
            }
            if (isActivityDestroyed.get()) {
                res.error("destroyed", "Activity is destroyed", null)
                return@setMethodCallHandler
            }
            try {
                imageEncodeExecutor.execute {
                    try {
                        val jpeg = encodePixelsToJpeg(pixels, width, height, format, quality)
                        runOnUiThread {
                            try {
                                if (!isActivityDestroyed.get() && !isDestroyed && !isFinishing) {
                                    res.success(jpeg)
                                } else {
                                    res.error("destroyed", "Activity is destroyed", null)
                                }
                            } catch (_: Throwable) {
                            }
                        }
                    } catch (e: Throwable) {
                        runOnUiThread {
                            try {
                                res.error("encode_error", e.message, null)
                            } catch (_: Throwable) {
                            }
                        }
                    }
                }
            } catch (_: RejectedExecutionException) {
                try {
                    res.error("destroyed", "Image encoder is shutting down", null)
                } catch (_: Throwable) {
                }
            }
        }

        val shareTextChannel = EventChannel(flutterEngine.dartExecutor.binaryMessenger, "venera/text_share")
        shareTextChannel.setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    textShareHandler = {text ->
                        events.success(text)
                    }
                    if (sharedTexts.isNotEmpty()) {
                        for (text in sharedTexts) {
                            events.success(text)
                        }
                        sharedTexts.clear()
                    }
                }

                override fun onCancel(arguments: Any?) {
                    textShareHandler = null
                }
            })
    }

    @Suppress("DEPRECATION")
    private fun validateUpdate(path: String?): File {
        requireNotNull(path) { "Missing update path" }
        val apk = File(path).canonicalFile
        val updateDir = File(cacheDir, "updates").canonicalFile
        require(apk.parentFile == updateDir && apk.isFile && apk.extension == "apk") {
            "Invalid update path"
        }
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P)
            PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
        val candidate = packageManager.getPackageArchiveInfo(apk.path, flags)
            ?: throw IllegalArgumentException("Invalid APK")
        val installed = packageManager.getPackageInfo(packageName, flags)
        require(candidate.packageName == packageName) { "Update package does not match this app" }
        val candidateVersion = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P)
            candidate.longVersionCode else candidate.versionCode.toLong()
        val installedVersion = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P)
            installed.longVersionCode else installed.versionCode.toLong()
        require(candidateVersion > installedVersion) { "Update is not newer than this app" }
        val signaturesMatch = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val signers = candidate.signingInfo?.apkContentsSigners
            // hasSigningCertificate also accepts historical certificates and
            // does not establish equality for a multi-signer installation.
            // This updater supports the exact current signing identity.
            !signers.isNullOrEmpty() &&
                signers.toSet() == installed.signingInfo?.apkContentsSigners?.toSet()
        } else {
            val signers = candidate.signatures
            !signers.isNullOrEmpty() && signers.toSet() == installed.signatures?.toSet()
        }
        require(signaturesMatch) { "Update signing certificate does not match this app" }

        return apk
    }

    private fun installUpdate(path: String?, result: MethodChannel.Result) {
        Thread {
            try {
                val apk = validateUpdate(path)
                runOnUiThread { launchUpdateInstaller(apk, result) }
            } catch (e: Exception) {
                runOnUiThread { result.error("install_update_failed", e.message, null) }
            }
        }.start()
    }

    private fun launchUpdateInstaller(apk: File, result: MethodChannel.Result) {
        try {
            fun launchInstaller() {
                try {
                    check(!isFinishing && !isDestroyed) { "Update activity is no longer available" }
                    val uri = FileProvider.getUriForFile(this, "$packageName.updates", apk)
                    val intent = Intent(Intent.ACTION_VIEW)
                        .setDataAndType(uri, "application/vnd.android.package-archive")
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    startActivity(intent)
                    result.success(true)
                } catch (e: Exception) {
                    result.error("install_update_failed", e.message, null)
                }
            }

            check(!isFinishing && !isDestroyed) { "Update activity is no longer available" }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                !packageManager.canRequestPackageInstalls()) {
                val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName"))
                startContractForResult(ActivityResultContracts.StartActivityForResult(), intent) {
                    if (packageManager.canRequestPackageInstalls()) {
                        // Permission UI can remain open while the cached file
                        // changes. Recheck its current bytes off the UI thread
                        // before handing the URI to Android's installer.
                        Thread {
                            try {
                                val checked = validateUpdate(apk.path)
                                runOnUiThread { launchUpdateInstaller(checked, result) }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error("install_update_failed", e.message, null)
                                }
                            }
                        }.start()
                    } else {
                        result.success(false)
                    }
                }
            } else {
                launchInstaller()
            }
        } catch (e: Exception) {
            result.error("install_update_failed", e.message, null)
        }
    }

    private fun getProxy(): String {
        val host = System.getProperty("http.proxyHost")
        val port = System.getProperty("http.proxyPort")
        return if (host != null && port != null) {
            "$host:$port"
        } else {
            "No Proxy"
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (listening) {
            when (keyCode) {
                KeyEvent.KEYCODE_VOLUME_DOWN -> {
                    volumeListen.down()
                    return true
                }

                KeyEvent.KEYCODE_VOLUME_UP -> {
                    volumeListen.up()
                    return true
                }
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    /// Ensure that the directory is accessible by dart:io
    private fun onPickedDirectory(uri: Uri, result: MethodChannel.Result) {
        if (hasStoragePermission()) {
            var plain = uri.toString()
            if(plain.contains("%3A")) {
                plain = Uri.decode(plain)
            }
            val externalStoragePrefix = "content://com.android.externalstorage.documents/tree/primary:";
            if(plain.startsWith(externalStoragePrefix)) {
                val path = plain.substring(externalStoragePrefix.length)
                result.success(Environment.getExternalStorageDirectory().absolutePath + "/" + path)
                return
            }
            // The uri cannot be parsed to plain path, use copy method
        }
        // dart:io cannot access the directory without permission.
        // so we need to copy the directory to cache directory
        val contentResolver = contentResolver
        // Do not use a provider-controlled directory name as a cache path.
        // A malformed provider can return an empty name or path separators.
        val tmp = File(
            cacheDir,
            "selected_directory_${nextLocalRequestCode.getAndIncrement()}"
        )
        if(tmp.exists()) {
            tmp.deleteRecursively()
        }
        if (!tmp.mkdirs()) {
            result.error("copy error", "Unable to create temporary directory", null)
            return
        }
        Thread {
            try {
                copyDirectory(contentResolver, uri, tmp)
                runOnUiThread { result.success(tmp.absolutePath) }
            }
            catch (e: Exception) {
                tmp.deleteRecursively()
                runOnUiThread { result.error("copy error", e.message, null) }
            }
        }.start()

    }

    private fun isSafeDocumentName(name: String?): Boolean {
        return !name.isNullOrBlank() && name != "." && name != ".." &&
            !name.contains('/') && !name.contains('\\')
    }

    private fun copyDirectory(resolver: ContentResolver, srcUri: Uri, destDir: File) {
        val src = DocumentFile.fromTreeUri(this, srcUri) ?: return
        for (file in src.listFiles()) {
            val fileName = file.name
            if (!isSafeDocumentName(fileName)) {
                throw IOException("Invalid document name")
            }
            val newFile = File(destDir, fileName!!)
            if (file.isDirectory) {
                val newDir = newFile
                if (!newDir.mkdirs() && !newDir.isDirectory) {
                    throw IOException("Unable to create directory")
                }
                copyDirectory(resolver, file.uri, newDir)
            } else {
                val input = resolver.openInputStream(file.uri)
                    ?: throw IOException("Unable to open document")
                input.use {
                    FileOutputStream(newFile).use { output ->
                        it.copyTo(output, bufferSize = DEFAULT_BUFFER_SIZE)
                        output.flush()
                    }
                }
            }
        }
    }

    private fun hasStoragePermission(): Boolean {
        return if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.READ_EXTERNAL_STORAGE
            ) == PackageManager.PERMISSION_GRANTED && ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.WRITE_EXTERNAL_STORAGE
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            Environment.isExternalStorageManager()
        }
    }

    private fun requestStoragePermission(result: (Boolean) -> Unit) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            val readPermission = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.READ_EXTERNAL_STORAGE
            ) == PackageManager.PERMISSION_GRANTED

            val writePermission = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.WRITE_EXTERNAL_STORAGE
            ) == PackageManager.PERMISSION_GRANTED

            if (!readPermission || !writePermission) {
                storagePermissionRequest = result
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(
                        Manifest.permission.READ_EXTERNAL_STORAGE,
                        Manifest.permission.WRITE_EXTERNAL_STORAGE
                    ),
                    storageRequestCode
                )
            } else {
                result(true)
            }
        } else {
            if (!Environment.isExternalStorageManager()) {
                try {
                    val intent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION)
                    intent.addCategory("android.intent.category.DEFAULT")
                    intent.data = Uri.parse("package:$packageName")
                    startContractForResult(ActivityResultContracts.StartActivityForResult(), intent){ _ ->
                        result(Environment.isExternalStorageManager())
                    }
                } catch (e: Exception) {
                    result(false)
                }
            } else {
                result(true)
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == storageRequestCode) {
            storagePermissionRequest?.invoke(grantResults.all {
                it == PackageManager.PERMISSION_GRANTED
            })
            storagePermissionRequest = null
        }
    }

    private fun encodePixelsToJpeg(
        pixels: ByteArray,
        width: Int,
        height: Int,
        format: String,
        quality: Int
    ): ByteArray {
        val countLong = width.toLong() * height.toLong()
        require(countLong > 0 && countLong <= MAX_NATIVE_ENCODE_PIXELS) { "Invalid pixel count: $countLong" }
        val count = countLong.toInt()
        val bpp = when (format) {
            "gray" -> 1
            "bgr" -> 3
            "bgrx", "bgra", "bgraPremul" -> 4
            else -> throw IllegalArgumentException("Unsupported pixel format: $format")
        }
        require(pixels.size.toLong() >= countLong * bpp) {
            "Pixel buffer too small: ${pixels.size} < ${countLong * bpp}"
        }
        val argb = IntArray(count)
        when (format) {
            "gray" -> {
                var i = 0
                while (i < count) {
                    val v = pixels[i].toInt() and 0xFF
                    argb[i] = (0xFF shl 24) or (v shl 16) or (v shl 8) or v
                    i++
                }
            }
            "bgr" -> {
                var i = 0
                var s = 0
                while (i < count) {
                    val b = pixels[s].toInt() and 0xFF
                    val g = pixels[s + 1].toInt() and 0xFF
                    val r = pixels[s + 2].toInt() and 0xFF
                    argb[i] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
                    i++
                    s += 3
                }
            }
            "bgrx" -> {
                var i = 0
                var s = 0
                while (i < count) {
                    val b = pixels[s].toInt() and 0xFF
                    val g = pixels[s + 1].toInt() and 0xFF
                    val r = pixels[s + 2].toInt() and 0xFF
                    argb[i] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
                    i++
                    s += 4
                }
            }
            "bgra" -> {
                var i = 0
                var s = 0
                while (i < count) {
                    val b = pixels[s].toInt() and 0xFF
                    val g = pixels[s + 1].toInt() and 0xFF
                    val r = pixels[s + 2].toInt() and 0xFF
                    val a = pixels[s + 3].toInt() and 0xFF
                    if (a == 255) {
                        argb[i] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
                    } else if (a == 0) {
                        argb[i] = Color.WHITE
                    } else {
                        val inv = 255 - a
                        val outR = (r * a + 255 * inv + 127) / 255
                        val outG = (g * a + 255 * inv + 127) / 255
                        val outB = (b * a + 255 * inv + 127) / 255
                        argb[i] = (0xFF shl 24) or (outR shl 16) or (outG shl 8) or outB
                    }
                    i++
                    s += 4
                }
            }
            "bgraPremul" -> {
                var i = 0
                var s = 0
                while (i < count) {
                    val b = pixels[s].toInt() and 0xFF
                    val g = pixels[s + 1].toInt() and 0xFF
                    val r = pixels[s + 2].toInt() and 0xFF
                    val inv = 255 - (pixels[s + 3].toInt() and 0xFF)
                    val outR = (r + inv).coerceIn(0, 255)
                    val outG = (g + inv).coerceIn(0, 255)
                    val outB = (b + inv).coerceIn(0, 255)
                    argb[i] = (0xFF shl 24) or (outR shl 16) or (outG shl 8) or outB
                    i++
                    s += 4
                }
            }
        }
        val bitmap = Bitmap.createBitmap(argb, width, height, Bitmap.Config.ARGB_8888)
        return try {
            val out = ByteArrayOutputStream()
            if (!bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)) {
                throw IOException("Bitmap.compress returned false")
            }
            out.toByteArray()
        } finally {
            bitmap.recycle()
        }
    }

    private fun openFile(result: MethodChannel.Result, mimeType: String) {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
        intent.addCategory(Intent.CATEGORY_OPENABLE)
        intent.type = mimeType
        startContractForResult(ActivityResultContracts.StartActivityForResult(), intent){ activityResult ->
            if (activityResult.resultCode != Activity.RESULT_OK) {
                result.success(null)
                return@startContractForResult
            }
            val uri = activityResult.data?.data
            if (uri == null) {
                result.success(null)
                return@startContractForResult
            }
            val contentResolver = contentResolver
            val file = DocumentFile.fromSingleUri(this, uri)
            if (file == null) {
                result.success(null)
                return@startContractForResult
            }
            val fileName = file.name
            if (fileName == null) {
                result.success(null)
                return@startContractForResult
            }
            if(hasStoragePermission()) {
                try {
                    val filePath = FileUtils.getPathFromUri(this, uri)
                    result.success(filePath)
                    return@startContractForResult
                }
                catch (e: Exception) {
                    // ignore
                }
            }
            // use copy method
            val tmp = File(cacheDir, fileName)
            if(tmp.exists()) {
                tmp.delete()
            }
            Log.i("Venera", "copy file (${fileName}) to ${tmp.absolutePath}")
            Thread {
                try {
                    contentResolver.openInputStream(uri)?.use { input ->
                        FileOutputStream(tmp).use { output ->
                            input.copyTo(output, bufferSize = DEFAULT_BUFFER_SIZE)
                            output.flush()
                        }
                    }
                    result.success(tmp.absolutePath)
                }
                catch (e: Exception) {
                    result.error("copy error", e.message, null)
                }
            }.start()
        }
    }
}

class VolumeListen {
    var onUp = fun() {}
    var onDown = fun() {}
    fun up() {
        onUp()
    }

    fun down() {
        onDown()
    }
}
