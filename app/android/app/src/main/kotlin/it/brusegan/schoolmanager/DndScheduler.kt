package it.brusegan.schoolmanager

import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import org.json.JSONArray

/**
 * Pianifica il silenzio automatico: per ogni finestra [start, end] viene
 * impostato un alarmo che attiva "Non disturbare" a inizio e lo disattiva
 * alla fine. Le finestre sono persistite in SharedPreferences così il
 * BootReceiver può riprogrammarle dopo un riavvio del telefono.
 */
object DndScheduler {
    const val ACTION_DND = "it.brusegan.schoolmanager.DND_CHANGED"
    const val EXTRA_SILENT = "silent"
    private const val PREFS = "dnd_prefs"
    private const val KEY_WINDOWS = "windows"
    private const val MAX_ALARMS = 60

    fun sync(context: Context, windowsJson: String) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_WINDOWS, windowsJson)
            .apply()
        reschedule(context)
    }

    fun reschedule(context: Context) {
        val alarmManager = context.getSystemService(AlarmManager::class.java)
        // Cancella gli allarmi esistenti ricreando i PendingIntent.
        val stored = windows(context)
        for (window in stored) {
            alarmManager.cancel(pendingIntent(context, window.start, true))
            alarmManager.cancel(pendingIntent(context, window.end, false))
        }
        val now = System.currentTimeMillis()
        var scheduled = 0
        for (window in stored) {
            if (window.end <= now || scheduled >= MAX_ALARMS) continue
            if (window.start > now) {
                schedule(alarmManager, context, window.start, true)
                scheduled++
            }
            schedule(alarmManager, context, window.end, false)
            scheduled++
        }
        applyCurrentState(context)
    }

    /** Stato corrente: silenzio se "ora" cade dentro una finestra salvata. */
    fun applyCurrentState(context: Context) {
        val now = System.currentTimeMillis()
        val inside = windows(context).any { now in it.start..<it.end }
        setSilent(context, inside)
    }

    fun setSilent(context: Context, silent: Boolean) {
        val nm = context.getSystemService(NotificationManager::class.java)
        if (!nm.isNotificationPolicyAccessGranted) return
        nm.setInterruptionFilter(
            if (silent) NotificationManager.INTERRUPTION_FILTER_PRIORITY
            else NotificationManager.INTERRUPTION_FILTER_ALL
        )
    }

    private fun schedule(
        alarmManager: AlarmManager,
        context: Context,
        atMillis: Long,
        silent: Boolean,
    ) {
        val intent = pendingIntent(context, atMillis, silent)
        if (alarmManager.canScheduleExactAlarms()) {
            alarmManager.setExactAndAllowWhileIdle(
                AlarmManager.RTC_WAKEUP, atMillis, intent)
        } else {
            alarmManager.setWindow(
                AlarmManager.RTC_WAKEUP, atMillis, 5 * 60 * 1000L, intent)
        }
    }

    private fun pendingIntent(
        context: Context,
        atMillis: Long,
        silent: Boolean,
    ): PendingIntent {
        val intent = Intent(context, DndReceiver::class.java)
            .setAction(ACTION_DND)
            .putExtra(EXTRA_SILENT, silent)
        return PendingIntent.getBroadcast(
            context,
            (atMillis xor if (silent) 1L else 0L).toInt(),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun windows(context: Context): List<Window> {
        val raw = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_WINDOWS, "[]") ?: "[]"
        val result = mutableListOf<Window>()
        val array = JSONArray(raw)
        for (index in 0 until array.length()) {
            val item = array.optJSONObject(index) ?: continue
            result.add(
                Window(
                    item.optLong("start", 0),
                    item.optLong("end", 0),
                )
            )
        }
        return result
    }

    data class Window(val start: Long, val end: Long)
}
