import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/admin_models.dart';
import '../models/models.dart';
import '../models/request_models.dart';
import 'api_client.dart';
import 'app_settings.dart';
import 'employee_scope.dart';
import 'requests_api.dart';
import 'roster_cache.dart';

/// Normalises a [DateTime] to a date-only key (midnight, no time zone shifts).
DateTime dateKey(DateTime d) => DateTime(d.year, d.month, d.day);

/// Why an operation failed. The controller reports the reason rather than a
/// ready-made sentence so the widget layer can translate it.
enum FailureReason {
  /// No API base URL configured yet.
  notConfigured,

  /// A wish was attempted without an employee to attach it to.
  noEmployeeSelected,

  /// The server already holds a wish for that employee and date.
  wishConflict,

  /// The tenant's wish window is shut, so no wish may be placed or withdrawn
  /// on any date.
  wishesClosed,

  /// No connection to the server.
  offline,

  /// The server did not answer in time.
  timeout,

  /// The session was refused (401): sign in again.
  unauthorized,

  /// The role may not do this (403).
  forbidden,

  /// Anything else — [DataFailure.detail] carries the server's own words.
  request,
}

/// A failed load or write, in a form the UI can turn into a localized message.
@immutable
class DataFailure {
  final FailureReason reason;

  /// Server/exception text for [FailureReason.request]; null otherwise.
  final String? detail;
  final int? statusCode;

  const DataFailure(this.reason, {this.detail, this.statusCode});

  factory DataFailure.from(Object error) {
    if (error is ApiException) {
      final reason = error.isTimeout
          ? FailureReason.timeout
          : error.isNetwork
              ? FailureReason.offline
              : error.statusCode == 401
                  ? FailureReason.unauthorized
                  : error.statusCode == 403
                      ? FailureReason.forbidden
                      : FailureReason.request;
      return DataFailure(
        reason,
        detail: error.message,
        statusCode: error.statusCode,
      );
    }
    return DataFailure(FailureReason.request, detail: error.toString());
  }
}

/// What a bulk wish operation managed to do.
@immutable
class WishBatchResult {
  /// Days that now carry the wish, or had theirs withdrawn.
  final int applied;

  /// Days left alone because the shift does not run on that weekday.
  final int skipped;

  /// Days left alone because they fall outside the tenant's wish window.
  final int blocked;

  /// Days whose earlier wish was withdrawn to make room for the new one, and
  /// then neither the new wish could be placed nor the earlier one put back.
  /// Those days now carry no wish at all, which the user has to be told.
  final int lost;

  /// What stopped the run, when something did. Days handled before it keep
  /// their change — the count says how many.
  final DataFailure? failure;

  const WishBatchResult({
    this.applied = 0,
    this.skipped = 0,
    this.blocked = 0,
    this.lost = 0,
    this.failure,
  });
}

/// What can be done to a roster month's lifecycle (`/roster-months/{m}/…`).
enum RosterMonthAction {
  /// Draft → published (planner, admin).
  publish,

  /// Published → draft (admin, with a reason).
  unpublish,

  /// Locked → published again (admin, with a reason).
  unlock,

  /// Published and ended → locked (admin).
  lock,
}

/// What is waiting under "Requests". A null count means the backend did not
/// answer that endpoint, so the feature is not offered.
@immutable
class RequestCounts {
  final int? swaps;
  final int? leave;
  final int? openShifts;
  const RequestCounts({this.swaps, this.leave, this.openShifts});

  int get total => (swaps ?? 0) + (leave ?? 0) + (openShifts ?? 0);
}

/// Loads shifts, employees, workstations and confirmed shift plans for a
/// visible date range and exposes them to the calendar/detail UI.
///
/// The calendar highlights one [selectedEmployeeId]'s shifts, while the day
/// detail shows every employee working that day.
class ShiftDataController extends ChangeNotifier {
  AppSettings _settings;

  /// Asked for the access token before every request rather than handed one
  /// up front, so a session that outlives its access token keeps working: the
  /// auth layer renews it in place and the call carries the new one.
  AccessTokenProvider? _tokenProvider;

  /// Supplies the transport for every request, so tests can stand in for the
  /// network. Null means a real client per call, as in production.
  final http.Client Function()? _httpClientFactory;

  ShiftDataController(
    this._settings, {
    http.Client Function()? httpClientFactory,
    ScopeStore? scopeStore,
    RosterCache? rosterCache,
  }) : _httpClientFactory = httpClientFactory,
       _scopeStore = scopeStore ?? MemoryScopeStore(),
       _rosterCache = rosterCache;

  /// The offline copy of the roster; null keeps none.
  final RosterCache? _rosterCache;

  /// Server and user the cache is read and written for, from [restoreCache].
  String? _cacheOwner;

  /// What was last written, so later loads can be merged into it.
  RosterSnapshot? _snapshot;

  RequestCounts _requestCounts = const RequestCounts();
  RequestCounts get requestCounts => _requestCounts;

  /// Where the last chosen scope is remembered per user across cold starts.
  final ScopeStore _scopeStore;

  /// The caller as `/self` described them; null until read, or when the
  /// endpoint is unavailable.
  UserInfo? _self;
  bool _selfTried = false;

