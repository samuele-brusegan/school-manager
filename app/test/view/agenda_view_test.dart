import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:school_manager/controller/school_data_controller.dart';
import 'package:school_manager/controller/theme_controller.dart';
import 'package:school_manager/controller/timetable_controller.dart';
import 'package:school_manager/model/contracts/classviva_data_gateway.dart';
import 'package:school_manager/model/contracts/classviva_gateway.dart';
import 'package:school_manager/model/contracts/school_data_repository.dart';
import 'package:school_manager/model/contracts/theme_preference_repository.dart';
import 'package:school_manager/model/contracts/timetable_repository.dart';
import 'package:school_manager/model/entities/classroom_resource.dart';
import 'package:school_manager/model/entities/classviva_record.dart';
import 'package:school_manager/model/entities/lesson.dart';
import 'package:school_manager/model/entities/period_time.dart';
import 'package:school_manager/model/entities/remote_lesson.dart';
import 'package:school_manager/model/entities/study_task.dart';
import 'package:school_manager/model/entities/subject.dart';
import 'package:school_manager/view/agenda_view.dart';

void main() {
  test('snaps slightly wrong event times to the bell schedule', () {
    final periods = [
      PeriodTime(number: 4, startMinute: 665, endMinute: 720),
      PeriodTime(number: 5, startMinute: 725, endMinute: 780),
    ];

    expect(snapAgendaTimeToPeriods(720, 780, periods), (725, 780));
    expect(snapAgendaTimeToPeriods(720, 750, periods), (725, 780));
    expect(snapAgendaTimeToPeriods(600, 630, periods), (600, 630));
    expect(snapAgendaTimeToPeriods(720, 780, const []), (720, 780));
  });

  test('maps approximate Wednesday events to the configured school slots', () {
    final periods = [
      PeriodTime(number: 1, startMinute: 480, endMinute: 535),
      PeriodTime(number: 2, startMinute: 535, endMinute: 590),
      PeriodTime(number: 3, startMinute: 600, endMinute: 655),
      PeriodTime(number: 4, startMinute: 655, endMinute: 710),
      PeriodTime(number: 5, startMinute: 725, endMinute: 780),
      PeriodTime(number: 6, startMinute: 780, endMinute: 830),
      PeriodTime(number: 7, startMinute: 830, endMinute: 880),
    ];

    // Casi reali: 10:50-11:30 e 12:00-13:40.
    expect(snapAgendaTimeToPeriods(650, 690, periods), (655, 710));
    expect(snapAgendaTimeToPeriods(720, 820, periods), (725, 830));
  });

  test('uses the ClasseViva period position when available', () {
    final periods = [
      PeriodTime(number: 4, startMinute: 655, endMinute: 710),
      PeriodTime(number: 5, startMinute: 725, endMinute: 780),
      PeriodTime(number: 6, startMinute: 780, endMinute: 830),
    ];
    final record = ClassVivaRecord(
      id: 'event-1',
      section: ClassVivaSection.agenda.name,
      title: 'LETTERE',
      subtitle: 'Interrogazioni',
      values: const {'evtHPos': 5, 'evtDuration': 2},
    );

    expect(snapAgendaRecordToPeriods(record, 720, null, periods), (725, 830));
  });

  test('uses cached lessons to extend an event across consecutive periods', () {
    final periods = [
      PeriodTime(number: 5, startMinute: 725, endMinute: 780),
      PeriodTime(number: 6, startMinute: 780, endMinute: 830),
    ];
    final date = DateTime(2026, 12, 23);
    final event = ClassVivaRecord(
      id: 'event-1',
      section: ClassVivaSection.agenda.name,
      title: 'LETTERE',
      subtitle: 'Interrogazioni',
      date: date,
      values: const {'subjectId': 10, 'subjectDesc': 'LETTERE'},
    );
    final lessons = [
      for (final position in const [5, 6])
        ClassVivaRecord(
          id: 'lesson-$position',
          section: ClassVivaSection.lessons.name,
          title: 'LETTERE',
          subtitle: 'Interrogazioni',
          date: date,
          values: {
            'subjectId': 10,
            'subjectDesc': 'LETTERE',
            'evtHPos': position,
            'evtDuration': 1,
          },
        ),
    ];

    expect(
      snapAgendaRecordToPeriods(event, 720, null, periods,
          lessonRecords: lessons),
      (725, 830),
    );

    final otherSubjectLessons = [
      for (final lesson in lessons)
        ClassVivaRecord(
          id: lesson.id,
          section: lesson.section,
          title: 'STORIA',
          subtitle: lesson.subtitle,
          date: lesson.date,
          values: {...lesson.values, 'subjectId': 11},
        ),
    ];
    expect(
      snapAgendaRecordToPeriods(event, 720, null, periods,
          lessonRecords: otherSubjectLessons),
      (725, 780),
    );
  });

  testWidgets('expands a register event across its configured periods',
      (tester) async {
    final timetableRepository = _MemoryTimetableRepository()
      ..periods.addAll([
        PeriodTime(number: 5, startMinute: 725, endMinute: 780),
        PeriodTime(number: 6, startMinute: 780, endMinute: 830),
      ]);
    final timetableController = TimetableController(timetableRepository);
    await timetableController.load();
    final schoolController = SchoolDataController(
      dataGateway: _FakeClassVivaGateway(),
      sessionGateway: _FakeClassVivaGateway(),
      repository: _MemorySchoolDataRepository(),
    );
    final today = DateTime.now();
    final date = DateTime(today.year, today.month, today.day);
    final begin =
        DateTime(date.year, date.month, date.day, 12).toUtc().toIso8601String();
    schoolController.records[ClassVivaSection.lessons] = [
      for (final position in const [5, 6])
        ClassVivaRecord(
          id: 'lesson-$position',
          section: ClassVivaSection.lessons.name,
          title: 'LETTERE',
          subtitle: 'Interrogazioni generali',
          date: date,
          values: {
            'evtCode': 'LSF0',
            'subjectId': 10,
            'subjectDesc': 'LETTERE',
            'evtHPos': position,
            'evtDuration': 1,
          },
        ),
    ];
    schoolController.records[ClassVivaSection.agenda] = [
      ClassVivaRecord(
        id: 'event-1',
        section: ClassVivaSection.agenda.name,
        title: 'LETTERE',
        subtitle: 'Interrogazioni generali',
        date: date,
        values: {
          'evtCode': 'AGCR',
          'subjectId': 10,
          'subjectDesc': 'LETTERE',
          'evtDatetimeBegin': begin,
        },
      ),
    ];

    await tester.binding.setSurfaceSize(const Size(500, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AgendaView(
          controller: schoolController,
          timetableController: timetableController,
          themeController: ThemeController(_MemoryThemeRepository()),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Interrogazioni generali'));
    await tester.pumpAndSettle();

    expect(find.textContaining('12:05 – 13:50'), findsOneWidget);
  });

  testWidgets('shows grades and teacher messages but not lesson arguments',
      (tester) async {
    final timetableRepository = _MemoryTimetableRepository()
      ..subjects.add(Subject(
        id: 'math',
        name: 'Matematica',
        classvivaId: '10',
        teachers: ['ROSSI MARIO'],
      ))
      ..periods.addAll([
        PeriodTime(number: 1, startMinute: 480, endMinute: 540),
        PeriodTime(number: 2, startMinute: 540, endMinute: 600),
        PeriodTime(number: 5, startMinute: 725, endMinute: 780),
      ]);
    final timetableController = TimetableController(timetableRepository);
    await timetableController.load();
    final schoolController = SchoolDataController(
      dataGateway: _FakeClassVivaGateway(),
      sessionGateway: _FakeClassVivaGateway(),
      repository: _MemorySchoolDataRepository(),
    );
    final today = DateTime.now();
    final date = DateTime(today.year, today.month, today.day);
    String apiTime(int minute) =>
        DateTime(date.year, date.month, date.day, minute ~/ 60, minute % 60)
            .toUtc()
            .toIso8601String();
    schoolController.records[ClassVivaSection.grades] = [
      ClassVivaRecord(
        id: 'grade-1',
        section: ClassVivaSection.grades.name,
        title: 'MATEMATICA',
        subtitle: '8',
        date: date,
        values: const {
          'evtCode': 'GRV0',
          'subjectId': 10,
          'subjectDesc': 'MATEMATICA',
          'displayValue': '8',
          'componentDesc': 'Scritto',
          'notesForFamily': 'Verifica sulle equazioni',
        },
      ),
    ];
    schoolController.records[ClassVivaSection.lessons] = [
      ClassVivaRecord(
        id: 'lesson-1',
        section: ClassVivaSection.lessons.name,
        title: 'MATEMATICA',
        subtitle: 'Equazioni di secondo grado',
        date: date,
        values: const {
          'evtCode': 'LSF0',
          'evtHPos': 2,
          'evtDuration': 1,
          'subjectId': 10,
          'subjectDesc': 'MATEMATICA',
          'authorName': 'ROSSI MARIO',
          'lessonArg': 'Equazioni di secondo grado',
        },
      ),
      // Anche le righe di compresenza restano disponibili nella cache,
      // ma non devono comparire in agenda.
      ClassVivaRecord(
        id: 'lesson-2',
        section: ClassVivaSection.lessons.name,
        title: 'MATEMATICA',
        subtitle: 'Equazioni di secondo grado',
        date: date,
        values: const {
          'evtCode': 'LSC0',
          'evtHPos': 2,
          'evtDuration': 1,
          'subjectId': 10,
          'subjectDesc': 'MATEMATICA',
          'authorName': 'BIANCHI LUIGI',
          'lessonArg': 'Equazioni di secondo grado',
        },
      ),
    ];
    schoolController.records[ClassVivaSection.agenda] = [
      ClassVivaRecord(
        id: 'homework-1',
        section: ClassVivaSection.agenda.name,
        title: 'MATEMATICA',
        subtitle: 'Fare gli esercizi 1-3',
        date: date,
        values: {
          'evtCode': 'NEWDC',
          'subjectId': 10,
          'subjectDesc': 'MATEMATICA',
          'teacherName': 'ROSSI MARIO',
          'homeworkDesc': 'Fare gli esercizi 1-3',
          'lastTeacherMsg': 'Portate anche il quaderno di teoria',
          'evtDatetimeBegin': apiTime(720),
          'evtDatetimeEnd': apiTime(765),
        },
      ),
    ];

    await tester.binding.setSurfaceSize(const Size(500, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AgendaView(
          controller: schoolController,
          timetableController: timetableController,
          themeController: ThemeController(_MemoryThemeRepository()),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Voto 8'), findsOneWidget);
    expect(find.text('Equazioni di secondo grado'), findsNothing);
    expect(find.text('Fare gli esercizi 1-3'), findsOneWidget);

    await tester.tap(find.text('Fare gli esercizi 1-3'));
    await tester.pumpAndSettle();

    expect(find.text('Messaggio del docente'), findsOneWidget);
    expect(find.text('Portate anche il quaderno di teoria'), findsOneWidget);
    expect(find.textContaining('12:05 – 13:00'), findsOneWidget);
  });
}

class _FakeClassVivaGateway implements ClassVivaGateway, ClassVivaDataGateway {
  @override
  Future<bool> hasSession() async => false;
  @override
  Future<List<RemoteLesson>> lessonsBetween(
          DateTime start, DateTime end) async =>
      const [];
  @override
  Future<({String fileName, Uint8List bytes})> noticeboardAttachment(
          ClassVivaRecord record, int index) async =>
      (fileName: '', bytes: Uint8List(0));
  @override
  Future<String> noticeboardText(ClassVivaRecord record) async => '';
  @override
  Future<List<ClassVivaRecord>> records(ClassVivaSection section,
          {DateTime? start, DateTime? end}) async =>
      const [];
  @override
  Future<void> signIn({required String username, required String password}) =>
      Future.value();
  @override
  Future<void> signOut() => Future.value();
}

class _MemorySchoolDataRepository implements SchoolDataRepository {
  final Map<String, List<ClassVivaRecord>> storedRecords = {};
  final Map<String, bool> flags = {};
  List<StudyTask> storedTasks = [];

  @override
  Future<void> deleteTask(String id) async =>
      storedTasks.removeWhere((task) => task.id == id);
  @override
  Future<DateTime?> getLastUpdated() async => null;
  @override
  Future<bool> hasCachedSection(String section) async =>
      storedRecords.containsKey(section);
  @override
  Future<List<ClassVivaRecord>> getRecords(String section) async =>
      storedRecords[section] ?? const [];
  @override
  Future<List<StudyTask>> getTasks() async => storedTasks;
  @override
  Future<Map<String, bool>> getTestFlags() async => flags;
  @override
  Future<void> saveRecords(
      String section, List<ClassVivaRecord> records) async {
    storedRecords[section] = records;
  }

  @override
  Future<void> saveTask(StudyTask task) async {
    storedTasks.removeWhere((item) => item.id == task.id);
    storedTasks.add(task);
  }

  @override
  Future<void> setTestFlag(String recordId, bool value) async {
    flags[recordId] = value;
  }
}

class _MemoryThemeRepository implements ThemePreferenceRepository {
  @override
  Future<int> getAutoRefreshMinutes() async => 0;
  @override
  Future<bool> getBackgroundSyncEnabled() async => false;
  @override
  Future<bool> getDndDuringLessons() async => false;
  @override
  Future<bool> getNotifyRegisterNews() async => false;
  @override
  Future<bool> getNotifyReminders() async => false;
  @override
  Future<bool> getDebugMode() async => false;
  @override
  Future<bool> getDebugUnlocked() async => false;
  @override
  Future<double?> getDefaultGradeTarget() async => null;
  @override
  Future<Map<String, double>> getGradeTargets() async => {};
  @override
  Future<bool> getHasSeenWelcome() async => true;
  @override
  Future<bool> getShowAttendanceRate() async => true;
  @override
  Future<String> getThemeMode() async => 'system';
  @override
  Future<String> getWeekendMode() async => 'all';
  @override
  Future<void> saveAutoRefreshMinutes(int minutes) async {}
  @override
  Future<void> saveBackgroundSyncEnabled(bool enabled) async {}
  @override
  Future<void> saveDndDuringLessons(bool enabled) async {}
  @override
  Future<void> saveNotifyRegisterNews(bool enabled) async {}
  @override
  Future<void> saveNotifyReminders(bool enabled) async {}
  @override
  Future<void> saveDebugMode(bool enabled) async {}
  @override
  Future<void> saveDebugUnlocked(bool unlocked) async {}
  @override
  Future<void> saveDefaultGradeTarget(double? target) async {}
  @override
  Future<void> saveGradeTargets(Map<String, double> targets) async {}
  @override
  Future<void> saveHasSeenWelcome(bool seen) async {}
  @override
  Future<void> saveShowAttendanceRate(bool enabled) async {}
  @override
  Future<void> saveThemeMode(String mode) async {}
  @override
  Future<void> saveWeekendMode(String mode) async {}
}

class _MemoryTimetableRepository implements TimetableRepository {
  List<Subject> subjects = [];
  List<Lesson> lessons = [];
  List<PeriodTime> periods = [];
  List<ClassroomResource> resources = [];

  @override
  Future<void> clearAll() async {
    subjects = [];
    lessons = [];
    periods = [];
    resources = [];
  }

  @override
  Future<void> deleteLesson(String id) async =>
      lessons.removeWhere((lesson) => lesson.id == id);
  @override
  Future<void> deleteResource(String id) async =>
      resources.removeWhere((resource) => resource.id == id);
  @override
  Future<void> deleteSubject(String id) async {
    subjects.removeWhere((subject) => subject.id == id);
    lessons.removeWhere((lesson) => lesson.subjectId == id);
  }

  @override
  Future<Map<String, Object?>> exportConfig() async => {};
  @override
  Future<List<Lesson>> getLessons() async => List.of(lessons);
  @override
  Future<List<PeriodTime>> getPeriodTimes() async => List.of(periods);
  @override
  Future<List<ClassroomResource>> getResources() async => List.of(resources);
  @override
  Future<List<Subject>> getSubjects() async => List.of(subjects);
  @override
  Future<void> importConfig(Map<String, Object?> data) async {}
  @override
  Future<void> replaceAll(
      {required List<Subject> subjects, required List<Lesson> lessons}) async {
    this.subjects = List.of(subjects);
    this.lessons = List.of(lessons);
  }

  @override
  Future<void> saveLesson(Lesson lesson) async {
    lessons.removeWhere((item) => item.id == lesson.id);
    lessons.add(lesson);
  }

  @override
  Future<void> savePeriodTimes(List<PeriodTime> periods) async =>
      this.periods = List.of(periods);
  @override
  Future<void> saveResource(ClassroomResource resource) async {
    resources.removeWhere((item) => item.id == resource.id);
    resources.add(resource);
  }

  @override
  Future<void> saveSubject(Subject subject) async {
    subjects.removeWhere((item) => item.id == subject.id);
    subjects.add(subject);
  }
}
