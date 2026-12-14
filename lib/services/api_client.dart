import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';

import '../models/admin_models.dart';
import '../models/models.dart';
import 'app_settings.dart';
import 'http_client_factory.dart';

/// Thrown when an API call fails.
class ApiException implements Exception {
  final String message;
  final int? statusCode;

  /// The request never got an answer: no connection ([isTimeout] false) or no
  /// reply in time ([isTimeout] true).
  final bool isNetwork;
  final bool isTimeout;
  ApiException(
    this.message, {
    this.statusCode,
    this.isNetwork = false,
    this.isTimeout = false,
  });

  /// Wraps a transport failure, keeping the raw text out of the way.
  factory ApiException.transport(Object error) => ApiException(
        'Network error: $error',
        isNetwork: true,
        isTimeout: error is TimeoutException,
      );

  /// The write needs an `X-Change-Reason` (`428 reason_required`): it touches
  /// a published day inside the freeze window or a locked month.
  bool get reasonRequired => statusCode == 428;
  @override
  String toString() => 'ApiException($statusCode): $message';
}

/// Thrown by an [AccessTokenProvider] when a signed-in session exists but no
/// usable access token can be had right now — the renewal failed for a
/// transient reason (offline, server error). It is a connectivity problem, not
/// a sign-out: the request must fail locally instead of going out anonymous or
/// under some other stored credential.
class TokenUnavailableException implements Exception {
  const TokenUnavailableException();
  @override
  String toString() => 'the sign-in could not be renewed just now '
      '(no connection to the identity provider?)';
}

/// Supplies a currently-valid OIDC access token, renewing it from the refresh
/// token when the current one has run out. `forceRefresh` asks for a renewal
/// even when the cached token still looks valid, which is what the client does
/// after a 401. Returns null when there is no session (never signed in, or it
/// has ended), and throws [TokenUnavailableException] when a session exists but
/// its token cannot be renewed at the moment.
typedef AccessTokenProvider = Future<String?> Function({bool forceRefresh});

/// Thin REST client for the Hospital Shift Management API.
///
/// Builds requests from the current [AppSettings] (base URL + auth). Auth uses
/// the bearer token when present, otherwise HTTP basic auth if a username is
/// set; requests are sent unauthenticated when neither is configured.
class ShiftApiClient {
  final AppSettings settings;

  /// OIDC access token from the login flow; takes precedence over the manual
  /// bearer token / basic auth in settings when present. Only used when no
  /// [tokenProvider] is given.
  final String? accessToken;

  /// Asked for the access token before every request, so a token that expired
  /// while the app was open is renewed instead of being sent stale.
  final AccessTokenProvider? tokenProvider;

  final http.Client _http;

  ShiftApiClient(
    this.settings, {
    this.accessToken,
    this.tokenProvider,
    http.Client? client,
  }) : _http = client ?? createHttpClient();

  static final DateFormat _dateFmt = DateFormat('yyyy-MM-dd');

  Uri _uri(String path, [Map<String, String>? query]) {
    final base = settings.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    return Uri.parse(
      '$base$path',
    ).replace(queryParameters: (query == null || query.isEmpty) ? null : query);
  }

  Future<String?> _resolveToken({required bool forceRefresh}) async {
    final provider = tokenProvider;
    if (provider == null) return accessToken;
    return provider(forceRefresh: forceRefresh);
  }

  Future<Map<String, String>> _buildHeaders({bool forceRefresh = false}) async {
    final headers = <String, String>{'Accept': 'application/json'};
    final oidc = (await _resolveToken(forceRefresh: forceRefresh))?.trim() ?? '';
    if (oidc.isNotEmpty) {
      headers['Authorization'] = 'Bearer $oidc';
      // The backend authenticates off this header (see docs/auth.md); the
      // gateway normally injects it from the session.
      headers['X-Access-Token'] = oidc;
    } else if (settings.bearerToken.trim().isNotEmpty) {
      headers['Authorization'] = 'Bearer ${settings.bearerToken.trim()}';
      headers['X-Access-Token'] = settings.bearerToken.trim();
    } else if (settings.username.trim().isNotEmpty) {
      final creds = base64Encode(
        utf8.encode('${settings.username}:${settings.password}'),
      );
      headers['Authorization'] = 'Basic $creds';
    }
    return headers;
  }

