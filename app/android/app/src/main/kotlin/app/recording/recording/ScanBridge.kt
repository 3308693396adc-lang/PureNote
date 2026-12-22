package app.recording.recording

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.provider.MediaStore
import androidx.core.content.FileProvider
import androidx.exifinterface.media.ExifInterface
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean

/** Owns temporary scans only. Gallery originals and the vault are never modified. */
class ScanBridge(private val activity: Activity) {
    private val worker = Executors.newSingleThreadExecutor()
    private val folder = File(activity.cacheDir, "recording-scans").apply { mkdirs() }
    private var pending: MethodChannel.Result? = null
    private var cameraFile: File? = null
    private val pickCode = 7813
    @Volatile private var chineseRecognizer: com.google.mlkit.vision.text.TextRecognizer? = null
    @Volatile private var latinRecognizer: com.google.mlkit.vision.text.TextRecognizer? = null

    private fun getRecognizer(latin: Boolean): com.google.mlkit.vision.text.TextRecognizer {
        return if (latin) {
            latinRecognizer ?: TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS).also { latinRecognizer = it }
        } else {
            chineseRecognizer ?: TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build()).also { chineseRecognizer = it }
        }
    }

    private fun safeSuccess(result: MethodChannel.Result, value: Any?, replied: AtomicBoolean = AtomicBoolean(false)) {
        if (!replied.compareAndSet(false, true)) return
        activity.runOnUiThread {
            runCatching { result.success(value) }
        }
    }

    private fun safeError(
        result: MethodChannel.Result,
        code: String,
        message: String,
        replied: AtomicBoolean = AtomicBoolean(false),
    ) {
        if (!replied.compareAndSet(false, true)) return
        activity.runOnUiThread {
            runCatching { result.error(code, message, null) }
        }
    }

    private fun safeExecute(result: MethodChannel.Result, replied: AtomicBoolean, block: () -> Unit) {
        if (worker.isShutdown) {
            safeError(result, "scan", "Scanner is shutting down. Please retry.", replied)
            return
        }
        try {
            worker.execute(block)
        } catch (_: RejectedExecutionException) {
            safeError(result, "scan", "Scanner is temporarily unavailable. Please retry.", replied)
        }
    }

    fun dispose() {
        val pendingResult = pending
        pending = null
        cameraFile?.delete()
        cameraFile = null
        if (pendingResult != null) {
            safeSuccess(pendingResult, null)
        }
        try { chineseRecognizer?.close() } catch (_: Exception) {}
        try { latinRecognizer?.close() } catch (_: Exception) {}
        chineseRecognizer = null
        latinRecognizer = null
        worker.shutdown()
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        val replied = AtomicBoolean(false)
        when (call.method) {
            "copyImage" -> safeExecute(result, replied) {
                try {
                    val bytes = call.argument<ByteArray>("bytes") ?: error("Missing image")
                    check(bytes.size <= 50 * 1024 * 1024)
                    val ext = call.argument<String>("extension") ?: "png"
                    check(ext in setOf("png", "jpg", "gif", "webp", "bmp"))
                    val file = File(folder, "clipboard-${UUID.randomUUID()}.$ext")
                    file.writeBytes(bytes)
                    val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.fileprovider", file)
                    activity.runOnUiThread {
                        try {
                            val clipboard = activity.getSystemService(android.content.Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
                            clipboard.setPrimaryClip(android.content.ClipData.newUri(activity.contentResolver, "PureNote", uri))
                            safeSuccess(result, null, replied)
                        } catch (_: Exception) {
                            safeError(result, "scan", "Unable to copy image. Please retry.", replied)
                        }
                    }
                } catch (_: Exception) { safeError(result, "scan", "Unable to copy image. Please retry.", replied) }
            }
            "pick" -> activity.runOnUiThread { pick(call.argument<String>("source") == "camera", result) }
            "saveEdited" -> safeExecute(result, replied) {
                var output: File? = null
                try {
                    val bytes = call.argument<ByteArray>("bytes") ?: error("Missing image")
                    check(bytes.size in 8..(8 * 1024 * 1024))
                    val signature = byteArrayOf(0x89.toByte(), 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a)
                    check(bytes.copyOfRange(0, 8).contentEquals(signature))
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                    check(bounds.outWidth in 1..2560 && bounds.outHeight in 1..2560)
                    output = File(folder, "scan-${UUID.randomUUID()}.png")
                    output!!.outputStream().use { it.write(bytes); it.flush() }
                    safeSuccess(result, mapOf("path" to output!!.path, "width" to bounds.outWidth, "height" to bounds.outHeight), replied)
                } catch (_: Exception) {
                    output?.delete()
                    safeError(result, "scan", "Unable to save edited image. Please retry.", replied)
                }
            }
            "recognize" -> safeExecute(result, replied) {
                var stage = "validate"
                try {
                    val file = owned(call.argument<String>("path") ?: "")
                    check(file.isFile)
                    val digest = MessageDigest.getInstance("SHA-256")
                    file.inputStream().use { input ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) { val count = input.read(buffer); if (count < 0) break; digest.update(buffer, 0, count) }
                    }
                    val hash = digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
                    val expected = call.argument<String>("sha256")
                    check(expected == null || expected == hash) { "Image changed" }
                    android.util.Log.i("PureNoteScan", "OCR input sha256=$hash bytes=${file.length()}")
                    val imgBounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeFile(file.path, imgBounds)
                    val imgW = imgBounds.outWidth.coerceAtLeast(1).toDouble()
                    val imgH = imgBounds.outHeight.coerceAtLeast(1).toDouble()
                    stage = "initialize"
                    val recognizer = getRecognizer(call.argument<String>("script") == "latin")
                    stage = "decode"
                    recognizer.process(InputImage.fromFilePath(activity, Uri.fromFile(file)))
                        .addOnSuccessListener { text ->
                            val ordered = readingOrderWithBoxes(text, imgW, imgH)
                            safeSuccess(
                                result,
                                mapOf(
                                    "text" to ordered.first,
                                    "lines" to ordered.second,
                                    "engine" to "ML Kit · Local OCR (Bundled Model)"
                                ),
                                replied,
                            )
                        }.addOnFailureListener {
                            safeError(result, "ocr", "Local OCR failed. Choose a clearer image and retry.", replied)
                        }
                } catch (error: Exception) {
                    // Record only the failing phase and exception type, never paths or image content.
                    android.util.Log.w("PureNoteScan", "OCR $stage failed: ${error.javaClass.simpleName}")
                    safeError(
                        result,
                        "ocr",
                        if (stage == "initialize") "Local OCR initialization failed. Please retry." else "Unable to read scanned image. Select it again.",
                        replied,
                    )
                }
            }
            "release" -> safeExecute(result, replied) {
                try { owned(call.argument<String>("path") ?: "").delete(); safeSuccess(result, null, replied) }
                catch (_: Exception) { safeError(result, "scan", "Unable to clean up temporary scan image", replied) }
            }
            else -> activity.runOnUiThread { runCatching { result.notImplemented() } }
        }
    }

    private fun owned(path: String): File {
        val file = File(path).canonicalFile
        check(file.parentFile == folder.canonicalFile && file.name.startsWith("scan-") && file.extension in setOf("jpg", "png"))
        return file
    }

    /** ML Kit blocks may put answer A before the right half of its question.
     * Merge fragments on a shared visual row, then preserve top-to-bottom lines
     * together with normalized (0..1) bounding boxes for ephemeral highlights.
     * This changes ordering/spacing only, never guesses missing or incorrect words.
     */
    private fun readingOrderWithBoxes(
        text: Text,
        imgW: Double,
        imgH: Double
    ): Pair<String, List<Map<String, Any>>> {
        val lines = text.textBlocks.flatMap { it.lines }.filter { it.text.isNotBlank() }
        if (lines.any { it.boundingBox == null }) return Pair(text.text, emptyList())
        val rows = mutableListOf<MutableList<Text.Line>>()
        for (line in lines.sortedWith(compareBy<Text.Line> { it.boundingBox!!.centerY() }.thenBy { it.boundingBox!!.left })) {
            val row = rows.lastOrNull()
            val rect = line.boundingBox!!
            val top = row?.minOf { it.boundingBox!!.top } ?: 0
            val bottom = row?.maxOf { it.boundingBox!!.bottom } ?: 0
            val tolerance = maxOf(8.0, maxOf(rect.height(), bottom - top) * 0.55)
            if (row != null && kotlin.math.abs(rect.centerY() - (top + bottom) / 2.0) <= tolerance) row.add(line)
            else rows.add(mutableListOf(line))
        }
        val boxList = mutableListOf<Map<String, Any>>()
        val orderedLines = mutableListOf<String>()
        for (row in rows) {
            val sorted = row.sortedBy { it.boundingBox!!.left }
            // Split wide column gutters so multi-column PDFs keep accurate line boxes.
            val segments = mutableListOf<MutableList<Text.Line>>()
            for (ln in sorted) {
                val prevSeg = segments.lastOrNull()
                if (prevSeg == null) {
                    segments.add(mutableListOf(ln))
                } else {
                    val prevLast = prevSeg.last()
                    val gap = ln.boundingBox!!.left - prevLast.boundingBox!!.right
                    val lineH = maxOf(prevLast.boundingBox!!.height(), ln.boundingBox!!.height()).toDouble().coerceAtLeast(8.0)
                    if (gap > maxOf(lineH * 3.2, imgW * 0.06)) {
                        segments.add(mutableListOf(ln))
                    } else {
                        prevSeg.add(ln)
                    }
                }
            }
            for (seg in segments) {
                val segText = seg.joinToString(" ") { it.text }
                val minL = (seg.minOf { it.boundingBox!!.left } / imgW).coerceIn(0.0, 1.0)
                val minT = (seg.minOf { it.boundingBox!!.top } / imgH).coerceIn(0.0, 1.0)
                val maxR = (seg.maxOf { it.boundingBox!!.right } / imgW).coerceIn(0.0, 1.0)
                val maxB = (seg.maxOf { it.boundingBox!!.bottom } / imgH).coerceIn(0.0, 1.0)
                val wordList = mutableListOf<Map<String, Any>>()
                for (ln in seg) {
                    for (el in ln.elements) {
                        val b = el.boundingBox ?: continue
                        val wl = (b.left / imgW).coerceIn(0.0, 1.0)
                        val wt = (b.top / imgH).coerceIn(0.0, 1.0)
                        val wr = (b.right / imgW).coerceIn(0.0, 1.0)
                        val wb = (b.bottom / imgH).coerceIn(0.0, 1.0)
                        if (wr > wl && wb > wt && el.text.isNotBlank()) {
                            wordList.add(
                                mapOf(
                                    "x" to el.text,
                                    "l" to wl,
                                    "t" to wt,
                                    "r" to wr,
                                    "b" to wb
                                )
                            )
                        }
                    }
                }
                if (maxR > minL && maxB > minT) {
                    val entry = mutableMapOf<String, Any>(
                        "text" to segText,
                        "l" to minL,
                        "t" to minT,
                        "r" to maxR,
                        "b" to maxB
                    )
                    if (wordList.isNotEmpty()) entry["w"] = wordList
                    boxList.add(entry)
                }
                orderedLines.add(segText)
            }
        }
        return Pair(orderedLines.joinToString("\n"), boxList)
    }

    private fun pick(camera: Boolean, result: MethodChannel.Result) {
        if (pending != null) { result.error("scan", "An image picker is already open. Complete or cancel it first.", null); return }
        // Expired files belong exclusively to this feature; no picker originals.
        folder.listFiles()?.filter { System.currentTimeMillis() - it.lastModified() > 86400000 }?.forEach { it.delete() }
        try {
            val intent = if (camera) {
                cameraFile = File(folder, "camera-${UUID.randomUUID()}.jpg")
                val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.fileprovider", cameraFile!!)
                Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                    putExtra(MediaStore.EXTRA_OUTPUT, uri)
                    clipData = android.content.ClipData.newRawUri("Scan", uri)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                }
            } else Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                type = "image/*"; addCategory(Intent.CATEGORY_OPENABLE)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            pending = result
            activity.startActivityForResult(intent, pickCode)
        } catch (_: android.content.ActivityNotFoundException) {
            pending = null; cameraFile?.delete(); cameraFile = null
            result.error("scan", if (camera) "No camera app is available. Choose an image from the gallery." else "No image picker is available", null)
        } catch (_: Exception) {
            pending = null; cameraFile?.delete(); cameraFile = null
            result.error("scan", "Unable to open camera or image picker. Check system permissions.", null)
        }
    }

    fun activityResult(code: Int, status: Int, data: Intent?): Boolean {
        if (code != pickCode) return false
        val result = pending; pending = null
        val raw = cameraFile; cameraFile = null
        if (result == null) { raw?.delete(); return true }
        if (status != Activity.RESULT_OK) { raw?.delete(); safeSuccess(result, null); return true }
        val replied = AtomicBoolean(false)
        safeExecute(result, replied) {
            var output: File? = null
            var importing: File? = null
            try {
                val uri = if (raw != null) Uri.fromFile(raw) else data?.data ?: error("No image")
                // Keep an owned original until Dart has explicitly inserted or released it.
                val source = File(folder, "scan-original-${UUID.randomUUID()}.jpg").also { dst ->
                    importing = dst
                    (if (raw != null) raw.inputStream() else activity.contentResolver.openInputStream(uri)!!).use { input ->
                        dst.outputStream().use { out ->
                            val buffer = ByteArray(64 * 1024); var total = 0L
                            while (true) {
                                val count = input.read(buffer); if (count < 0) break
                                total += count; check(total <= 50L * 1024 * 1024) { "Image exceeds 50 MB" }
                                out.write(buffer, 0, count)
                            }
                        }
                    }
                }
                try {
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeFile(source.path, bounds)
                    check(bounds.outWidth > 0 && bounds.outHeight > 0)
                    var sample = 1
                    while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 3200) sample *= 2
                    val bitmap = BitmapFactory.decodeFile(source.path, BitmapFactory.Options().apply { inSampleSize = sample }) ?: error("Decode")
                    val exif = ExifInterface(source)
                    val matrix = android.graphics.Matrix().apply {
                        postRotate(exif.rotationDegrees.toFloat())
                        if (exif.isFlipped) postScale(-1f, 1f)
                    }
                    val rotated = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
                    val ratio = minOf(1.0, 2560.0 / maxOf(rotated.width, rotated.height))
                    val scaled = if (ratio < 1) Bitmap.createScaledBitmap(rotated, (rotated.width * ratio).toInt().coerceAtLeast(1), (rotated.height * ratio).toInt().coerceAtLeast(1), true) else rotated
                    output = File(folder, "scan-${UUID.randomUUID()}.jpg")
                    output!!.outputStream().use { scaled.compress(Bitmap.CompressFormat.JPEG, 92, it) }
                    check(output!!.length() <= 8L * 1024 * 1024)
                    val width = scaled.width; val height = scaled.height
                    if (scaled !== rotated) scaled.recycle()
                    if (rotated !== bitmap) rotated.recycle()
                    bitmap.recycle()
                    safeSuccess(result, mapOf("path" to output!!.path, "originalPath" to source.path, "width" to width, "height" to height), replied)
                    importing = null // Ownership transferred to ScanService.release.
                } finally { raw?.delete() }
            } catch (_: Exception) {
                output?.delete(); raw?.delete()
                safeError(result, "scan", "Image is unreadable or too large. Choose a clear JPEG, PNG, or WebP image up to 50 MB.", replied)
            } catch (_: OutOfMemoryError) {
                output?.delete()
                safeError(result, "scan", "Image resolution is too high. Resize or crop it and retry.", replied)
            } finally {
                importing?.delete(); raw?.delete()
            }
        }
        return true
    }
}