  /// The signed-in user's own employee, once [settleScope] has worked it out.
  String? _ownEmployeeId;
  bool _scopeSettled = false;
  bool _scopeLocked = false;
  String? _scopeKey;

  /// Bumped by [forgetIdentity], so answers about a previous session that
  /// arrive late are dropped.
  int _identityEpoch = 0;

  bool _loading = false;
  DataFailure? _error;

  /// Counts [refresh] calls. Each call remembers its number and only applies
  /// its answers while it is still the latest: stepping through months faster
  /// than the server answers starts overlapping loads, and an older one that
  /// finishes last must not paint its range over the newer one's.
  int _refreshGeneration = 0;
  Map<String, Shift> _shiftsById = {};
  Map<String, Employee> _employeesById = {};
  Map<String, Workstation> _workstationsById = {};
  List<Employee> _employees = [];
  Map<DateTime, List<ConfirmedShiftPlan>> _plansByDate = {};
  Map<DateTime, List<ShiftWish>> _wishesByDate = {};
  WishSettings _wishSettings = WishSettings.open;
  HolidayCalendar _holidays = HolidayCalendar.none;
  String? _selectedEmployeeId;

  /// Roster month status by `YYYY-MM`, for the months the loaded range
  /// touches. Empty until read, or on a backend without the lifecycle.
  Map<String, RosterMonth> _rosterMonths = {};

  /// The caller's unacknowledged roster change notices and their count.
  List<RosterChangeNotice> _unreadNotices = const [];
  int _unreadNoticeCount = 0;
  bool _noticesAvailable = false;
  int _noticeGeneration = 0;

  /// The range the loaded plans and wishes cover, so the insight sheets can
  /// say what their per-employee totals are counted over.
  DateTime? _loadedFrom;
  DateTime? _loadedTo;

  /// Per-day analysis, fetched on demand when an insight sheet opens and kept
  /// for the session: the numbers only change when the roster does, and
  /// [refresh] clears them.
  final Map<DateTime, DayAnalysis> _analysisByDay = {};
  final Map<DateTime, Future<DayAnalysis>> _analysisInFlight = {};

  /// Employees re-read one by one, which is the only way to get their
  /// capabilities and available shifts — the list endpoint omits both.
  final Map<String, Employee> _employeeDetails = {};
  final Map<String, Future<Employee?>> _employeeDetailsInFlight = {};

  bool get loading => _loading;
  DataFailure? get error => _error;

  /// When the roster data last loaded successfully; null until it has. It is
  /// what a returning user checks to know how old the shown shifts are.
  DateTime? get lastUpdated => _lastUpdated;
  DateTime? _lastUpdated;
  bool get isConfigured => _settings.isConfigured;

  /// The last load found no server, so what is shown is what was known before
  /// and writes are not attempted.
  bool get offline =>
      _error?.reason == FailureReason.offline ||
      _error?.reason == FailureReason.timeout;

  List<Employee> get employees => List.unmodifiable(_employees);

  /// Every known workstation, by name.
  List<Workstation> get workstations => _workstationsById.values.toList()
    ..sort((a, b) => a.name.compareTo(b.name));

  /// Every known shift, in roster order.
  List<Shift> get shifts =>
      _shiftsById.values.toList()..sort((a, b) => a.order.compareTo(b.order));

  /// The tenant's wish window as last read from `/wish-settings`. Until the
  /// first successful read this is [WishSettings.open] — the server is the
  /// authority, so an unreachable setting must not hide the feature.
  WishSettings get wishSettings => _wishSettings;

  /// Whether any wish may be placed at all right now.
  bool get wishesOpen => _wishSettings.isOpen;

  /// Whether a wish may be placed or withdrawn for [day].
  bool canWishOn(DateTime day) => _wishSettings.allows(day);

  /// Public holidays covering the loaded range, as last read from
  /// `/holidays`. Empty and disabled until the first successful read or on a
  /// deployment that has the feature switched off.
  HolidayCalendar get holidays => _holidays;

  /// The holiday on [day], or null on an ordinary day. A holiday runs on its
  /// shifts' Sunday times and counts as a weekend day for the planner.
  Holiday? holidayOn(DateTime day) => _holidays.byDate[dateKey(day)];

  /// The lifecycle status of [day]'s month, or null when unknown (not
  /// loaded, or a backend without `/roster-months`).
  RosterMonth? rosterMonthFor(DateTime day) =>
      _rosterMonths[RosterMonth.monthKey(day.year, day.month)];

  /// Whether [day] shows no roster to this user only because its month is
  /// not published yet: a `shift-viewer` receives entries of published and
  /// locked months only, so a draft month reads as "nobody is scheduled".
  bool unpublishedFor(DateTime day) =>
      _scopeLocked &&
      rosterMonthFor(day)?.status == RosterMonthStatus.draft;

  /// The caller's unread roster change notices, newest first.
  List<RosterChangeNotice> get unreadNotices => List.unmodifiable(_unreadNotices);

  /// How many change notices about the caller are unacknowledged.
  int get unreadNoticeCount => _unreadNoticeCount;

  /// Whether the backend answered the change-notice endpoints at all; the
  /// bell stays hidden on one without them.
  bool get noticesAvailable => _noticesAvailable;

