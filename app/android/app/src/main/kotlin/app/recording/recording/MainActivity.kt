package app.recording.recording

import android.app.Activity
import android.app.ActivityManager
import android.app.NotificationManager
import android.content.ComponentCallbacks2
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.content.Context
import android.content.Intent
import android.provider.DocumentsContract
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.graphics.Bitmap
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.net.http.SslError
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Message
import android.view.ActionMode
import android.view.Display
import android.view.KeyEvent
import android.view.Menu
import android.view.MenuInflater
import android.view.MenuItem
import android.widget.PopupMenu
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.inputmethod.InputMethodManager
import android.webkit.ClientCertRequest
import android.webkit.HttpAuthHandler
import android.webkit.MimeTypeMap
import android.webkit.RenderProcessGoneDetail
import android.webkit.SslErrorHandler
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.security.KeyStore
import java.util.Collections
import java.util.WeakHashMap
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

class MainActivity : FlutterActivity() {
    private var pendingPick: MethodChannel.Result? = null
    private lateinit var scans: ScanBridge
    private var phoneAgent: PhoneAgentBridge? = null
    private var systemChannel: MethodChannel? = null
    private val notificationRequests = mutableListOf<MethodChannel.Result>()
    private var pendingRestoreWebViewIme = false
    private var activeActionMode: ActionMode? = null
    private var suppressActionModeUntilMs = 0L
    private var customWebViewSelectionMenuEnabled = false
    private var editorWebViewHasSelection = false
    private var displayManager: DisplayManager? = null
    private var displayListener: DisplayManager.DisplayListener? = null
    private var targetPeakRefreshRate: Float = 60f
    private val boundSurfaceHolders =
        Collections.newSetFromMap(WeakHashMap<SurfaceHolder, Boolean>())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val saf = SafStore(this)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        if (::scans.isInitialized) {
            runCatching { scans.dispose() }
        }
        scans = ScanBridge(this)
        phoneAgent?.dispose()
        val agent = PhoneAgentBridge(this)
        phoneAgent = agent
        MethodChannel(messenger, "app.recording/phone_agent")
            .setMethodCallHandler(agent::handle)
        MethodChannel(messenger, "app.recording/scan", StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
            .setMethodCallHandler(scans::handle)
        // Serial background queue keeps SAF provider I/O off Android's UI thread
        // while preserving atomic write/move ordering. Picker UI stays on main.
        MethodChannel(messenger, "app.recording/saf", StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
            .setMethodCallHandler { call, result ->
                if (call.method == "pick") {
                    runOnUiThread {
                        try {
                            launchTreePicker(result)
                        } catch (error: Exception) { result.error("saf", error.message, null) }
                    }
                    return@setMethodCallHandler
                }
                val fullFlush = call.method in setOf("recover", "release", "status")
                if (fullFlush) saf.invalidateCache()
                try {
                    when (call.method) {
                        "pick" -> launchTreePicker(result)
                        "status" -> result.success(saf.status(call.argument<String>("uri") ?: ""))
                        "release" -> {
                            saf.release(call.argument<String>("uri") ?: "")
                            result.success(null)
                        }
                        "list" -> result.success(saf.list(call.argument("uri") ?: "", call.argument("relative") ?: ""))
                        "exists" -> result.success(saf.exists(call.argument("uri") ?: "", call.argument("relative") ?: ""))
                        "read" -> result.success(saf.read(call.argument("uri") ?: "", call.argument("relative") ?: ""))
                        "readSmart" -> {
                            val uri = call.argument<String>("uri") ?: ""
                            val relative = call.argument<String>("relative") ?: ""
                            val inlineLimit = (call.argument<Number>("inlineLimitBytes"))?.toLong()
                                ?: SafStore.DEFAULT_INLINE_READ_LIMIT_BYTES
                            val payload = saf.readStreamed(uri, relative, inlineLimit)
                            try {
                                result.success(payload)
                            } catch (_: OutOfMemoryError) {
                                // StandardMethodCodec may still OOM while encoding an inline ByteArray under
                                // severe heap fragmentation; degrade to a 64 KB streamed temp file path.
                                saf.invalidateCache()
                                val fallbackPath = saf.readToTemp(uri, relative)
                                result.success(mapOf("mode" to "file", "path" to fallbackPath))
                            }
                        }
                        "readToTemp" -> {
                            result.success(
                                saf.readToTemp(
                                    call.argument("uri") ?: "",
                                    call.argument("relative") ?: "",
                                ),
                            )
                        }
                        "prepareWriteTemp" -> result.success(saf.prepareWriteTemp())
                        "writeFromTemp" -> {
                            saf.writeFromTemp(
                                call.argument("uri") ?: "",
                                call.argument("relative") ?: "",
                                call.argument("path") ?: "",
                            )
                            result.success(null)
                        }
                        "write" -> {
                            val bytes = call.argument<ByteArray>("bytes") ?: ByteArray(0)
                            saf.write(call.argument("uri") ?: "", call.argument("relative") ?: "", bytes)
                            result.success(null)
                        }
                        "writeNewBatch" -> {
                            val rawFiles = call.argument<List<*>>("files") ?: emptyList<Any?>()
                            val files = rawFiles.mapNotNull { item ->
                                (item as? Map<*, *>)?.entries?.associate { e -> e.key.toString() to e.value }
                            }
                            saf.writeNewBatch(
                                call.argument("uri") ?: "",
                                call.argument("relative") ?: "",
                                files,
                            )
                            result.success(null)
                        }
                        "copyPdfFromLocal" -> {
                            saf.copyPdfFromLocal(call.argument("uri") ?: "", call.argument("relative") ?: "", call.argument("path") ?: "")
                            result.success(null)
                        }
                        "copyPdfToLocal" -> {
                            saf.copyPdfToLocal(call.argument("uri") ?: "", call.argument("relative") ?: "", call.argument("path") ?: "")
                            result.success(null)
                        }
                        "delete" -> {
                            saf.delete(call.argument("uri") ?: "", call.argument("relative") ?: "")
                            result.success(null)
                        }
                        "move" -> {
                            saf.move(call.argument("uri") ?: "", call.argument("relative") ?: "", call.argument("target") ?: "")
                            result.success(null)
                        }
                        "ensureDir" -> {
                            saf.ensureDir(call.argument("uri") ?: "", call.argument("relative") ?: "")
                            result.success(null)
                        }
                        "recover" -> {
                            saf.recover(call.argument("uri") ?: "")
                            result.success(null)
                        }
                        "open" -> {
                            saf.open(call.argument("uri") ?: "", call.argument("relative") ?: "")
                            result.success(true)
                        }
                        else -> result.notImplemented()
                    }
                } catch (error: SecurityException) {
                    saf.invalidateCache()
                    result.error("saf", "No permission to access this folder", null)
                } catch (_: OutOfMemoryError) {
                    saf.invalidateCache()
                    result.error("saf_oom", "File is too large for available memory", null)
                } catch (error: Exception) {
                    saf.invalidateCache()
                    result.error("saf", error.message, null)
                } finally {
                    if (fullFlush) saf.invalidateCache()
                }
            }
        MethodChannel(messenger, "app.recording/secrets", StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue())
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "read" -> result.success(readSecret(call.argument<String>("slot")))
                        "write" -> {
                            writeSecret(
                                call.argument<String>("value") ?: "",
                                call.argument<String>("slot"),
                            )
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (error: Exception) {
                    result.error("secret", error.message, null)
                }
            }
        val sysChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.recording/system")
        systemChannel = sysChannel
        sysChannel
            .setMethodCallHandler { call, result ->
                if (call.method == "isLowRamDevice") {
                    val manager = getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
                    result.success(manager?.isLowRamDevice ?: false)
                    return@setMethodCallHandler
                }
                if (call.method == "memoryInfo") {
                    try {
                        val manager = getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
                        val info = ActivityManager.MemoryInfo()
                        manager?.getMemoryInfo(info)
                        result.success(
                            mapOf(
                                "availMem" to info.availMem,
                                "totalMem" to info.totalMem,
                                "threshold" to info.threshold,
                                "lowMemory" to info.lowMemory,
                                "isLowRamDevice" to (manager?.isLowRamDevice ?: false),
                            ),
                        )
                    } catch (_: Exception) {
                        result.success(emptyMap<String, Any>())
                    }
                    return@setMethodCallHandler
                }
                if (call.method == "installWebViewCrashGuard") {
                    result.success(installWebViewCrashGuardNow())
                    return@setMethodCallHandler
                }
                if (call.method == "displayInfo") {
                    result.success(buildDisplayInfo())
                    return@setMethodCallHandler
                }
                if (call.method == "enableMaxRefreshRate") {
                    applyPreferredHighRefreshRate()
                    result.success(buildDisplayInfo())
                    return@setMethodCallHandler
                }
                if (call.method == "setWindowDarkMode") {
                    result.success(true)
                    return@setMethodCallHandler
                }
                if (call.method == "showWebViewSoftInput") {
                    pendingRestoreWebViewIme = true
                    result.success(runCatching { restoreWebViewSoftInputNow() }.getOrDefault(false))
                    return@setMethodCallHandler
                }
                if (call.method == "cancelWebViewSoftInput") {
                    pendingRestoreWebViewIme = false
                    result.success(true)
                    return@setMethodCallHandler
                }
                if (call.method == "clearWebViewFocus") {
                    runCatching { dismissWebViewSelectionNow(hideKeyboard = false) }
                    result.success(true)
                    return@setMethodCallHandler
                }
                if (call.method == "dismissWebViewSelection") {
                    val hideKeyboard = call.argument<Boolean>("hideKeyboard") ?: true
                    runCatching { dismissWebViewSelectionNow(hideKeyboard = hideKeyboard) }
                    result.success(true)
                    return@setMethodCallHandler
                }
                if (call.method == "setWebViewSelectionMenuGuard") {
                    customWebViewSelectionMenuEnabled =
                        call.argument<Boolean>("enabled") ?: false
                    editorWebViewHasSelection =
                        call.argument<Boolean>("hasSelection") ?: false
                    result.success(true)
                    return@setMethodCallHandler
                }
                if (call.method != "open") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                if (path.isNullOrEmpty()) {
                    result.error("arg", "missing path", null)
                    return@setMethodCallHandler
                }
                try {
                    val file = File(path)
                    val mime = MimeTypeMap.getSingleton()
                        .getMimeTypeFromExtension(file.extension.lowercase()) ?: "*/*"
                    val uri = FileProvider.getUriForFile(
                        this,
                        "${applicationContext.packageName}.fileprovider",
                        file,
                    )
                    val view = Intent(Intent.ACTION_VIEW)
                        .setDataAndType(uri, mime)
                        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    startActivity(Intent.createChooser(view, "Open"))
                    result.success(true)
                } catch (error: Exception) {
                    result.error("open", error.message, null)
                }
            }
        MethodChannel(messenger, "app.recording/focuswork")
            .setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "permission" -> {
                            if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                                notificationRequests.add(result)
                                if (notificationRequests.size == 1) requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 8701)
                            } else result.success(true)
                        }
                        "settings" -> {
                            val manager = getSystemService(NotificationManager::class.java)
                            val settingsIntent = if (!manager.areNotificationsEnabled() && Build.VERSION.SDK_INT >= 26) {
                                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                            } else if (!(getSystemService(POWER_SERVICE) as PowerManager).isIgnoringBatteryOptimizations(packageName)) {
                                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName"))
                            } else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
                            startActivity(settingsIntent)
                            result.success(true)
                        }
                        "sync" -> {
                            FocusForegroundService.sync(applicationContext, call.arguments as? Map<*, *> ?: emptyMap<Any, Any>())
                            result.success(true)
                        }
                        else -> result.notImplemented()
                    }
                } catch (error: Exception) {
                    notificationRequests.remove(result)
                    result.error("focus", "Focus notification is unavailable", null)
                }
            }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        registerDisplayListener()
        applyPreferredHighRefreshRate()
    }

    override fun onResume() {
        super.onResume()
        applyPreferredHighRefreshRate()
    }

    override fun onFlutterUiDisplayed() {
        super.onFlutterUiDisplayed()
        applyPreferredHighRefreshRate()
        notifyDisplayChanged()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus && !isFinishing && !isDestroyed) {
            applyPreferredHighRefreshRate()
            runCatching { installWebViewCrashGuardNow() }
            if (pendingRestoreWebViewIme) {
                window?.decorView?.postDelayed({
                    if (!isFinishing && !isDestroyed && pendingRestoreWebViewIme && hasWindowFocus()) {
                        runCatching { restoreWebViewSoftInputNow() }
                        pendingRestoreWebViewIme = false
                    }
                }, 60L)
            }
        }
    }

    private class SilentWebViewActionMode(
        private val callback: ActionMode.Callback,
        private val backingMenu: Menu,
        private val inflater: MenuInflater,
        private val onFinished: (ActionMode) -> Unit,
    ) : ActionMode() {
        private var finished = false
        private var modeTitle: CharSequence? = null
        private var modeSubtitle: CharSequence? = null
        private var modeCustomView: View? = null

        init {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                type = TYPE_FLOATING
            }
        }

        override fun setTitle(title: CharSequence?) {
            modeTitle = title
        }

        override fun setTitle(resId: Int) {
            modeTitle = null
        }

        override fun setSubtitle(subtitle: CharSequence?) {
            modeSubtitle = subtitle
        }

        override fun setSubtitle(resId: Int) {
            modeSubtitle = null
        }

        override fun setCustomView(view: View?) {
            modeCustomView = view
        }

        override fun invalidate() {
            if (finished) return
            runCatching {
                callback.onPrepareActionMode(this, backingMenu)
                backingMenu.clear()
            }
        }

        override fun finish() {
            if (finished) return
            finished = true
            runCatching { callback.onDestroyActionMode(this) }
            onFinished(this)
        }

        override fun getMenu(): Menu = backingMenu

        override fun getTitle(): CharSequence? = modeTitle

        override fun getSubtitle(): CharSequence? = modeSubtitle

        override fun getCustomView(): View? = modeCustomView

        override fun getMenuInflater(): MenuInflater = inflater
    }

    private fun menuHasSelectionActions(menu: Menu?): Boolean {
        if (menu == null) return false
        for (i in 0 until menu.size()) {
            val item = menu.getItem(i)
            val id = item.itemId
            if (id == android.R.id.copy || id == android.R.id.cut) {
                return true
            }
            val title = item.title?.toString()?.trim()?.lowercase() ?: ""
            if (title == "copy" || title == "cut" || title == "复制" || title == "剪切") {
                return true
            }
        }
        return false
    }

    private fun isWebViewSelectionCallback(callback: ActionMode.Callback): Boolean {
        val cls = callback.javaClass.name.lowercase()
        if (cls.contains("chromium") || cls.contains("webkit") || cls.contains("webview")) {
            return true
        }
        return isVisibleWebViewFocused()
    }

    override fun onWindowStartingActionMode(
        callback: ActionMode.Callback?,
        type: Int,
    ): ActionMode? {
        if (callback != null &&
            type == ActionMode.TYPE_FLOATING &&
            customWebViewSelectionMenuEnabled &&
            isWebViewSelectionCallback(callback)
        ) {
            val anchorView = window?.decorView ?: findViewById<View>(android.R.id.content)
            if (anchorView != null) {
                val probeMenu = PopupMenu(this, anchorView).menu
                val silentMode = SilentWebViewActionMode(
                    callback = callback,
                    backingMenu = probeMenu,
                    inflater = menuInflater,
                    onFinished = { finishedMode ->
                        if (activeActionMode === finishedMode) {
                            activeActionMode = null
                        }
                    },
                )
                val created = runCatching {
                    callback.onCreateActionMode(silentMode, probeMenu)
                }.getOrDefault(false)
                if (created) {
                    runCatching { callback.onPrepareActionMode(silentMode, probeMenu) }
                    val isSelection = editorWebViewHasSelection || menuHasSelectionActions(probeMenu)
                    if (isSelection) {
                        probeMenu.clear()
                        activeActionMode = silentMode
                        // Returning a non-null ActionMode stops DecorView from spawning the
                        // native floating toolbar (ColorOS / HyperOS / OneUI / AOSP) while
                        // keeping Chromium's native text selection & teardrop handles intact.
                        return silentMode
                    }
                }
            }
        }
        return super.onWindowStartingActionMode(callback, type)
    }

    private fun isVisibleWebViewFocused(): Boolean {
        val webView = findVisibleWebView(window?.decorView) ?: return false
        return webView.hasFocus()
    }

    override fun onActionModeStarted(mode: ActionMode?) {
        super.onActionModeStarted(mode)
        if (SystemClock.uptimeMillis() < suppressActionModeUntilMs) {
            try {
                mode?.finish()
            } catch (_: Exception) {
                // Ignore if already dismissed.
            }
            activeActionMode = null
            return
        }
        activeActionMode = mode
    }

    override fun onActionModeFinished(mode: ActionMode?) {
        super.onActionModeFinished(mode)
        if (activeActionMode === mode) {
            activeActionMode = null
        }
    }

    override fun onStop() {
        pendingRestoreWebViewIme = false
        suppressActionModeUntilMs = 0L
        finishActiveActionMode()
        super.onStop()
    }

    private fun finishActiveActionMode() {
        val mode = activeActionMode
        activeActionMode = null
        try {
            mode?.finish()
        } catch (_: Exception) {
            // Ignore if the system has already torn down this ActionMode.
        }
    }

    private fun dismissWebViewSelectionNow(hideKeyboard: Boolean) {
        pendingRestoreWebViewIme = false
        suppressActionModeUntilMs = SystemClock.uptimeMillis() + 500L
        finishActiveActionMode()
        val webView = findVisibleWebView(window?.decorView)
        webView?.clearFocus()
        val decor = window?.decorView
        if (hideKeyboard) {
            val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
            val token = webView?.windowToken ?: currentFocus?.windowToken ?: decor?.windowToken
            if (token != null) {
                imm?.hideSoftInputFromWindow(token, 0)
            }
            if (Build.VERSION.SDK_INT >= 30) {
                decor?.windowInsetsController?.hide(WindowInsets.Type.ime())
            }
        }
        // Sweep once more on the next UI message turn so OEM floating
        // ActionModes (e.g. ColorOS/OriginOS/MIUI) cannot reappear over a dialog.
        decor?.post {
            if (isFinishing || isDestroyed) return@post
            finishActiveActionMode()
            if (hideKeyboard && webView != null && webView.isAttachedToWindow && webView.hasFocus()) {
                runCatching { webView.clearFocus() }
            }
        }
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_MODERATE ||
            level == ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN
        ) {
            runOnUiThread {
                try {
                    systemChannel?.invokeMethod("onTrimMemory", level)
                } catch (_: Exception) {
                    // Engine may already be detached.
                }
            }
        }
    }

    private fun findVisibleWebView(root: View?): WebView? {
        if (root == null || root.visibility != View.VISIBLE) return null
        if (root is WebView && root.isAttachedToWindow) return root
        if (root is ViewGroup) {
            for (i in 0 until root.childCount) {
                val found = findVisibleWebView(root.getChildAt(i))
                if (found != null) return found
            }
        }
        return null
    }

    private fun installWebViewCrashGuardNow(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || isFinishing || isDestroyed) return false
        val webView = findVisibleWebView(window?.decorView) ?: return false
        return try {
            val current = webView.webViewClient
            if (current is CrashSafeWebViewClient) {
                true
            } else {
                webView.webViewClient = CrashSafeWebViewClient(current) { failedView, didCrash ->
                    runOnUiThread {
                        runCatching {
                            (failedView.parent as? ViewGroup)?.removeView(failedView)
                            failedView.destroy()
                        }
                        if (!isFinishing && !isDestroyed) {
                            runCatching {
                                systemChannel?.invokeMethod(
                                    "onWebViewRenderProcessGone",
                                    mapOf("didCrash" to didCrash),
                                )
                            }
                        }
                    }
                }
                true
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun restoreWebViewSoftInputNow(): Boolean {
        if (isFinishing || isDestroyed) return false
        val webView = findVisibleWebView(window?.decorView) ?: return false
        runCatching { installWebViewCrashGuardNow() }
        webView.isFocusable = true
        webView.isFocusableInTouchMode = true
        webView.requestFocus()
        val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
        val shown = imm?.showSoftInput(webView, InputMethodManager.SHOW_IMPLICIT) ?: false
        if (Build.VERSION.SDK_INT >= 30) {
            runCatching { webView.windowInsetsController?.show(WindowInsets.Type.ime()) }
        }
        if (hasWindowFocus()) {
            webView.postDelayed({
                if (!isFinishing && !isDestroyed && pendingRestoreWebViewIme && hasWindowFocus() && webView.isAttachedToWindow) {
                    val imeAlreadyVisible = Build.VERSION.SDK_INT >= 30 &&
                        (webView.rootWindowInsets?.isVisible(WindowInsets.Type.ime()) == true)
                    if (!imeAlreadyVisible || !webView.hasFocus()) {
                        runCatching {
                            if (!webView.hasFocus()) webView.requestFocus()
                            imm?.showSoftInput(webView, InputMethodManager.SHOW_IMPLICIT)
                            if (Build.VERSION.SDK_INT >= 30) {
                                webView.windowInsetsController?.show(WindowInsets.Type.ime())
                            }
                        }
                    }
                    pendingRestoreWebViewIme = false
                }
            }, 130L)
        }
        return shown || Build.VERSION.SDK_INT >= 30
    }

    private fun currentDisplayCompat(): Display? {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                this.display
            } else {
                @Suppress("DEPRECATION")
                windowManager?.defaultDisplay
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun resolveBestDisplayMode(screen: Display): Display.Mode? {
        val current = screen.mode
        val modes = screen.supportedModes
        if (modes.isNullOrEmpty()) return current
        val sameResolutionBest = if (current != null) {
            modes
                .filter {
                    it.physicalWidth == current.physicalWidth &&
                        it.physicalHeight == current.physicalHeight
                }
                .maxByOrNull { it.refreshRate }
        } else {
            null
        }
        return sameResolutionBest ?: modes.maxByOrNull { it.refreshRate } ?: current
    }

    private fun buildDisplayInfo(): Map<String, Any?> {
        return try {
            val screen = currentDisplayCompat()
            val currentMode = screen?.mode
            val bestMode = screen?.let { resolveBestDisplayMode(it) }
            val currentHz = screen?.refreshRate?.toDouble()
                ?: currentMode?.refreshRate?.toDouble()
                ?: 60.0
            val maxHz = maxOf(currentHz, bestMode?.refreshRate?.toDouble() ?: currentHz)
            val supportedHz = (screen?.supportedModes
                ?.filter { mode ->
                    currentMode == null ||
                        (mode.physicalWidth == currentMode.physicalWidth &&
                            mode.physicalHeight == currentMode.physicalHeight)
                }
                ?.map { it.refreshRate.toDouble() }
                ?.distinct()
                ?.sortedDescending()
                ?: listOf(currentHz))
            mapOf(
                "currentHz" to currentHz,
                "maxHz" to maxHz,
                "supportedHz" to supportedHz,
                "requestedMode" to (window?.attributes?.preferredDisplayModeId ?: 0),
                "width" to (currentMode?.physicalWidth ?: 0),
                "height" to (currentMode?.physicalHeight ?: 0),
                "platform" to "android",
            )
        } catch (_: Exception) {
            mapOf(
                "currentHz" to 60.0,
                "maxHz" to 60.0,
                "supportedHz" to listOf(60.0),
                "requestedMode" to 0,
                "platform" to "android",
            )
        }
    }

    private fun notifyDisplayChanged() {
        if (isFinishing || isDestroyed) return
        runOnUiThread {
            if (!isFinishing && !isDestroyed) {
                runCatching { systemChannel?.invokeMethod("onDisplayChanged", buildDisplayInfo()) }
            }
        }
    }

    private fun registerDisplayListener() {
        val dm = getSystemService(Context.DISPLAY_SERVICE) as? DisplayManager ?: return
        displayManager = dm
        if (displayListener != null) return
        val listener = object : DisplayManager.DisplayListener {
            override fun onDisplayAdded(displayId: Int) {}
            override fun onDisplayRemoved(displayId: Int) {}
            override fun onDisplayChanged(displayId: Int) {
                if (isFinishing || isDestroyed) return
                val activeId = currentDisplayCompat()?.displayId
                if (activeId == null || activeId == displayId) {
                    applySurfaceFrameRates(targetPeakRefreshRate)
                    notifyDisplayChanged()
                }
            }
        }
        displayListener = listener
        runCatching { dm.registerDisplayListener(listener, Handler(Looper.getMainLooper())) }
    }

    private fun disableArrPowerSavingsThrottling() {
        if (Build.VERSION.SDK_INT < 35) return
        try {
            val win = window ?: return
            val method = win.javaClass.getMethod(
                "setFrameRatePowerSavingsBalanced",
                Boolean::class.javaPrimitiveType,
            )
            method.invoke(win, false)
        } catch (_: Exception) {
            // Optional API on Android 15+.
        }
    }

    private fun applyPreferredHighRefreshRate() {
        if (isFinishing || isDestroyed) return
        try {
            val screen = currentDisplayCompat() ?: return
            val best = resolveBestDisplayMode(screen) ?: return
            targetPeakRefreshRate = best.refreshRate
            disableArrPowerSavingsThrottling()
            if (best.refreshRate > 60f) {
                val win = window ?: return
                val attrs = win.attributes
                if (attrs.preferredDisplayModeId != best.modeId ||
                    attrs.preferredRefreshRate != best.refreshRate
                ) {
                    attrs.preferredDisplayModeId = best.modeId
                    attrs.preferredRefreshRate = best.refreshRate
                    win.attributes = attrs
                }
                applySurfaceFrameRates(best.refreshRate)
                win.decorView.post {
                    if (!isFinishing && !isDestroyed) {
                        applySurfaceFrameRates(best.refreshRate)
                    }
                }
            }
        } catch (_: Exception) {
            // Ignore display-mode update rejections on OEM ROMs during window teardown.
        }
    }

    private fun applySurfaceFrameRates(targetHz: Float) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || targetHz <= 60f) return
        val root = window?.decorView ?: return
        applySurfaceFrameRatesRecursive(root, targetHz)
    }

    private fun applySurfaceFrameRatesRecursive(view: View, targetHz: Float) {
        if (view is SurfaceView) {
            val holder = view.holder
            applyFrameRateToSurface(holder.surface, targetHz)
            if (boundSurfaceHolders.add(holder)) {
                holder.addCallback(object : SurfaceHolder.Callback {
                    override fun surfaceCreated(h: SurfaceHolder) {
                        applyFrameRateToSurface(h.surface, targetPeakRefreshRate)
                    }

                    override fun surfaceChanged(
                        h: SurfaceHolder,
                        format: Int,
                        width: Int,
                        height: Int,
                    ) {
                        applyFrameRateToSurface(h.surface, targetPeakRefreshRate)
                    }

                    override fun surfaceDestroyed(h: SurfaceHolder) {}
                })
            }
        } else if (view is ViewGroup) {
            for (i in 0 until view.childCount) {
                applySurfaceFrameRatesRecursive(view.getChildAt(i), targetHz)
            }
        }
    }

    private fun applyFrameRateToSurface(surface: Surface?, targetHz: Float) {
        if (surface == null || !surface.isValid || targetHz <= 60f) return
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                surface.setFrameRate(
                    targetHz,
                    Surface.FRAME_RATE_COMPATIBILITY_FIXED_SOURCE,
                    Surface.CHANGE_FRAME_RATE_ALWAYS,
                )
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                surface.setFrameRate(
                    targetHz,
                    Surface.FRAME_RATE_COMPATIBILITY_DEFAULT,
                )
            }
        } catch (_: Exception) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    surface.setFrameRate(
                        targetHz,
                        Surface.FRAME_RATE_COMPATIBILITY_DEFAULT,
                    )
                }
            } catch (_: Exception) {}
        }
    }

    override fun onDestroy() {
        displayListener?.let { listener ->
            runCatching { displayManager?.unregisterDisplayListener(listener) }
        }
        displayListener = null
        displayManager = null
        systemChannel = null
        phoneAgent?.dispose()
        phoneAgent = null
        if (::scans.isInitialized) scans.dispose()
        notificationRequests.toList().forEach { req -> runCatching { req.success(false) } }
        notificationRequests.clear()
        super.onDestroy()
    }

    private fun launchTreePicker(result: MethodChannel.Result) {
        if (pendingPick != null) {
            result.error("saf", "Choosing folder", null)
            return
        }
        pendingPick = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(
                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                    Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                    Intent.FLAG_GRANT_PREFIX_URI_PERMISSION,
            )
            putExtra(DocumentsContract.EXTRA_INITIAL_URI, SafStore.documentsInitialUri())
        }
        try {
            startActivityForResult(intent, requestPickTree)
        } catch (error: Exception) {
            pendingPick = null
            result.error("saf", error.message ?: "Unable to open folder picker", null)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (requestCode == 8701) {
            val granted = grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED
            notificationRequests.toList().forEach { it.success(granted) }
            notificationRequests.clear()
            return
        }
        if (phoneAgent?.onRequestPermissionsResult(requestCode, grantResults) == true) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (::scans.isInitialized && scans.activityResult(requestCode, resultCode, data)) return
        if (requestCode != requestPickTree) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val pending = pendingPick
        pendingPick = null
        if (pending == null) return
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null || data == null) {
            pending.success(null)
            return
        }
        try {
            val granted = data.flags and (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            val flags = if (granted != 0) {
                granted
            } else {
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            }
            contentResolver.takePersistableUriPermission(uri, flags)
            pending.success(mapOf("uri" to uri.toString(), "label" to SafStore.labelOf(uri)))
        } catch (error: Exception) {
            pending.error("saf", error.message ?: "Unable to save folder access grant", null)
        }
    }

    private fun prefs() = getSharedPreferences("recording_secrets", Context.MODE_PRIVATE)

    private fun secretKey(): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = keyStore.getKey(keyAlias, null) as? SecretKey
        if (existing != null) return existing
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        val spec = KeyGenParameterSpec.Builder(
            keyAlias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setRandomizedEncryptionRequired(true)
            .build()
        generator.init(spec)
        return generator.generateKey()
    }

    private fun prefKeyForSlot(slot: String?): String = when (slot) {
        null, "", "deepseek" -> "api"
        "gemini" -> "gemini_api"
        "openai" -> "openai_api"
        "claude" -> "claude_api"
        else -> "slot_" + slot.replace(Regex("[^a-zA-Z0-9_\\-]"), "_")
    }

    private fun readSecret(slot: String? = null): String? {
        val stored = prefs().getString(prefKeyForSlot(slot), null) ?: return null
        val combined = Base64.decode(stored, Base64.NO_WRAP)
        if (combined.size <= 12) return null
        val iv = combined.copyOfRange(0, 12)
        val cipherText = combined.copyOfRange(12, combined.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, secretKey(), GCMParameterSpec(128, iv))
        return cipher.doFinal(cipherText).toString(Charsets.UTF_8)
    }

    private fun writeSecret(value: String, slot: String? = null) {
        val key = prefKeyForSlot(slot)
        if (value.isEmpty()) {
            prefs().edit().remove(key).apply()
            return
        }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, secretKey())
        val iv = cipher.iv
        val encrypted = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        val combined = ByteArray(iv.size + encrypted.size)
        System.arraycopy(iv, 0, combined, 0, iv.size)
        System.arraycopy(encrypted, 0, combined, iv.size, encrypted.size)
        prefs().edit().putString(key, Base64.encodeToString(combined, Base64.NO_WRAP)).apply()
    }

    private class CrashSafeWebViewClient(
        private val delegate: WebViewClient?,
        private val onRendererGone: (WebView, Boolean) -> Unit,
    ) : WebViewClient() {
        override fun onPageStarted(view: WebView?, url: String?, favicon: Bitmap?) {
            delegate?.onPageStarted(view, url, favicon) ?: super.onPageStarted(view, url, favicon)
        }

        override fun onPageFinished(view: WebView?, url: String?) {
            delegate?.onPageFinished(view, url) ?: super.onPageFinished(view, url)
        }

        override fun onPageCommitVisible(view: WebView?, url: String?) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && delegate != null) {
                delegate.onPageCommitVisible(view, url)
            } else {
                super.onPageCommitVisible(view, url)
            }
        }

        override fun onLoadResource(view: WebView?, url: String?) {
            delegate?.onLoadResource(view, url) ?: super.onLoadResource(view, url)
        }

        override fun shouldOverrideUrlLoading(view: WebView?, request: WebResourceRequest?): Boolean {
            return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && delegate != null) {
                delegate.shouldOverrideUrlLoading(view, request)
            } else {
                super.shouldOverrideUrlLoading(view, request)
            }
        }

        override fun onReceivedError(view: WebView?, request: WebResourceRequest?, error: WebResourceError?) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && delegate != null) {
                delegate.onReceivedError(view, request, error)
            } else {
                super.onReceivedError(view, request, error)
            }
        }

        override fun onReceivedHttpError(
            view: WebView?,
            request: WebResourceRequest?,
            errorResponse: WebResourceResponse?,
        ) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && delegate != null) {
                delegate.onReceivedHttpError(view, request, errorResponse)
            } else {
                super.onReceivedHttpError(view, request, errorResponse)
            }
        }

        override fun onReceivedSslError(view: WebView?, handler: SslErrorHandler?, error: SslError?) {
            delegate?.onReceivedSslError(view, handler, error) ?: super.onReceivedSslError(view, handler, error)
        }

        override fun doUpdateVisitedHistory(view: WebView?, url: String?, isReload: Boolean) {
            delegate?.doUpdateVisitedHistory(view, url, isReload) ?: super.doUpdateVisitedHistory(view, url, isReload)
        }

        override fun onReceivedHttpAuthRequest(view: WebView?, handler: HttpAuthHandler?, host: String?, realm: String?) {
            delegate?.onReceivedHttpAuthRequest(view, handler, host, realm)
                ?: super.onReceivedHttpAuthRequest(view, handler, host, realm)
        }

        override fun onFormResubmission(view: WebView?, dontResend: Message?, resend: Message?) {
            delegate?.onFormResubmission(view, dontResend, resend) ?: super.onFormResubmission(view, dontResend, resend)
        }

        override fun onReceivedClientCertRequest(view: WebView?, request: ClientCertRequest?) {
            delegate?.onReceivedClientCertRequest(view, request) ?: super.onReceivedClientCertRequest(view, request)
        }

        override fun onReceivedLoginRequest(view: WebView?, realm: String?, account: String?, args: String?) {
            delegate?.onReceivedLoginRequest(view, realm, account, args)
                ?: super.onReceivedLoginRequest(view, realm, account, args)
        }

        override fun onScaleChanged(view: WebView?, oldScale: Float, newScale: Float) {
            delegate?.onScaleChanged(view, oldScale, newScale) ?: super.onScaleChanged(view, oldScale, newScale)
        }

        override fun onUnhandledKeyEvent(view: WebView?, event: KeyEvent?) {
            delegate?.onUnhandledKeyEvent(view, event) ?: super.onUnhandledKeyEvent(view, event)
        }

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            val didCrash = try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) detail.didCrash() else false
            } catch (_: Exception) {
                false
            }
            android.util.Log.w("PureNoteWebView", "WebView render process gone (didCrash=$didCrash); recovering safely")
            onRendererGone(view, didCrash)
            return true
        }
    }

    companion object {
        private const val keyAlias = "recording_deepseek"
        private const val requestPickTree = 4101
    }
}
