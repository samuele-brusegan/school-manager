import '../entities/classviva_record.dart';
import '../entities/study_task.dart';

abstract interface class SchoolDataRepository {
  Future<List<ClassVivaRecord>> getRecords(String section);

  /// Vero se la sezione è già stata scaricata almeno una volta (anche se
  /// vuota): distingue "nessun record" da "mai sincronizzata".
  Future<bool> hasCachedSection(String section);
  Future<DateTime?> getLastUpdated();
  Future<void> saveRecords(String section, List<ClassVivaRecord> records);
  Future<List<StudyTask>> getTasks();
  Future<void> saveTask(StudyTask task);
  Future<void> deleteTask(String id);
  Future<Map<String, bool>> getTestFlags();
  Future<void> setTestFlag(String recordId, bool value);
}