  /// Unread notices on [day] for the employee in scope (everyone in scope:
  /// all of the caller's), which the calendars mark until acknowledged.
  List<RosterChangeNotice> unreadNoticesForDay(DateTime day) {
    final key = dateKey(day);
    final employeeId = _selectedEmployeeId;
    return [
      for (final n in _unreadNotices)
        if (n.date == key && (employeeId == null || n.employeeId == employeeId))
          n,
    ];
  }

  String? get selectedEmployeeId => _selectedEmployeeId;
  Employee? get selectedEmployee => _employeesById[_selectedEmployeeId];

  /// First/last day the loaded roster covers, or null before the first load.
  DateTime? get loadedFrom => _loadedFrom;
  DateTime? get loadedTo => _loadedTo;

  Shift? shiftById(String? id) => id == null ? null : _shiftsById[id];
  Employee? employeeById(String? id) => id == null ? null : _employeesById[id];
  Workstation? workstationById(String? id) =>
      id == null ? null : _workstationsById[id];

  void updateSettings(AppSettings settings) {
    // Another server is another tenant: who the user is there is unknown.
    if (settings.baseUrl != _settings.baseUrl) forgetIdentity();
    _settings = settings;
  }
  void updateTokenProvider(AccessTokenProvider? provider) =>
      _tokenProvider = provider;

  /// Selects the employee whose shifts the calendar highlights (null = all).
  ///
  /// While the scope is [scopeLocked] only the user's own employee or
  /// everyone may be chosen; anything else is ignored. Once the scope has
  /// settled the choice is remembered for the next start.
  void selectEmployee(String? employeeId) {
    if (!canSelect(employeeId)) return;
    if (_selectedEmployeeId == employeeId) return;
    _selectedEmployeeId = employeeId;
    notifyListeners();
    final key = _scopeKey;
    if (_scopeSettled && key != null) {
      _scopeStore.write(key, employeeId ?? scopeEveryone);
    }
  }

  /// The caller as `/self` described them, when the server offers it.
  UserInfo? get self => _self;

  /// The signed-in user's own employee id, once the scope has settled.
  String? get ownEmployeeId => _ownEmployeeId;
  Employee? get ownEmployee => _employeesById[_ownEmployeeId];

  /// Whether [settleScope] has run for this session.
  bool get scopeSettled => _scopeSettled;

  /// A `shift-viewer` only sees their own shifts or, read-only, everyone's.
  bool get scopeLocked => _scopeLocked;

  /// The scope has settled and no employee record belongs to the account.
  bool get noOwnRecord => _scopeSettled && _ownEmployeeId == null;

  /// Whether [employeeId] (null = everyone) may be chosen as the scope.
  bool canSelect(String? employeeId) =>
      !_scopeLocked || employeeId == null || employeeId == _ownEmployeeId;

  /// Works out, once per session and after the first successful load, whose
  /// roster to show: the choice remembered for this user, else their own
  /// employee, else everyone. [email], [subject] and [tokenRoles] come from
  /// the sign-in token and stand in for `/self` when the server lacks it.
  Future<void> settleScope({
    String? email,
    String? subject,
    Set<String> tokenRoles = const {},
  }) async {
    if (_scopeSettled || _employees.isEmpty || !_selfTried) return;
    _scopeSettled = true;
    final epoch = _identityEpoch;
    final self = _self;
    final roles =
        self != null && self.roles.isNotEmpty ? self.roles : tokenRoles;
    _scopeLocked = isViewerOnly(roles);
    // Offline, `/self` is missing; the match kept with the cached roster
    // still stands then.
    _ownEmployeeId = resolveOwnEmployeeId(
          employees: _employees,
          self: self,
          configuredId: _settings.employeeId,
          email: email,
        ) ??
        _ownEmployeeId;
    final key = _scopeKey =
        scopeUserKey(self: self, subject: subject, email: email);
    String? stored;
    if (key != null) {
      try {
        stored = await _scopeStore.read(key);
      } catch (e) {
        debugPrint('[data] remembered scope unavailable: $e');
      }
    }
    if (epoch != _identityEpoch) return;

    final current = _selectedEmployeeId;
    if (current != null && _employeesById.containsKey(current) &&
        canSelect(current)) {
      // Chosen in this session before the scope settled: keep it.
    } else if (stored == scopeEveryone) {
      _selectedEmployeeId = null;
    } else if (stored != null &&
        _employeesById.containsKey(stored) &&
        canSelect(stored)) {
      _selectedEmployeeId = stored;
    } else {
      _selectedEmployeeId = _ownEmployeeId;
    }
    notifyListeners();
  }

  /// Drops everything known about the signed-in user — a new session starts
  /// from scratch. Does not notify: it is called while a screen is set up.
  void forgetIdentity() {
    _identityEpoch++;
    _self = null;
    _selfTried = false;
    _ownEmployeeId = null;
    _scopeSettled = false;
    _scopeLocked = false;
    _scopeKey = null;
    _selectedEmployeeId = null;
    _noticeGeneration++;
    _unreadNotices = const [];
    _unreadNoticeCount = 0;
    _noticesAvailable = false;
    _requestCounts = const RequestCounts();
  }

