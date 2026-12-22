package app.recording.recording

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.webkit.MimeTypeMap
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID

/**
 * Reads and writes a user-chosen tree through the Storage Access Framework.
 * Releasing a grant does not delete the documents in that tree.
 */
class SafStore(private val activity: Activity) {
    private val resolver get() = activity.contentResolver
    private val lookupCache = LinkedHashMap<String, Pair<Long, List<Child>>>(128, .75f, true)
    @Volatile
    private var lastTransferSweepAtMs: Long = 0L
    fun invalidateCache() { lookupCache.clear() }
    private fun cacheKey(tree: Uri, parent: Uri): String =
        tree.toString() + ":" + DocumentsContract.getDocumentId(parent)
    private fun invalidateParent(tree: Uri, parent: Uri) {
        lookupCache.remove(cacheKey(tree, parent))
    }

    fun status(uriString: String): String {
        if (uriString.isBlank()) return "missing"
        val uri = Uri.parse(uriString)
        if (!persisted(uri)) return "revoked"
        return try {
            resolver.query(
                root(uri),
                arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID),
                null,
                null,
                null,
            )?.use { cursor -> if (cursor.moveToFirst()) "ok" else "missing" } ?: "missing"
        } catch (_: SecurityException) {
            "revoked"
        } catch (_: Exception) {
            "missing"
        }
    }

    fun release(uriString: String) {
        if (uriString.isBlank()) return
        val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        try {
            resolver.releasePersistableUriPermission(Uri.parse(uriString), flags)
        } catch (_: SecurityException) {
            // The grant is already gone. Nothing in the folder is deleted.
        }
    }

    fun list(uriString: String, relative: String): List<Map<String, Any?>> {
        val tree = parseTree(uriString)
        val parts = segments(relative)
        val parent = if (parts.isEmpty()) {
            root(tree)
        } else {
            val node = resolve(tree, relative) ?: return emptyList()
            if (!node.isDirectory) return emptyList()
            node.uri
        }
        return children(tree, parent).map {
            mapOf(
                "name" to it.name,
                "isDirectory" to it.isDirectory,
                "modified" to it.modified,
                "size" to it.size,
            )
        }
    }

    fun exists(uriString: String, relative: String): Boolean {
        val tree = parseTree(uriString)
        if (segments(relative).isEmpty()) return status(uriString) == "ok"
        return resolve(tree, relative) != null
    }

    fun read(uriString: String, relative: String): ByteArray {
        val tree = parseTree(uriString)
        val node = resolve(tree, relative) ?: error("File not found")
        if (node.isDirectory) error("Cannot read a folder as a file")
        val maxReadBytes = 64L * 1024 * 1024
        if (node.size != null && node.size > maxReadBytes) {
            error("File exceeds safe direct-read limit (64 MB)")
        }
        val initialCapacity = node.size?.takeIf { it in 1L..maxReadBytes }?.toInt() ?: (32 * 1024)
        return resolver.openInputStream(node.uri)?.use { input ->
            val out = ByteArrayOutputStream(initialCapacity)
            val buffer = ByteArray(STREAM_BUFFER_BYTES)
            var total = 0L
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                total += count
                if (total > maxReadBytes) {
                    error("File exceeds safe direct-read limit (64 MB)")
                }
                out.write(buffer, 0, count)
            }
            out.toByteArray()
        } ?: error("Unable to read file")
    }

    private fun transferDir(): File {
        val dir = File(activity.cacheDir, SAF_TRANSFER_DIR_NAME)
        if (!dir.exists()) dir.mkdirs()
        return dir.canonicalFile
    }

    private fun validateTransferFile(path: String): File {
        val root = transferDir()
        val file = File(path).canonicalFile
        check(file.parentFile == root && file.extension == "bin") {
            "Invalid temporary SAF transfer path"
        }
        return file
    }

    private fun newTransferFile(): File {
        maybeSweepStaleTransferFiles()
        val dir = transferDir()
        return File(dir, "${UUID.randomUUID()}.bin")
    }

    private fun maybeSweepStaleTransferFiles(maxAgeMs: Long = STALE_TRANSFER_AGE_MS) {
        val now = System.currentTimeMillis()
        if (now - lastTransferSweepAtMs < SWEEP_INTERVAL_MS) return
        lastTransferSweepAtMs = now
        runCatching {
            val dir = File(activity.cacheDir, SAF_TRANSFER_DIR_NAME)
            val entries = dir.listFiles() ?: return@runCatching
            for (entry in entries) {
                if (!entry.isFile || entry.extension != "bin") continue
                if (now - entry.lastModified() >= maxAgeMs) {
                    runCatching { entry.delete() }
                }
            }
        }
    }

    fun prepareWriteTemp(): String {
        val file = newTransferFile()
        check(!file.exists()) { "Temporary SAF transfer file already exists" }
        return file.absolutePath
    }

    fun readToTemp(uriString: String, relative: String): String {
        val tree = parseTree(uriString)
        val node = resolve(tree, relative) ?: error("File not found")
        if (node.isDirectory) error("Cannot read a folder as a file")
        if (node.size != null && node.size > MAX_STREAM_TRANSFER_BYTES) {
            error("File exceeds safe transfer limit (512 MB)")
        }
        val file = copyUriToTempFile(node.uri, MAX_STREAM_TRANSFER_BYTES)
        return file.absolutePath
    }

    /**
     * Reads small files inline for minimum latency and automatically streams
     * medium/large files (or any read under JVM heap pressure) to an isolated
     * `cacheDir/saf-transfer/<uuid>.bin` file using a fixed 64 KB buffer so large
     * notes, Word documents, and media assets never trigger Android `saf_oom`.
     */
    fun readStreamed(
        uriString: String,
        relative: String,
        inlineLimitBytes: Long = DEFAULT_INLINE_READ_LIMIT_BYTES,
    ): Map<String, Any> {
        val tree = parseTree(uriString)
        val node = resolve(tree, relative) ?: error("File not found")
        if (node.isDirectory) error("Cannot read a folder as a file")
        if (node.size != null && node.size > MAX_STREAM_TRANSFER_BYTES) {
            error("File exceeds safe transfer limit (512 MB)")
        }
        val safeInlineLimit = inlineLimitBytes.coerceIn(0L, MAX_INLINE_READ_LIMIT_BYTES)
        if (safeInlineLimit == 0L || (node.size != null && node.size > safeInlineLimit)) {
            val temp = copyUriToTempFile(node.uri, MAX_STREAM_TRANSFER_BYTES)
            return mapOf("mode" to "file", "path" to temp.absolutePath)
        }
        try {
            return resolver.openInputStream(node.uri)?.use { input ->
                readStreamedFromInput(input, node.size, safeInlineLimit)
            } ?: error("Unable to read file")
        } catch (_: OutOfMemoryError) {
            invalidateCache()
            val temp = copyUriToTempFile(node.uri, MAX_STREAM_TRANSFER_BYTES)
            return mapOf("mode" to "file", "path" to temp.absolutePath)
        }
    }

    private fun readStreamedFromInput(
        input: InputStream,
        knownSize: Long?,
        inlineLimit: Long,
    ): Map<String, Any> {
        val initialCap = knownSize?.takeIf { it in 1L..inlineLimit }?.toInt() ?: (32 * 1024)
        var memoryOut: ByteArrayOutputStream? = ByteArrayOutputStream(initialCap)
        var tempFile: File? = null
        var fileOut: FileOutputStream? = null
        val buffer = ByteArray(STREAM_BUFFER_BYTES)
        var total = 0L
        try {
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                total += count
                if (total > MAX_STREAM_TRANSFER_BYTES) {
                    error("File exceeds safe transfer limit (512 MB)")
                }
                if (fileOut == null && total > inlineLimit) {
                    val file = newTransferFile()
                    tempFile = file
                    val fos = FileOutputStream(file)
                    fileOut = fos
                    memoryOut?.writeTo(fos)
                    memoryOut = null
                }
                val currentFileOut = fileOut
                if (currentFileOut != null) {
                    currentFileOut.write(buffer, 0, count)
                } else {
                    memoryOut!!.write(buffer, 0, count)
                }
            }
            val currentFileOut = fileOut
            if (currentFileOut != null) {
                currentFileOut.flush()
                currentFileOut.close()
                fileOut = null
                return mapOf("mode" to "file", "path" to tempFile!!.absolutePath)
            }
            val bytes = memoryOut?.toByteArray() ?: ByteArray(0)
            return mapOf("mode" to "bytes", "bytes" to bytes)
        } catch (error: Throwable) {
            runCatching { fileOut?.close() }
            runCatching { tempFile?.delete() }
            throw error
        }
    }

    private fun copyUriToTempFile(uri: Uri, maxBytes: Long): File {
        val file = newTransferFile()
        try {
            resolver.openInputStream(uri)?.use { input ->
                FileOutputStream(file).use { output ->
                    val buffer = ByteArray(STREAM_BUFFER_BYTES)
                    var total = 0L
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        total += count
                        check(total <= maxBytes) { "File exceeds safe transfer limit (512 MB)" }
                        output.write(buffer, 0, count)
                    }
                    output.flush()
                }
            } ?: error("Unable to read file")
            return file
        } catch (error: Throwable) {
            runCatching { file.delete() }
            throw error
        }
    }

    fun writeFromTemp(uriString: String, relative: String, path: String) {
        val file = validateTransferFile(path)
        try {
            check(file.isFile) { "Temporary SAF transfer file not found" }
            check(file.length() <= MAX_STREAM_TRANSFER_BYTES) {
                "File exceeds safe transfer limit (512 MB)"
            }
            writeWith(uriString, relative) { output ->
                file.inputStream().use { input -> input.copyTo(output, STREAM_BUFFER_BYTES) }
            }
        } finally {
            runCatching { file.delete() }
        }
    }

    private fun pdfCacheFile(path: String): File {
        val root = File(activity.cacheDir, "recording-pdfs").canonicalFile
        val file = File(path).canonicalFile
        check(file.parentFile == root && file.extension == "pdf") { "Invalid temporary PDF path" }
        return file
    }

    fun copyPdfFromLocal(uri: String, relative: String, path: String) {
        val file = pdfCacheFile(path)
        check(file.length() in 1..(512L * 1024 * 1024)) { "Invalid PDF size" }
        writeWith(uri, relative) { output -> file.inputStream().use { it.copyTo(output, 64 * 1024) } }
    }

    fun copyPdfToLocal(uriString: String, relative: String, path: String) {
        val tree = parseTree(uriString)
        val node = resolve(tree, relative) ?: error("PDF file not found")
        check(!node.isDirectory)
        val file = pdfCacheFile(path)
        check(!file.exists()) { "Temporary PDF file already exists" }
        try {
            resolver.openInputStream(node.uri)!!.use { input ->
                file.outputStream().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        total += count
                        check(total <= 512L * 1024 * 1024) { "PDF exceeds 512 MB" }
                        output.write(buffer, 0, count)
                    }
                }
            }
        } catch (error: Exception) { file.delete(); throw error }
    }

    fun write(uriString: String, relative: String, bytes: ByteArray) =
        writeWith(uriString, relative) { it.write(bytes) }

    fun writeNewBatch(uriString: String, rootRelative: String, files: List<Map<String, Any?>>) {
        if (files.isEmpty()) return
        val tree = parseTree(uriString)
        val stagingRoot = ensure(tree, segments(rootRelative))
        val subDirs = HashMap<String, Uri>()
        subDirs[""] = stagingRoot

        fun ensureSubDir(relSub: String): Uri {
            subDirs[relSub]?.let { return it }
            var current = stagingRoot
            var acc = ""
            for (part in segments(relSub)) {
                acc = if (acc.isEmpty()) part else "$acc/$part"
                val hit = subDirs[acc]
                if (hit != null) {
                    current = hit
                    continue
                }
                val existing = children(tree, current, cached = true).firstOrNull { it.name == part }
                val next = if (existing != null) {
                    if (!existing.isDirectory) error("A file with the same name blocks this folder")
                    existing.uri
                } else {
                    val created = DocumentsContract.createDocument(
                        resolver,
                        current,
                        DocumentsContract.Document.MIME_TYPE_DIR,
                        part,
                    ) ?: error("Unable to create folder")
                    invalidateParent(tree, current)
                    created
                }
                subDirs[acc] = next
                current = next
            }
            return current
        }

        val touchedParents = HashSet<Uri>()
        try {
            for (item in files) {
                val rel = (item["path"] as? String) ?: error("Missing batch file path")
                val bytes = (item["bytes"] as? ByteArray) ?: ByteArray(0)
                val parts = segments(rel)
                if (parts.isEmpty()) error("Invalid batch file path")
                val fileName = parts.last()
                val subKey = parts.dropLast(1).joinToString("/")
                val parent = ensureSubDir(subKey)
                val doc = DocumentsContract.createDocument(resolver, parent, mimeFor(fileName), fileName)
                    ?: error("Unable to create staged file: $fileName")
                touchedParents.add(parent)
                resolver.openOutputStream(doc, "wt")?.use { stream ->
                    stream.write(bytes)
                    stream.flush()
                    runCatching { (stream as? FileOutputStream)?.fd?.sync() }
                } ?: error("Unable to write staged file: $fileName")
            }
        } finally {
            for (p in touchedParents) invalidateParent(tree, p)
        }
    }

    private fun writeWith(uriString: String, relative: String, write: (OutputStream) -> Unit) {
        val tree = parseTree(uriString)
        val parts = segments(relative)
        if (parts.isEmpty()) error("Invalid path")
        val fileName = parts.last()
        val parent = ensure(tree, parts.dropLast(1))
        deleteNamed(tree, parent, "$fileName.tmp")
        if (fileName.endsWith(".json", ignoreCase = true)) {
            deleteNamed(tree, parent, "$fileName.tmp.json")
        }
        // Use octet-stream for the staging file so DocumentsProviders (e.g. HyperOS/MIUI)
        // do not append an extra `.json` suffix to `"$fileName.tmp"`.
        val tmp = DocumentsContract.createDocument(resolver, parent, "application/octet-stream", "$fileName.tmp")
            ?: error("Unable to create temporary file")
        invalidateParent(tree, parent)
        resolver.openOutputStream(tmp, "wt")?.use { stream ->
            write(stream)
            stream.flush()
            runCatching { (stream as? FileOutputStream)?.fd?.sync() }
        } ?: error("Unable to write file")
        val target = findChild(tree, parent, fileName)
        var backupUri: Uri? = null
        if (target != null) {
            deleteNamed(tree, parent, "$fileName.bak")
            backupUri = DocumentsContract.renameDocument(resolver, target.uri, "$fileName.bak")
                ?: error("Unable to retain original file")
            invalidateParent(tree, parent)
        }
        try {
            DocumentsContract.renameDocument(resolver, tmp, fileName) ?: error("Unable to finish saving")
            invalidateParent(tree, parent)
            if (backupUri != null) {
                runCatching { DocumentsContract.deleteDocument(resolver, backupUri) }
            }
            deleteNamed(tree, parent, "$fileName.bak")
            invalidateParent(tree, parent)
        } catch (error: Exception) {
            invalidateParent(tree, parent)
            var written = findChild(tree, parent, fileName)
            val backup = backupUri ?: findChild(tree, parent, "$fileName.bak")?.uri
            if (written == null && backup != null) {
                runCatching { DocumentsContract.renameDocument(resolver, backup, fileName) }
                invalidateParent(tree, parent)
                written = findChild(tree, parent, fileName)
            }
            if (written != null) {
                runCatching { DocumentsContract.deleteDocument(resolver, tmp) }
                invalidateParent(tree, parent)
            }
            throw error
        }
    }

    fun delete(uriString: String, relative: String) {
        val tree = parseTree(uriString)
        if (segments(relative).isEmpty()) error("Cannot delete vault root")
        val node = resolve(tree, relative) ?: return
        deleteRec(tree, node)
    }

    fun move(uriString: String, from: String, to: String) {
        val tree = parseTree(uriString)
        val fromParts = segments(from)
        val toParts = segments(to)
        if (fromParts.isEmpty() || toParts.isEmpty()) error("Invalid path")
        if (resolve(tree, to) != null) error("Destination already exists")
        val source = resolve(tree, from) ?: error("File not found")
        val destParent = ensure(tree, toParts.dropLast(1))
        val sameParent = DocumentsContract.getDocumentId(source.parent) == DocumentsContract.getDocumentId(destParent)
        val moved = if (sameParent) {
            source.uri
        } else {
            DocumentsContract.moveDocument(resolver, source.uri, source.parent, destParent)
                ?: error("Unable to move")
        }
        if (source.isDirectory) {
            invalidateCache()
        } else {
            invalidateParent(tree, source.parent)
            invalidateParent(tree, destParent)
        }
        if (source.name != toParts.last()) {
            try {
                DocumentsContract.renameDocument(resolver, moved, toParts.last()) ?: error("Unable to rename")
                if (source.isDirectory) invalidateCache() else invalidateParent(tree, destParent)
            } catch (error: Exception) {
                if (!sameParent) DocumentsContract.moveDocument(resolver, moved, destParent, source.parent)
                invalidateCache()
                throw error
            }
        }
    }

    fun ensureDir(uriString: String, relative: String) {
        val tree = parseTree(uriString)
        ensure(tree, segments(relative))
    }

    fun recover(uriString: String) {
        invalidateCache()
        val tree = parseTree(uriString)
        val dirtyParents = ArrayList<Uri>()
        walkRecoveryParents(tree, root(tree), "", dirtyParents)
        val parents = dirtyParents.distinctBy { DocumentsContract.getDocumentId(it) }
        for (parent in parents) {
            val names = children(tree, parent).filter { !it.isDirectory }.map { it.name }.toSet()
            for (name in names) {
                if (name.endsWith(".tmp.json", ignoreCase = true) && name.length > 9) {
                    val base = name.substring(0, name.length - 9)
                    val now = children(tree, parent)
                    val hasBase = now.any { it.name == base }
                    val tmpJson = now.firstOrNull { it.name == name }
                    if (hasBase && tmpJson != null) {
                        DocumentsContract.deleteDocument(resolver, tmpJson.uri)
                        invalidateParent(tree, parent)
                    }
                    continue
                }
                if (!name.endsWith(".tmp") || name.length <= 4) continue
                val base = name.removeSuffix(".tmp")
                val backup = "$base.bak"
                val now = children(tree, parent)
                val hasBase = now.any { it.name == base }
                val hasBackup = now.any { it.name == backup }
                val tmp = now.firstOrNull { it.name == name } ?: continue
                if (!hasBase && hasBackup) {
                    DocumentsContract.renameDocument(resolver, tmp.uri, base)
                    invalidateParent(tree, parent)
                    deleteNamed(tree, parent, backup)
                } else if (hasBase) {
                    DocumentsContract.deleteDocument(resolver, tmp.uri)
                    invalidateParent(tree, parent)
                }
            }
        }
        for (parent in parents) {
            for (node in children(tree, parent)) {
                if (node.isDirectory || !node.name.endsWith(".bak") || node.name.length <= 4) continue
                val base = node.name.removeSuffix(".bak")
                val current = children(tree, parent)
                if (current.any { it.name == base }) {
                    DocumentsContract.deleteDocument(resolver, node.uri)
                } else {
                    DocumentsContract.renameDocument(resolver, node.uri, base)
                }
                invalidateParent(tree, parent)
            }
        }
    }

    fun open(uriString: String, relative: String) {
        val tree = parseTree(uriString)
        val node = resolve(tree, relative) ?: error("File not found")
        if (node.isDirectory) error("Cannot open folder")
        val view = Intent(Intent.ACTION_VIEW)
            .setDataAndType(node.uri, mimeFor(node.name))
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        activity.runOnUiThread {
            try { activity.startActivity(Intent.createChooser(view, "Open")) }
            catch (_: Exception) { android.widget.Toast.makeText(activity, "No app can open this file. Original is unchanged.", android.widget.Toast.LENGTH_LONG).show() }
        }
    }

    private fun persisted(uri: Uri): Boolean {
        return resolver.persistedUriPermissions.any { perm ->
            perm.isReadPermission && perm.isWritePermission && sameTree(perm.uri, uri)
        }
    }

    private fun parseTree(uriString: String): Uri {
        val uri = Uri.parse(uriString)
        if (uri.scheme != "content") error("Invalid folder access grant")
        return uri
    }

    private fun root(tree: Uri): Uri {
        return DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
    }

    private fun resolve(tree: Uri, relative: String): Child? {
        val parts = segments(relative)
        var parent = root(tree)
        var current: Child? = null
        for ((index, part) in parts.withIndex()) {
            val found = children(tree, parent, cached = true).firstOrNull { it.name == part } ?: return null
            if (index < parts.lastIndex && !found.isDirectory) return null
            current = found
            parent = found.uri
        }
        return current
    }

    private fun ensure(tree: Uri, parts: List<String>): Uri {
        var parent = root(tree)
        for (part in parts) {
            val existing = children(tree, parent, cached = true).firstOrNull { it.name == part }
            if (existing != null) {
                if (!existing.isDirectory) error("A file with the same name blocks this folder")
                parent = existing.uri
            } else {
                val created = DocumentsContract.createDocument(
                    resolver,
                    parent,
                    DocumentsContract.Document.MIME_TYPE_DIR,
                    part,
                ) ?: error("Unable to create folder")
                invalidateParent(tree, parent)
                parent = created
            }
        }
        return parent
    }

    private fun findChild(tree: Uri, parent: Uri, name: String): Child? {
        return children(tree, parent, cached = true).firstOrNull { it.name == name }
    }

    private fun deleteNamed(tree: Uri, parent: Uri, name: String) {
        val child = findChild(tree, parent, name) ?: return
        deleteRec(tree, child)
    }

    private fun deleteRec(tree: Uri, node: Child) {
        val wasDir = node.isDirectory
        if (wasDir) {
            // Standard Android SAF providers (including ExternalStorageProvider)
            // delete directories recursively in a single IPC call. Avoid walking
            // thousands of children one-by-one on the serial SAF queue unless the
            // provider explicitly refuses deleting a non-empty folder.
            val deletedDirectly = try {
                DocumentsContract.deleteDocument(resolver, node.uri)
            } catch (_: Exception) {
                false
            }
            if (deletedDirectly) {
                invalidateCache()
                return
            }
            for (child in children(tree, node.uri)) deleteRecNoInvalidate(tree, child)
            DocumentsContract.deleteDocument(resolver, node.uri)
            invalidateCache()
            return
        }
        DocumentsContract.deleteDocument(resolver, node.uri)
        invalidateParent(tree, node.parent)
    }

    private fun deleteRecNoInvalidate(tree: Uri, node: Child) {
        if (node.isDirectory) {
            for (child in children(tree, node.uri)) deleteRecNoInvalidate(tree, child)
        }
        DocumentsContract.deleteDocument(resolver, node.uri)
    }

    private fun shouldSkipRecoveryDir(relPath: String, name: String): Boolean {
        if (name == "assets") return true
        return relPath == ".recording/kb" ||
            relPath == ".recording/knowledge" ||
            relPath == ".recording/trash" ||
            relPath == ".recording/locks" ||
            relPath == ".recording/cache" ||
            relPath == ".recording/originals" ||
            relPath == ".recording/knowledge/originals" ||
            relPath == ".recording/knowledge/index" ||
            relPath == ".recording/recordings/audio"
    }

    private fun walkRecoveryParents(
        tree: Uri,
        parent: Uri,
        relPrefix: String,
        dirtyParents: MutableList<Uri>,
    ) {
        val entries = children(tree, parent, cached = true)
        if (entries.any {
                !it.isDirectory && (
                    it.name.endsWith(".tmp") ||
                        it.name.endsWith(".bak") ||
                        it.name.endsWith(".tmp.json", ignoreCase = true) ||
                        it.name.endsWith(".bak.json", ignoreCase = true)
                )
            }
        ) {
            dirtyParents.add(parent)
        }
        for (child in entries) {
            if (!child.isDirectory) continue
            val childRel = if (relPrefix.isEmpty()) child.name else "$relPrefix/${child.name}"
            if (shouldSkipRecoveryDir(childRel, child.name)) continue
            walkRecoveryParents(tree, child.uri, childRel, dirtyParents)
        }
    }

    private fun children(tree: Uri, parent: Uri, cached: Boolean = false): List<Child> {
        val key = cacheKey(tree, parent)
        val now = android.os.SystemClock.elapsedRealtime()
        if (cached) lookupCache[key]?.let { if (now - it.first < 5000L) return it.second }
        val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(
            tree,
            DocumentsContract.getDocumentId(parent),
        )
        val result = mutableListOf<Child>()
        resolver.query(
            childrenUri,
            arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
                DocumentsContract.Document.COLUMN_LAST_MODIFIED,
                DocumentsContract.Document.COLUMN_SIZE,
            ),
            null,
            null,
            null,
        )?.use { cursor ->
            check(!cursor.extras.getBoolean(DocumentsContract.EXTRA_LOADING, false)) {
                "The folder is still loading. Retry sync."
            }
            val idCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
            val nameCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
            val mimeCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
            val modifiedCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
            val sizeCol = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
            check(idCol >= 0 && nameCol >= 0 && mimeCol >= 0) {
                "Incomplete folder listing"
            }
            while (cursor.moveToNext()) {
                val name = cursor.getString(nameCol) ?: continue
                val id = cursor.getString(idCol) ?: continue
                val mime = if (mimeCol < 0 || cursor.isNull(mimeCol)) null else cursor.getString(mimeCol)
                val modified = if (modifiedCol < 0 || cursor.isNull(modifiedCol)) 0L else cursor.getLong(modifiedCol)
                val isDir = mime == DocumentsContract.Document.MIME_TYPE_DIR
                val size = if (isDir || sizeCol < 0 || cursor.isNull(sizeCol)) null else cursor.getLong(sizeCol)
                result.add(
                    Child(
                        parent = parent,
                        name = name,
                        uri = DocumentsContract.buildDocumentUriUsingTree(tree, id),
                        isDirectory = isDir,
                        modified = modified,
                        size = size,
                    ),
                )
            }
        } ?: error("Unable to list the selected folder")
        if (lookupCache.size >= 128 && !lookupCache.containsKey(key)) lookupCache.remove(lookupCache.keys.first())
        lookupCache[key] = Pair(now, result)
        return result
    }

    private fun segments(relative: String): List<String> {
        val normalized = relative.replace('\\', '/').replace(Regex("/+"), "/")
        if (normalized.startsWith("/") || normalized.split("/").any { it == "." || it == ".." }) error("Invalid path")
        if (normalized.isEmpty()) return emptyList()
        return normalized.split("/").filter { it.isNotEmpty() }
    }

    private fun mimeFor(name: String): String {
        val ext = name.substringAfterLast('.', "").lowercase()
        return when (ext) {
            "md", "markdown" -> "text/markdown"
            "txt" -> "text/plain"
            "json" -> "application/json"
            "pdf" -> "application/pdf"
            "docx" -> "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
            else -> MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "application/octet-stream"
        }
    }

    private data class Child(
        val parent: Uri,
        val name: String,
        val uri: Uri,
        val isDirectory: Boolean,
        val modified: Long,
        val size: Long? = null,
    )

    companion object {
        const val SAF_TRANSFER_DIR_NAME = "saf-transfer"
        const val DEFAULT_INLINE_READ_LIMIT_BYTES = 2L * 1024 * 1024
        const val MAX_INLINE_READ_LIMIT_BYTES = 8L * 1024 * 1024
        const val MAX_STREAM_TRANSFER_BYTES = 512L * 1024 * 1024
        const val STREAM_BUFFER_BYTES = 64 * 1024
        private const val STALE_TRANSFER_AGE_MS = 30L * 60L * 1000L
        private const val SWEEP_INTERVAL_MS = 5L * 60L * 1000L

        fun labelOf(uri: Uri): String {
            val id = runCatching { DocumentsContract.getTreeDocumentId(uri) }.getOrNull() ?: return "Selected folder"
            val path = id.substringAfter(':', id).trim('/')
            return if (path.isEmpty()) "Selected folder" else path
        }

        fun documentsInitialUri(): Uri {
            return DocumentsContract.buildDocumentUri(
                "com.android.externalstorage.documents",
                "primary:Documents",
            )
        }

        fun sameTree(left: Uri, right: Uri): Boolean {
            if (left == right || left.toString() == right.toString()) return true
            return try {
                left.authority == right.authority &&
                    DocumentsContract.getTreeDocumentId(left) == DocumentsContract.getTreeDocumentId(right)
            } catch (_: Exception) {
                false
            }
        }
    }
}
