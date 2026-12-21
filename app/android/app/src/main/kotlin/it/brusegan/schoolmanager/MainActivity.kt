package it.brusegan.schoolmanager

import android.content.Intent
import android.app.NotificationManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "it.brusegan.schoolmanager/dnd"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isPolicyGranted" -> {
                    val nm = getSystemService(NotificationManager::class.java)
                    result.success(nm.isNotificationPolicyAccessGranted)
                }
                "requestPolicyAccess" -> {
                    startActivity(
                        Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS)
                    )
                    result.success(null)
                }
                "scheduleDnd" -> {
                    val windows = call.argument<String>("windows") ?: "[]"
                    DndScheduler.sync(applicationContext, windows)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }
}
