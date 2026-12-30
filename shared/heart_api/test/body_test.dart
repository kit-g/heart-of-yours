import 'dart:convert';

import 'package:heart_api/src/api.dart';
import 'package:heart_models/heart_models.dart';
import 'package:mockito/mockito.dart';
import 'package:test/test.dart';

import 'support/http.dart';

const _entryId = '01a1b7d4-bf38-7301-b458-4d1ee7dae674';
const _connectionId = '01a1b7d4-bd0d-7eec-a569-2bc08ea3787f';
const _checkInId = '01a1b7d4-bf38-7301-b458-4d1ee7dae675';
final _at = DateTime.utc(2026, 12, 29, 9);

Map<String, dynamic> _entry() => {'id': _entryId, 'content': 'sealed', 'updatedAt': '2026-12-29T09:00:00.000Z'};

Map<String, dynamic> _schedule({bool? reminders}) => {
  'connectionId': _connectionId,
  'every': 'week',
  'startsOn': '2027-01-04',
  'content': 'sealed',
  'updatedAt': '2026-12-29T09:00:00.000Z',
  'due': [
    {'dueOn': '2027-01-04'},
  ],
  'reminders': ?reminders,
};

Map<String, dynamic> _checkIn() => {
  'id': _checkInId,
  'connectionId': _connectionId,
  'clientId': 'muffin',
  'dueOn': '2027-01-04',
  'content': 'sealed',
  'sentAt': '2027-01-04T18:00:00.000Z',
  'updatedAt': '2027-01-04T18:00:00.000Z',
};

/// Body entries and check-ins (#910): ciphertext in, ciphertext out.
void main() {
  late MockClient client;
  late Api api;

  setUp(() {
    client = MockClient();
    api = Api(gateway: 'api.example.com', client: client);
  });

  Object? sentBy(String method, String path) {
    final uri = Uri.https('api.example.com', path);
    final body = switch (method) {
      'PUT' => verify(client.put(uri, headers: anyNamed('headers'), body: captureAnyNamed('body'))).captured.single,
      _ => throw ArgumentError(method),
    };
    return jsonDecode(body as String);
  }

  test('the feed is read from the beginning, or since a cursor with a limit', () async {
    respond(
      client: client,
      method: 'GET',
      path: Router.sealedEntries,
      statusCode: 200,
      body: {
        'entries': [_entry()],
        'deleted': [],
        'hasMore': false,
      },
    );
    respond(
      client: client,
      method: 'GET',
      path: Router.sealedEntries,
      query: {'since': 'c1', 'limit': 500},
      statusCode: 200,
      body: {
        'entries': [],
        'deleted': [
          {'id': _entryId, 'deletedAt': '2026-12-29T10:00:00.000Z'},
        ],
        'cursor': 'c2',
        'hasMore': true,
      },
    );

    expect((await api.getSealedEntries()).entries.single.id, _entryId);
    final page = await api.getSealedEntries(since: 'c1', limit: 500);
    expect((page.deleted.single.id, page.cursor, page.hasMore), (_entryId, 'c2', true));
  });

  test('an entry goes up as its content and when it changed, nothing beside', () async {
    respond(client: client, method: 'PUT', path: Router.sealedEntry(_entryId), statusCode: 201, body: _entry());

    await api.putSealedEntry(SealedEntry(id: _entryId, content: 'sealed', updatedAt: _at));

    expect(sentBy('PUT', Router.sealedEntry(_entryId)), {'content': 'sealed', 'updatedAt': '2026-12-29T09:00:00.000Z'});
  });

  test('a removal answers nothing once gone, and the entry when a later change stands', () async {
    final path = Router.sealedEntry(_entryId);
    respond(
      client: client,
      method: 'DELETE',
      path: path,
      query: {'at': _at.toIso8601String()},
      statusCode: 204,
      body: {},
    );
    expect(await api.deleteSealedEntry(_entryId, at: _at), isNull);

    final later = DateTime.utc(2026, 12, 29, 8);
    respond(
      client: client,
      method: 'DELETE',
      path: path,
      query: {'at': later.toIso8601String()},
      statusCode: 200,
      body: _entry(),
    );
    expect((await api.deleteSealedEntry(_entryId, at: later))?.id, _entryId);
  });

  test('a stale cursor is the refusal whole', () async {
    respond(
      client: client,
      method: 'GET',
      path: Router.sealedEntries,
      query: {'since': 'old'},
      statusCode: 400,
      body: {'error': 'bad request', 'code': 'stale_cursor'},
    );

    expect(api.getSealedEntries(since: 'old'), throwsA(refused('stale_cursor')));
  });

  test('a schedule goes up without its dates, and reminders as the client chose them', () async {
    final path = Router.checkInSchedule(_connectionId);
    respond(client: client, method: 'PUT', path: path, statusCode: 200, body: _schedule());
    respond(
      client: client,
      method: 'PUT',
      path: Router.checkInReminders(_connectionId),
      statusCode: 200,
      body: _schedule(reminders: true),
    );

    await api.putCheckInSchedule(CheckInSchedule.fromJson(_schedule()));
    expect(sentBy('PUT', path), {
      'every': 'week',
      'startsOn': '2027-01-04',
      'content': 'sealed',
      'updatedAt': '2026-12-29T09:00:00.000Z',
    });

    final reminded = await api.putCheckInReminders(_connectionId, on: true, at: _at);
    expect(reminded.reminders, isTrue);
    expect(sentBy('PUT', Router.checkInReminders(_connectionId)), {'on': true, 'at': '2026-12-29T09:00:00.000Z'});
  });

  test('a check-in goes up with its connection and due date, and comes back by the feed', () async {
    respond(client: client, method: 'PUT', path: Router.checkIn(_checkInId), statusCode: 201, body: _checkIn());
    respond(
      client: client,
      method: 'GET',
      path: Router.connectionCheckIns(_connectionId),
      statusCode: 200,
      body: {
        'checkIns': [_checkIn()],
        'deleted': [],
        'hasMore': false,
      },
    );

    await api.putCheckIn(CheckIn.fromJson(_checkIn()));
    expect(sentBy('PUT', Router.checkIn(_checkInId)), {
      'connectionId': _connectionId,
      'dueOn': '2027-01-04',
      'content': 'sealed',
      'updatedAt': '2027-01-04T18:00:00.000Z',
    });
    expect((await api.getCheckIns(_connectionId)).checkIns.single.id, _checkInId);
  });

  test('stopping a schedule and taking a check-in back answer nothing once gone', () async {
    respond(
      client: client,
      method: 'DELETE',
      path: Router.checkInSchedule(_connectionId),
      query: {'at': _at.toIso8601String()},
      statusCode: 204,
      body: {},
    );
    respond(
      client: client,
      method: 'DELETE',
      path: Router.checkIn(_checkInId),
      query: {'at': _at.toIso8601String()},
      statusCode: 204,
      body: {},
    );

    expect(await api.deleteCheckInSchedule(_connectionId, at: _at), isNull);
    expect(await api.deleteCheckIn(_checkInId, at: _at), isNull);
  });
}
