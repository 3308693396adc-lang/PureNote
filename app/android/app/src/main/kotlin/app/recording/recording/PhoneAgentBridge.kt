package app.recording.recording

import android.Manifest
import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.AlarmClock
import android.provider.CalendarContract
import android.provider.ContactsContract
import android.telephony.SmsManager
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Calendar
import java.util.TimeZone
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/**
 * Native Android bridge for Recording's built-in AI assistant actions:
 * - Contacts lookup (`READ_CONTACTS`)
 * - User-confirmed SMS send with automatic fallback to system SMS composer
 * - User-confirmed phone call with automatic fallback to system dialer
 * - System calendar insertion (`CalendarContract`) with automatic fallback to system Calendar Intent
 * - System clock alarm & countdown timer (`AlarmClock`)
 */
class PhoneAgentBridge(private val activity: Activity) {
    private val ioPool = Executors.newSingleThreadExecutor()
    private val permissionCallbacks = mutableMapOf<Int, (Boolean) -> Unit>()
    private var nextRequestCode = REQUEST_BASE

    private fun safeExecute(result: MethodChannel.Result, code: String, block: () -> Unit) {
        if (ioPool.isShutdown) {
            activity.runOnUiThread { runCatching { result.error(code, "Bridge unavailable", null) } }
            return
        }
        try {
            ioPool.execute(block)
        } catch (_: RejectedExecutionException) {
            activity.runOnUiThread { runCatching { result.error(code, "Bridge unavailable", null) } }
        }
    }