  /// Shows the cached roster of [owner] while the first load is still on its
  /// way (or cannot succeed). Does nothing once live data has arrived, and
  /// discards a cache that belongs to someone else.
  Future<void> restoreCache(String owner) async {
    if (owner != _cacheOwner) {
      _snapshot = null;
      _windowFetched = false;
    }
    _cacheOwner = owner;
    final cache = _rosterCache;
    if (cache == null) return;
    final epoch = _identityEpoch;
    final text = await cache.read();
    final snapshot = text == null ? null : RosterSnapshot.tryDecode(text);
    if (snapshot == null) return;
    if (snapshot.owner != owner) {
      _snapshot = null;
      await cache.clear();
      return;
    }
    if (epoch != _identityEpoch || _cacheOwner != owner) return;
    _snapshot = snapshot;
    if (_lastUpdated != null && _employees.isNotEmpty) return;

    _shiftsById = {for (final s in snapshot.shifts) s.id: s};
    _employees = [...snapshot.employees];
    _employeesById = {for (final e in _employees) e.id: e};
    _workstationsById = {for (final w in snapshot.workstations) w.id: w};
    _plansByDate = _byDate(snapshot.plans, (p) => p.date);
    _wishesByDate = _byDate(snapshot.wishes, (w) => w.date);
    _loadedFrom = snapshot.from;
    _loadedTo = snapshot.to;
    _lastUpdated = snapshot.updatedAt;
    _ownEmployeeId = snapshot.ownEmployeeId;
    _selectedEmployeeId = snapshot.selectedEmployeeId;
    notifyListeners();
  }

  /// Writes what is loaded to the offline cache. The cache covers the previous
  /// to the next month: the first write of a session fetches that window, and
  /// later loads are merged into it.
  Future<void> persistCache() async {
    final cache = _rosterCache;
    final owner = _cacheOwner;
    final from = _loadedFrom;
    final to = _loadedTo;
    final updated = _lastUpdated;
    if (cache == null || owner == null || from == null || to == null) return;
    if (_error != null || updated == null || !_settings.isConfigured) return;
    final epoch = _identityEpoch;

    final now = DateTime.now();
    final start = DateTime(now.year, now.month - 1, 1);
    final end = DateTime(now.year, now.month + 2, 0);
    var plans = [for (final day in _plansByDate.values) ...day];
    var wishes = [for (final day in _wishesByDate.values) ...day];

    var base = _snapshot;
    if (base == null || !_windowFetched) {
      final client = _client();
      try {
        final results = await Future.wait([
          client.confirmedShiftPlans(start, end),
          client.listShiftWishes(start, end),
        ]);
        base = RosterSnapshot(
          owner: owner,
          from: start,
          to: end,
          updatedAt: updated,
          plans: results[0] as List<ConfirmedShiftPlan>,
          wishes: results[1] as List<ShiftWish>,
        );
        _windowFetched = true;
      } catch (e) {
        debugPrint('[data] could not fill the offline window: $e');
      } finally {
        client.close();
      }
    }
    if (epoch != _identityEpoch) return;

    bool keep(DateTime d) =>
        !d.isBefore(start) &&
        !d.isAfter(end) &&
        (d.isBefore(from) || d.isAfter(to));
    if (base != null && base.owner == owner) {
      plans = [...plans, ...base.plans.where((p) => keep(dateKey(p.date)))];
      wishes = [...wishes, ...base.wishes.where((w) => keep(dateKey(w.date)))];
    }
    final snapshot = _snapshot = RosterSnapshot(
      owner: owner,
      from: start.isBefore(from) ? start : from,
      to: end.isAfter(to) ? end : to,
      updatedAt: updated,
      ownEmployeeId: _ownEmployeeId,
      selectedEmployeeId: _selectedEmployeeId,
      shifts: shifts,
      employees: _employees,
      workstations: _workstationsById.values.toList(),
      plans: plans,
      wishes: wishes,
    );
    await cache.write(snapshot.encode());
  }

  bool _windowFetched = false;

  /// Removes the offline copy and what is held in memory: on sign-out nothing
  /// of the roster stays behind.
  Future<void> clearCache() async {
    forgetIdentity();
    _cacheOwner = null;
    _snapshot = null;
    _windowFetched = false;
    _refreshGeneration++;
    _loading = false;
    _error = null;
    _lastUpdated = null;
    _shiftsById = {};
    _employees = [];
    _employeesById = {};
    _workstationsById = {};
    _plansByDate = {};
    _wishesByDate = {};
    _employeeDetails.clear();
    notifyListeners();
    await _rosterCache?.clear();
  }

  static Map<DateTime, List<T>> _byDate<T>(
    Iterable<T> items,
    DateTime Function(T) date,
  ) {
    final grouped = <DateTime, List<T>>{};
    for (final item in items) {
      grouped.putIfAbsent(dateKey(date(item)), () => []).add(item);
    }
    return grouped;
  }

