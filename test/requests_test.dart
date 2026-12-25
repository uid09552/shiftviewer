// Shift swaps, leave, open shifts and the profile, against a mocked backend.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shiftviewer/l10n/app_localizations.dart';
import 'package:shiftviewer/models/models.dart';
import 'package:shiftviewer/screens/requests/leave_screen.dart';
import 'package:shiftviewer/screens/requests/open_shifts_screen.dart';
import 'package:shiftviewer/screens/requests/profile_screen.dart';
import 'package:shiftviewer/screens/requests/swaps_screen.dart';
import 'package:shiftviewer/services/app_settings.dart';
import 'package:shiftviewer/services/month_stats.dart';
import 'package:shiftviewer/services/shift_data_controller.dart';

const _base = 'https://example.test/api/v1';

String _iso(DateTime d) => d.toIso8601String().substring(0, 10);
final _soon = dateKey(DateTime.now().add(const Duration(days: 3)));

/// Writes seen by the fake backend, as `METHOD path`, with their headers.
final _writes = <http.Request>[];

/// Answers from [routes] (`path` → JSON); unknown paths are 404.
http.Client Function() _api(Map<String, Object?> routes) =>
    () => MockClient((request) async {
      final path = request.url.path.replaceFirst('/api/v1', '');
      if (request.method != 'GET') {
        _writes.add(request);
        if (path.endsWith('/approve') &&
            request.headers['X-Change-Reason'] == null) {
          return http.Response('{"error":"reason_required"}', 428);
        }
        return http.Response('', 200);
      }
      if (!routes.containsKey(path)) {
        return http.Response('{"error":"not found"}', 404);
      }
      return http.Response.bytes(
        utf8.encode(jsonEncode(routes[path])),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

const _roster = <String, Object?>{
  '/employees': {
    'data': [
      {'id': 'e1', 'name': 'Ada', 'email': 'ada@example.test'},
      {'id': 'e2', 'name': 'Bob', 'email': 'bob@example.test'},
    ],
    'total': 2,
  },
  '/shifts': [
    {
      'id': 's1',
      'name': 'Early',
      'short_name': 'E',
      'color': '#00ff00',
      'weekday_times': <Object>[],
    },
  ],
  '/workstations': <Object>[],
  '/confirmed-shift-plans': {'data': <Object>[], 'total': 0},
  '/shift-wishes': <Object>[],
  '/self': {
    'roles': ['shift-viewer'],
    'employee_id': 'e1',
  },
};

Map<String, Object?> _swap(String status) => {
  'id': 'w1',
  'status': status,
  'requester': {'employee_id': 'e2', 'date': _iso(_soon), 'shift_id': 's1'},
  'colleague': {'employee_id': 'e1', 'date': _iso(_soon), 'shift_id': 's1'},
};

Future<void> _pump(
  WidgetTester tester,
  Widget screen,
  Map<String, Object?> routes,
) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  _writes.clear();
  final data = ShiftDataController(
    const AppSettings(baseUrl: _base),
    httpClientFactory: _api({..._roster, ...routes}),
  );
  await tester.runAsync(() async {
    await data.refresh(_soon, _soon);
    await data.settleScope();
  });
  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: data,
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: screen,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the named colleague can accept a swap', (tester) async {
    await _pump(tester, const SwapsScreen(planner: false), {
      '/shift-swaps': [_swap('pending_colleague')],
    });
    expect(find.text('Waiting for colleague'), findsOneWidget);
    await tester.tap(find.text('Accept'));
    await tester.pumpAndSettle();
    expect(_writes.single.url.path, endsWith('/shift-swaps/w1/accept'));
  });

  testWidgets('a planner sees warnings and approves with a reason', (
    tester,
  ) async {
    await _pump(tester, const SwapsScreen(planner: true), {
      '/shift-swaps': [_swap('pending_planner')],
      '/shift-swaps/w1': {
        ..._swap('pending_planner'),
        'warnings': [
          {
            'name': 'Bob',
            'violations': ['rest too short'],
          },
        ],
      },
    });
    expect(find.text('Bob: rest too short'), findsOneWidget);

    await tester.tap(find.text('Approve'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'agreed');
    await tester.pump();
    await tester.tap(find.byType(FilledButton).last);
    await tester.pumpAndSettle();
    expect(_writes, hasLength(2));
    expect(_writes.last.headers['X-Change-Reason'], 'agreed');
  });

  testWidgets('an employee withdraws their own pending leave', (tester) async {
    await _pump(tester, const LeaveScreen(planner: false), {
      '/leave-requests': [
        {
          'id': 'l1',
          'employee_id': 'e1',
          'start_date': _iso(_soon),
          'end_date': _iso(_soon),
          'status': 'pending',
        },
      ],
    });
    expect(find.text('Request leave'), findsOneWidget);
    await tester.tap(find.text('Withdraw request'));
    await tester.pumpAndSettle();
    expect(_writes.single.url.path, endsWith('/leave-requests/l1/cancel'));
  });

  testWidgets('open shifts: volunteer when eligible, else say why not', (
    tester,
  ) async {
    Map<String, Object?> offer(String id, bool eligible) => {
      'id': id,
      'date': _iso(_soon),
      'shift_id': 's1',
      'status': 'open',
      'eligible': eligible,
      'reasons': eligible ? <String>[] : ['already working that day'],
    };
    await _pump(tester, const OpenShiftsScreen(planner: false), {
      '/open-shifts': [offer('o1', true), offer('o2', false)],
    });
    expect(find.text('• already working that day'), findsOneWidget);
    await tester.tap(find.text('Volunteer'));
    await tester.pumpAndSettle();
    expect(_writes.single.url.path, endsWith('/open-shifts/o1/volunteer'));
  });

  testWidgets('a backend without the feature says so', (tester) async {
    await _pump(tester, const OpenShiftsScreen(planner: false), {});
    expect(
      find.text('This server does not offer this feature.'),
      findsOneWidget,
    );
  });

  testWidgets('the profile leaves out sections the server refuses', (
    tester,
  ) async {
    await _pump(tester, const ProfileScreen(planner: false), {
      '/employees/e1': {
        'id': 'e1',
        'name': 'Ada',
        'effective_weekly_working_hours': 35,
      },
      '/employees/e1/confirmed-shift-plans': <Object>[],
      '/employees/e1/capabilities': [
        {'id': 'c1', 'name': 'ICU', 'valid_until': '2000-01-01'},
      ],
    });
    expect(find.textContaining('h planned'), findsOneWidget);
    expect(find.textContaining('Expired on'), findsOneWidget);
    expect(find.text('Standing availability'), findsNothing);
  });

  test('month stats count hours, nights and weekends', () {
    const night = Shift(
      id: 'n',
      name: 'Night',
      shortName: 'N',
      color: '#000000',
      order: 0,
      weekdayTimes: [
        WeekdayTime(
          weekday: 5,
          startTime: '22:00',
          endTime: '06:00',
          minEmployees: 1,
        ),
      ],
    );
    ConfirmedShiftPlan plan(int day, {bool present = true}) =>
        ConfirmedShiftPlan(
          id: '$day',
          employeeId: 'e1',
          shiftId: 'n',
          workstationId: null,
          date: DateTime(2026, 6, day),
          isPresent: present,
          absenceType: null,
          creationType: 'manual',
        );
    final stats = MonthStats.compute(
      month: DateTime(2026, 6),
      // Saturday 6th and Sunday 7th are one weekend; the 13th is an absence.
      plans: [plan(6), plan(7), plan(13, present: false)],
      shiftById: (_) => night,
      employee: const Employee(
        id: 'e1',
        name: 'Ada',
        email: '',
        monthlyWorkingHours: 0,
        weeklyWorkingHours: 35,
      ),
    );
    expect(stats.hours, 16);
    expect(stats.nights, 2);
    expect(stats.weekends, 1);
    expect(stats.targetHours, 150);
  });
}