    fun dispose() {
        val pending = permissionCallbacks.values.toList()
        permissionCallbacks.clear()
        activity.runOnUiThread {
            pending.forEach { callback ->
                try {
                    callback(false)
                } catch (_: Exception) {
                }
            }
        }
        ioPool.shutdownNow()
    }

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray): Boolean {
        val callback = permissionCallbacks.remove(requestCode) ?: return false
        val granted = grantResults.isNotEmpty() &&
            grantResults.all { it == PackageManager.PERMISSION_GRANTED }
        callback(granted)
        return true
    }

    private fun withPermissions(permissions: Array<String>, onResult: (Boolean) -> Unit) {
        activity.runOnUiThread {
            val missing = permissions.filter {
                ContextCompat.checkSelfPermission(activity, it) != PackageManager.PERMISSION_GRANTED
            }
            if (missing.isEmpty()) {
                onResult(true)
                return@runOnUiThread
            }
            val code = nextRequestCode
            nextRequestCode = if (nextRequestCode >= REQUEST_MAX) REQUEST_BASE else nextRequestCode + 1
            permissionCallbacks[code] = onResult
            try {
                ActivityCompat.requestPermissions(activity, missing.toTypedArray(), code)
            } catch (_: Exception) {
                permissionCallbacks.remove(code)
                onResult(false)
            }
        }
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "searchContacts" -> searchContacts(call, result)
            "sendSms" -> sendSms(call, result)
            "makeCall" -> makeCall(call, result)
            "insertSystemCalendar" -> insertSystemCalendar(call, result)
            "setSystemAlarm" -> setSystemAlarm(call, result)
            "setSystemTimer" -> setSystemTimer(call, result)
            else -> activity.runOnUiThread { result.notImplemented() }
        }
    }

    private fun searchContacts(call: MethodCall, result: MethodChannel.Result) {
        val query = (call.argument<String>("query") ?: "").trim()
        val limit = (call.argument<Int>("limit") ?: 15).coerceIn(1, 50)
        withPermissions(arrayOf(Manifest.permission.READ_CONTACTS)) { granted ->
            if (!granted) {
                activity.runOnUiThread {
                    result.success(
                        mapOf(
                            "granted" to false,
                            "contacts" to emptyList<Map<String, String>>(),
                        ),
                    )
                }
                return@withPermissions
            }
            safeExecute(result, "contacts") {
                try {
                    val contacts = queryContactsFromProvider(query, limit)
                    activity.runOnUiThread {
                        runCatching {
                            result.success(
                                mapOf(
                                    "granted" to true,
                                    "contacts" to contacts,
                                ),
                            )
                        }
                    }
                } catch (error: Exception) {
                    activity.runOnUiThread {
                        runCatching { result.error("contacts", error.message ?: "Unable to read contacts", null) }
                    }
                }
            }
        }
    }

    private fun queryContactsFromProvider(
        query: String,
        limit: Int,
    ): List<Map<String, String>> {
        val resolver = activity.contentResolver
        val projection = arrayOf(
            ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
            ContactsContract.CommonDataKinds.Phone.NUMBER,
            ContactsContract.CommonDataKinds.Phone.TYPE,
            ContactsContract.CommonDataKinds.Phone.LABEL,
        )
        val selection: String?
        val selectionArgs: Array<String>?
        if (query.isEmpty()) {
            selection = null
            selectionArgs = null
        } else {
            selection = "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} LIKE ? OR " +
                "${ContactsContract.CommonDataKinds.Phone.NUMBER} LIKE ?"
            selectionArgs = arrayOf("%$query%", "%$query%")
        }
        val sortOrder = "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME} COLLATE LOCALIZED ASC"
        val items = mutableListOf<Map<String, String>>()
        val seen = HashSet<String>()
        resolver.query(
            ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
            projection,
            selection,
            selectionArgs,
            sortOrder,
        )?.use { cursor ->
            val nameIdx = cursor.getColumnIndex(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME)
            val numIdx = cursor.getColumnIndex(ContactsContract.CommonDataKinds.Phone.NUMBER)
            val typeIdx = cursor.getColumnIndex(ContactsContract.CommonDataKinds.Phone.TYPE)
            val labelIdx = cursor.getColumnIndex(ContactsContract.CommonDataKinds.Phone.LABEL)
            while (cursor.moveToNext() && items.size < limit) {
                val name = (if (nameIdx >= 0) cursor.getString(nameIdx) else null)?.trim().orEmpty()
                val rawPhone = (if (numIdx >= 0) cursor.getString(numIdx) else null)?.trim().orEmpty()
                if (rawPhone.isEmpty()) continue
                val normalized = rawPhone.replace(Regex("[\\s\\-()]"), "")
                val dedupeKey = "${name.lowercase()}|$normalized"
                if (!seen.add(dedupeKey)) continue
                val typeInt = if (typeIdx >= 0) cursor.getInt(typeIdx) else ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE
                val customLabel = if (labelIdx >= 0) cursor.getString(labelIdx) else null
                val typeLabel = ContactsContract.CommonDataKinds.Phone.getTypeLabel(
                    activity.resources,
                    typeInt,
                    customLabel,
                )?.toString()?.trim().orEmpty()
                items.add(
                    mapOf(
                        "name" to (if (name.isEmpty()) rawPhone else name),
                        "phone" to normalized,
                        "type" to typeLabel,
                    ),
                )
            }
        }
        return items
    }

    private fun sendSms(call: MethodCall, result: MethodChannel.Result) {
        val phone = (call.argument<String>("phone") ?: "").trim()
        val message = call.argument<String>("message") ?: ""
        val preferDirect = call.argument<Boolean>("preferDirect") ?: true
        if (phone.isEmpty()) {
            activity.runOnUiThread { result.error("arg", "Missing phone number", null) }
            return
        }
        if (!preferDirect) {
            activity.runOnUiThread {
                val opened = openSmsComposer(phone, message)
                if (opened) {
                    result.success(mapOf("mode" to "composer", "sent" to false))
                } else {
                    result.error("sms", "No SMS application available on this device", null)
                }
            }
            return
        }
        withPermissions(arrayOf(Manifest.permission.SEND_SMS)) { granted ->
            activity.runOnUiThread {
                if (granted) {
                    try {
                        @Suppress("DEPRECATION")
                        val smsManager: SmsManager = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                            activity.getSystemService(SmsManager::class.java) ?: SmsManager.getDefault()
                        } else {
                            SmsManager.getDefault()
                        }
                        val parts = smsManager.divideMessage(message)
                        if (parts.size > 1) {
                            smsManager.sendMultipartTextMessage(phone, null, parts, null, null)
                        } else {
                            smsManager.sendTextMessage(phone, null, message, null, null)
                        }
                        result.success(mapOf("mode" to "direct", "sent" to true))
                        return@runOnUiThread
                    } catch (error: Exception) {
                        val opened = openSmsComposer(phone, message)
                        if (opened) {
                            result.success(
                                mapOf(
                                    "mode" to "composer_fallback",
                                    "sent" to false,
                                    "reason" to (error.message ?: "Direct SMS failed"),
                                ),
                            )
                        } else {
                            result.error("sms", error.message ?: "Unable to send SMS", null)
                        }
                        return@runOnUiThread
                    }
                }
                val opened = openSmsComposer(phone, message)
                if (opened) {
                    result.success(
                        mapOf(
                            "mode" to "composer_fallback",
                            "sent" to false,
                            "reason" to "permission_denied",
                        ),
                    )
                } else {
                    result.error("sms", "SMS permission denied and no SMS app found", null)
                }
            }
        }
    }

    private fun openSmsComposer(phone: String, message: String): Boolean {
        return try {
            val uri = Uri.parse("smsto:${Uri.encode(phone)}")
            val intent = Intent(Intent.ACTION_SENDTO, uri).apply {
                putExtra("sms_body", message)
            }
            activity.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun makeCall(call: MethodCall, result: MethodChannel.Result) {
        val phone = (call.argument<String>("phone") ?: "").trim()
        val preferDirect = call.argument<Boolean>("preferDirect") ?: true
        if (phone.isEmpty()) {
            activity.runOnUiThread { result.error("arg", "Missing phone number", null) }
            return
        }
        if (!preferDirect) {
            activity.runOnUiThread {
                if (openDialer(phone)) {
                    result.success(mapOf("mode" to "dialer", "called" to false))
                } else {
                    result.error("call", "No phone dialer available on this device", null)
                }
            }
            return
        }
        withPermissions(arrayOf(Manifest.permission.CALL_PHONE)) { granted ->
            activity.runOnUiThread {
                if (granted) {
                    try {
                        val uri = Uri.parse("tel:${Uri.encode(phone)}")
                        activity.startActivity(Intent(Intent.ACTION_CALL, uri))
                        result.success(mapOf("mode" to "direct", "called" to true))
                        return@runOnUiThread
                    } catch (_: Exception) {
                        // Fall through to dialer
                    }
                }
                if (openDialer(phone)) {
                    result.success(
                        mapOf(
                            "mode" to "dialer_fallback",
                            "called" to false,
                        ),
                    )
                } else {
                    result.error("call", "Unable to start call or open dialer", null)
                }
            }
        }
    }

    private fun openDialer(phone: String): Boolean {
        return try {
            val uri = Uri.parse("tel:${Uri.encode(phone)}")
            activity.startActivity(Intent(Intent.ACTION_DIAL, uri))
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun insertSystemCalendar(call: MethodCall, result: MethodChannel.Result) {
        val title = (call.argument<String>("title") ?: "").trim()
        val description = call.argument<String>("description") ?: ""
        val year = call.argument<Int>("year") ?: 0
        val month = call.argument<Int>("month") ?: 0
        val day = call.argument<Int>("day") ?: 0
        val allDay = call.argument<Boolean>("allDay") ?: false
        val startMinute = call.argument<Int>("startMinute") ?: 540
        val endMinute = call.argument<Int>("endMinute") ?: 600
        val reminderMinutes = (call.argument<Int>("reminderMinutes") ?: 15).coerceIn(0, 10080)
        val rrule = (call.argument<String>("rrule") ?: "").trim()

        if (title.isEmpty() || year < 1970 || month !in 1..12 || day !in 1..31) {
            activity.runOnUiThread { result.error("arg", "Invalid calendar event parameters", null) }
            return
        }

        val (startMillis, endMillis, tzId) = computeCalendarMillis(
            year = year,
            month = month,
            day = day,
            allDay = allDay,
            startMinute = startMinute,
            endMinute = endMinute,
        )

        withPermissions(
            arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR),
        ) { granted ->
            if (!granted) {
                activity.runOnUiThread {
                    if (openCalendarInsertIntent(title, description, startMillis, endMillis, allDay, rrule)) {
                        result.success(mapOf("mode" to "intent_fallback", "inserted" to false))
                    } else {
                        result.error("calendar", "Calendar permission denied and no calendar app available", null)
                    }
                }
                return@withPermissions
            }
            safeExecute(result, "calendar") {
                try {
                    val calId = findWritableCalendarId()
                    if (calId == null) {
                        activity.runOnUiThread {
                            runCatching {
                                if (openCalendarInsertIntent(title, description, startMillis, endMillis, allDay, rrule)) {
                                    result.success(mapOf("mode" to "intent_fallback", "inserted" to false))
                                } else {
                                    result.error("calendar", "No writable system calendar account found", null)
                                }
                            }
                        }
                        return@safeExecute
                    }
                    val values = ContentValues().apply {
                        put(CalendarContract.Events.CALENDAR_ID, calId)
                        put(CalendarContract.Events.TITLE, title)
                        put(CalendarContract.Events.DESCRIPTION, description)
                        put(CalendarContract.Events.DTSTART, startMillis)
                        put(CalendarContract.Events.ALL_DAY, if (allDay) 1 else 0)
                        put(CalendarContract.Events.EVENT_TIMEZONE, tzId)
                        if (rrule.isNotEmpty()) {
                            put(CalendarContract.Events.RRULE, rrule)
                            val durationSec = ((endMillis - startMillis) / 1000L).coerceAtLeast(60L)
                            put(CalendarContract.Events.DURATION, "PT${durationSec}S")
                        } else {
                            put(CalendarContract.Events.DTEND, endMillis)
                        }
                        put(CalendarContract.Events.HAS_ALARM, if (reminderMinutes >= 0) 1 else 0)
                    }
                    val eventUri = activity.contentResolver.insert(CalendarContract.Events.CONTENT_URI, values)
                    val eventId = eventUri?.lastPathSegment?.toLongOrNull()
                    if (eventId == null) {
                        activity.runOnUiThread {
                            runCatching {
                                if (openCalendarInsertIntent(title, description, startMillis, endMillis, allDay, rrule)) {
                                    result.success(mapOf("mode" to "intent_fallback", "inserted" to false))
                                } else {
                                    result.error("calendar", "Unable to insert system calendar event", null)
                                }
                            }
                        }
                        return@safeExecute
                    }
                    try {
                        val reminder = ContentValues().apply {
                            put(CalendarContract.Reminders.EVENT_ID, eventId)
                            put(CalendarContract.Reminders.MINUTES, reminderMinutes)
                            put(CalendarContract.Reminders.METHOD, CalendarContract.Reminders.METHOD_ALERT)
                        }
                        activity.contentResolver.insert(CalendarContract.Reminders.CONTENT_URI, reminder)
                    } catch (_: Exception) {
                        // Event itself is already saved
                    }
                    activity.runOnUiThread {
                        result.success(
                            mapOf(
                                "mode" to "direct",
                                "inserted" to true,
                                "eventId" to eventId,
                            ),
                        )
                    }
                } catch (error: Exception) {
                    activity.runOnUiThread {
                        if (openCalendarInsertIntent(title, description, startMillis, endMillis, allDay, rrule)) {
                            result.success(mapOf("mode" to "intent_fallback", "inserted" to false))
                        } else {
                            result.error("calendar", error.message ?: "Calendar write failed", null)
                        }
                    }
                }
            }
        }
    }

    private fun computeCalendarMillis(
        year: Int,
        month: Int,
        day: Int,
        allDay: Boolean,
        startMinute: Int,
        endMinute: Int,
    ): Triple<Long, Long, String> {
        if (allDay) {
            val utc = TimeZone.getTimeZone("UTC")
            val startCal = Calendar.getInstance(utc).apply {
                clear()
                set(year, month - 1, day, 0, 0, 0)
            }
            val endCal = Calendar.getInstance(utc).apply {
                clear()
                set(year, month - 1, day, 0, 0, 0)
                add(Calendar.DAY_OF_MONTH, 1)
            }
            return Triple(startCal.timeInMillis, endCal.timeInMillis, "UTC")
        }
        val localTz = TimeZone.getDefault()
        val safeStart = startMinute.coerceIn(0, 1438)
        val safeEnd = endMinute.coerceIn(safeStart + 1, 1439)
        val startCal = Calendar.getInstance(localTz).apply {
            clear()
            set(year, month - 1, day, safeStart / 60, safeStart % 60, 0)
        }
        val endCal = Calendar.getInstance(localTz).apply {
            clear()
            set(year, month - 1, day, safeEnd / 60, safeEnd % 60, 0)
        }
        return Triple(startCal.timeInMillis, endCal.timeInMillis, localTz.id)
    }

    private fun findWritableCalendarId(): Long? {
        val projection = arrayOf(
            CalendarContract.Calendars._ID,
            CalendarContract.Calendars.IS_PRIMARY,
            CalendarContract.Calendars.VISIBLE,
            CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL,
        )
        val selection = "${CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL} >= ?"
        val selectionArgs = arrayOf(CalendarContract.Calendars.CAL_ACCESS_CONTRIBUTOR.toString())
        var fallbackId: Long? = null
        var visibleId: Long? = null
        activity.contentResolver.query(
            CalendarContract.Calendars.CONTENT_URI,
            projection,
            selection,
            selectionArgs,
            null,
        )?.use { cursor ->
            val idIdx = cursor.getColumnIndex(CalendarContract.Calendars._ID)
            val primaryIdx = cursor.getColumnIndex(CalendarContract.Calendars.IS_PRIMARY)
            val visibleIdx = cursor.getColumnIndex(CalendarContract.Calendars.VISIBLE)
            while (cursor.moveToNext()) {
                if (idIdx < 0) continue
                val id = cursor.getLong(idIdx)
                val primary = primaryIdx >= 0 && cursor.getInt(primaryIdx) == 1
                val visible = visibleIdx < 0 || cursor.getInt(visibleIdx) == 1
                if (primary && visible) return id
                if (visible && visibleId == null) visibleId = id
                if (fallbackId == null) fallbackId = id
            }
        }
        return visibleId ?: fallbackId
    }

    private fun openCalendarInsertIntent(
        title: String,
        description: String,
        startMillis: Long,
        endMillis: Long,
        allDay: Boolean,
        rrule: String,
    ): Boolean {
        return try {
            val intent = Intent(Intent.ACTION_INSERT).apply {
                data = CalendarContract.Events.CONTENT_URI
                putExtra(CalendarContract.Events.TITLE, title)
                putExtra(CalendarContract.Events.DESCRIPTION, description)
                putExtra(CalendarContract.EXTRA_EVENT_BEGIN_TIME, startMillis)
                putExtra(CalendarContract.EXTRA_EVENT_END_TIME, endMillis)
                putExtra(CalendarContract.EXTRA_EVENT_ALL_DAY, allDay)
                if (rrule.isNotEmpty()) {
                    putExtra(CalendarContract.Events.RRULE, rrule)
                }
            }
            activity.startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun setSystemAlarm(call: MethodCall, result: MethodChannel.Result) {
        val hour = call.argument<Int>("hour") ?: -1
        val minute = call.argument<Int>("minute") ?: -1
        val message = (call.argument<String>("message") ?: "").trim()
        val rawWeekdays = call.argument<List<*>>("weekdays") ?: emptyList<Any?>()
        val skipUi = call.argument<Boolean>("skipUi") ?: true
        if (hour !in 0..23 || minute !in 0..59) {
            activity.runOnUiThread { result.error("arg", "Invalid alarm hour or minute", null) }
            return
        }
        val calendarDays = ArrayList<Int>()
        for (item in rawWeekdays) {
            val iso = (item as? Number)?.toInt() ?: continue
            val androidDay = when (iso) {
                1 -> Calendar.MONDAY
                2 -> Calendar.TUESDAY
                3 -> Calendar.WEDNESDAY
                4 -> Calendar.THURSDAY
                5 -> Calendar.FRIDAY
                6 -> Calendar.SATURDAY
                7 -> Calendar.SUNDAY
                else -> null
            }
            if (androidDay != null && !calendarDays.contains(androidDay)) {
                calendarDays.add(androidDay)
            }
        }
        activity.runOnUiThread {
            try {
                val intent = Intent(AlarmClock.ACTION_SET_ALARM).apply {
                    putExtra(AlarmClock.EXTRA_HOUR, hour)
                    putExtra(AlarmClock.EXTRA_MINUTES, minute)
                    if (message.isNotEmpty()) putExtra(AlarmClock.EXTRA_MESSAGE, message)
                    if (calendarDays.isNotEmpty()) putExtra(AlarmClock.EXTRA_DAYS, calendarDays)
                    putExtra(AlarmClock.EXTRA_SKIP_UI, skipUi)
                }
                activity.startActivity(intent)
                result.success(mapOf("ok" to true, "skipUi" to skipUi))
            } catch (firstError: Exception) {
                if (skipUi) {
                    try {
                        val retryIntent = Intent(AlarmClock.ACTION_SET_ALARM).apply {
                            putExtra(AlarmClock.EXTRA_HOUR, hour)
                            putExtra(AlarmClock.EXTRA_MINUTES, minute)
                            if (message.isNotEmpty()) putExtra(AlarmClock.EXTRA_MESSAGE, message)
                            if (calendarDays.isNotEmpty()) putExtra(AlarmClock.EXTRA_DAYS, calendarDays)
                            putExtra(AlarmClock.EXTRA_SKIP_UI, false)
                        }
                        activity.startActivity(retryIntent)
                        result.success(mapOf("ok" to true, "skipUi" to false))
                        return@runOnUiThread
                    } catch (_: Exception) {
                    }
                }
                result.error("alarm", firstError.message ?: "No system clock app handled alarm request", null)
            }
        }
    }

    private fun setSystemTimer(call: MethodCall, result: MethodChannel.Result) {
        val seconds = call.argument<Int>("seconds") ?: 0
        val message = (call.argument<String>("message") ?: "").trim()
        val skipUi = call.argument<Boolean>("skipUi") ?: true
        if (seconds <= 0 || seconds > 86400 * 7) {
            activity.runOnUiThread { result.error("arg", "Invalid timer seconds", null) }
            return
        }
        activity.runOnUiThread {
            try {
                val intent = Intent(AlarmClock.ACTION_SET_TIMER).apply {
                    putExtra(AlarmClock.EXTRA_LENGTH, seconds)
                    if (message.isNotEmpty()) putExtra(AlarmClock.EXTRA_MESSAGE, message)
                    putExtra(AlarmClock.EXTRA_SKIP_UI, skipUi)
                }
                activity.startActivity(intent)
                result.success(mapOf("ok" to true, "skipUi" to skipUi))
            } catch (error: Exception) {
                result.error("timer", error.message ?: "No system clock app handled timer request", null)
            }
        }
    }

    companion object {
        private const val REQUEST_BASE = 8720
        private const val REQUEST_MAX = 8799
    }
}