  /// Runs [attempt] with fresh auth headers, and once more with a renewed
  /// access token when the server answers 401.
  ///
  /// An expired access token is an ordinary event in a long-lived session, not
  /// a reason to send the user back to sign in: the second attempt carries the
  /// token the refresh produced. When the renewal yields nothing new — no
  /// refresh token, or the server refused it — the 401 stands and the auth
  /// layer has already ended the session.
  Future<http.Response> _withAuthRetry(
    Future<http.Response> Function(Map<String, String> headers) attempt,
  ) async {
    final headers = await _buildHeaders();
    final res = await attempt(headers);
    if (res.statusCode != 401 || tokenProvider == null) return res;

    debugPrint('[api] 401 -> renewing the access token and retrying once');
    final renewed = await _buildHeaders(forceRefresh: true);
    if (renewed['Authorization'] == headers['Authorization']) return res;
    return attempt(renewed);
  }

  /// Idempotent GETs are tried once more, after a short pause, when the
  /// connection failed or the gateway answered 502/503/504 — flaky Wi-Fi and
  /// a restarting backend are usual enough not to bother the user with.
  Future<dynamic> _get(String path, [Map<String, String>? query]) async {
    try {
      return await _getOnce(path, query);
    } on ApiException catch (e) {
      final transient = e.isNetwork ||
          e.statusCode == 502 ||
          e.statusCode == 503 ||
          e.statusCode == 504;
      if (!transient) rethrow;
      debugPrint('[api] GET $path failed (${e.statusCode ?? 'network'}), retrying once');
      await Future<void>.delayed(retryDelay);
      return _getOnce(path, query);
    }
  }

  /// Pause before the single retry of a GET; tests shorten it.
  @visibleForTesting
  static Duration retryDelay = const Duration(milliseconds: 600);

  Future<dynamic> _getOnce(String path, [Map<String, String>? query]) async {
    final http.Response res;
    try {
      res = await _withAuthRetry((headers) {
        final auth = headers['Authorization'];
        debugPrint(
          '[api] GET $path  Authorization=${auth == null ? "MISSING" : "${auth.split(' ').first} len=${auth.length}"}',
        );
        return _http
            .get(_uri(path, query), headers: headers)
            .timeout(const Duration(seconds: 15));
      });
    } catch (e) {
      throw ApiException.transport(e);
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      debugPrint(
        '[api] GET $path -> ${res.statusCode}. '
        'www-authenticate=${res.headers['www-authenticate']} '
        'body=${res.body.length > 300 ? res.body.substring(0, 300) : res.body}',
      );
      throw ApiException(
        res.reasonPhrase ?? 'Request failed',
        statusCode: res.statusCode,
      );
    }
    if (res.body.isEmpty) return null;
    return jsonDecode(res.body);
  }

  /// Sends a body-carrying or bodyless write request and decodes the response.
  Future<dynamic> _send(
    String method,
    String path, [
    Map<String, dynamic>? body,
    Map<String, String>? query,
    String? changeReason,
  ]) async {
    final http.Response res;
    try {
      // A sent request cannot be re-sent, so each attempt builds its own.
      res = await _withAuthRetry((headers) async {
        final request = http.Request(method, _uri(path, query))
          ..headers.addAll(headers);
        // The roster lifecycle asks for a reason on edits to published or
        // locked months. It travels URL-encoded: header values must be ASCII.
        if (changeReason != null && changeReason.trim().isNotEmpty) {
          request.headers['X-Change-Reason'] =
              Uri.encodeComponent(changeReason.trim());
        }
        if (body != null) {
          request.headers['Content-Type'] = 'application/json';
          request.body = jsonEncode(body);
        }
        final streamed = await _http
            .send(request)
            .timeout(const Duration(seconds: 15));
        return http.Response.fromStream(streamed);
      });
    } catch (e) {
      throw ApiException.transport(e);
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      debugPrint(
        '[api] $method $path -> ${res.statusCode} '
        'body=${res.body.length > 300 ? res.body.substring(0, 300) : res.body}',
      );
      throw ApiException(
        _errorText(res) ?? res.reasonPhrase ?? 'Request failed',
        statusCode: res.statusCode,
      );
    }
    if (res.body.isEmpty) return null;
    return jsonDecode(res.body);
  }

  /// GET [path] under the API base and decode the JSON body. For the
  /// management screens, whose endpoints live in `admin_api.dart`.
  Future<dynamic> getJson(String path, [Map<String, String>? query]) =>
      _get(path, query);

  /// Page size for [getAllPages] unless the caller asks for another.
  static const int defaultPageSize = 1000;

