package com.everlyai.everly

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.WindowInsets
import android.widget.FrameLayout
import android.widget.ProgressBar
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.FileProvider
import com.everlyai.everly.account.LoginMode
import com.everlyai.everly.account.LoginScreen
import com.everlyai.everly.data.CharacterCard
import com.everlyai.everly.data.DocumentType
import com.everlyai.everly.design.EverlyDesign
import com.everlyai.everly.profile.AdultConfirmation
import com.everlyai.everly.profile.AdultGate
import java.io.File
import java.io.IOException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class EverlyActivity : ComponentActivity() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val app get() = application as EverlyApplication
    private lateinit var design: EverlyDesign
    private lateinit var root: FrameLayout
    private lateinit var adultConfirmation: AdultConfirmation
    private var adultConfirmed: Boolean? = null
    private var currentScreen: Screen? = null
    private var loginScreen: LoginScreen? = null
    private var home: HomeScreen? = null
    private var debugGuest = false
    private var characterImportHome: HomeScreen? = null
    private var photoRequest: PhotoRequest? = null
    private var cameraFile: File? = null
    private var documentSelection: ((List<Uri>) -> Unit)? = null
    private var documentDestination: ((Uri?) -> Unit)? = null
    private val openChatDocuments = registerForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        val callback = documentSelection
        documentSelection = null
        callback?.invoke(uris.filter { it.scheme == ContentResolver.SCHEME_CONTENT })
    }
    private val createChatDocument = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val callback = documentDestination
        documentDestination = null
        callback?.invoke(result.data?.data?.takeIf { result.resultCode == RESULT_OK && it.scheme == ContentResolver.SCHEME_CONTENT })
    }
    private val selectChatPhotos = registerForActivityResult(ActivityResultContracts.GetMultipleContents()) { uris ->
        deliverPhotos(ChatPhotoSource.GALLERY, ChatPhotoSelection(uris.filter { it.scheme == ContentResolver.SCHEME_CONTENT }))
    }
    private val captureChatPhoto = registerForActivityResult(object : ActivityResultContracts.TakePicture() {
        override fun createIntent(context: Context, input: Uri): Intent = super.createIntent(context, input).apply {
            clipData = ClipData.newRawUri("Everly", input)
            addFlags(CAMERA_URI_FLAGS)
        }
    }) { captured -> finishCapture(captured) }
    private val selectCharacterFile = registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val activeHome = characterImportHome
        characterImportHome = null
        if (uri != null && activeHome != null && home === activeHome) {
            scope.launch {
                try {
                    val character = withContext(Dispatchers.IO) {
                        contentResolver.openInputStream(uri)?.use(CharacterCard::read)
                            ?: throw java.io.IOException("Could not open character card")
                    }
                    if (home === activeHome) characterEditor(activeHome, character)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (_: Exception) {
                    if (home === activeHome) activeHome.toast(R.string.invalid_card)
                }
            }
        }
    }
    private val backNavigation = object : OnBackPressedCallback(false) {
        override fun handleOnBackPressed() {
            if (home?.back() != true && currentScreen == Screen.LOGIN) app.login.mode(LoginMode.PASSWORD)
            updateBackNavigation()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        debugGuest = BuildConfig.DEBUG && savedInstanceState?.getBoolean(DEBUG_GUEST_KEY) == true
        cameraFile = savedInstanceState?.getString(CAPTURE_FILE_KEY)?.takeIf { CAPTURE_FILENAME.matches(it) }
            ?.let { File(captureDirectory(), it) }
        design = EverlyDesign(this)
        adultConfirmation = AdultConfirmation(this)
        root = FrameLayout(this).apply { background = design.background() }
        installInsets()
        setContentView(root)
        onBackPressedDispatcher.addCallback(this, backNavigation)
        render()
        scope.launch {
            adultConfirmed = withContext(Dispatchers.IO) {
                try {
                    adultConfirmation.isConfirmed()
                } catch (_: RuntimeException) {
                    false
                }
            }
            render()
        }
        scope.launch { app.session.entry.collect { render() } }
        scope.launch { app.login.state.collect { renderLogin() } }
        scope.launch { app.session.account.collect { if (!debugGuest) home?.renderAccount(it) } }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        if (BuildConfig.DEBUG && debugGuest) outState.putBoolean(DEBUG_GUEST_KEY, true)
        cameraFile?.let { outState.putString(CAPTURE_FILE_KEY, it.name) }
    }

    override fun onResume() {
        super.onResume()
        if (!debugGuest) app.session.refreshAccount()
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    private fun render() {
        val entry = app.session.entry.value
        val next = when {
            !debugGuest && entry.restoring -> Screen.LOADING
            !debugGuest && entry.session == null -> Screen.LOGIN
            adultConfirmed == null -> Screen.LOADING
            adultConfirmed == false -> Screen.ADULT
            else -> Screen.HOME
        }
        if (next != currentScreen) {
            if (currentScreen == Screen.LOGIN && (entry.session != null || debugGuest)) app.login.clear()
            currentScreen = next
            loginScreen = null
            home?.destroy()
            home = null
            val content = when (next) {
                Screen.LOADING -> FrameLayout(this).apply {
                    val spinner = ProgressBar(this@EverlyActivity).apply {
                        contentDescription = getString(R.string.restoring_session)
                    }
                    val progress = design.column().apply {
                        gravity = Gravity.CENTER_HORIZONTAL
                        addView(spinner, android.widget.LinearLayout.LayoutParams(design.dp(36), design.dp(36)))
                        if (BuildConfig.DEBUG && !debugGuest && entry.restoring) {
                            design.add(this, design.button(R.string.debug_skip_login, action = ::enterDebugGuest), top = 12)
                        }
                    }
                    addView(progress, FrameLayout.LayoutParams(-2, -2, Gravity.CENTER))
                }
                Screen.LOGIN -> LoginScreen(design, app.login, app.session::restore,
                    onDebugSkip = if (BuildConfig.DEBUG) ::enterDebugGuest else null,
                ).also { loginScreen = it }.view
                Screen.ADULT -> AdultGate(design, adultConfirmation, scope) {
                    adultConfirmed = true
                    render()
                }.view
                Screen.HOME -> HomeScreen(design, if (debugGuest) "" else entry.session?.email.orEmpty(), app,
                    if (debugGuest) app.debugLocal else app.local, scope, ::updateBackNavigation,
                    pickCharacterCard = ::pickCharacterCard,
                    pickChatPhotos = ::pickChatPhotos,
                    pickChatDocuments = ::pickChatDocuments,
                    saveChatDocument = ::saveChatDocument,
                    exitDebugGuest = if (debugGuest) ::exitDebugGuest else null,
                ).also {
                    home = it
                    if (!debugGuest) it.renderAccount(app.session.account.value)
                }.view
            }
            root.removeAllViews()
            root.addView(content, FrameLayout.LayoutParams(-1, -1))
        }
        renderLogin()
    }

    private fun enterDebugGuest() {
        if (!BuildConfig.DEBUG || debugGuest || app.login.state.value.savingSession) return
        if (currentScreen != Screen.LOGIN && currentScreen != Screen.LOADING) return
        if (app.session.entry.value.session != null) return
        debugGuest = true
        app.login.clear()
        currentScreen = null
        render()
    }

    private fun exitDebugGuest() {
        if (!BuildConfig.DEBUG || !debugGuest) return
        debugGuest = false
        currentScreen = null
        render()
    }

    private fun pickCharacterCard() {
        if (characterImportHome != null) return
        characterImportHome = home ?: return
        try {
            selectCharacterFile.launch(arrayOf("application/json", "application/octet-stream", "text/plain", "image/png"))
        } catch (_: ActivityNotFoundException) {
            characterImportHome = null
            home?.toast(R.string.operation_failed)
        }
    }

    private fun pickChatPhotos(source: ChatPhotoSource, callback: (ChatPhotoSelection) -> Unit) {
        if (photoRequest != null || cameraFile != null) {
            callback(ChatPhotoSelection(emptyList()))
            return
        }
        photoRequest = PhotoRequest(source, callback)
        try {
            if (source == ChatPhotoSource.CAMERA) {
                val directory = captureDirectory()
                if (!directory.isDirectory && !directory.mkdirs()) throw IOException("Camera cache unavailable")
                val cutoff = System.currentTimeMillis() - CAMERA_CACHE_LIFETIME_MS
                directory.listFiles()?.forEach { file ->
                    if (CAPTURE_FILENAME.matches(file.name) && file.isFile && file.lastModified() < cutoff) file.delete()
                }
                val file = File.createTempFile("capture-", ".jpg", directory)
                cameraFile = file
                captureChatPhoto.launch(captureUri(file))
            } else {
                selectChatPhotos.launch("image/*")
            }
        } catch (failure: Exception) {
            if (failure !is ActivityNotFoundException && failure !is SecurityException && failure !is IOException) throw failure
            val message = if (source == ChatPhotoSource.CAMERA) R.string.chat_camera_unavailable else R.string.operation_failed
            home?.toast(message)
            if (source == ChatPhotoSource.CAMERA) finishCapture(false)
            else deliverPhotos(source, ChatPhotoSelection(emptyList()))
        }
    }

    private fun pickChatDocuments(callback: (List<Uri>) -> Unit) {
        if (documentSelection != null) {
            callback(emptyList())
            return
        }
        documentSelection = callback
        try {
            openChatDocuments.launch((DocumentType.entries.map { it.mime } + listOf("text/*", "application/octet-stream"))
                .distinct().toTypedArray())
        } catch (_: ActivityNotFoundException) {
            documentSelection = null
            home?.toast(R.string.operation_failed)
            callback(emptyList())
        }
    }

    private fun saveChatDocument(name: String, mime: String, callback: (Uri?) -> Unit) {
        if (documentDestination != null) return
        documentDestination = callback
        try {
            createChatDocument.launch(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = mime
                putExtra(Intent.EXTRA_TITLE, name)
            })
        } catch (_: ActivityNotFoundException) {
            documentDestination = null
            home?.toast(R.string.operation_failed)
        }
    }

    private fun finishCapture(captured: Boolean) {
        val file = cameraFile
        cameraFile = null
        if (file == null) {
            deliverPhotos(ChatPhotoSource.CAMERA, ChatPhotoSelection(emptyList()))
            return
        }
        val uri = captureUri(file)
        revokeUriPermission(uri, CAMERA_URI_FLAGS)
        val uris = if (captured && file.exists()) listOf(uri) else emptyList()
        deliverPhotos(ChatPhotoSource.CAMERA, ChatPhotoSelection(uris) { file.delete() })
    }

    private fun deliverPhotos(source: ChatPhotoSource, selection: ChatPhotoSelection) {
        val request = photoRequest
        if (request?.source != source) {
            selection.release()
            return
        }
        photoRequest = null
        request.callback(selection)
    }

    private fun captureDirectory() = File(cacheDir, "chat-captures")

    private fun captureUri(file: File): Uri = FileProvider.getUriForFile(this, "$packageName.chat-capture", file)

    private fun renderLogin() {
        loginScreen?.render(app.login.state.value, app.session.entry.value.notice)
        updateBackNavigation()
    }

    private fun updateBackNavigation() {
        backNavigation.isEnabled = home?.canNavigateBack() == true ||
            (currentScreen == Screen.LOGIN && app.login.state.value.mode != LoginMode.PASSWORD)
    }

    @Suppress("DEPRECATION")
    private fun installInsets() {
        if (Build.VERSION.SDK_INT < 30) return
        window.setDecorFitsSystemWindows(false)
        root.setOnApplyWindowInsetsListener { view, windowInsets ->
            val insets = windowInsets.getInsets(
                WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime()
            )
            view.setPadding(insets.left, insets.top, insets.right, insets.bottom)
            windowInsets
        }
    }

    private enum class Screen { LOADING, LOGIN, ADULT, HOME }

    private data class PhotoRequest(val source: ChatPhotoSource, val callback: (ChatPhotoSelection) -> Unit)

    private companion object {
        const val DEBUG_GUEST_KEY = "debug.guest"
        const val CAPTURE_FILE_KEY = "chat.capture.file"
        const val CAMERA_URI_FLAGS = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        const val CAMERA_CACHE_LIFETIME_MS = 24 * 60 * 60 * 1_000L
        val CAPTURE_FILENAME = Regex("capture-[0-9]+\\.jpg")
    }
}
