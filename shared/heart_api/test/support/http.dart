/// What the route tests share: a mocked HTTP client, and answers stubbed on it
/// for one request each.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:heart_models/heart_models.dart' show ServerRefusal;
import 'package:mockito/mockito.dart';
import 'package:test/test.dart';

import '../mocks.mocks.dart';

export '../mocks.mocks.dart' hide MockHttpVerbs;

/// A mocked HTTP client the tests stub and verify by its verbs (`get`,
/// `post`, …), whose [send] goes to them: network_utils sends every request
/// as an [http.AbortableRequest] through `send`, so the verbs are only ever
/// reached from here. An abort that fires before the stub answers throws
/// [http.RequestAbortedException], as `IOClient` does.
class MockClient extends MockHttpVerbs {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest? request) async {
    final http.Request(:method, :url, :headers, :body) = request! as http.Request;
    final answer = switch (method) {
      'GET' => get(url, headers: headers),
      'POST' => post(url, headers: headers, body: body),
      'PUT' => put(url, headers: headers, body: body),
      'PATCH' => patch(url, headers: headers, body: body),
      'DELETE' => delete(url, headers: headers),
      'HEAD' => head(url, headers: headers),
      _ => throw UnsupportedError(method),
    };
    final aborted = switch (request) {
      http.Abortable(:final abortTrigger?) => () async {
        await abortTrigger;
        throw http.RequestAbortedException(url);
      }(),
      _ => null,
    };
    final response = await Future.any([answer, ?aborted]);
    return http.StreamedResponse(
      Stream.value(response.bodyBytes),
      response.statusCode,
      headers: response.headers,
      request: response.request ?? request,
      reasonPhrase: response.reasonPhrase,
    );
  }
}

/// Has [client] answer [method] [path] (with [query]) with [statusCode] and
/// [body], as the API at [gateway] would.
void respond({
  required http.Client client,
  required String method,
  required String path,
  required int statusCode,
  required Map<String, dynamic> body,
  Map<String, String>? headers,
  String gateway = 'api.example.com',
  Map<String, dynamic>? query,
}) {
  final uri = Uri.https(gateway, path, query?.map((k, v) => MapEntry(k, v.toString())));
  final request = http.Request(method, uri);
  final response = StubResponse(jsonEncode(body), statusCode, request: request, headers: headers ?? const {});

  return switch (method.toUpperCase()) {
    'GET' => when(client.get(uri, headers: anyNamed('headers'))).thenAnswer((_) async => response),
    'POST' => when(
      client.post(uri, headers: anyNamed('headers'), body: anyNamed('body')),
    ).thenAnswer((_) async => response),
    'PUT' => when(
      client.put(uri, headers: anyNamed('headers'), body: anyNamed('body')),
    ).thenAnswer((_) async => response),
    'PATCH' => when(
      client.patch(uri, headers: anyNamed('headers'), body: anyNamed('body')),
    ).thenAnswer((_) async => response),
    'DELETE' => when(client.delete(uri, headers: anyNamed('headers'))).thenAnswer((_) async => response),
    'HEAD' => when(client.head(uri, headers: anyNamed('headers'))).thenAnswer((_) async => response),
    _ => throw UnsupportedError('Unsupported HTTP method: $method'),
  };
}

/// A [ServerRefusal] naming [code], with each of [details] among its own.
Matcher refused(String code, [Map<String, Object?> details = const {}]) {
  return isA<ServerRefusal>()
      .having((refusal) => refusal.code, 'code', code)
      .having(
        (refusal) => refusal.details,
        'details',
        allOf([for (final MapEntry(:key, :value) in details.entries) containsPair(key, value), anything]),
      );
}

/// The [ServerRefusal] [body] reads as: its `code`, and the rest as details.
Matcher refusedAs(Map<String, Object?> body) => refused(body['code'] as String, {...body}..remove('code'));

/// A response with the request it answers, as the client hands it back.
class StubResponse(
  super.body,
  super.statusCode, {
  required super.request,
  super.headers,
}) extends http.Response;