  /// Upper bound on the pages [getAllPages] reads, so a server that ignores
  /// `offset` and keeps answering full pages cannot keep the app looping.
  static const int maxPages = 100;

  /// GETs every page of a list endpoint that takes `limit`/`offset` and
  /// answers with the envelope `{ data, total, limit, offset }`, and returns
  /// the items of all pages in order.
  ///
  /// Reading stops at the first short or empty page, or once `total` items
  /// are in. An endpoint that answers with a bare list (no envelope) has no
  /// paging to follow, so its one answer is the whole list.
  Future<List<dynamic>> getAllPages(
    String path, {
    Map<String, String>? query,
    int pageSize = defaultPageSize,
  }) async {
    final items = <dynamic>[];
    for (var page = 0; page < maxPages; page++) {
      final data = await _get(path, {
        ...?query,
        'limit': '$pageSize',
        'offset': '${items.length}',
      });
      if (data is! Map<String, dynamic>) {
        items.addAll(_asList(data));
        return items;
      }
      final batch = _asList(data);
      items.addAll(batch);
      final total = (data['total'] as num?)?.toInt();
      if (batch.length < pageSize || (total != null && items.length >= total)) {
        return items;
      }
    }
    debugPrint('[api] GET $path: stopped after $maxPages pages');
    return items;
  }

  /// POST/PUT/PATCH/DELETE [path] with an optional JSON body and query.
  ///
  /// [changeReason] is sent as `X-Change-Reason`; roster writes in a published
  /// or locked month answer `428` without it (see [ApiException.reasonRequired]).
  Future<dynamic> sendJson(
    String method,
    String path, [
    Map<String, dynamic>? body,
    Map<String, String>? query,
    String? changeReason,
  ]) => _send(method, path, body, query, changeReason);

  /// The assistant (agent) service, which the gateway serves at `/agent`
  /// beside the API's `/api/v1`. Null when the base URL does not end in
  /// `/api/v1`, since the agent's address cannot be derived then.
  Uri? agentUri(String path) {
    final base = settings.baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (!base.endsWith('/api/v1')) return null;
    final root = base.substring(0, base.length - '/api/v1'.length);
    return Uri.parse('$root/agent$path');
  }

  /// POST a JSON body to the assistant service; see [agentUri]. Plan checks
  /// take a while, so the timeout is generous.
  Future<dynamic> postAgent(String path, Map<String, dynamic> body) async {
    final uri = agentUri(path);
    if (uri == null) {
      throw ApiException('Assistant address unknown for this API base URL');
    }
    final http.Response res;
    try {
      res = await _withAuthRetry((headers) async {
        return _http
            .post(
              uri,
              headers: {...headers, 'Content-Type': 'application/json'},
              body: jsonEncode(body),
            )
            .timeout(const Duration(minutes: 5));
      });
    } catch (e) {
      throw ApiException.transport(e);
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw ApiException(
        _errorText(res) ?? res.reasonPhrase ?? 'Request failed',
        statusCode: res.statusCode,
      );
    }
    if (res.body.isEmpty) return null;
    return jsonDecode(res.body);
  }

  /// The `error`/`message` the backend puts in a failed response's JSON body,
  /// which says far more than the status line ("Workstation is closed on …").
  static String? _errorText(http.Response res) {
    try {
      final body = jsonDecode(res.body);
      if (body is Map) {
        final text = body['error'] ?? body['message'] ?? body['detail'];
        if (text is String && text.trim().isNotEmpty) return text.trim();
      }
    } catch (_) {}
    return null;
  }

  /// Lightweight connectivity/auth check used by the settings screen.
  Future<void> ping() async {
    await _get('/shifts');
  }