  /// Reloads the numbers behind the "Requests" badge: what waits for a
  /// planner, or for the caller as a colleague in a swap, and the open shifts.
  Future<void> refreshRequestCounts({required bool planner}) async {
    if (!_settings.isConfigured) return;
    final epoch = _identityEpoch;
    final api = RequestsApi(_client());
    try {
      final results = await Future.wait<int?>([
        _orNull(() async {
          if (planner) return api.pendingSwapCount();
          final own = _ownEmployeeId;
          final list = await api.swaps();
          return list
              .where((s) =>
                  s.status == SwapStatus.pendingColleague &&
                  s.colleague.employeeId == own)
              .length;
        }),
        // Nothing of an employee's own leave waits for them.
        planner ? _orNull(api.pendingLeaveCount) : Future.value(),
        _orNull(api.openShiftCount),
      ]);
      if (epoch != _identityEpoch) return;
      _requestCounts = RequestCounts(
        swaps: results[0],
        leave: results[1],
        openShifts: results[2],
      );
      notifyListeners();
    } finally {
      api.close();
    }
  }

  /// All confirmed plans on [day], across every employee.
  List<ConfirmedShiftPlan> allPlansForDay(DateTime day) =>
      _plansByDate[dateKey(day)] ?? const [];

  /// Plans on [day] limited to the selected employee (or all when none set).
  /// Used by the calendar markers.
  List<ConfirmedShiftPlan> plansForDay(DateTime day) {
    final all = allPlansForDay(day);
    if (_selectedEmployeeId == null) return all;
    return all.where((p) => p.employeeId == _selectedEmployeeId).toList();
  }

  bool hasPlans(DateTime day) => plansForDay(day).isNotEmpty;

  /// All wishes placed for [day], across every employee.
  List<ShiftWish> wishesForDay(DateTime day) =>
      _wishesByDate[dateKey(day)] ?? const [];

  /// The selected employee's wish for [day] — at most one per API contract.
  ShiftWish? wishForDay(DateTime day) {
    final employeeId = _selectedEmployeeId;
    if (employeeId == null) return null;
    for (final w in wishesForDay(day)) {
      if (w.employeeId == employeeId) return w;
    }
    return null;
  }

  /// The selected employee's wishes falling in `[from, to]`, oldest first.
  /// Empty while no employee is selected — wishes always belong to one.
  List<ShiftWish> wishesInRange(DateTime from, DateTime to) {
    final employeeId = _selectedEmployeeId;
    if (employeeId == null) return const [];
    final start = dateKey(from);
    final end = dateKey(to);
    final found = <ShiftWish>[];
    for (final entry in _wishesByDate.entries) {
      if (entry.key.isBefore(start) || entry.key.isAfter(end)) continue;
      found.addAll(entry.value.where((w) => w.employeeId == employeeId));
    }
    return found..sort((a, b) => a.date.compareTo(b.date));
  }

  /// Shifts the selected employee may wish for: the ones they are available
  /// for, or every shift when the roster does not restrict them.
  List<Shift> get wishableShifts {
    final available = selectedEmployee?.availableShifts ?? const [];
    if (available.isEmpty) return shifts;
    // Prefer the full shift records (colors, times) over the nested copies.
    final resolved = [for (final s in available) _shiftsById[s.id] ?? s]
      ..sort((a, b) => a.order.compareTo(b.order));
    return resolved;
  }

  /// Places the selected employee's wish for [shiftId] on every day in [days],
  /// replacing whatever they wished for on those days.
  ///
  /// Days the shift does not run on are skipped rather than refused, and days
  /// outside the tenant's wish window are left alone as blocked, so a whole
  /// week or month can be filled in one pass; days that already carry the wish
  /// are left untouched instead of being rewritten. The run stops at the first
  /// failure and reports how far it got.
  Future<WishBatchResult> placeWishes(
    Iterable<DateTime> days,
    String shiftId,
  ) async {
    final employeeId = _selectedEmployeeId;
    if (employeeId == null) {
      return const WishBatchResult(
        failure: DataFailure(FailureReason.noEmployeeSelected),
      );
    }
    if (!_wishSettings.isOpen) {
      return const WishBatchResult(
        failure: DataFailure(FailureReason.wishesClosed),
      );
    }
    if (offline) {
      return const WishBatchResult(
        failure: DataFailure(FailureReason.offline),
      );
    }
    final shift = shiftById(shiftId);
    final client = _client();
    var applied = 0;
    var skipped = 0;
    var blocked = 0;
    var lost = 0;
    DataFailure? failure;
    try {
      for (final raw in days) {
        final day = dateKey(raw);
        // The window binds every role, so a date outside it would only earn a
        // rejection — don't spend the request.
        if (!_wishSettings.allows(day)) {
          blocked++;
          continue;
        }
        if (shift != null && shift.timesFor(day) == null) {
          skipped++;
          continue;
        }
        final existing = wishForDay(day);
        if (existing != null && existing.shiftId == shiftId) {
          applied++;
          continue;
        }
        // Only one wish per employee and date is allowed and the API has no
        // way to change one, so the old wish goes before the new one is asked
        // for — and comes back if the new one is refused.
        if (existing != null) {
          await client.deleteShiftWish(existing.id);
          _forgetWish(existing);
        }
        final ShiftWish created;
        try {
          created = await client.createShiftWish(
            employeeId: employeeId,
            shiftId: shiftId,
            date: day,
          );
        } catch (_) {
          if (existing != null && !await _restoreWish(client, existing)) {
            lost++;
          }
          rethrow;
        }
        _remember(created);
        applied++;
      }
    } on ApiException catch (e) {
      failure = e.statusCode == 409
          ? const DataFailure(FailureReason.wishConflict)
          : DataFailure.from(e);
    } catch (e) {
      failure = DataFailure.from(e);
    } finally {
      client.close();
      notifyListeners();
    }
    return WishBatchResult(
      applied: applied,
      skipped: skipped,
      blocked: blocked,
      lost: lost,
      failure: failure,
    );
  }

