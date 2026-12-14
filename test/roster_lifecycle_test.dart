// Roster month status (#25): the month's lifecycle in the toolbar, the
// "not published yet" state a viewer gets for a draft month, and the publish /
// unpublish / unlock / lock actions with their reason.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shiftviewer/l10n/app_localizations.dart';
import 'package:shiftviewer/models/admin_models.dart';
import 'package:shiftviewer/services/api_client.dart';
import 'package:shiftviewer/services/app_settings.dart';
import 'package:shiftviewer/services/shift_data_controller.dart';
import 'package:shiftviewer/widgets/day_detail.dart';
import 'package:shiftviewer/widgets/day_legend.dart';
import 'package:shiftviewer/widgets/roster_month_status.dart';

const _base = 'https://example.test/api/v1';
const _settings = AppSettings(baseUrl: _base);

/// A fake backend holding month statuses; records every request.
class _Backend {
  final requests = <http.Request>[];
  final months = <String, Map<String, dynamic>>{};
  Set<String> roles = {'shift-viewer'};
  int statusCode = 200;

  http.Client client() => MockClient((req) async {
        requests.add(req);
        final path = req.url.path.replaceFirst('/api/v1', '');
        Object? body;
        if (req.method == 'POST' && path.startsWith('/roster-months/')) {
          if (statusCode != 200) {
            return http.Response(
                jsonEncode({'error': 'month is not draft'}), statusCode);
          }
          final parts = path.split('/'); // '', roster-months, key, action
          final key = parts[2];
          final next = switch (parts[3]) {
            'publish' => 'published',
            'unpublish' => 'draft',
            'unlock' => 'published',
            _ => 'locked',
          };
          months[key] = {
            ...?months[key],
            'month': key,
            'status': next,
            'reopened': parts[3] == 'unlock',
            'publish_by': '2026-10-04',
          };
          body = months[key];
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
                ],
                'total': 1,
              },
            '/confirmed-shift-plans' => {'data': <Object>[], 'total': 0},
            '/roster-months' => months.values.toList(),
            '/roster-change-notices/unread-count' => {'count': 0},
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

  group('RosterMonth', () {
    test('reads every field of a /roster-months row', () {
      final m = RosterMonth.tryParse({
        'month': '2026-11',
        'status': 'draft',
        'reopened': false,
        'publish_by': '2026-10-04',
        'deadline': 'due',
        'published_at': null,
      })!;
      expect(m.key, '2026-11');
      expect(m.status, RosterMonthStatus.draft);
      expect(m.deadline, RosterMonthDeadline.due);
      expect(m.publishBy, DateTime(2026, 10, 4));
      expect(m.daysUntilPublishBy(DateTime(2026, 9, 29, 23, 30)), 5);
      expect(m.daysUntilPublishBy(DateTime(2026, 10, 6)), -2);
      expect(m.hasEnded(DateTime(2026, 11, 30)), isFalse);
      expect(m.hasEnded(DateTime(2026, 12, 1)), isTrue);

      final locked = RosterMonth.tryParse({
        'month': '2026-09',
        'status': 'locked',
        'reopened': false,
        'publish_by': '2026-08-04',
        // A deadline only means something for a draft.
        'deadline': 'overdue',
        'published_at': '2026-08-01T10:00:00Z',
        'published_by': 'pia@example.test',
        'locked_by': 'adam@example.test',
      })!;
      expect(locked.deadline, isNull);
      expect(locked.publishedBy, 'pia@example.test');
      expect(locked.publishedAt, isNotNull);
      expect(locked.lockedBy, 'adam@example.test');
      expect(RosterMonth.tryParse({'month': 'soon'}), isNull);
    });
  });

  group('ShiftApiClient roster lifecycle', () {
    late List<http.Request> sent;
    late ShiftApiClient client;

    setUp(() {
      sent = [];
      client = ShiftApiClient(
        _settings,
        client: MockClient((req) async {
          sent.add(req);
          return http.Response(
            jsonEncode({'month': '2026-11', 'status': 'draft'}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
    });

    test('asks for the months of a range as YYYY-MM', () async {
      await client.rosterMonths(
          from: DateTime(2026, 10, 26), to: DateTime(2026, 12, 6));
      expect(sent.single.url.path, '/api/v1/roster-months');
      expect(sent.single.url.queryParameters,
          {'from': '2026-10', 'to': '2026-12'});
    });

    test('publish and lock carry no reason', () async {
      await client.publishRosterMonth(2026, 3);
      await client.lockRosterMonth(2026, 3);
      expect(sent.map((r) => '${r.method} ${r.url.path}'), [
        'POST /api/v1/roster-months/2026-03/publish',
        'POST /api/v1/roster-months/2026-03/lock',
      ]);
      expect(sent.every((r) => !r.headers.containsKey('X-Change-Reason')),
          isTrue);
    });

    test('unpublish and unlock send the reason URL-encoded', () async {
      await client.unpublishRosterMonth(2026, 11, reason: 'Krankmeldung Müller');
      await client.unlockRosterMonth(2026, 11, reason: 'Korrektur');
      expect(sent[0].url.path, '/api/v1/roster-months/2026-11/unpublish');
      expect(sent[0].headers['X-Change-Reason'], 'Krankmeldung%20M%C3%BCller');
      expect(sent[1].url.path, '/api/v1/roster-months/2026-11/unlock');
      expect(sent[1].headers['X-Change-Reason'], 'Korrektur');
    });
  });

  group('ShiftDataController', () {
    test('knows the status of the loaded months', () async {
      final backend = _Backend()
        ..months['2026-11'] = {'month': '2026-11', 'status': 'published'};
      final data = await _loaded(backend);
      expect(data.rosterMonthFor(DateTime(2026, 11, 14))?.status,
          RosterMonthStatus.published);
      expect(data.rosterMonthFor(DateTime(2027, 1, 1)), isNull);
      final asked = backend.requests
          .firstWhere((r) => r.url.path.endsWith('/roster-months'));
      expect(asked.url.queryParameters, {'from': '2026-11', 'to': '2026-11'});
    });

    test('a draft month is "not published yet" for a viewer only', () async {
      final backend = _Backend()
        ..months['2026-11'] = {'month': '2026-11', 'status': 'draft'};
      final viewer = await _loaded(backend);
      expect(viewer.unpublishedFor(DateTime(2026, 11, 3)), isTrue);

      backend.roles = {'shift-planner'};
      final planner = await _loaded(backend);
      expect(planner.unpublishedFor(DateTime(2026, 11, 3)), isFalse,
          reason: 'planners receive the draft entries themselves');
    });

    test('a backend without /roster-months still loads the calendar',
        () async {
      final data = ShiftDataController(
        _settings,
        httpClientFactory: () => MockClient((req) async {
          if (req.url.path.endsWith('/roster-months')) {
            return http.Response('not found', 404);
          }
          return http.Response('[]', 200);
        }),
      );
      await data.refresh(DateTime(2026, 11, 1), DateTime(2026, 11, 30));
      expect(data.error, isNull);
      expect(data.rosterMonthFor(DateTime(2026, 11, 1)), isNull);
    });

    test('changeRosterMonth applies the new status, or reports the refusal',
        () async {
      final backend = _Backend()
        ..roles = {'shift-admin'}
        ..months['2026-11'] = {'month': '2026-11', 'status': 'draft'};
      final data = await _loaded(backend);
      final nov = data.rosterMonthFor(DateTime(2026, 11, 1))!;

      expect(await data.changeRosterMonth(nov, RosterMonthAction.publish),
          isNull);
      expect(data.rosterMonthFor(DateTime(2026, 11, 1))!.status,
          RosterMonthStatus.published);

      backend.statusCode = 409;
      final failure =
          await data.changeRosterMonth(nov, RosterMonthAction.publish);
      expect(failure?.statusCode, 409);
      expect(failure?.detail, 'month is not draft');
    });
  });

  group('widgets', () {
    testWidgets('the chip shows the status and, for planners, the deadline',
        (tester) async {
      final soon = DateTime.now().add(const Duration(days: 5));
      final month = RosterMonth(
        year: 2026,
        month: 11,
        status: RosterMonthStatus.draft,
        publishBy: DateTime(soon.year, soon.month, soon.day),
        deadline: RosterMonthDeadline.due,
      );
      await tester.pumpWidget(_app(Column(children: [
        RosterMonthChip(month: month, showDeadline: true, onTap: () {}),
        RosterMonthChip(month: month),
      ])));
      expect(find.text('Draft · publish due in 5 days'), findsOneWidget);
      expect(find.text('Draft'), findsOneWidget,
          reason: 'a viewer cannot act on the deadline');
      expect(
        find.bySemanticsLabel(
            'Roster status for November 2026: Draft · publish due in 5 days. '
            'Show details'),
        findsOneWidget,
      );
    });

    testWidgets('a viewer reads "Not published yet" on a draft month',
        (tester) async {
      final backend = _Backend()
        ..months['2026-11'] = {'month': '2026-11', 'status': 'draft'};
      late ShiftDataController data;
      await tester.runAsync(() async => data = await _loaded(backend));
      final day = DateTime(2026, 11, 3);
      await tester.pumpWidget(_app(Column(children: [
        UnpublishedMonthNotice(month: DateTime(2026, 11)),
        DayLegend(day: day, data: data),
        Expanded(child: DayShiftList(day: day, data: data)),
      ])));
      expect(find.text('Not published yet'), findsNWidgets(3));
      expect(find.textContaining('The roster for November 2026 is still'),
          findsOneWidget);
      expect(find.text('No shifts scheduled'), findsNothing);
    });

    testWidgets('a planner publishes a draft month after confirming',
        (tester) async {
      final backend = _Backend()
        ..roles = {'shift-planner'}
        ..months['2026-11'] = {
          'month': '2026-11',
          'status': 'draft',
          'publish_by': '2026-10-04',
          'deadline': 'overdue',
        };
      late ShiftDataController data;
      await tester.runAsync(() async => data = await _loaded(backend));
      final month = data.rosterMonthFor(DateTime(2026, 11, 1))!;

      await tester.pumpWidget(_app(Builder(
        builder: (context) => TextButton(
          onPressed: () => showRosterMonthSheet(context,
              data: data, month: month, canPublish: true, isAdmin: false),
          child: const Text('open'),
        ),
      )));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('Roster for November 2026'), findsOneWidget);
      expect(find.text('Draft · publishing overdue'), findsOneWidget);
      expect(find.text('Publish by Oct 4, 2026'), findsOneWidget);
      expect(find.byKey(const Key('rosterMonthUnpublish')), findsNothing);

      await tester.tap(find.byKey(const Key('rosterMonthPublish')));
      await tester.pumpAndSettle();
      expect(find.text('Publish November 2026?'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(FilledButton, 'Publish month').last);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();

      expect(
        backend.requests.where((r) => r.method == 'POST').map((r) => r.url.path),
        ['/api/v1/roster-months/2026-11/publish'],
      );
      expect(find.text('Published'), findsOneWidget);
      expect(find.byKey(const Key('rosterMonthPublish')), findsNothing,
          reason: 'only an admin acts on a published month');
    });

    testWidgets('an admin takes a month back to draft with a reason',
        (tester) async {
      final backend = _Backend()
        ..roles = {'shift-admin'}
        ..months['2026-11'] = {'month': '2026-11', 'status': 'published'};
      late ShiftDataController data;
      await tester.runAsync(() async => data = await _loaded(backend));
      final month = data.rosterMonthFor(DateTime(2026, 11, 1))!;

      await tester.pumpWidget(_app(Builder(
        builder: (context) => TextButton(
          onPressed: () => showRosterMonthSheet(context,
              data: data, month: month, canPublish: true, isAdmin: true),
          child: const Text('open'),
        ),
      )));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      // Unpublish is offered whether or not the month has ended (lock only
      // once it has).
      await tester.tap(find.byKey(const Key('rosterMonthUnpublish')));
      await tester.pumpAndSettle();

      // No reason, no request.
      final confirm = find.widgetWithText(FilledButton, 'Take back to draft');
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      await tester.enterText(find.byKey(const Key('monthReasonField')),
          'Plan neu rechnen');
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(confirm);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();

      final post = backend.requests.singleWhere((r) => r.method == 'POST');
      expect(post.url.path, '/api/v1/roster-months/2026-11/unpublish');
      expect(post.headers['X-Change-Reason'], 'Plan%20neu%20rechnen');
      expect(data.rosterMonthFor(DateTime(2026, 11, 1))!.status,
          RosterMonthStatus.draft);
    });

    testWidgets('an admin unlocks a locked month', (tester) async {
      final backend = _Backend()
        ..roles = {'shift-admin'}
        ..months['2026-09'] = {'month': '2026-09', 'status': 'locked'};
      final data = ShiftDataController(_settings, httpClientFactory: backend.client);
      await tester.runAsync(() async {
        await data.refresh(DateTime(2026, 9, 1), DateTime(2026, 9, 30));
      });
      final month = data.rosterMonthFor(DateTime(2026, 9, 1))!;

      await tester.pumpWidget(_app(Builder(
        builder: (context) => TextButton(
          onPressed: () => showRosterMonthSheet(context,
              data: data, month: month, canPublish: true, isAdmin: true),
          child: const Text('open'),
        ),
      )));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('rosterMonthPublish')), findsNothing);
      await tester.tap(find.byKey(const Key('rosterMonthUnlock')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const Key('monthReasonField')), 'Nachtrag');
      await tester.pump();
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(FilledButton, 'Unlock month'));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();

      final post = backend.requests.singleWhere((r) => r.method == 'POST');
      expect(post.url.path, '/api/v1/roster-months/2026-09/unlock');
      expect(post.headers['X-Change-Reason'], 'Nachtrag');
      expect(find.textContaining('Reopened by an admin'), findsOneWidget);
    });
  });
}
