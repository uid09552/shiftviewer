// Calendar cells and roster cells say what they show — date, shift,
// workstation, absence, wish — are big enough to hit, carry their meaning in
// a shape as well as a colour, and survive large text.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:shiftviewer/l10n/app_localizations.dart';
import 'package:shiftviewer/screens/admin/roster_screen.dart';
import 'package:shiftviewer/services/admin_api.dart';
import 'package:shiftviewer/services/app_settings.dart';
import 'package:shiftviewer/services/shift_data_controller.dart';
import 'package:shiftviewer/widgets/month_view.dart';
import 'package:shiftviewer/widgets/week_view.dart';

const _base = 'https://example.test/api/v1';

/// Monday of the week every fixture lives in. The roster screen opens on the
/// current week, so the fixtures follow the clock.
final _monday = () {
  final now = DateTime.now();
  return DateTime(now.year, now.month, now.day - (now.weekday - 1));
}();
DateTime get _tuesday => _monday.add(const Duration(days: 1));
String _d(DateTime d) => AdminApi.day(d);

Map<String, dynamic> _shift(
  String id,
  String name,
  String short,
  String color,
) => {
  'id': id,
  'name': name,
  'short_name': short,
  'color': color,
  'order': 1,
  'weekday_times': [
    for (int w = 0; w < 7; w++)
      {
        'weekday': w,
        'start_time': '06:00',
        'end_time': '14:00',
        'min_employees': 1,
      },
  ],
};

/// Ada works Early at ICU on Monday and wished for Late; on Tuesday she is
/// sick. Bob works Late, unassigned, on Monday and wished for it.
http.Client _fakeApi() => MockClient((request) async {
  final path = request.url.path.replaceFirst('/api/v1', '');
  final body = switch (path) {
    '/shifts' => [
      _shift('early', 'Early', 'E', '#FFEB3B'),
      _shift('late', 'Late', 'L', '#1976D2'),
    ],
    '/employees' => {
      'data': [
        {'id': 'e1', 'name': 'Ada', 'email': 'ada@example.test'},
        {'id': 'e2', 'name': 'Bob', 'email': 'bob@example.test'},
      ],
      'total': 2,
    },
    '/workstations' => [
      {'id': 'ws1', 'name': 'ICU', 'available': true},
    ],
    '/confirmed-shift-plans' => {
      'total': 3,
      'data': [
        {
          'id': 'p1',
          'employee_id': 'e1',
          'shift_id': 'early',
          'workstation_id': 'ws1',
          'date': _d(_monday),
          'is_present': true,
        },
        {
          'id': 'p2',
          'employee_id': 'e1',
          'date': _d(_tuesday),
          'is_present': false,
          'absence_type': 'sick',
        },
        {
          'id': 'p3',
          'employee_id': 'e2',
          'shift_id': 'late',
          'date': _d(_monday),
          'is_present': true,
        },
      ],
    },
    '/shift-wishes' => [
      {
        'id': 'w1',
        'employee_id': 'e1',
        'shift_id': 'late',
        'wish_date': _d(_monday),
      },
      {
        'id': 'w2',
        'employee_id': 'e2',
        'shift_id': 'late',
        'wish_date': _d(_monday),
      },
    ],
    _ => <Object>[],
  };
  return http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );
});

Future<ShiftDataController> _loaded({String? employeeId}) async {
  final data = ShiftDataController(
    const AppSettings(baseUrl: _base),
    httpClientFactory: _fakeApi,
  );
  await data.refresh(
    _monday.subtract(const Duration(days: 14)),
    _monday.add(const Duration(days: 35)),
  );
  if (employeeId != null) data.selectEmployee(employeeId);
  return data;
}

void _phone(WidgetTester tester, {double textScale = 1}) {
  tester.view.physicalSize = const Size(400, 800);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

Widget _app(Widget body, {ShiftDataController? data}) {
  final app = MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: body,
  );
  return data == null
      ? app
      : ChangeNotifierProvider<ShiftDataController>.value(
          value: data,
          child: app,
        );
}

Widget _month(ShiftDataController data) => _app(
  Scaffold(
    body: MonthView(
      visibleMonth: _monday,
      selectedDay: null,
      data: data,
      onDaySelected: (_) {},
    ),
  ),
);

Widget _week(ShiftDataController data) => _app(
  Scaffold(
    body: WeekView(
      visibleWeek: _monday,
      selectedDay: null,
      data: data,
      onDaySelected: (_) {},
    ),
  ),
);

