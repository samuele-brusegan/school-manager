package it.brusegan.schoolmanager

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/// Riceve gli allarmi di inizio/fine lezione e commuta "Non disturbare".
class DndReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != DndScheduler.ACTION_DND) return
        DndScheduler.setSilent(
            context,
            intent.getBooleanExtra(DndScheduler.EXTRA_SILENT, false),
        )
    }
}
