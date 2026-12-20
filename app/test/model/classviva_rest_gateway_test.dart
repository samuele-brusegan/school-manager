import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:school_manager/model/contracts/classviva_data_gateway.dart';
import 'package:school_manager/model/contracts/classviva_gateway.dart';
import 'package:school_manager/model/contracts/credential_store.dart';
import 'package:school_manager/model/infrastructure/classviva_rest_gateway.dart';

void main() {
  test(
    'authenticates, derives student id, and parses lesson period fields',
    () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        if (request.url.path.endsWith('/v1/auth/login')) {
          return http.Response(
            jsonEncode({'ident': 'S123456X', 'token': 'test-token'}),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'lessons': [
              {
                'evtDate': '2026-09-21',
                'evtCode': 'LSF0',
                'evtHPos': 2,
                'evtDuration': 1,
                'subjectDesc': 'MATEMATICA',
              },
              {
                'evtDate': '2026-09-21',
                'evtCode': 'LSS0',
                'evtHPos': 2,
                'evtDuration': 1,
                'subjectDesc': 'SOSTEGNO',
              },
            ],
          }),
          200,
        );
      });
      final store = _MemoryCredentialStore();
      final gateway = ClassVivaRestGateway(
        client: client,
        credentialStore: store,
      );
      await gateway.signIn(username: 'S123456X', password: 'secret');
      final lessons = await gateway.lessonsBetween(
        DateTime(2026, 9, 21),
        DateTime(2026, 9, 27),
      );

      expect(jsonDecode(requests.first.body), {
        'ident': null,
        'uid': 'S123456X',
        'pass': 'secret',
      });
      expect(requests.first.headers['Z-Dev-ApiKey'], 'Tg1NWEwNGIgIC0K');
      expect(
        requests[1].url.path,
        '/rest/v1/students/123456/lessons/20260921/20260927',
      );
      expect(requests[1].headers['Z-Auth-Token'], 'test-token');
      expect(lessons, hasLength(1));
      expect(lessons.single.periodNumber, 2);
      expect(lessons.single.subjectName, 'MATEMATICA');
      final restoredGateway = ClassVivaRestGateway(
        client: client,
        credentialStore: store,
      );
      final restoredLessons = await restoredGateway.lessonsBetween(
        DateTime(2026, 9, 21),
        DateTime(2026, 9, 27),
      );
      expect(restoredLessons, hasLength(1));
      expect(requests.last.headers['Z-Auth-Token'], 'test-token');
    },
  );

  test('reports an expired or unsupported session', () async {
    final client = MockClient((_) async => http.Response('denied', 401));
    final store = _MemoryCredentialStore()
      ..studentId = '123456'
      ..token = 'expired';
    final gateway = ClassVivaRestGateway(
      client: client,
      credentialStore: store,
    );
    await expectLater(
      gateway.lessonsBetween(DateTime(2026, 9, 21), DateTime(2026, 9, 27)),
      throwsA(isA<ClassVivaException>()),
    );
  });

  test('parses lesson arguments as agenda-ready records', () async {
    final requests = <http.BaseRequest>[];
    final client = MockClient((request) async {
      requests.add(request);
      return http.Response(
        jsonEncode({
          'lessons': [
            {
              'evtId': 42,
              'evtDate': '2026-09-21',
              'evtCode': 'LSF0',
              'evtHPos': 2,
              'evtDuration': 2,
              'authorName': 'ROSSI MARIO',
              'subjectId': 10,
              'subjectDesc': 'MATEMATICA',
              'lessonType': 'Lezione',
              'lessonArg': 'Equazioni di secondo grado',
            },
          ],
        }),
        200,
      );
    });
    final store = _MemoryCredentialStore()
      ..studentId = '123456'
      ..token = 'test-token';
    final gateway = ClassVivaRestGateway(
      client: client,
      credentialStore: store,
    );

    final records = await gateway.records(
      ClassVivaSection.lessons,
      start: DateTime(2026, 9, 21),
      end: DateTime(2026, 9, 27),
    );

    expect(requests.single.url.path,
        '/rest/v1/students/123456/lessons/20260921/20260927');
    expect(records, hasLength(1));
    final record = records.single;
    expect(record.section, ClassVivaSection.lessons.name);
    expect(record.title, 'MATEMATICA');
    expect(record.subtitle, 'Equazioni di secondo grado');
    expect(record.content, 'Equazioni di secondo grado');
    expect(record.teacherName, 'ROSSI MARIO');
    expect(record.typeLabel, 'Lezione');
    expect(record.date, DateTime(2026, 9, 21));
    expect(record.values['evtHPos'], 2);
  });

  test('parses grade values and notes for the agenda', () async {
    final client = MockClient((request) async {
      return http.Response(
        jsonEncode({
          'grades': [
            {
              'evtId': 77,
              'evtCode': 'GRV0',
              'evtDate': '2026-10-14',
              'subjectId': 10,
              'subjectDesc': 'MATEMATICA',
              'displayValue': '7+',
              'decimalValue': 7.25,
              'componentDesc': 'Scritto',
              'periodDesc': '1° PERIODO',
              'notesForFamily': 'Verifica sulle equazioni',
            },
          ],
        }),
        200,
      );
    });
    final store = _MemoryCredentialStore()
      ..studentId = '123456'
      ..token = 'test-token';
    final gateway = ClassVivaRestGateway(
      client: client,
      credentialStore: store,
    );

    final records = await gateway.records(ClassVivaSection.grades);

    expect(records, hasLength(1));
    final record = records.single;
    expect(record.typeLabel, 'Valutazione');
    expect(record.values['displayValue'], '7+');
    expect(record.content, 'Verifica sulle equazioni');
    expect(record.date, DateTime(2026, 10, 14));
  });
}

class _MemoryCredentialStore implements CredentialStore {
  String? studentId;
  String? token;
  @override
  Future<void> clear() async {
    studentId = null;
    token = null;
  }

  @override
  Future<(String, String)?> read() async =>
      token == null || studentId == null ? null : (studentId!, token!);
  @override
  Future<void> save({
    required String studentId,
    required String token,
    String? username,
    String? password,
    DateTime? expiresAt,
  }) async {
    this.studentId = studentId;
    this.token = token;
  }

  @override
  Future<(String, String)?> readCredentials() async => null;

  @override
  Future<DateTime?> readExpiry() async => null;
}
