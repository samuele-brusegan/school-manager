import 'package:flutter_test/flutter_test.dart';
import 'package:school_manager/model/entities/classviva_record.dart';

void main() {
  test('extracts a teacher message from string and object payloads', () {
    ClassVivaRecord record(Object? message) => ClassVivaRecord(
          id: '1',
          section: 'agenda',
          title: 'Compito',
          subtitle: '',
          values: {'lastTeacherMsg': message},
        );

    expect(record('Controllare il file allegato').teacherMessage,
        'Controllare il file allegato');
    expect(
      record({'message': 'Ho corretto la consegna'}).teacherMessage,
      'Ho corretto la consegna',
    );
    expect(
      record([
        {'text': 'Ripetere l’esercizio 4'}
      ]).teacherMessage,
      'Ripetere l’esercizio 4',
    );
    expect(record(null).teacherMessage, isNull);
    expect(record({'attachments': []}).teacherMessage, isNull);
  });
}
