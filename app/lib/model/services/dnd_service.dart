import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../entities/lesson.dart';
import '../entities/period_time.dart';
import '../entities/timetable.dart';

/// Silenzio automatico durante le ore di lezione: le finestre orarie dei
/// prossimi 7 giorni vengono passate al codice nativo, che le traduce in
/// alarmi di sistema (funzionano anche ad app chiusa). No-op fuori da
/// Android.
class DndService {
  DndService._();

  static const _channel =
      MethodChannel('it.brusegan.schoolmanager/dnd');

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Vero se l'app ha l'accesso alle regole "Non disturbare".
  static Future<bool> isPolicyGranted() async {
    if (!isSupported) return false;
    try {
      return await _channel.invokeMethod<bool>('isPolicyGranted') ?? false;
    } on Object {
      return false;
    }
  }

  /// Apre le impostazioni di sistema per concedere l'accesso a Non
  /// disturbare. L'utente deve attivare l'interruttore per l'app.
  static Future<void> requestPolicyAccess() async {
    if (!isSupported) return;
    try {
      await _channel.invokeMethod<void>('requestPolicyAccess');
    } on Object {/* piattaforma non supportata */}
  }

  /// Pianifica il silenzio per i prossimi 7 giorni: per ogni giornata con
  /// almeno una lezione in orario la finestra va dall'inizio della prima
  /// campanella alla fine dell'ultima configurata per quel giorno.
  /// Una lista vuota disattiva ogni alarmo e riporta l'audio normale.
  static Future<void> sync({
    required Timetable? timetable,
    required List<PeriodTime> Function(int weekday) periodsForWeekday,
  }) async {
    if (!isSupported) return;
    try {
      final now = DateTime.now();
      final lessons = timetable?.lessons ?? const <Lesson>[];
      final windows = <Map<String, int>>[];
      for (var offset = 0; offset < 7; offset++) {
        final day = DateTime(now.year, now.month, now.day)
            .add(Duration(days: offset));
        if (lessons.every((lesson) => lesson.weekday != day.weekday)) {
          continue;
        }
        final periods = periodsForWeekday(day.weekday);
        if (periods.isEmpty) continue;
        final start = DateTime(day.year, day.month, day.day)
            .add(Duration(minutes: periods.first.startMinute));
        final end = DateTime(day.year, day.month, day.day)
            .add(Duration(minutes: periods.last.endMinute));
        if (end.isAfter(now)) {
          windows.add({
            'start': start.millisecondsSinceEpoch,
            'end': end.millisecondsSinceEpoch,
          });
        }
      }
      await _channel.invokeMethod<void>(
          'scheduleDnd', {'windows': jsonEncode(windows)});
    } on Object {/* piattaforma non supportata */}
  }
}
