// The offline roster: shown when the server cannot be reached, only to its
// owner, without colleagues' addresses, and gone after sign-out.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shiftviewer/services/api_client.dart';
import 'package:shiftviewer/services/app_settings.dart';
import 'package:shiftviewer/services/roster_cache.dart';
import 'package:shiftviewer/services/shift_data_controller.dart';

const _settings = AppSettings(baseUrl: 'https://example.test/api/v1');

bool _online = true;
final _today = dateKey(DateTime.now());

http.Client _client() => MockClient((request) async {
  if (!_online) throw http.ClientException('no network');
  final path = request.url.path.replaceFirst('/api/v1', '');
  final body = switch (path) {
    '/employees' => [
      {'id': 'e1', 'name': 'Ada', 'email': 'ada@example.test'},
      {'id': 'e2', 'name': 'Bob', 'email': 'bob@example.test'},
    ],
    '/confirmed-shift-plans' => [
      {
        'id': 'p1',
        'employee_id': 'e1',
        'shift_id': 's1',
        'date': _today.toIso8601String().substring(0, 10),
      },
    ],
    '/self' => {
      'roles': ['shift-viewer'],
      'employee_id': 'e1',
    },
    _ => <Object>[],
  };
  return http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );
});

ShiftDataController _controller(RosterCache cache) => ShiftDataController(
  _settings,
  httpClientFactory: _client,
  rosterCache: cache,
);

Future<MemoryRosterCache> _filled() async {
  final cache = MemoryRosterCache();
  final data = _controller(cache);
  await data.restoreCache('me');
  await data.refresh(_today, _today);
  await data.settleScope();
  await data.persistCache();
  return cache;
}

void main() {
  setUp(() {
    _online = true;
    ShiftApiClient.retryDelay = Duration.zero;
  });

  test('a cold start without a connection shows the cached roster', () async {
    final cache = await _filled();
    _online = false;

    final data = _controller(cache);
    await data.restoreCache('me');
    expect(data.allPlansForDay(_today), hasLength(1));
    expect(data.lastUpdated, isNotNull);

    await data.refresh(_today, _today);
    await data.settleScope();
    expect(data.offline, isTrue);
    expect(data.ownEmployeeId, 'e1');
    expect(data.allPlansForDay(_today), hasLength(1));

    final wish = await data.placeWishes([_today], 's1');
    expect(wish.failure?.reason, FailureReason.offline);
  });

  test("colleagues' e-mail addresses are not written", () async {
    final cache = await _filled();
    expect(cache.value, contains('ada@example.test'));
    expect(cache.value, isNot(contains('bob@example.test')));
  });

  test('another user gets nothing, and the file is removed', () async {
    final cache = await _filled();
    final data = _controller(cache);
    await data.restoreCache('someone else');
    expect(data.employees, isEmpty);
    expect(cache.value, isNull);
  });

  test('signing out removes the cache and what was loaded', () async {
    final cache = await _filled();
    final data = _controller(cache);
    await data.restoreCache('me');
    await data.clearCache();
    expect(cache.value, isNull);
    expect(data.employees, isEmpty);
    expect(data.allPlansForDay(_today), isEmpty);
  });

  test('a damaged cache is ignored', () async {
    final data = _controller(MemoryRosterCache()..value = '{"version":1');
    await data.restoreCache('me');
    expect(data.employees, isEmpty);
  });
}
