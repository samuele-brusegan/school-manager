import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';

import '../entities/lesson.dart';
import '../entities/subject.dart';
import '../entities/timetable.dart';

/// Sincronizza l'orario con il widget home Android: salva i dati nelle
/// SharedPreferences condivise e chiede l'aggiornamento della vista
/// nativa. No-op fuori da Android o se il plugin non è registrato.
class HomeWidgetSync {
  HomeWidgetSync._();

  static const _providerName = 'SchoolWidgetProvider';

  static bool get _isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Aggiorna il widget con le lezioni di oggi; se oggi non ci sono,
  /// mostra quelle del prossimo giorno di scuola con il nome del giorno.
  static Future<void> sync(Timetable? timetable) async {
    if (!_isSupported) return;
    try {
      final now = DateTime.now();
      final lessons = timetable?.lessons ?? const <Lesson>[];
      final subjects = {
        for (final subject in timetable?.subjects ?? const <Subject>[])
          subject.id: subject.name,
      };
      var label = 'Oggi';
      var dayLessons = lessons
          .where((lesson) => lesson.weekday == now.weekday)
          .toList()
        ..sort((a, b) => a.startMinute.compareTo(b.startMinute));
      var showCurrent = true;
      if (dayLessons.isEmpty) {
        showCurrent = false;
        for (var offset = 1; offset <= 7; offset++) {
          final day = now.add(Duration(days: offset));
          dayLessons = lessons
              .where((lesson) => lesson.weekday == day.weekday)
              .toList()
            ..sort((a, b) => a.startMinute.compareTo(b.startMinute));
          if (dayLessons.isNotEmpty) {
            label = _weekdayName(day.weekday);
            break;
          }
        }
      }
      final nowMinute = now.hour * 60 + now.minute;
      final lines = <String>[
        for (final lesson in dayLessons)
          '${showCurrent && lesson.startMinute <= nowMinute && nowMinute < lesson.endMinute ? '→ ' : ''}'
          '${_clock(lesson.startMinute)}–${_clock(lesson.endMinute)}  ${subjects[lesson.subjectId] ?? 'Materia'}',
      ];
      await HomeWidget.saveWidgetData('widget_title', label);
      await HomeWidget.saveWidgetData('widget_lines', lines.join('\n'));
      await HomeWidget.updateWidget(
        androidName: _providerName,
        qualifiedAndroidName:
            'it.brusegan.schoolmanager.SchoolWidgetProvider',
      );
    } on Object {/* widget non installato o piattaforma non supportata */}
  }

  static String _clock(int minutes) =>
      '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

  static String _weekdayName(int weekday) => switch (weekday) {
        1 => 'Lunedì',
        2 => 'Martedì',
        3 => 'Mercoledì',
        4 => 'Giovedì',
        5 => 'Venerdì',
        6 => 'Sabato',
        _ => 'Domenica',
      };
}