  /// Places [wish] again after its replacement was refused. Returns whether
  /// the day carries it again; a failure here is not reported on its own —
  /// the refusal that caused it is what the user sees, plus the lost count.
  Future<bool> _restoreWish(ShiftApiClient client, ShiftWish wish) async {
    try {
      _remember(await client.createShiftWish(
        employeeId: wish.employeeId,
        shiftId: wish.shiftId,
        date: wish.date,
      ));
      return true;
    } catch (e) {
      debugPrint('[data] could not restore wish ${wish.id}: $e');
      return false;
    }
  }

  void _remember(ShiftWish wish) {
    _wishesByDate.putIfAbsent(dateKey(wish.date), () => []).add(wish);
  }

  /// Withdraws the selected employee's wishes on every day in [days]. Days
  /// carrying no wish are not counted and cost no request.
  ///
  /// The wish window covers withdrawals too — a wish placed while it was open
  /// cannot be taken back once it closed — so days outside it are reported as
  /// blocked rather than attempted.
  Future<WishBatchResult> removeWishes(Iterable<DateTime> days) async {
    if (_selectedEmployeeId == null) {
      return const WishBatchResult(
        failure: DataFailure(FailureReason.noEmployeeSelected),
      );
    }
    if (!_wishSettings.isOpen) {
      return const WishBatchResult(
        failure: DataFailure(FailureReason.wishesClosed),
      );
    }
    if (offline) {
      return const WishBatchResult(
        failure: DataFailure(FailureReason.offline),
      );
    }
    final client = _client();
    var applied = 0;
    var blocked = 0;
    DataFailure? failure;
    try {
      for (final raw in days) {
        final wish = wishForDay(raw);
        if (wish == null) continue;
        if (!_wishSettings.allows(raw)) {
          blocked++;
          continue;
        }
        try {
          await client.deleteShiftWish(wish.id);
        } on ApiException catch (e) {
          // Already gone server-side: treat as done rather than nagging.
          if (e.statusCode != 404) rethrow;
        }
        _forgetWish(wish);
        applied++;
      }
    } catch (e) {
      failure = DataFailure.from(e);
    } finally {
      client.close();
      notifyListeners();
    }
    return WishBatchResult(
      applied: applied,
      blocked: blocked,
      failure: failure,
    );
  }

  void _forgetWish(ShiftWish wish) {
    _wishesByDate[dateKey(wish.date)]?.removeWhere((w) => w.id == wish.id);
  }

  /// Fetches shifts, employees, workstations and all confirmed plans covering
  /// [from]..[to].
  ///
  /// A call overtaken by a newer one before it finishes drops its results, so
  /// what is shown always belongs to the range asked for last.
  Future<void> refresh(DateTime from, DateTime to) async {
    final generation = ++_refreshGeneration;
    if (!_settings.isConfigured) {
      _error = const DataFailure(FailureReason.notConfigured);
      _plansByDate = {};
      _wishesByDate = {};
      notifyListeners();
      return;
    }
    _loading = true;
    _error = null;
    _analysisByDay.clear();
    _analysisInFlight.clear();
    notifyListeners();

    final client = _client();
    try {
      final results = await Future.wait([
        client.listShifts(),
        client.listEmployees(),
        client.listWorkstations(),
        client.confirmedShiftPlans(from, to),
        client.listShiftWishes(from, to),
        _loadWishSettings(client),
        _loadHolidays(client, from, to),
        _loadSelf(client),
        _loadRosterMonths(client, from, to),
      ]);
      final shifts = results[0] as List<Shift>;
      final employees = results[1] as List<Employee>;
      final workstations = results[2] as List<Workstation>;
      final plans = results[3] as List<ConfirmedShiftPlan>;
      final wishes = results[4] as List<ShiftWish>;
      if (generation != _refreshGeneration) return;
      _wishSettings = results[5] as WishSettings;
      _holidays = results[6] as HolidayCalendar;
      final months = results[8] as List<RosterMonth>?;
      if (months != null) {
        _rosterMonths = {for (final m in months) m.key: m};
      }

      _shiftsById = {for (final s in shifts) s.id: s};
      _employees = employees..sort((a, b) => a.name.compareTo(b.name));
      _employeesById = {for (final e in employees) e.id: e};
      _workstationsById = {for (final w in workstations) w.id: w};

      final grouped = <DateTime, List<ConfirmedShiftPlan>>{};
      for (final p in plans) {
        grouped.putIfAbsent(dateKey(p.date), () => []).add(p);
      }
      _plansByDate = grouped;

      final groupedWishes = <DateTime, List<ShiftWish>>{};
      for (final w in wishes) {
        groupedWishes.putIfAbsent(dateKey(w.date), () => []).add(w);
      }
      _wishesByDate = groupedWishes;

      _loadedFrom = dateKey(from);
      _loadedTo = dateKey(to);
      _lastUpdated = DateTime.now();

      // Drop a selection that no longer exists.
      if (_selectedEmployeeId != null &&
          !_employeesById.containsKey(_selectedEmployeeId)) {
        _selectedEmployeeId = null;
      }
    } catch (e) {
      if (generation == _refreshGeneration) {
        _error = DataFailure.from(e);
        if (offline) _fallBackToSnapshot();
      }
    } finally {
      client.close();
      // A superseded load leaves the spinner to the one still running.
      if (generation == _refreshGeneration) {
        _loading = false;
        notifyListeners();
      }
    }
  }

