import 'dart:convert';

import 'package:heart_api/src/api.dart';
import 'package:heart_models/heart_models.dart';
import 'package:mockito/mockito.dart';
import 'package:test/test.dart';

import 'support/http.dart';

const _workoutId = '01a1bd7a-d9f0-7c2e-9b1a-5e2f3c4d5e6f';

/// A reaction as heart-api's contract writes it (docs/2026-11-08.reactions.md).
Map<String, dynamic> _reaction({String kind = 'cheer'}) => {
  'id': '01a1bd7a-da8c-7e1b-ad89-d47c92e465d3',
  'authorId': 'FriendUid',
  'authorName': 'Whiskers',
  'kind': kind,
  'targetType': 'workout',
  'targetId': _workoutId,
  'createdAt': '2026-11-08T23:30:00.000Z',
};

/// Reactions (#580): one word per person per thing, refusals whole.
void main() {
  late MockClient client;
  late Api api;
  final path = Router.reactions('workout', _workoutId);

  setUp(() {
    client = MockClient();
    api = Api(gateway: 'api.example.com', client: client);
  });

  test('getReactions reads who reacted, the counts of every word, and the caller\'s own', () async {
    respond(
      client: client,
      method: 'GET',
      path: path,
      statusCode: 200,
      body: {
        'reactions': [_reaction(), _reaction(kind: 'salute')],
        'counts': {'cheer': 3, 'salute': 1},
        'mine': 'cheer',
      },
    );

    final read = await api.getReactions(.workout, _workoutId);

    expect(read.reactions.map((each) => each.kind), ['cheer', 'salute'], reason: 'an unknown word is kept');
    expect(read.counts, {'cheer': 3, 'salute': 1});
    expect(read.mine, 'cheer');
  });

  test('setReaction puts the word with when it was left', () async {
    respond(client: client, method: 'PUT', path: path, statusCode: 201, body: _reaction());

    final left = await api.setReaction(.workout, _workoutId, kind: 'cheer', at: DateTime.utc(2026, 11, 8, 23, 30));

    expect(left.targetType, ReactionTarget.workout);
    final sent = verify(
      client.put(
        Uri.https('api.example.com', path),
        headers: anyNamed('headers'),
        body: captureAnyNamed('body'),
      ),
    ).captured.single;
    expect(jsonDecode(sent as String), {'kind': 'cheer', 'at': '2026-11-08T23:30:00.000Z'});
  });

  test('setReaction throws the refusal whole', () async {
    respond(
      client: client,
      method: 'PUT',
      path: path,
      statusCode: 403,
      body: {'error': 'forbidden', 'code': 'forbidden', 'message': 'not yours to react to'},
    );

    expect(api.setReaction(.workout, _workoutId, kind: 'cheer'), throwsA(refused('forbidden')));
  });

  test('removeReaction deletes the caller\'s own', () async {
    respond(client: client, method: 'DELETE', path: path, statusCode: 204, body: {});

    await api.removeReaction(.workout, _workoutId);

    verify(client.delete(Uri.https('api.example.com', path), headers: anyNamed('headers'))).called(1);
  });
}
