package it.brusegan.schoolmanager

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews

/// Widget home con l'orario del giorno (o del prossimo giorno di scuola):
/// i dati arrivano dalle SharedPreferences scritte dal plugin home_widget.
class SchoolWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val prefs = context.getSharedPreferences(
            "HomeWidgetPreferences", Context.MODE_PRIVATE)
        for (appWidgetId in appWidgetIds) {
            val views = RemoteViews(context.packageName, R.layout.widget_school)
            views.setTextViewText(
                R.id.widget_title,
                prefs.getString("widget_title", "Oggi"),
            )
            val lines = prefs.getString("widget_lines", "") ?: ""
            views.setTextViewText(
                R.id.widget_lines,
                lines.ifBlank { "Nessuna lezione in orario" },
            )
            val launch = Intent(context, MainActivity::class.java)
            views.setOnClickPendingIntent(
                R.id.widget_root,
                PendingIntent.getActivity(
                    context,
                    0,
                    launch,
                    PendingIntent.FLAG_UPDATE_CURRENT or
                        PendingIntent.FLAG_IMMUTABLE,
                ),
            )
            appWidgetManager.updateAppWidget(appWidgetId, views)
        }
    }
}