  /// All shifts defined in the system.
  Future<List<Shift>> listShifts() async {
    final data = await _get('/shifts');
    final list = _asList(data);
    return list.map((e) => Shift.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// Every employee, read page by page.
  Future<List<Employee>> listEmployees({int pageSize = defaultPageSize}) async {
    final list = await getAllPages('/employees', pageSize: pageSize);
    return list
        .map((e) => Employee.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<Employee> getEmployee(String employeeId) async {
    final data = await _get('/employees/$employeeId');
    return Employee.fromJson(data as Map<String, dynamic>);
  }

  /// Who the caller is: roles, identity and their own employee (`/self`).
  Future<UserInfo> getSelf() async {
    final data = await _get('/self');
    return UserInfo.fromJson(data as Map<String, dynamic>);
  }

  /// All workstations.
  Future<List<Workstation>> listWorkstations() async {
    final data = await _get('/workstations');
    return _asList(
      data,
    ).map((e) => Workstation.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// Confirmed shift plans for one employee in `[from, to]`.
  Future<List<ConfirmedShiftPlan>> employeeConfirmedShiftPlans(
    String employeeId,
    DateTime from,
    DateTime to,
  ) async {
    final data = await _get('/employees/$employeeId/confirmed-shift-plans', {
      'from_date': _dateFmt.format(from),
      'to_date': _dateFmt.format(to),
    });
    return _asList(data)
        .map((e) => ConfirmedShiftPlan.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Confirmed shift plans across all employees in `[from, to]`, every page
  /// of them: a six-week month grid of a large ward runs to thousands.
  Future<List<ConfirmedShiftPlan>> confirmedShiftPlans(
    DateTime from,
    DateTime to, {
    int pageSize = defaultPageSize,
  }) async {
    final list = await getAllPages(
      '/confirmed-shift-plans',
      query: {
        'from_date': _dateFmt.format(from),
        'to_date': _dateFmt.format(to),
      },
      pageSize: pageSize,
    );
    return list
        .map((e) => ConfirmedShiftPlan.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// The tenant's shift-wish window: whether, and for which dates, employees
  /// may place wishes. Readable by every role — the UI needs it to decide
  /// whether to offer the wish picker at all.
  Future<WishSettings> getWishSettings() async {
    final data = await _get('/wish-settings');
    return WishSettings.fromJson(data as Map<String, dynamic>);
  }

  // ── Roster lifecycle ────────────────────────────────────────────────────

  /// Status and publish deadline of every month from [from] to [to] (at most
  /// 36). Any role may read it; a month nobody touched is a draft.
  Future<List<RosterMonth>> rosterMonths({DateTime? from, DateTime? to}) async {
    final data = await _get('/roster-months', {
      if (from != null) 'from': RosterMonth.monthKey(from.year, from.month),
      if (to != null) 'to': RosterMonth.monthKey(to.year, to.month),
    });
    return [
      for (final row in _asList(data))
        if (row is Map<String, dynamic>) ?RosterMonth.tryParse(row),
    ];
  }

  /// `POST /roster-months/{YYYY-MM}/publish` (planner, admin): a draft month
  /// becomes visible to every employee. 409 when it is not a draft.
  Future<RosterMonth?> publishRosterMonth(int year, int month) =>
      _rosterMonthAction(year, month, 'publish');

  /// Back to draft (admin only; [reason] is required and audited).
  Future<RosterMonth?> unpublishRosterMonth(
    int year,
    int month, {
    required String reason,
  }) => _rosterMonthAction(year, month, 'unpublish', reason);

  /// Reopens a locked month (admin only; [reason] is required and audited).
  Future<RosterMonth?> unlockRosterMonth(
    int year,
    int month, {
    required String reason,
  }) => _rosterMonthAction(year, month, 'unlock', reason);

  /// Locks a published month that has ended (admin only).
  Future<RosterMonth?> lockRosterMonth(int year, int month) =>
      _rosterMonthAction(year, month, 'lock');

  Future<RosterMonth?> _rosterMonthAction(
    int year,
    int month,
    String action, [
    String? reason,
  ]) async {
    final data = await _send(
      'POST',
      '/roster-months/${RosterMonth.monthKey(year, month)}/$action',
      null,
      null,
      reason,
    );
    return data is Map<String, dynamic> ? RosterMonth.tryParse(data) : null;
  }

  /// Changes to published rosters, newest first. A `shift-viewer` gets only
  /// their own ([employeeId] is ignored for them); planners and admins get the
  /// tenant's unless filtered. [acknowledged] false = only unread ones.
  Future<List<RosterChangeNotice>> rosterChangeNotices({
    String? employeeId,
    DateTime? from,
    DateTime? to,
    bool? acknowledged,
  }) async {
    final data = await _get('/roster-change-notices', {
      'employee_id': ?employeeId,
      if (from != null) 'from_date': _dateFmt.format(from),
      if (to != null) 'to_date': _dateFmt.format(to),
      if (acknowledged != null) 'acknowledged': '$acknowledged',
    });
    return [
      for (final row in _asList(data))
        if (row is Map<String, dynamic>) RosterChangeNotice.fromJson(row),
    ];
  }

  /// How many notices about the caller are still unacknowledged.
  Future<int> unreadRosterChangeNoticeCount() async {
    final data = await _get('/roster-change-notices/unread-count');
    return data is Map<String, dynamic> ? _intOf(data['count']) : 0;
  }

  /// Acknowledges the caller's notices [ids], or all their unread ones when
  /// [ids] is null. Returns how many were acknowledged. 403 when any id is
  /// about someone else.
  Future<int> acknowledgeRosterChangeNotices({List<String>? ids}) async {
    final data = await _send(
      'POST',
      '/roster-change-notices/acknowledge',
      ids == null ? const {} : {'ids': ids},
    );
    return data is Map<String, dynamic> ? _intOf(data['acknowledged']) : 0;
  }

  static int _intOf(Object? raw) => raw is num ? raw.toInt() : 0;

  /// Public holidays of the configured state in `[from, to]`.
  ///
  /// Years the backend has not stored yet are fetched from its holiday API on
  /// the way, so the first call for a new year can be slow. A deployment with
  /// holidays switched off answers with `enabled: false` and no days.
  Future<HolidayCalendar> holidays(DateTime from, DateTime to) async {
    final data = await _get('/holidays', {
      'from': _dateFmt.format(from),
      'to': _dateFmt.format(to),
    });
    return data is Map<String, dynamic>
        ? HolidayCalendar.fromJson(data)
        : HolidayCalendar.none;
  }

  /// Version, commit and build date of the backend being talked to. Useful
  /// when a bug report has to name which deployment produced it.
  Future<BackendInfo> info() async {
    final data = await _get('/info');
    return data is Map<String, dynamic>
        ? BackendInfo.fromJson(data)
        : const BackendInfo();
  }

  /// Shift wishes in `[from, to]`, optionally for a single employee.
  Future<List<ShiftWish>> listShiftWishes(
    DateTime from,
    DateTime to, {
    String? employeeId,
  }) async {
    final data = await _get('/shift-wishes', {
      'employee_id': ?employeeId,
      'from_date': _dateFmt.format(from),
      'to_date': _dateFmt.format(to),
    });
    return _asList(
      data,
    ).map((e) => ShiftWish.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// Places a wish. Fails with status 409 when the employee already wishes for
  /// something on [date] — delete that wish first to replace it.
  Future<ShiftWish> createShiftWish({
    required String employeeId,
    required String shiftId,
    required DateTime date,
  }) async {
    final data = await _send('POST', '/shift-wishes', {
      'employee_id': employeeId,
      'shift_id': shiftId,
      'wish_date': _dateFmt.format(date),
    });
    return ShiftWish.fromJson(data as Map<String, dynamic>);
  }

  Future<void> deleteShiftWish(String wishId) async {
    await _send('DELETE', '/shift-wishes/$wishId');
  }

  /// Who works each day in `[from, to]` and how many, split per shift —
  /// `GET /analysis/staffing-per-day`.
  Future<List<DailyStaffing>> staffingPerDay(DateTime from, DateTime to) async {
    final data = await _get('/analysis/staffing-per-day', {
      'from_date': _dateFmt.format(from),
      'to_date': _dateFmt.format(to),
    });
    return _asList(
      data,
    ).map((e) => DailyStaffing.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// Planned hours per day per workstation in `[from, to]`.
  Future<List<WorkstationDailyHours>> plannedHoursPerWorkstation(
    DateTime from,
    DateTime to,
  ) async {
    final data = await _get('/analysis/planned-hours-per-day-per-workstation', {
      'from_date': _dateFmt.format(from),
      'to_date': _dateFmt.format(to),
    });
    return _asList(data)
        .map((e) => WorkstationDailyHours.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Planned head count per day per workstation in `[from, to]`.
  Future<List<WorkstationDailyEmployees>> plannedEmployeesPerWorkstation(
    DateTime from,
    DateTime to,
  ) async {
    final data = await _get(
      '/analysis/planned-employees-per-day-per-workstation',
      {'from_date': _dateFmt.format(from), 'to_date': _dateFmt.format(to)},
    );
    return _asList(data)
        .map(
          (e) => WorkstationDailyEmployees.fromJson(e as Map<String, dynamic>),
        )
        .toList();
  }

  List<dynamic> _asList(dynamic data) {
    if (data is List) return data;
    if (data is Map<String, dynamic> && data['data'] is List) {
      return data['data'] as List;
    }
    return const [];
  }

  void close() => _http.close();
}
