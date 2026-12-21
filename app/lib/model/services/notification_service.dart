import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../entities/classviva_record.dart';

/// Notifiche locali: novità dal registro dopo ogni refresh e promemoria
/// per verifiche e compiti. Su web e piattaforme non supportate ogni
/// metodo è un no-op.
class NotificationService {
  NotificationService();
  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  static const _newsChannel = 'registro_novita';
  static const _reminderChannel = 'promemoria';
  static const _reminderBase = 10000;

  /// Vero solo dove il plugin ha un'implementazione utile.
  static bool get isSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.macOS);

  Future<void> init() async {
    if (_ready || !isSupported) return;
    try {
      tz_data.initializeTimeZones();
      final localZone = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(localZone.identifier));
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: DarwinInitializationSettings(),
          linux: LinuxInitializationSettings(defaultActionName: 'Apri'),
        ),
      );
      _ready = true;
    } on Object {
      _ready = false;
    }
  }

  /// Chiede il permesso di notifica (necessario da Android 13). Restituisce
  /// falso se negato o non supportato.
  Future<bool> requestPermission() async {
    if (!_ready || !isSupported) return false;
    try {
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      if (android != null) {
        return await android.requestNotificationsPermission() ?? false;
      }
      final ios = _plugin.resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin>();
      if (ios != null) {
        return await ios.requestPermissions(
                alert: true, badge: true, sound: true) ??
            false;
      }
      return true;
    } on Object {
      return false;
    }
  }

  /// Raggruppa le novità del refresh in un'unica notifica espandibile:
  /// "3 novità: Voto 8 di MATEMATICA; Nuova circolare; …".
  Future<void> notifyNews(List<ClassVivaRecord> records) async {
    if (!_ready || records.isEmpty) return;
    final lines = records
        .take(6)
        .map((record) => record.title.trim())
        .where((title) => title.isNotEmpty)
        .toList();
    if (lines.isEmpty) return;
    final extra = records.length - lines.length;
    if (extra > 0) lines.add('…e altre $extra');
    final title = records.length == 1
        ? 'Novità ClasseViva'
        : '${records.length} novità ClasseViva';
    try {
      await _plugin.show(
        id: 0,
        title: title,
        body: lines.join('\n'),
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _newsChannel,
            'Novità registro',
            channelDescription:
                'Avvisi per nuovi voti, comunicazioni e note da ClasseViva',
            importance: Importance.defaultImportance,
            styleInformation: InboxStyleInformation(lines),
          ),
          iOS: const DarwinNotificationDetails(),
        ),
      );
    } on Object {/* permesso negato o piattaforma non supportata */}
  }

  /// Riprogramma i promemoria: una notifica per ogni verifica e compito in
  /// scadenza. I promemoria precedenti vengono cancellati prima di
  /// pianificare i nuovi.
  Future<void> syncReminders(
      List<({int id, String title, String body, DateTime when})>
          reminders) async {
    if (!_ready) return;
    try {
      final pending = await _plugin.pendingNotificationRequests();
      for (final request in pending) {
        if (request.id >= _reminderBase) {
          await _plugin.cancel(id: request.id);
        }
      }
      final now = DateTime.now();
      for (final reminder in reminders.take(30)) {
        if (!reminder.when.isAfter(now)) continue;
        await _plugin.zonedSchedule(
          id: _reminderBase + (reminder.id & 0xFFFF),
          title: reminder.title,
          body: reminder.body,
          scheduledDate: tz.TZDateTime.from(reminder.when, tz.local),
          notificationDetails: const NotificationDetails(
            android: AndroidNotificationDetails(
              _reminderChannel,
              'Promemoria',
              channelDescription:
                  'Avvisi la sera prima di verifiche e compiti',
              importance: Importance.high,
            ),
            iOS: DarwinNotificationDetails(),
          ),
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        );
      }
    } on Object {/* scheduling non supportato */}
  }
}
