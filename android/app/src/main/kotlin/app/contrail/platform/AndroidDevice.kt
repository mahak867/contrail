package app.contrail.platform

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.view.HapticFeedbackConstants
import androidx.activity.ComponentActivity
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.State
import androidx.compose.runtime.mutableStateOf
import androidx.lifecycle.lifecycleScope
import app.contrail.core.feed.PreparedPhoto
import app.contrail.ui.kit.Device
import kotlinx.coroutines.launch

/** What the screens ask of the phone. Make it in onCreate: Android takes the picker and the permission question only then. */
class AndroidDevice(private val activity: ComponentActivity, private val alerts: Alerts) : Device {
    private val photos = PhotoPrep(activity.contentResolver)
    private var onPhoto: ((PreparedPhoto?) -> Unit)? = null
    private var square = false
    private var onAlerts: ((Boolean) -> Unit)? = null

    private val picker = activity.registerForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri -> picked(uri) }
    private val permission = activity.registerForActivityResult(ActivityResultContracts.RequestPermission()) { answered() }

    private val allowed = mutableStateOf(alerts.allowed)
    override val alertsAllowed: State<Boolean> get() = allowed

    /** Notifications can be switched on or off in the phone's settings while the app is away. */
    fun returned() { allowed.value = alerts.allowed }

    override fun shareText(text: String) {
        val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, text)
        open(Intent.createChooser(send, null))
    }

    override fun openUrl(url: String) {
        val page = Uri.parse(url)
        if (page.scheme != "https") return
        open(Intent(Intent.ACTION_VIEW, page).addCategory(Intent.CATEGORY_BROWSABLE))
    }

    override fun copy(text: String) {
        activity.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Contrail", text))
    }

    override fun pickPhoto(square: Boolean, onResult: (PreparedPhoto?) -> Unit) {
        this.square = square
        onPhoto = onResult
        try {
            picker.launch(PickVisualMediaRequest.Builder().setMediaType(ActivityResultContracts.PickVisualMedia.ImageOnly).build())
        } catch (_: ActivityNotFoundException) {
            picked(null)
        }
    }

    private fun picked(uri: Uri?) {
        // Gone when the system closed the app while the picker was open. The screen starts again then, and so does its question.
        val tell = onPhoto ?: return
        onPhoto = null
        if (uri == null) return tell(null)
        activity.lifecycleScope.launch { tell(photos.prepare(uri, square)) }
    }

    override fun requestAlerts(onResult: (allowed: Boolean) -> Unit) {
        returned()
        // Before Android 13 there is no question to ask: notifications are on until someone turns them off.
        if (allowed.value || Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return onResult(allowed.value)
        onAlerts = onResult
        permission.launch(Manifest.permission.POST_NOTIFICATIONS)
    }

    private fun answered() {
        returned()
        onAlerts?.invoke(allowed.value)
        onAlerts = null
    }

    override fun openAlertSettings() =
        open(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName))

    /** The model. The name someone gave their phone often holds their own name, which has no need to travel. */
    override val deviceName: String
        get() {
            val maker = Build.MANUFACTURER.orEmpty().replaceFirstChar { it.uppercase() }
            val model = Build.MODEL.orEmpty()
            return (if (model.startsWith(maker, ignoreCase = true)) model else "$maker $model").trim().ifEmpty { "Android" }.take(40)
        }

    override fun tap(kind: Device.Tap) {
        val new = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R
        val feel = when (kind) {
            Device.Tap.Light -> HapticFeedbackConstants.CONTEXT_CLICK
            Device.Tap.Success -> if (new) HapticFeedbackConstants.CONFIRM else HapticFeedbackConstants.CONTEXT_CLICK
            Device.Tap.Warning -> if (new) HapticFeedbackConstants.REJECT else HapticFeedbackConstants.LONG_PRESS
        }
        // Follows the phone's own touch feedback setting, and needs no permission to vibrate.
        activity.window.decorView.performHapticFeedback(feel)
    }

    private fun open(intent: Intent) {
        try {
            activity.startActivity(intent)
        } catch (_: ActivityNotFoundException) {
            // Nothing on this phone can do it.
        }
    }
}
