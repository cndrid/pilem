package id.cndr.pilem

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.drawable.Icon
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.provider.Settings
import android.util.Rational
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
    companion object {
        private const val BRIGHTNESS_CHANNEL = "pilem/brightness"
        private const val VOLUME_CHANNEL = "pilem/volume"
        private const val PIP_CHANNEL = "pilem/pip"
        private const val FILES_CHANNEL = "pilem/files"
        private const val MEDIA_CONTROLS_CHANNEL = "pilem/media_controls"

        private const val REQ_PICK_SUBTITLE = 4101
        private const val REQ_POST_NOTIFICATIONS = 4102

        private const val MEDIA_NOTIFICATION_CHANNEL_ID = "pilem_media_playback"
        private const val MEDIA_NOTIFICATION_ID = 7101

        private const val ACTION_MEDIA_TOGGLE_PLAY = "id.cndr.pilem.action.TOGGLE_PLAY"
        private const val ACTION_MEDIA_REWIND = "id.cndr.pilem.action.REWIND"
        private const val ACTION_MEDIA_FORWARD = "id.cndr.pilem.action.FORWARD"
    }

    // --- Picture-in-Picture ---
    private var pipChannel: MethodChannel? = null
    private var autoPipEnabled = false
    private var pipIsPlaying = false
    private var pipAspectWidth = 16
    private var pipAspectHeight = 9

    // --- Device Volume ---
    private var originalMusicVolume: Int? = null

    // --- File Picker Subtitle ---
    private var pendingSubtitleResult: MethodChannel.Result? = null

    // --- Media Session & Notification ---
    private var mediaControlsChannel: MethodChannel? = null
    private var mediaSession: MediaSession? = null
    private var mediaReceiverRegistered = false
    private var notificationPermissionRequested = false
    private var mediaNotificationActive = false
    private var lastMediaTitle = "Pilem"
    private var lastMediaSubtitle = ""
    private var lastMediaPlaying = false
    private var lastMediaPositionMs = 0L
    private var lastMediaDurationMs = 0L

    private val mediaActionReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val action = intent?.action ?: return
            when (action) {
                ACTION_MEDIA_TOGGLE_PLAY ->
                    mediaControlsChannel?.invokeMethod("onMediaAction", "togglePlay")
                ACTION_MEDIA_REWIND ->
                    mediaControlsChannel?.invokeMethod("onMediaAction", "seekBackward")
                ACTION_MEDIA_FORWARD ->
                    mediaControlsChannel?.invokeMethod("onMediaAction", "seekForward")
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        registerMediaActionReceiver()

        // 1. Channel Kecerahan
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            BRIGHTNESS_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getBrightness" -> {
                    val current = window.attributes.screenBrightness
                    if (current >= 0f) {
                        result.success(current.toDouble().coerceIn(0.01, 1.0))
                    } else {
                        result.success(readSystemBrightness())
                    }
                }

                "setBrightness" -> {
                    val level = (call.arguments as? Number)?.toFloat()
                    if (level == null) {
                        result.error("INVALID_ARGS", "Expected numeric brightness level", null)
                        return@setMethodCallHandler
                    }
                    val clamped = level.coerceIn(0.01f, 1.0f)
                    val lp = window.attributes
                    lp.screenBrightness = clamped
                    window.attributes = lp
                    result.success(null)
                }

                "resetBrightness" -> {
                    val lp = window.attributes
                    lp.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                    window.attributes = lp
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }

        // 2. Channel Volume Media Perangkat (AudioManager.STREAM_MUSIC)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            VOLUME_CHANNEL,
        ).setMethodCallHandler { call, result ->
            val audio = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            if (audio == null) {
                result.success(1.0)
                return@setMethodCallHandler
            }
            val maxVol = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
            when (call.method) {
                "captureOriginalVolume" -> {
                    val cur = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
                    if (originalMusicVolume == null) {
                        originalMusicVolume = cur
                    }
                    result.success((cur.toDouble() / maxVol.toDouble()).coerceIn(0.0, 1.0))
                }

                "getVolume" -> {
                    val cur = audio.getStreamVolume(AudioManager.STREAM_MUSIC)
                    result.success((cur.toDouble() / maxVol.toDouble()).coerceIn(0.0, 1.0))
                }

                "setVolume" -> {
                    val level = (call.arguments as? Number)?.toDouble()
                    if (level == null) {
                        result.error("INVALID_ARGS", "Expected numeric volume level", null)
                        return@setMethodCallHandler
                    }
                    val clamped = level.coerceIn(0.0, 1.0)
                    val target = (clamped * maxVol).roundToInt().coerceIn(0, maxVol)
                    try {
                        audio.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
                    } catch (_: SecurityException) {
                        // Do Not Disturb bisa menolak perubahan volume di beberapa OEM.
                    }
                    result.success((target.toDouble() / maxVol.toDouble()).coerceIn(0.0, 1.0))
                }

                "restoreOriginalVolume" -> {
                    restoreOriginalVolumeInternal()
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }

        // 3. Channel Picture-in-Picture
        pipChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            PIP_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "enterPip" -> {
                        updatePipConfig(call.arguments)
                        result.success(enterPip())
                    }

                    "setAutoPip" -> {
                        val args = call.arguments as? Map<*, *>
                        autoPipEnabled = args?.get("enabled") == true
                        if (args?.containsKey("isPlaying") == true) {
                            pipIsPlaying = args["isPlaying"] == true
                        } else {
                            pipIsPlaying = autoPipEnabled
                        }
                        updatePipConfig(call.arguments)
                        applyPipParams()
                        result.success(null)
                    }

                    "isPipSupported" -> result.success(isPipSupported())

                    else -> result.notImplemented()
                }
            }
        }

        // 4. Channel File Picker Subtitle Native (Storage Access Framework)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            FILES_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "pickSubtitleFile" -> {
                    if (pendingSubtitleResult != null) {
                        result.error("BUSY", "File picker sedang terbuka", null)
                        return@setMethodCallHandler
                    }
                    pendingSubtitleResult = result
                    try {
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                            putExtra(
                                Intent.EXTRA_MIME_TYPES,
                                arrayOf(
                                    "application/x-subrip",
                                    "text/vtt",
                                    "text/plain",
                                    "application/octet-stream",
                                    "*/*",
                                ),
                            )
                        }
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, REQ_PICK_SUBTITLE)
                    } catch (e: Exception) {
                        pendingSubtitleResult = null
                        result.error("PICKER_ERROR", e.message, null)
                    }
                }

                else -> result.notImplemented()
            }
        }

        // 5. Channel Notifikasi Media & MediaSession
        mediaControlsChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            MEDIA_CONTROLS_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "updateMediaNotification" -> {
                        val args = call.arguments as? Map<*, *>
                        val title = (args?.get("title") as? String)?.takeIf { it.isNotBlank() }
                            ?: "Pilem"
                        val subtitle = (args?.get("subtitle") as? String) ?: ""
                        val isPlaying = args?.get("isPlaying") == true
                        val positionMs = (args?.get("positionMs") as? Number)?.toLong() ?: 0L
                        val durationMs = (args?.get("durationMs") as? Number)?.toLong() ?: 0L
                        updateMediaNotification(
                            title = title,
                            subtitle = subtitle,
                            isPlaying = isPlaying,
                            positionMs = positionMs,
                            durationMs = durationMs,
                        )
                        result.success(null)
                    }

                    "clearMediaNotification" -> {
                        clearMediaNotification()
                        result.success(null)
                    }

                    else -> result.notImplemented()
                }
            }
        }
    }

    // --- Kecerahan sistem (akurat di semua rentang OEM 255 / 2047 / 4095) ---

    private fun readSystemBrightness(): Double {
        try {
            val floatVal = Settings.System.getFloat(
                contentResolver,
                "screen_brightness_float",
                -1f,
            )
            if (floatVal in 0.0f..1.0f) {
                return floatVal.toDouble().coerceIn(0.01, 1.0)
            }
        } catch (_: Exception) {
        }

        return try {
            val system = Settings.System.getInt(
                contentResolver,
                Settings.System.SCREEN_BRIGHTNESS,
                128,
            )
            var maxBrightness = 255
            val resId = resources.getIdentifier(
                "config_screenBrightnessSettingMaximum",
                "integer",
                "android",
            )
            if (resId != 0) {
                val resMax = resources.getInteger(resId)
                if (resMax > 0) maxBrightness = resMax
            }
            if (system > maxBrightness) {
                maxBrightness = when {
                    system <= 1023 -> 1023
                    system <= 2047 -> 2047
                    system <= 4095 -> 4095
                    else -> system
                }
            }
            (system.toDouble() / maxBrightness.toDouble()).coerceIn(0.01, 1.0)
        } catch (_: Exception) {
            0.5
        }
    }

    // --- Volume sistem ---

    private fun restoreOriginalVolumeInternal() {
        val saved = originalMusicVolume ?: return
        originalMusicVolume = null
        val audio = getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        val maxVol = audio.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
        try {
            audio.setStreamVolume(AudioManager.STREAM_MUSIC, saved.coerceIn(0, maxVol), 0)
        } catch (_: Exception) {
        }
    }

    // --- File Picker Subtitle ---

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQ_PICK_SUBTITLE) return
        val callback = pendingSubtitleResult ?: return
        pendingSubtitleResult = null

        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            callback.success(null)
            return
        }
        val uri = data.data!!
        val copiedPath = copySubtitleUriToCache(uri)
        callback.success(copiedPath)
    }

    private fun copySubtitleUriToCache(uri: Uri): String? {
        return try {
            val displayName = queryDisplayName(uri) ?: "subtitle.srt"
            val safeName = displayName.replace(Regex("""[\\/:*?"<>|]"""), "_")
            val targetDir = File(cacheDir, "local_subtitles")
            if (!targetDir.exists()) targetDir.mkdirs()
            val outFile = File(targetDir, safeName)
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(outFile).use { output ->
                    input.copyTo(output)
                }
            } ?: return null
            outFile.absolutePath
        } catch (_: Exception) {
            null
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) cursor.getString(idx) else null
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    // --- Picture-in-Picture ---

    private fun updatePipConfig(arguments: Any?) {
        val args = arguments as? Map<*, *> ?: return
        val width = (args["width"] as? Number)?.toInt()
        val height = (args["height"] as? Number)?.toInt()
        if (width != null && height != null && width > 0 && height > 0) {
            pipAspectWidth = width
            pipAspectHeight = height
        }
        if (args.containsKey("isPlaying")) {
            pipIsPlaying = args["isPlaying"] == true
        }
    }

    private fun isPipSupported(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun buildPipActions(): List<RemoteAction> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return emptyList()
        val rewIntent = createMediaPendingIntent(ACTION_MEDIA_REWIND, 101)
        val toggleIntent = createMediaPendingIntent(ACTION_MEDIA_TOGGLE_PLAY, 102)
        val ffIntent = createMediaPendingIntent(ACTION_MEDIA_FORWARD, 103)

        val playPauseIcon = if (pipIsPlaying) {
            android.R.drawable.ic_media_pause
        } else {
            android.R.drawable.ic_media_play
        }
        val playPauseTitle = if (pipIsPlaying) "Jeda" else "Putar"

        return listOf(
            RemoteAction(
                Icon.createWithResource(this, android.R.drawable.ic_media_rew),
                "Mundur 10 dtk",
                "Mundur 10 detik",
                rewIntent,
            ),
            RemoteAction(
                Icon.createWithResource(this, playPauseIcon),
                playPauseTitle,
                playPauseTitle,
                toggleIntent,
            ),
            RemoteAction(
                Icon.createWithResource(this, android.R.drawable.ic_media_ff),
                "Maju 10 dtk",
                "Maju 10 detik",
                ffIntent,
            ),
        )
    }

    private fun buildPipParams(): PictureInPictureParams {
        // Android menolak rasio aspek di luar 0,41841..2,39.
        val ratio = (pipAspectWidth.toDouble() / pipAspectHeight.toDouble())
            .coerceIn(0.41841, 2.39)
        val rational = Rational((ratio * 1000).toInt().coerceAtLeast(1), 1000)
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(rational)
            .setActions(buildPipActions())
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(autoPipEnabled)
            builder.setSeamlessResizeEnabled(true)
        }
        return builder.build()
    }

    private fun applyPipParams() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        try {
            setPictureInPictureParams(buildPipParams())
        } catch (_: Exception) {
        }
    }

    private fun enterPip(): Boolean {
        if (!isPipSupported() || isFinishing || isDestroyed) return false
        if (isInPictureInPictureMode) return true
        return try {
            enterPictureInPictureMode(buildPipParams())
        } catch (_: Exception) {
            false
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // Dipanggil saat pengguna menekan Home atau pindah aplikasi.
        // Di Android 12+, beberapa OEM/navigasi 3-tombol tidak memicu
        // setAutoEnterEnabled secara konsisten, jadi fallback enterPip()
        // tetap aman dipanggil jika belum berada di mode PiP.
        if (autoPipEnabled &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !isInPictureInPictureMode
        ) {
            enterPip()
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pipChannel?.invokeMethod("onPipModeChanged", isInPictureInPictureMode)
    }

    // --- MediaSession & Notifikasi Pemutaran ---

    private fun registerMediaActionReceiver() {
        if (mediaReceiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(ACTION_MEDIA_TOGGLE_PLAY)
            addAction(ACTION_MEDIA_REWIND)
            addAction(ACTION_MEDIA_FORWARD)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(mediaActionReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(mediaActionReceiver, filter)
        }
        mediaReceiverRegistered = true
    }

    private fun createMediaPendingIntent(action: String, requestCode: Int): PendingIntent {
        val intent = Intent(action).setPackage(packageName)
        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        return PendingIntent.getBroadcast(this, requestCode, intent, flags)
    }

    private fun ensureNotificationChannel(manager: NotificationManager) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        if (manager.getNotificationChannel(MEDIA_NOTIFICATION_CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            MEDIA_NOTIFICATION_CHANNEL_ID,
            "Pemutar Film",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "Kontrol pemutaran film yang sedang berjalan"
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun ensureMediaSession(): MediaSession {
        val existing = mediaSession
        if (existing != null) return existing
        val session = MediaSession(this, "PilemMediaSession")
        session.setCallback(
            object : MediaSession.Callback() {
                override fun onPlay() {
                    mediaControlsChannel?.invokeMethod("onMediaAction", "play")
                }

                override fun onPause() {
                    mediaControlsChannel?.invokeMethod("onMediaAction", "pause")
                }

                override fun onRewind() {
                    mediaControlsChannel?.invokeMethod("onMediaAction", "seekBackward")
                }

                override fun onFastForward() {
                    mediaControlsChannel?.invokeMethod("onMediaAction", "seekForward")
                }

                override fun onSeekTo(pos: Long) {
                    mediaControlsChannel?.invokeMethod("onMediaSeekTo", pos)
                }
            },
        )
        mediaSession = session
        return session
    }

    private fun ensureNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        val granted = checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        if (!granted && !notificationPermissionRequested) {
            notificationPermissionRequested = true
            requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                REQ_POST_NOTIFICATIONS,
            )
        }
        return granted
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_POST_NOTIFICATIONS &&
            grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED &&
            mediaNotificationActive
        ) {
            updateMediaNotification(
                title = lastMediaTitle,
                subtitle = lastMediaSubtitle,
                isPlaying = lastMediaPlaying,
                positionMs = lastMediaPositionMs,
                durationMs = lastMediaDurationMs,
            )
        }
    }

    private fun updateMediaNotification(
        title: String,
        subtitle: String,
        isPlaying: Boolean,
        positionMs: Long,
        durationMs: Long,
    ) {
        mediaNotificationActive = true
        lastMediaTitle = title
        lastMediaSubtitle = subtitle
        lastMediaPlaying = isPlaying
        lastMediaPositionMs = positionMs
        lastMediaDurationMs = durationMs

        // Sinkronkan status play/pause untuk tombol di PiP juga.
        if (pipIsPlaying != isPlaying) {
            pipIsPlaying = isPlaying
            applyPipParams()
        }

        val session = ensureMediaSession()
        session.isActive = true

        val metadata = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, title)
            .putString(
                MediaMetadata.METADATA_KEY_ARTIST,
                subtitle.ifBlank { "Pilem" },
            )
            .putLong(MediaMetadata.METADATA_KEY_DURATION, durationMs.coerceAtLeast(0L))
            .build()
        session.setMetadata(metadata)

        val pbState = PlaybackState.Builder()
            .setActions(
                PlaybackState.ACTION_PLAY or
                    PlaybackState.ACTION_PAUSE or
                    PlaybackState.ACTION_PLAY_PAUSE or
                    PlaybackState.ACTION_REWIND or
                    PlaybackState.ACTION_FAST_FORWARD or
                    PlaybackState.ACTION_SEEK_TO,
            )
            .setState(
                if (isPlaying) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                positionMs.coerceAtLeast(0L),
                if (isPlaying) 1.0f else 0.0f,
            )
            .build()
        session.setPlaybackState(pbState)

        if (!ensureNotificationPermission()) return

        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        ensureNotificationChannel(manager)

        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val contentIntent = PendingIntent.getActivity(this, 100, openIntent, contentFlags)

        val rewPending = createMediaPendingIntent(ACTION_MEDIA_REWIND, 201)
        val togglePending = createMediaPendingIntent(ACTION_MEDIA_TOGGLE_PLAY, 202)
        val ffPending = createMediaPendingIntent(ACTION_MEDIA_FORWARD, 203)

        val playPauseIcon = if (isPlaying) {
            android.R.drawable.ic_media_pause
        } else {
            android.R.drawable.ic_media_play
        }
        val playPauseLabel = if (isPlaying) "Jeda" else "Putar"

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, MEDIA_NOTIFICATION_CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        val smallIcon = if (applicationInfo.icon != 0) {
            applicationInfo.icon
        } else {
            android.R.drawable.ic_media_play
        }

        @Suppress("DEPRECATION")
        builder
            .setSmallIcon(smallIcon)
            .setContentTitle(title)
            .setContentText(subtitle.ifBlank { if (isPlaying) "Sedang diputar" else "Dijeda" })
            .setContentIntent(contentIntent)
            .setOngoing(isPlaying)
            .setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_rew,
                    "Mundur 10 dtk",
                    rewPending,
                ).build(),
            )
            .addAction(
                Notification.Action.Builder(
                    playPauseIcon,
                    playPauseLabel,
                    togglePending,
                ).build(),
            )
            .addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_ff,
                    "Maju 10 dtk",
                    ffPending,
                ).build(),
            )
            .setStyle(
                Notification.MediaStyle()
                    .setMediaSession(session.sessionToken)
                    .setShowActionsInCompactView(0, 1, 2),
            )

        try {
            manager.notify(MEDIA_NOTIFICATION_ID, builder.build())
        } catch (_: SecurityException) {
        }
    }

    private fun clearMediaNotification() {
        mediaNotificationActive = false
        try {
            mediaSession?.isActive = false
        } catch (_: Exception) {
        }
        try {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            manager?.cancel(MEDIA_NOTIFICATION_ID)
        } catch (_: Exception) {
        }
    }

    override fun onDestroy() {
        clearMediaNotification()
        restoreOriginalVolumeInternal()
        try {
            mediaSession?.release()
        } catch (_: Exception) {
        }
        mediaSession = null
        if (mediaReceiverRegistered) {
            try {
                unregisterReceiver(mediaActionReceiver)
            } catch (_: Exception) {
            }
            mediaReceiverRegistered = false
        }
        super.onDestroy()
    }
}
