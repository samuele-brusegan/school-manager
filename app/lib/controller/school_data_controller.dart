import 'dart:async';

import 'package:flutter/foundation.dart';

import '../model/contracts/classviva_data_gateway.dart';
import '../model/contracts/classviva_gateway.dart';
import '../model/contracts/school_data_repository.dart';
import '../model/entities/classviva_record.dart';
import '../model/entities/study_task.dart';
import '../model/services/notification_service.dart';
import '../model/services/test_detector.dart';

class SchoolDataController extends ChangeNotifier {
  SchoolDataController({
    required ClassVivaDataGateway dataGateway,
    required ClassVivaGateway sessionGateway,
    required SchoolDataRepository repository,
    NotificationService? notifications,
    bool Function()? notifyNews,
    bool Function()? notifyReminders,
  })  : _dataGateway = dataGateway,
        _sessionGateway = sessionGateway,
        _repository = repository,
        _notifications = notifications,
        _notifyNews = notifyNews ?? (() => false),
        _notifyReminders = notifyReminders ?? (() => false);

  final ClassVivaDataGateway _dataGateway;
  final ClassVivaGateway _sessionGateway;
  final SchoolDataRepository _repository;
  final NotificationService? _notifications;
  final bool Function() _notifyNews;
  final bool Function() _notifyReminders;
  final List<ClassVivaRecord> _pendingNews = [];
  bool _batching = false;

  final Map<ClassVivaSection, List<ClassVivaRecord>> records = {};
  final Map<ClassVivaSection, String> errors = {};
  List<StudyTask> tasks = [];
  Map<String, bool> testFlags = {};
  bool isLoading = false;
  String? message;
  DateTime? lastUpdated;

  Future<void> loadLocal() async {
    for (final section in ClassVivaSection.values) {
      records[section] = await _repository.getRecords(section.name);
    }
    tasks = await _repository.getTasks();
    testFlags = await _repository.getTestFlags();
    lastUpdated = await _repository.getLastUpdated();
    notifyListeners();
  }

  /// Marca o smarca un evento come verifica/prova, sovrascrivendo il
  /// riconoscimento automatico da parole chiave.
  Future<void> setTestFlag(String recordId, bool value) async {
    await _repository.setTestFlag(recordId, value);
    testFlags = await _repository.getTestFlags();
    await _syncReminders();
    notifyListeners();
  }

  /// Vero se esiste una sessione ClasseViva salvata o attiva.
  Future<bool> hasSession() => _sessionGateway.hasSession();

  /// Chiede il permesso di inviare notifiche (Android 13+). Falso se
  /// negato o piattaforma non supportata.
  Future<bool> requestNotificationPermission() async =>
      _notifications?.requestPermission() ?? false;

  /// Testo di una comunicazione di bacheca, senza scaricare il PDF allegato.
  Future<String> noticeboardText(ClassVivaRecord record) =>
      _dataGateway.noticeboardText(record);

  /// Allegato [index] di una comunicazione: byte in memoria, mai su disco.
  Future<({String fileName, Uint8List bytes})> noticeboardAttachment(
          ClassVivaRecord record, int index) =>
      _dataGateway.noticeboardAttachment(record, index);

  Timer? _autoRefreshTimer;
  int _autoRefreshMinutes = 0;

  /// Configura l'aggiornamento automatico dei dati ClasseViva: ogni
  /// [minutes] minuti i dati vengono ricaricati se esiste una sessione
  /// salvata. Un valore <= 0 disattiva l'aggiornamento automatico.
  void setAutoRefreshMinutes(int minutes) {
    _autoRefreshMinutes = minutes;
    _autoRefreshTimer?.cancel();
    _autoRefreshTimer = null;
    if (minutes <= 0) return;
    _autoRefreshTimer = Timer.periodic(
      Duration(minutes: minutes),
      (_) => refreshIfStale(),
    );
  }

  /// Aggiorna i dati se l'ultimo refresh è più vecchio dell'intervallo
  /// configurato o non è mai avvenuto. Chiamato dal timer periodico,
  /// all'avvio dell'app e al ritorno in foreground: con aggiornamento
  /// automatico disattivato o senza sessione salvata non fa nulla.
  Future<void> refreshIfStale() async {
    if (_autoRefreshMinutes <= 0 || isLoading) return;
    final last = lastUpdated;
    if (last != null &&
        DateTime.now().difference(last) <
            Duration(minutes: _autoRefreshMinutes)) {
      return;
    }
    try {
      if (!await hasSession()) return;
    } on Object {
      return;
    }
    await useSavedSession();
  }

