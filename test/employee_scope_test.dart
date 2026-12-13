// Whose shifts the calendars show: the user's own record (from `/self`, the
// Settings id or an e-mail match), a viewer locked to it, the choice
// remembered per user, and the searchable picker in the app bar.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shiftviewer/l10n/app_localizations.dart';
import 'package:shiftviewer/models/models.dart';
import 'package:shiftviewer/screens/home_screen.dart';
import 'package:shiftviewer/services/app_settings.dart';
import 'package:shiftviewer/services/auth_browser.dart';
import 'package:shiftviewer/services/auth_service.dart';
import 'package:shiftviewer/services/employee_scope.dart';
import 'package:shiftviewer/services/shift_data_controller.dart';
import 'package:shiftviewer/services/token_store.dart';

const _base = 'https://example.test/api/v1';

const _ada = Employee(
  id: 'e1',
  name: 'Ada Lovelace',
  email: 'ada@example.test',
  monthlyWorkingHours: 160,
);
const _bob = Employee(
  id: 'e2',
  name: 'Bob Builder',
  email: 'bob@example.test',
  monthlyWorkingHours: 160,
);
const _cy = Employee(
  id: 'e3',
  name: 'Cy Young',
  email: 'CY@Example.test',
  monthlyWorkingHours: 160,
);