/// The date as the cells speak it ("Monday, June 8").
String _date(DateTime d) => DateFormat.MMMMEEEEd('en').format(d);

void main() {
  setUpAll(() => initializeDateFormatting());

  group('month grid', () {
    testWidgets('spells out shift, workstation, absence and wish', (
      tester,
    ) async {
      _phone(tester);
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(_month(await _loaded(employeeId: 'e1')));

      expect(
        find.bySemanticsLabel('${_date(_monday)}, Early, ICU, Wish: Late'),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('${_date(_tuesday)}, Sick'), findsOneWidget);
      // The sick day carries an icon, not only a colour.
      expect(find.byIcon(Icons.sick_outlined), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('sums up the day when everyone is in scope', (tester) async {
      _phone(tester);
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(_month(await _loaded()));
      expect(
        find.bySemanticsLabel(
          '${_date(_monday)}, Early: 1 working, Late: 1 working',
        ),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('${_date(_tuesday)}, Sick: 1'),
          findsOneWidget);
      semantics.dispose();
    });

    testWidgets('meets the tap target and labelling guidelines', (
      tester,
    ) async {
      _phone(tester);
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(_month(await _loaded(employeeId: 'e1')));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      semantics.dispose();
    });

    testWidgets('survives twice the text size', (tester) async {
      _phone(tester, textScale: 2);
      await tester.pumpWidget(_month(await _loaded(employeeId: 'e1')));
      expect(tester.takeException(), isNull);
      expect(find.text('${_monday.day}'), findsWidgets);
    });
  });

  group('week strip', () {
    testWidgets('labels days and marks absences with an icon', (tester) async {
      _phone(tester);
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(_week(await _loaded(employeeId: 'e1')));
      expect(
        find.bySemanticsLabel('${_date(_monday)}, Early, ICU, Wish: Late'),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.sick_outlined), findsOneWidget);
      expect(find.text('Sick'), findsOneWidget);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      semantics.dispose();
    });

    for (final scale in [1.5, 2.0]) {
      testWidgets('survives text scale $scale', (tester) async {
        _phone(tester, textScale: scale);
        await tester.pumpWidget(_week(await _loaded(employeeId: 'e1')));
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('roster', () {
    Future<void> pumpRoster(WidgetTester tester) async {
      final data = ShiftDataController(
        const AppSettings(baseUrl: _base),
        httpClientFactory: _fakeApi,
      );
      await tester.pumpWidget(_app(const RosterScreen(), data: data));
      await tester.pumpAndSettle();
    }

    testWidgets('cells say who, when, what and whether the wish was granted', (
      tester,
    ) async {
      _phone(tester);
      final semantics = tester.ensureSemantics();
      await pumpRoster(tester);

      expect(
        find.bySemanticsLabel(
          'Ada, ${_date(_monday)}, Early, ICU, Wish: Late, Not granted',
        ),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(
          'Bob, ${_date(_monday)}, Late, Wish: Late, Granted',
        ),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel('Ada, ${_date(_tuesday)}, Sick'),
        findsOneWidget,
      );
      expect(
        find.bySemanticsLabel(RegExp('^Bob, .*, nothing planned\$')),
        findsWidgets,
      );
      // Granted and not granted differ in shape, not only in colour.
      expect(find.byIcon(Icons.star_rounded), findsOneWidget);
      expect(find.byIcon(Icons.star_border_rounded), findsOneWidget);
      expect(find.byIcon(Icons.sick_outlined), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('meets the tap target and labelling guidelines', (
      tester,
    ) async {
      _phone(tester);
      final semantics = tester.ensureSemantics();
      await pumpRoster(tester);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      semantics.dispose();
    });

    for (final scale in [1.5, 2.0]) {
      testWidgets('grows with text scale $scale instead of clipping', (
        tester,
      ) async {
        _phone(tester, textScale: scale);
        await pumpRoster(tester);
        expect(tester.takeException(), isNull);
        // The cell is taller than the old fixed 36 px and fits its text.
        final cell = find.ancestor(
          of: find.text('E').first,
          matching: find.byType(InkWell),
        );
        final text = tester.getSize(find.text('E').first);
        expect(
          tester.getSize(cell.first).height,
          greaterThanOrEqualTo(text.height),
        );
        expect(tester.getSize(cell.first).height, greaterThanOrEqualTo(48));
      });
    }
  });
}
