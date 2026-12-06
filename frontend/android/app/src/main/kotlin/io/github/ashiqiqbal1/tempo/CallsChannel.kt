package io.github.ashiqiqbal1.tempo

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.ContactsContract
import android.telephony.PhoneNumberUtils
import android.telephony.TelephonyManager
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

/**
 * The only native code that sees the phone's contacts. All matching and
 * confirming logic lives in Dart; this only reads, dials (or, when the person
 * turned it on in Settings, places the call) and answers two questions. It
 * never logs, stores or sends anything.
 *
 * Keep the channel name in step with `device_calls.dart`.
 */
class CallsChannel(private val context: Context) {
    fun register(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, NAME).setMethodCallHandler { call, result ->
            when (call.method) {
                "canPlaceCalls" -> result.success(canPlaceCalls())
                "homeRegion" -> result.success(homeRegion())
                "dial" -> result.success(dial(call.argument<String>("number")))
                "callDirect" -> result.success(callDirect(call.argument<String>("number")))
                "readContacts" -> readContacts(result)
                else -> result.notImplemented()
            }
        }
    }

    private fun dialIntent(number: String) =
        Intent(Intent.ACTION_DIAL, Uri.fromParts("tel", number, null))

    private fun canPlaceCalls(): Boolean =
        dialIntent("0").resolveActivity(context.packageManager) != null

    private fun homeRegion(): String? {
        val tm = context.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
        val fromSim = tm?.simCountryIso?.takeIf { it.length == 2 }
        val fromNetwork = tm?.networkCountryIso?.takeIf { it.length == 2 }
        val code = fromSim ?: fromNetwork ?: Locale.getDefault().country.takeIf { it.length == 2 }
        return code?.uppercase(Locale.ROOT)
    }

    /** ACTION_DIAL only fills the number in; the person presses Call. */
    private fun dial(number: String?): Boolean {
        if (number == null || !DIALABLE.matches(number)) return false
        return try {
            val intent = dialIntent(number).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            true
        } catch (e: Exception) {
            false
        }
    }

    /**
     * ACTION_CALL places the call at once. Dart only gets here after the
     * person said yes and turned the Settings switch on. This still refuses
     * without the Phone permission (the person may have taken it back) and for
     * any emergency number, which only ever goes to the dialer. False means
     * nothing was started and Dart opens the dialer instead.
     */
    private fun callDirect(number: String?): Boolean {
        if (number == null || !DIALABLE.matches(number)) return false
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.CALL_PHONE) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            return false
        }
        if (isEmergency(number)) return false
        return try {
            val intent = Intent(Intent.ACTION_CALL, Uri.fromParts("tel", number, null))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            true
        } catch (e: Exception) {
            false
        }
    }

    /** The phone's own emergency numbers, on top of the short number rule in Dart. */
    @Suppress("DEPRECATION")
    private fun isEmergency(number: String): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val tm = context.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
            if (tm?.isEmergencyNumber(number) == true) return true
        }
        return PhoneNumberUtils.isEmergencyNumber(number)
    }

    private fun readContacts(result: MethodChannel.Result) {
        Thread {
            val rows = try {
                query()
            } catch (e: Exception) {
                null
            }
            android.os.Handler(context.mainLooper).post {
                if (rows == null) result.error("read_failed", null, null) else result.success(rows)
            }
        }.start()
    }

    /** Display name, nickname, and numbers with label and primary flag. Nothing else. */
    private fun query(): List<Map<String, Any?>> {
        val byId = LinkedHashMap<Long, MutableMap<String, Any?>>()
        val phone = ContactsContract.CommonDataKinds.Phone.CONTENT_URI
        val phoneCols = arrayOf(
            ContactsContract.CommonDataKinds.Phone.CONTACT_ID,
            ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
            ContactsContract.CommonDataKinds.Phone.NUMBER,
            ContactsContract.CommonDataKinds.Phone.TYPE,
            ContactsContract.CommonDataKinds.Phone.LABEL,
            ContactsContract.CommonDataKinds.Phone.IS_PRIMARY,
        )
        context.contentResolver.query(phone, phoneCols, null, null, null)?.use { c ->
            while (c.moveToNext()) {
                val id = c.getLong(0)
                val number = c.getString(2) ?: continue
                val type = c.getInt(3)
                val custom = c.getString(4)
                val label = when (type) {
                    ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE -> "mobile"
                    ContactsContract.CommonDataKinds.Phone.TYPE_HOME -> "home"
                    ContactsContract.CommonDataKinds.Phone.TYPE_WORK -> "work"
                    ContactsContract.CommonDataKinds.Phone.TYPE_CUSTOM -> custom
                    else -> null
                }
                val entry = byId.getOrPut(id) {
                    mutableMapOf("name" to (c.getString(1) ?: ""), "numbers" to mutableListOf<Map<String, Any?>>())
                }
                @Suppress("UNCHECKED_CAST")
                (entry["numbers"] as MutableList<Map<String, Any?>>).add(
                    mapOf("number" to number, "label" to label, "primary" to (c.getInt(5) != 0)),
                )
            }
        }
        val data = ContactsContract.Data.CONTENT_URI
        val nickCols = arrayOf(
            ContactsContract.Data.CONTACT_ID,
            ContactsContract.CommonDataKinds.Nickname.NAME,
        )
        val nickSelection = "${ContactsContract.Data.MIMETYPE} = ?"
        val nickArgs = arrayOf(ContactsContract.CommonDataKinds.Nickname.CONTENT_ITEM_TYPE)
        context.contentResolver.query(data, nickCols, nickSelection, nickArgs, null)?.use { c ->
            while (c.moveToNext()) {
                val entry = byId[c.getLong(0)] ?: continue
                val nick = c.getString(1)
                if (!nick.isNullOrBlank() && entry["nickname"] == null) entry["nickname"] = nick
            }
        }
        return byId.values.toList()
    }

    companion object {
        const val NAME = "io.github.ashiqiqbal1.tempo/calls"
        private val DIALABLE = Regex("^\\+?[0-9]+$")
    }
}