/// A fake backend. [self] is what `/self` answers, or null for a backend that
/// does not have the endpoint (404).
http.Client Function() _api({Map<String, dynamic>? self}) =>
    () => MockClient((request) async {
      final path = request.url.path.replaceFirst('/api/v1', '');
      if (path == '/self') {
        return self == null
            ? http.Response('{"error":"not found"}', 404)
            : http.Response(
                jsonEncode(self),
                200,
                headers: {'content-type': 'application/json'},
              );
      }
      final body = switch (path) {
        '/employees' => {
          'data': [
            for (final e in [_ada, _bob, _cy])
              {'id': e.id, 'name': e.name, 'email': e.email},
          ],
          'total': 3,
        },
        '/confirmed-shift-plans' => {'data': <Object>[], 'total': 0},
        _ => <Object>[],
      };
      return http.Response(
        jsonEncode(body),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

Future<ShiftDataController> _loaded({
  Map<String, dynamic>? self,
  ScopeStore? store,
  AppSettings settings = const AppSettings(baseUrl: _base),
}) async {
  final data = ShiftDataController(
    settings,
    httpClientFactory: _api(self: self),
    scopeStore: store,
  );
  await data.refresh(DateTime(2026, 6, 1), DateTime(2026, 6, 30));
  return data;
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

/// The home screen, signed in as [email] with [roles], against [_api].
Future<ShiftDataController> _pumpHome(
  WidgetTester tester, {
  required String email,
  required List<String> roles,
  Map<String, dynamic>? self,
  ScopeStore? store,
}) async {
  tester.view.physicalSize = const Size(400, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final settings = _Settings();
  final auth = AuthController(
    settings,
    tokenStore: _MemoryTokenStore({
      'access_token': _jwt({
        'sub': 'kc-$email',
        'email': email,
        'realm_access': {'roles': roles},
      }),
      'refresh_token': 'r',
      'expiry_epoch_ms': DateTime.now()
          .add(const Duration(hours: 1))
          .millisecondsSinceEpoch,
    }),
    appAuth: FlutterAppAuth(),
  );
  await tester.runAsync(auth.initialize);
  final data = ShiftDataController(
    settings.settings,
    httpClientFactory: _api(self: self),
    scopeStore: store,
  );

  await tester.pumpWidget(
    MultiProvider(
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
    ),
  );
  await tester.pumpAndSettle();
  return data;
}

void main() {
  group('rules', () {
    test('only known viewer-only roles lock the scope', () {
      expect(isViewerOnly({'shift-viewer'}), isTrue);
      expect(isViewerOnly({'shift-viewer', 'shift-planner'}), isFalse);
      expect(isViewerOnly({'shift-admin'}), isFalse);
      // No roles known (basic auth): the server decides, nothing is locked.
      expect(isViewerOnly(const {}), isFalse);
    });

    test('own employee: /self first, then Settings, then the e-mail', () {
      const all = [_ada, _bob, _cy];
      expect(
        resolveOwnEmployeeId(
          employees: all,
          self: const UserInfo(employeeId: 'e2'),
          configuredId: 'e3',
          email: 'ada@example.test',
        ),
        'e2',
      );
      expect(
        resolveOwnEmployeeId(
          employees: all,
          configuredId: 'e3',
          email: 'ada@example.test',
        ),
        'e3',
      );
      expect(
        resolveOwnEmployeeId(employees: all, email: ' cy@example.TEST '),
        'e3',
        reason: 'the e-mail match ignores case and spaces',
      );
      expect(
        resolveOwnEmployeeId(
          employees: all,
          self: const UserInfo(employeeId: 'gone'),
          email: 'nobody@example.test',
        ),
        isNull,
        reason: 'an id the roster does not know is no match',
      );
    });

    test('search matches every word in the name or e-mail', () {
      const all = [_ada, _bob, _cy];
      expect(filterEmployees(all, ''), all);
      expect(filterEmployees(all, 'ada').map((e) => e.id), ['e1']);
      expect(filterEmployees(all, 'BUILDER bob').map((e) => e.id), ['e2']);
      expect(filterEmployees(all, 'example.test').length, 3);
      expect(filterEmployees(all, 'zed'), isEmpty);
    });

    test('the user key prefers the subject', () {
      expect(
        scopeUserKey(
          self: const UserInfo(sub: 'kc-1'),
          subject: 'tok',
          email: 'a@b',
        ),
        'kc-1',
      );
      expect(scopeUserKey(subject: 'tok', email: 'a@b'), 'tok');
      expect(scopeUserKey(email: 'a@b'), 'a@b');
      expect(scopeUserKey(), isNull);
    });
  });

  group('controller', () {
    test('a viewer is scoped to their own record from /self', () async {
      final data = await _loaded(
        self: {
          'sub': 'kc-bob',
          'roles': ['shift-viewer'],
          'employee_id': 'e2',
        },
      );
      await data.settleScope(email: 'someone-else@example.test');

      expect(data.scopeLocked, isTrue);
      expect(data.ownEmployeeId, 'e2');
      expect(data.selectedEmployeeId, 'e2');

      // A colleague cannot be picked; everyone (read-only) and back can.
      data.selectEmployee('e1');
      expect(data.selectedEmployeeId, 'e2');
      data.selectEmployee(null);
      expect(data.selectedEmployeeId, isNull);
      data.selectEmployee('e2');
      expect(data.selectedEmployeeId, 'e2');
    });

    test('falls back to the e-mail match without /self', () async {
      final data = await _loaded();
      await data.settleScope(
        email: 'ada@example.test',
        tokenRoles: {'shift-planner'},
      );
      expect(data.self, isNull);
      expect(data.scopeLocked, isFalse);
      expect(data.selectedEmployeeId, 'e1');
      data.selectEmployee('e3');
      expect(data.selectedEmployeeId, 'e3', reason: 'planners pick anyone');
    });

    test('says when no employee record matches the account', () async {
      final data = await _loaded();
      await data.settleScope(
        email: 'stranger@example.test',
        tokenRoles: {'shift-viewer'},
      );
      expect(data.noOwnRecord, isTrue);
      expect(data.selectedEmployeeId, isNull);
      expect(data.canSelect('e1'), isFalse);
    });

    test('the last choice is remembered per user across cold starts', () async {
      final store = MemoryScopeStore();
      final first = await _loaded(store: store);
      await first.settleScope(
        email: 'ada@example.test',
        subject: 'kc-ada',
        tokenRoles: {'shift-admin'},
      );
      first.selectEmployee('e3');
      expect(store.values['kc-ada'], 'e3');

      // A fresh controller — the app was killed and started again.
      final second = await _loaded(store: store);
      await second.settleScope(
        email: 'ada@example.test',
        subject: 'kc-ada',
        tokenRoles: {'shift-admin'},
      );
      expect(second.selectedEmployeeId, 'e3');

      // "All employees" is remembered too, rather than read as "no choice".
      second.selectEmployee(null);
      final third = await _loaded(store: store);
      await third.settleScope(
        email: 'ada@example.test',
        subject: 'kc-ada',
        tokenRoles: {'shift-admin'},
      );
      expect(third.selectedEmployeeId, isNull);

      // Someone else on the same device starts from their own record.
      final other = await _loaded(store: store);
      await other.settleScope(
        email: 'bob@example.test',
        subject: 'kc-bob',
        tokenRoles: {'shift-admin'},
      );
      expect(other.selectedEmployeeId, 'e2');
    });

    test('a remembered colleague does not survive becoming a viewer', () async {
      final store = MemoryScopeStore({'kc-ada': 'e3'});
      final data = await _loaded(store: store);
      await data.settleScope(
        email: 'ada@example.test',
        subject: 'kc-ada',
        tokenRoles: {'shift-viewer'},
      );
      expect(data.selectedEmployeeId, 'e1');
    });

    test('forgetting the identity starts the next session afresh', () async {
      final data = await _loaded(
        self: {
          'roles': ['shift-viewer'],
          'employee_id': 'e2',
        },
      );
      await data.settleScope();
      expect(data.selectedEmployeeId, 'e2');
      data.forgetIdentity();
      expect(data.selectedEmployeeId, isNull);
      expect(data.scopeSettled, isFalse);
      expect(data.scopeLocked, isFalse);
    });
  });

  group('picker', () {
    testWidgets('a viewer only gets their own shifts and everyone', (
      tester,
    ) async {
      final data = await _pumpHome(
        tester,
        email: 'bob@example.test',
        roles: ['shift-viewer'],
        self: {
          'sub': 'kc-bob',
          'roles': ['shift-viewer'],
          'employee_id': 'e2',
        },
      );
      expect(data.selectedEmployeeId, 'e2');
      expect(find.text('My shifts'), findsOneWidget);

      await tester.tap(find.byKey(const Key('employeeScopeButton')));
      await tester.pumpAndSettle();

      expect(find.text('Show the shifts of'), findsOneWidget);
      expect(find.byType(TextField), findsNothing, reason: 'nothing to search');
      expect(find.text('Ada Lovelace'), findsNothing);
      expect(find.text('Cy Young'), findsNothing);
      expect(find.text('The whole roster, read only'), findsOneWidget);

      await tester.tap(find.text('Everyone'));
      await tester.pumpAndSettle();
      expect(data.selectedEmployeeId, isNull);
      expect(find.text('Everyone'), findsOneWidget, reason: 'in the app bar');
    });

    testWidgets('a planner searches the whole list', (tester) async {
      final store = MemoryScopeStore();
      final data = await _pumpHome(
        tester,
        email: 'ada@example.test',
        roles: ['shift-planner'],
        store: store,
      );
      expect(data.selectedEmployeeId, 'e1', reason: 'matched by e-mail');

      await tester.tap(find.byKey(const Key('employeeScopeButton')));
      await tester.pumpAndSettle();
      expect(find.text('Bob Builder'), findsOneWidget);
      expect(find.text('Cy Young'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'young');
      await tester.pumpAndSettle();
      expect(find.text('Bob Builder'), findsNothing);
      expect(find.text('All employees'), findsNothing);

      await tester.enterText(find.byType(TextField), 'zzz');
      await tester.pumpAndSettle();
      expect(find.text('Nobody matches “zzz”.'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'cy');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cy Young'));
      await tester.pumpAndSettle();
      expect(data.selectedEmployeeId, 'e3');
      expect(store.values['kc-ada@example.test'], 'e3');
    });

    testWidgets('hints when no employee record matches the account', (
      tester,
    ) async {
      await _pumpHome(
        tester,
        email: 'stranger@example.test',
        roles: ['shift-viewer'],
      );
      expect(
        find.text(
          'No employee record matches your account '
          '(stranger@example.test).',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Ask a planner'), findsOneWidget);

      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Ask a planner'), findsNothing);
    });
  });
}
