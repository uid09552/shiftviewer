// Roster change notices (#23): the unread count on the bell, the list with
// "Tue 24 Nov: Early → Late (ICU)" entries, acknowledging one or all, and the
// marker on changed days until they are acknowledged. The home screen test
// also covers #25's month chip and "not published yet" state end to end.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:provider/provider.dart';
import 'package:shiftviewer/l10n/app_localizations.dart';
import 'package:shiftviewer/models/admin_models.dart';
import 'package:shiftviewer/models/models.dart';
import 'package:shiftviewer/screens/home_screen.dart';
import 'package:shiftviewer/services/api_client.dart';
import 'package:shiftviewer/services/app_settings.dart';
import 'package:shiftviewer/services/auth_browser.dart';
import 'package:shiftviewer/services/auth_service.dart';
import 'package:shiftviewer/services/shift_data_controller.dart';
import 'package:shiftviewer/services/token_store.dart';
import 'package:shiftviewer/widgets/change_notices.dart';
import 'package:shiftviewer/widgets/month_view.dart';

const _base = 'https://example.test/api/v1';
const _settings = AppSettings(baseUrl: _base);

Map<String, dynamic> _notice(
  String id, {
  String employeeId = 'e1',
  String date = '2026-11-24',
  Map<String, dynamic>? before = const {
    'shift_id': 's1',
    'shift_name': 'Early',
    'workstation_id': 'w1',
    'workstation_name': 'ICU',
  },
  Map<String, dynamic>? after = const {
    'shift_id': 's2',
    'shift_name': 'Late',
    'workstation_id': 'w1',
    'workstation_name': 'ICU',
  },
  String source = 'manual',
  String? reason,
  String createdAt = '2026-11-20T08:00:00Z',
}) =>
    {
      'id': id,
      'employee_id': employeeId,
      'employee_name': 'Ada',
      'date': date,
      'before': before,
      'after': after,
      'source': source,
      'actor': 'pia@example.test',
      'reason': reason,
      'created_at': createdAt,
      'acknowledged_at': null,
    };

/// A fake backend with change notices; records every request.
class _Backend {
  final requests = <http.Request>[];
  List<Map<String, dynamic>> notices = [];
  Set<String> roles = {'shift-viewer'};
  Map<String, dynamic> months = {};

  http.Client client() => MockClient((req) async {
        requests.add(req);
        final path = req.url.path.replaceFirst('/api/v1', '');
        Object? body;
        if (req.method == 'POST' && path == '/roster-change-notices/acknowledge') {
          final sent = req.body.isEmpty
              ? const <String, dynamic>{}
              : jsonDecode(req.body) as Map<String, dynamic>;
          final ids = (sent['ids'] as List?)?.cast<String>();
          final before = notices.length;
          notices.removeWhere((n) => ids == null || ids.contains(n['id']));
          body = {'acknowledged': before - notices.length};
        } else {
          body = switch (path) {
            '/self' => {
                'email': 'ada@example.test',
                'roles': roles.toList(),
                'employee_id': 'e1',
              },
            '/employees' => {
                'data': [
                  {'id': 'e1', 'name': 'Ada', 'email': 'ada@example.test'},
                  {'id': 'e2', 'name': 'Bob', 'email': 'bob@example.test'},
                ],
                'total': 2,
              },
            '/confirmed-shift-plans' => {'data': <Object>[], 'total': 0},
            '/roster-months' => months.values.toList(),
            '/roster-change-notices/unread-count' => {'count': notices.length},
            '/roster-change-notices' => notices,
            _ => <Object>[],
          };
        }
        return http.Response(jsonEncode(body), 200,
            headers: {'content-type': 'application/json'});
      });
}

Future<ShiftDataController> _loaded(_Backend backend) async {
  final data = ShiftDataController(_settings, httpClientFactory: backend.client);
  await data.refresh(DateTime(2026, 11, 1), DateTime(2026, 11, 30));
  await data.settleScope();
  await data.refreshNotices();
  return data;
}

Widget _app(Widget child) => MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    );