  Future<void> signInAndRefresh({
    required String username,
    required String password,
  }) async {
    isLoading = true;
    message = null;
    notifyListeners();
    try {
      await _sessionGateway.signIn(username: username, password: password);
      await _refreshAll();
    } on Object catch (error) {
      message = error.toString();
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  Future<void> useSavedSession() async {
    isLoading = true;
    message = null;
    notifyListeners();
    try {
      await _refreshAll();
    } on Object catch (error) {
      message = error.toString();
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  Future<void> signOut() async {
    await _sessionGateway.signOut();
    message = 'Sessione ClasseViva eliminata.';
    notifyListeners();
  }

  Future<void> refresh() => useSavedSession();

  Future<void> refreshSection(ClassVivaSection section) async {
    errors.remove(section);
    try {
      final now = DateTime.now();
      final schoolYearEnd =
          DateTime(now.month >= 9 ? now.year + 1 : now.year, 8, 31);
      // Agenda e presenze si caricano dall'inizio dell'anno scolastico:
      // anche gli eventi/compiti dei giorni passati restano consultabili.
      final start = switch (section) {
        ClassVivaSection.agenda ||
        ClassVivaSection.lessons ||
        ClassVivaSection.attendance =>
          DateTime(schoolYearEnd.year - 1, 9, 1),
        _ => null,
      };
      final end = section == ClassVivaSection.agenda ||
              section == ClassVivaSection.lessons
          ? schoolYearEnd
          : section == ClassVivaSection.attendance
              ? now
              : null;
      // La sezione notifica le novità solo se era già stata scaricata:
      // al primo download tutto è "nuovo" e si riempirebbe il telefono
      // di notifiche di record vecchi.
      final hadCache = await _repository.hasCachedSection(section.name);
      final previousIds = {
        for (final record in records[section] ?? const <ClassVivaRecord>[])
          record.id,
      };
      final loaded = await _dataGateway.records(
        section,
        start: start,
        end: end,
      );
      await _repository.saveRecords(section.name, loaded);
      records[section] = loaded;
      lastUpdated = DateTime.now();
      if (hadCache && _notifyNews()) {
        _pendingNews
            .addAll(loaded.where((record) => !previousIds.contains(record.id)));
      }
    } on Object catch (error) {
      errors[section] = error.toString();
    }
    if (!_batching) _flushNews();
    notifyListeners();
  }

  Future<void> addTask({
    required String title,
    required DateTime dueDate,
    String subject = '',
    int? startMinute,
    int? endMinute,
  }) async {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) return;
    final task = StudyTask(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      title: cleanTitle,
      dueDate: dueDate,
      subject: subject.trim(),
      startMinute: startMinute,
      endMinute: endMinute,
    );
    await _repository.saveTask(task);
    tasks = await _repository.getTasks();
    await _syncReminders();
    notifyListeners();
  }

  /// Aggiorna titolo, materia o scadenza di un compito personale
  /// esistente (mantenendo id e stato di completamento).
  Future<void> updateTask(StudyTask task) async {
    await _repository.saveTask(task);
    tasks = await _repository.getTasks();
    notifyListeners();
  }

  Future<void> toggleTask(StudyTask task) async {
    final updated = StudyTask(
      id: task.id,
      title: task.title,
      dueDate: task.dueDate,
      subject: task.subject,
      startMinute: task.startMinute,
      endMinute: task.endMinute,
      isDone: !task.isDone,
    );
    await _repository.saveTask(updated);
    tasks = await _repository.getTasks();
    await _syncReminders();
    notifyListeners();
  }

  Future<void> deleteTask(String id) async {
    await _repository.deleteTask(id);
    tasks = await _repository.getTasks();
    await _syncReminders();
    notifyListeners();
  }

  /// Riprogramma i promemoria da record e compiti già caricati (usata
  /// quando l'utente cambia la preferenza delle notifiche).
  Future<void> resyncReminders() => _syncReminders();

  /// Invia una notifica riepilogativa con le novità accumulate dalle
  /// sezioni aggiornate dall'ultimo flush.
  void _flushNews() {
    if (_pendingNews.isEmpty) return;
    final news = [..._pendingNews];
    _pendingNews.clear();
    _notifications?.notifyNews(news);
  }

  /// Riprogramma i promemoria: sera prima (ore 18) delle verifiche e dei
  /// compiti personali in scadenza; se l'orario è già passato cade alle
  /// 7:30 del giorno stesso, quando ancora utile.
  Future<void> _syncReminders() async {
    final notifications = _notifications;
    if (notifications == null) return;
    if (!_notifyReminders()) {
      await notifications.syncReminders(const []);
      return;
    }
    bool isTest(ClassVivaRecord record) =>
        testFlags[record.id] ??
        hasSchoolKeywordText(
            '${record.title} ${record.subtitle} ${record.content ?? ''}');
    final reminders = <({int id, String title, String body, DateTime when})>[];
    void add(int id, String title, String body, DateTime day) {
      var when = DateTime(day.year, day.month, day.day - 1, 18);
      final morning = DateTime(day.year, day.month, day.day, 7, 30);
      if (when.isBefore(DateTime.now())) when = morning;
      reminders.add((id: id, title: title, body: body, when: when));
    }

    final today = DateTime.now();
    final limit = today.add(const Duration(days: 14));
    for (final record
        in records[ClassVivaSection.agenda] ?? const <ClassVivaRecord>[]) {
      final date = record.date;
      if (date == null || !isTest(record)) continue;
      final day = DateTime(date.year, date.month, date.day);
      if (day.isAfter(limit) ||
          day.isBefore(DateTime(today.year, today.month, today.day))) {
        continue;
      }
      add(record.id.hashCode, 'Domani: ${record.title}',
          record.subjectName ?? 'Verifica', day);
    }
    for (final task in tasks.where((task) => !task.isDone)) {
      final day =
          DateTime(task.dueDate.year, task.dueDate.month, task.dueDate.day);
      add(task.id.hashCode, 'Compito in scadenza', task.title, day);
    }
    await notifications.syncReminders(reminders);
  }

  Future<void> _refreshAll() async {
    _batching = true;
    try {
      for (final section in ClassVivaSection.values) {
        await refreshSection(section);
      }
    } finally {
      _batching = false;
    }
    _flushNews();
    await _syncReminders();
    final failures = errors.length;
    if (failures == ClassVivaSection.values.length) {
      message = errors.values.first;
    } else if (failures > 0) {
      message =
          'Alcune sezioni non sono disponibili. I dati salvati restano visibili.';
    } else {
      message = 'Dati ClasseViva aggiornati.';
    }
  }
}
