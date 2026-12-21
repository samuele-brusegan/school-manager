package it.brusegan.schoolmanager

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/// Dopo un riavvio gli alarmi di sistema vengono persi: riprogramma le
/// finestre di silenzio salvate in SharedPreferences.
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED) {
            DndScheduler.reschedule(context)
        }
    }
}