void main() {
  setUpAll(() => initializeDateFormatting());

  test('decodes a notice, removed and absence sides included', () {
    final n = RosterChangeNotice.fromJson(_notice(
      'n1',
      after: {'absence_type': 'sick'},
      reason: 'Krank',
    ));
    expect(n.date, DateTime(2026, 11, 24));
    expect(n.before?.shiftName, 'Early');
    expect(n.after?.absenceType, 'sick');
    expect(n.reason, 'Krank');
    expect(n.acknowledged, isFalse);
    final removed = RosterChangeNotice.fromJson(_notice('n2', after: null));
    expect(removed.after, isNull);
  });

  group('ShiftApiClient', () {
    test('lists, counts and acknowledges as openapi.yaml says', () async {
      final sent = <http.Request>[];
      final client = ShiftApiClient(
        _settings,
        client: MockClient((req) async {
          sent.add(req);
          final body = switch (req.url.path) {
            '/api/v1/roster-change-notices/unread-count' => {'count': 3},
            '/api/v1/roster-change-notices/acknowledge' => {'acknowledged': 2},
            _ => [_notice('n1')],
          };
          return http.Response(jsonEncode(body), 200);
        }),
      );
      final list = await client.rosterChangeNotices(
          employeeId: 'e1', acknowledged: false);
      expect(list.single.id, 'n1');
      expect(sent.last.url.queryParameters,
          {'employee_id': 'e1', 'acknowledged': 'false'});
      expect(await client.unreadRosterChangeNoticeCount(), 3);

      expect(await client.acknowledgeRosterChangeNotices(ids: ['n1', 'n2']), 2);
      expect(sent.last.method, 'POST');
      expect(jsonDecode(sent.last.body), {
        'ids': ['n1', 'n2'],
      });
      await client.acknowledgeRosterChangeNotices();
      expect(jsonDecode(sent.last.body), isEmpty,
          reason: 'no ids = all of the caller\'s unread notices');
    });
  });

  group('ShiftDataController', () {
    test('a viewer reads their unread notices; days are marked', () async {
      final backend = _Backend()
        ..notices = [
          _notice('n1'),
          _notice('n2', date: '2026-11-26', createdAt: '2026-11-21T08:00:00Z'),
        ];
      final data = await _loaded(backend);
      expect(data.noticesAvailable, isTrue);
      expect(data.unreadNoticeCount, 2);
      expect(data.unreadNotices.first.id, 'n2', reason: 'newest first');
      expect(data.unreadNoticesForDay(DateTime(2026, 11, 24)).single.id, 'n1');
      final listed = backend.requests
          .lastWhere((r) => r.url.path.endsWith('/roster-change-notices'));
      expect(listed.url.queryParameters, {'acknowledged': 'false'},
          reason: 'the server narrows a viewer to themself');

      expect(await data.acknowledgeNotices(['n1']), isNull);
      expect(data.unreadNoticeCount, 1);
      expect(data.unreadNoticesForDay(DateTime(2026, 11, 24)), isEmpty);

      expect(await data.acknowledgeNotices(), isNull);
      expect(data.unreadNoticeCount, 0);
      expect(data.unreadNotices, isEmpty);
    });

    test('a planner lists only their own notices', () async {
      final backend = _Backend()
        ..roles = {'shift-planner'}
        ..notices = [_notice('n1')];
      final data = await _loaded(backend);
      final listed = backend.requests
          .lastWhere((r) => r.url.path.endsWith('/roster-change-notices'));
      expect(listed.url.queryParameters,
          {'employee_id': 'e1', 'acknowledged': 'false'});

      // Someone else in scope: their days carry none of the caller's notices.
      expect(data.unreadNoticesForDay(DateTime(2026, 11, 24)), hasLength(1));
      data.selectEmployee('e2');
      expect(data.unreadNoticesForDay(DateTime(2026, 11, 24)), isEmpty);
    });

    test('a backend without notices hides the bell', () async {
      final data = ShiftDataController(
        _settings,
        httpClientFactory: () => MockClient((req) async {
          if (req.url.path.contains('roster-change-notices')) {
            return http.Response('not found', 404);
          }
          if (req.url.path.endsWith('/employees')) {
            return http.Response(
                jsonEncode([
                  {'id': 'e1', 'name': 'Ada', 'email': 'ada@example.test'},
                ]),
                200);
          }
          return http.Response('[]', 200);
        }),
      );
      await data.refresh(DateTime(2026, 11, 1), DateTime(2026, 11, 30));
      await data.settleScope(email: 'ada@example.test');
      await data.refreshNotices();
      expect(data.noticesAvailable, isFalse);
    });
  });

  group('widgets', () {
    testWidgets('summaries read "Tue 24 Nov: Early → Late (ICU)"',
        (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(_app(Builder(builder: (c) {
        ctx = c;
        return const SizedBox();
      })));
      String summary(Map<String, dynamic> json) =>
          noticeSummary(ctx, RosterChangeNotice.fromJson(json));
      expect(summary(_notice('a')), 'Tue 24 Nov: Early → Late (ICU)');
      expect(
        summary(_notice('b', after: {
          'shift_name': 'Late',
          'workstation_name': 'ER',
        })),
        'Tue 24 Nov: Early (ICU) → Late (ER)',
      );
      expect(summary(_notice('c', before: null)),
          'Tue 24 Nov: nothing planned → Late (ICU)');
      expect(summary(_notice('d', after: {'absence_type': 'sick'})),
          'Tue 24 Nov: Early → Sick (ICU)');
    });

    testWidgets('the list acknowledges one notice, then all', (tester) async {
      final backend = _Backend()
        ..notices = [
          _notice('n1', reason: 'Krankmeldung'),
          _notice('n2', date: '2026-11-26'),
        ];
      late ShiftDataController data;
      await tester.runAsync(() async => data = await _loaded(backend));
      DateTime? opened;
      await tester.pumpWidget(_app(ChangeNoticesList(
        data: data,
        onOpenDay: (d) => opened = d,
      )));

      expect(find.text('Tue 24 Nov: Early → Late (ICU)'), findsOneWidget);
      expect(find.text('Thu 26 Nov: Early → Late (ICU)'), findsOneWidget);
      expect(find.text('Reason: Krankmeldung'), findsOneWidget);
      expect(find.textContaining('Edited by a planner'), findsNWidgets(2));

      await tester.tap(find.text('Tue 24 Nov: Early → Late (ICU)'));
      expect(opened, DateTime(2026, 11, 24));

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('noticeMarkRead-n1')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(find.text('Tue 24 Nov: Early → Late (ICU)'), findsNothing);
      final ack = backend.requests.lastWhere((r) => r.method == 'POST');
      expect(jsonDecode(ack.body), {
        'ids': ['n1'],
      });

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('noticesMarkAllRead')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(find.text('No unread changes. You are up to date.'),
          findsOneWidget);
      expect(find.byKey(const Key('noticesMarkAllRead')), findsNothing);
    });

    testWidgets('changed days carry a marker and say so', (tester) async {
      final backend = _Backend()..notices = [_notice('n1')];
      late ShiftDataController data;
      await tester.runAsync(() async => data = await _loaded(backend));
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_app(MonthView(
        visibleMonth: DateTime(2026, 11),
        selectedDay: null,
        data: data,
        onDaySelected: (_) {},
      )));
      expect(find.byType(ChangedDayMarker), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp(r'Tuesday, November 24.*1 unread roster change')),
        findsOneWidget,
      );
      handle.dispose();
    });
  });

  testWidgets('home: a viewer gets the bell, the month chip and the '
      'not-published state', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final now = DateTime.now();
    final key = RosterMonth.monthKey(now.year, now.month);
    final today =
        '$key-${now.day.toString().padLeft(2, '0')}';
    final backend = _Backend()
      ..notices = [_notice('n1', date: today), _notice('n2', date: today)]
      ..months = {
        for (final m in [
          DateTime(now.year, now.month - 1),
          DateTime(now.year, now.month),
          DateTime(now.year, now.month + 1),
        ])
          RosterMonth.monthKey(m.year, m.month): {
            'month': RosterMonth.monthKey(m.year, m.month),
            'status': 'draft',
          },
      };

    final settings = _Settings();
    final auth = AuthController(
      settings,
      tokenStore: _MemoryTokenStore({
        'access_token': _jwt({
          'sub': 'kc-ada',
          'email': 'ada@example.test',
          'realm_access': {
            'roles': ['shift-viewer'],
          },
        }),
        'refresh_token': 'r',
        'expiry_epoch_ms':
            now.add(const Duration(hours: 1)).millisecondsSinceEpoch,
      }),
      appAuth: FlutterAppAuth(),
    );
    await tester.runAsync(auth.initialize);
    final data =
        ShiftDataController(settings.settings, httpClientFactory: backend.client);

    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<SettingsController>.value(value: settings),
        ChangeNotifierProvider<ShiftDataController>.value(value: data),
        ChangeNotifierProvider<AuthController>.value(value: auth),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const HomeScreen(),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Roster changes: 2 unread'), findsOneWidget);
    expect(find.text('2'), findsOneWidget, reason: 'the badge');
    expect(find.byKey(const Key('unpublishedMonthNotice')), findsWidgets);
    // The day hero and the list both say why the day is empty.
    expect(find.text('Not published yet'), findsWidgets);
    expect(find.text('Off — no shift'), findsNothing);
    expect(find.text('Draft'), findsWidgets);

    await tester.tap(find.byKey(const Key('changeNoticesBell')));
    await tester.pumpAndSettle();
    expect(find.text('Roster changes'), findsOneWidget);
    expect(find.textContaining('Early → Late (ICU)'), findsNWidgets(2));
  });
}

String _jwt(Map<String, dynamic> claims) {
  String part(Map<String, dynamic> m) =>
      base64Url.encode(utf8.encode(jsonEncode(m))).replaceAll('=', '');
  return '${part({'alg': 'none'})}.${part(claims)}.sig';
}

class _MemoryTokenStore extends TokenStore {
  _MemoryTokenStore(this.data) : super(AuthBrowser());
  Map<String, dynamic> data;
  @override
  Future<Map<String, dynamic>> read() async => Map.of(data);
  @override
  Future<void> write(Map<String, dynamic> values) async =>
      data = Map.of(values);
  @override
  Future<void> clear() async => data = {};
}

class _Settings extends SettingsController {
  @override
  AppSettings get settings => const AppSettings(baseUrl: _base);
}