  /// With no connection, the cached window stands in for whatever range was
  /// asked for, so stepping to another week is not a blank calendar.
  void _fallBackToSnapshot() {
    final snapshot = _snapshot;
    if (snapshot == null) return;
    _plansByDate = _byDate(snapshot.plans, (p) => p.date);
    _wishesByDate = _byDate(snapshot.wishes, (w) => w.date);
    _loadedFrom = snapshot.from;
    _loadedTo = snapshot.to;
    _lastUpdated = snapshot.updatedAt;
  }

  /// Reads `/self` once per session. Any failure — an older backend without
  /// the endpoint, a refusal, a timeout — leaves [self] null, and the scope
  /// then falls back to matching the token's e-mail.
  Future<void> _loadSelf(ShiftApiClient client) async {
    if (_selfTried) return;
    final epoch = _identityEpoch;
    UserInfo? self;
    try {
      self = await client.getSelf();
    } catch (e) {
      debugPrint('[data] /self unavailable: $e');
    }
    if (epoch != _identityEpoch) return;
    _self = self;
    _selfTried = true;
  }

  /// Reads the wish window, falling back to the last known one when the
  /// endpoint is unavailable: the calendar must still load, and the server
  /// refuses out-of-window writes regardless of what the app believes.
  Future<WishSettings> _loadWishSettings(ShiftApiClient client) async {
    try {
      return await client.getWishSettings();
    } catch (e) {
      debugPrint('[data] wish settings unavailable: $e');
      return _wishSettings;
    }
  }

  /// Reads the holidays for `[from, to]`, falling back to the last known set
  /// when the endpoint is unavailable or the deployment has it switched off:
  /// the calendar must still load either way.
  Future<HolidayCalendar> _loadHolidays(
    ShiftApiClient client,
    DateTime from,
    DateTime to,
  ) async {
    try {
      return await client.holidays(from, to);
    } catch (e) {
      debugPrint('[data] holidays unavailable: $e');
      return _holidays;
    }
  }

  /// Reads the status of the months `[from, to]` touches. Null when the
  /// endpoint is unavailable: the calendar loads regardless, without a status.
  Future<List<RosterMonth>?> _loadRosterMonths(
    ShiftApiClient client,
    DateTime from,
    DateTime to,
  ) async {
    try {
      return await client.rosterMonths(from: from, to: to);
    } catch (e) {
      debugPrint('[data] roster months unavailable: $e');
      return null;
    }
  }

  /// Moves [month] along its lifecycle. [reason] is required for
  /// [RosterMonthAction.unpublish] and [RosterMonthAction.unlock] (sent as
  /// `X-Change-Reason`). Returns null on success, else what went wrong; the
  /// server decides who may, the app only hides what it would refuse.
  Future<DataFailure?> changeRosterMonth(
    RosterMonth month,
    RosterMonthAction action, {
    String? reason,
  }) async {
    if (!_settings.isConfigured) {
      return const DataFailure(FailureReason.notConfigured);
    }
    final client = _client();
    try {
      final updated = await switch (action) {
        RosterMonthAction.publish =>
          client.publishRosterMonth(month.year, month.month),
        RosterMonthAction.unpublish => client.unpublishRosterMonth(
            month.year, month.month, reason: reason ?? ''),
        RosterMonthAction.unlock => client.unlockRosterMonth(
            month.year, month.month, reason: reason ?? ''),
        RosterMonthAction.lock =>
          client.lockRosterMonth(month.year, month.month),
      };
      if (updated != null) {
        _rosterMonths = {..._rosterMonths, updated.key: updated};
      } else {
        final reread = await _loadRosterMonths(
            client, month.firstDay, month.firstDay);
        if (reread != null) {
          _rosterMonths = {
            ..._rosterMonths,
            for (final m in reread) m.key: m,
          };
        }
      }
      notifyListeners();
      return null;
    } catch (e) {
      return DataFailure.from(e);
    } finally {
      client.close();
    }
  }

  /// Reloads the caller's unread change notices and their count. Needs the
  /// scope to have settled: a planner's list is narrowed to their own
  /// employee, since nobody acknowledges on another's behalf. Failures leave
  /// the last known state; a backend without the endpoints hides the bell.
  Future<void> refreshNotices() async {
    if (!_settings.isConfigured || !_scopeSettled) return;
    final generation = ++_noticeGeneration;
    final client = _client();
    try {
      // A viewer is matched by e-mail on the server; anyone else asks for
      // their own employee, or has no notices to read.
      final ownId = _ownEmployeeId;
      final listable = _scopeLocked || ownId != null;
      final results = await Future.wait<Object?>([
        _orNull(() => client.unreadRosterChangeNoticeCount()),
        listable
            ? _orNull(() => client.rosterChangeNotices(
                  employeeId: _scopeLocked ? null : ownId,
                  acknowledged: false,
                ))
            : Future.value(const <RosterChangeNotice>[]),
      ]);
      if (generation != _noticeGeneration) return;
      final count = results[0] as int?;
      final list = results[1] as List<RosterChangeNotice>?;
      if (count == null && (list == null || !listable)) return;
      _noticesAvailable = true;
      if (list != null) {
        _unreadNotices = [
          for (final n in list)
            if (!n.acknowledged) n,
        ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      }
      _unreadNoticeCount = count ?? _unreadNotices.length;
      notifyListeners();
    } finally {
      client.close();
    }
  }

  /// Acknowledges the caller's notices [ids], or every unread one when null.
  /// Returns null on success, else what went wrong.
  Future<DataFailure?> acknowledgeNotices([List<String>? ids]) async {
    if (!_settings.isConfigured) {
      return const DataFailure(FailureReason.notConfigured);
    }
    if (ids != null && ids.isEmpty) return null;
    final client = _client();
    try {
      final done = await client.acknowledgeRosterChangeNotices(ids: ids);
      _noticeGeneration++;
      if (ids == null) {
        _unreadNotices = const [];
        _unreadNoticeCount = 0;
      } else {
        final gone = ids.toSet();
        final before = _unreadNotices.length;
        _unreadNotices = [
          for (final n in _unreadNotices)
            if (!gone.contains(n.id)) n,
        ];
        final removed = before - _unreadNotices.length;
        final left = _unreadNoticeCount - (done > 0 ? done : removed);
        _unreadNoticeCount = left < 0 ? 0 : left;
      }
      notifyListeners();
      return null;
    } catch (e) {
      return DataFailure.from(e);
    } finally {
      client.close();
    }
  }

  static Future<T?> _orNull<T>(Future<T> Function() call) async {
    try {
      return await call();
    } catch (e) {
      debugPrint('[data] count or notices unavailable: $e');
      return null;
    }
  }

  /// The analysis endpoints' view of [day], fetched once and then cached.
  ///
  /// The three calls are independent and any of them may be refused on a
  /// tenant where analysis is restricted, so each failure is absorbed into a
  /// missing field rather than an error: the sheet then shows what the roster
  /// alone can tell, which is most of it.
  Future<DayAnalysis> analysisForDay(DateTime raw) {
    final day = dateKey(raw);
    final cached = _analysisByDay[day];
    if (cached != null) return Future.value(cached);
    final running = _analysisInFlight[day];
    if (running != null) return running;

    final future = _loadAnalysis(day).whenComplete(() {
      _analysisInFlight.remove(day);
    });
    _analysisInFlight[day] = future;
    return future;
  }

  Future<DayAnalysis> _loadAnalysis(DateTime day) async {
    if (!_settings.isConfigured) return DayAnalysis.empty(day);
    final client = _client();
    try {
      final results = await Future.wait([
        _attempt(() => client.staffingPerDay(day, day)),
        _attempt(() => client.plannedHoursPerWorkstation(day, day)),
        _attempt(() => client.plannedEmployeesPerWorkstation(day, day)),
      ]);
      final staffing = (results[0] as List<DailyStaffing>?) ?? const [];
      final analysis = DayAnalysis(
        date: day,
        staffing: staffing.isEmpty ? null : staffing.first,
        hours: (results[1] as List<WorkstationDailyHours>?) ?? const [],
        headcount: (results[2] as List<WorkstationDailyEmployees>?) ?? const [],
        reachable: results.any((r) => r != null),
      );
      _analysisByDay[day] = analysis;
      return analysis;
    } finally {
      client.close();
    }
  }

  /// Runs one analysis call, turning any refusal into null. Analysis is extra
  /// detail on top of the roster — it must never take a sheet down with it.
  Future<T?> _attempt<T>(Future<T> Function() call) async {
    try {
      return await call();
    } catch (e) {
      debugPrint('[data] analysis call unavailable: $e');
      return null;
    }
  }

  /// The full record for [employeeId], including capabilities and available
  /// shifts. Falls back to the list entry when the read is refused.
  Future<Employee?> employeeDetail(String employeeId) {
    final cached = _employeeDetails[employeeId];
    if (cached != null) return Future.value(cached);
    final running = _employeeDetailsInFlight[employeeId];
    if (running != null) return running;

    final future = _loadEmployeeDetail(employeeId).whenComplete(() {
      _employeeDetailsInFlight.remove(employeeId);
    });
    _employeeDetailsInFlight[employeeId] = future;
    return future;
  }

  Future<Employee?> _loadEmployeeDetail(String employeeId) async {
    if (!_settings.isConfigured) return _employeesById[employeeId];
    final client = _client();
    try {
      final employee = await client.getEmployee(employeeId);
      _employeeDetails[employeeId] = employee;
      return employee;
    } catch (e) {
      debugPrint('[data] employee detail unavailable: $e');
      return _employeesById[employeeId];
    } finally {
      client.close();
    }
  }

  /// A client carrying the current settings and session, for screens that
  /// talk to endpoints this controller does not cover. The caller closes it.
  ShiftApiClient createClient() => _client();

  ShiftApiClient _client() => ShiftApiClient(
    _settings,
    tokenProvider: _tokenProvider,
    client: _httpClientFactory?.call(),
  );
}
