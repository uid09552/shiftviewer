import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../l10n/l10n_helpers.dart';
import '../services/app_settings.dart';
import '../services/auth_service.dart';
import '../services/iso_week.dart';
import '../services/shift_data_controller.dart';
import '../widgets/calendar_export_sheet.dart';
import '../widgets/change_notices.dart';
import '../widgets/day_detail.dart';
import '../widgets/day_legend.dart';
import '../widgets/employee_scope_sheet.dart';
import '../widgets/month_view.dart';
import '../widgets/resizable_pane.dart';
import '../widgets/roster_month_status.dart';
import '../widgets/shift_wish_sheet.dart';
import '../widgets/week_view.dart';
import '../widgets/wish_planner_view.dart';
import 'admin/management_screen.dart';
import 'requests/requests_screen.dart';
import 'requests/swaps_screen.dart';
import 'settings_screen.dart';

/// The views the bottom bar switches between. Exactly one fills the body at a
/// time — the panes are gone, so each view gets the whole screen.
enum HomeView { day, week, month, wishes }

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  /// The day view opens first: after signing in the question is almost always
  /// "what am I working today", and the calendars are one tap away.
  HomeView _view = HomeView.day;

  /// Day the month/week views are derived from. The day view steers it too, so
  /// switching back to the calendar lands on the month you were reading.
  DateTime _anchor = DateTime.now();
  DateTime _selectedDay = dateKey(DateTime.now());
  String _lastSettingsKey = '';

  /// The server and user the offline cache was last read for.
  String? _cacheOwnerRead;

  /// The "no employee record matches your account" hint was closed for this
  /// session.
  bool _noRecordHintDismissed = false;

  /// Height the user dragged the day view's summary pane to; null means the
  /// pane sizes itself to its content. It is the requested value —
  /// [_summaryFor] clamps it to what currently fits.
  double? _summaryHeight;

  /// Height available to the day view's two panes, captured during layout so
  /// the drag handler can clamp against it.
  double _paneArea = 0;

  /// Fling speed (logical px/s) that counts as a day-changing swipe.
  static const double _swipeMinVelocity = 300;

  final GlobalKey _summaryKey = GlobalKey();

  static const double _minSummary = 56;
  static const double _minList = 120;
  static const double _defaultSummaryShare = 0.34;

  /// Ceiling on the legend under the month/week calendars.
  static const double _maxLegendShare = 0.45;

  /// The calendar day the screen last knew to be today, so a rollover while
  /// the app was open or backgrounded can be told from "same day".
  DateTime _today = dateKey(DateTime.now());
  Timer? _midnightTimer;

  /// Data older than this is reloaded when the app comes back to the
  /// foreground; the roster can change while it sits in a pocket.
  static const Duration _staleAfter = Duration(minutes: 5);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // A new home screen is a new session: whoever signed in before on this
    // device must not leave their scope behind.
    context.read<ShiftDataController>().forgetIdentity();
    _scheduleMidnight();
    // Load once settings are available.
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeRefresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _midnightTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final rolledOver = _rolloverIfNewDay();
    final updated = context.read<ShiftDataController>().lastUpdated;
    final stale =
        updated == null || DateTime.now().difference(updated) > _staleAfter;
    if (rolledOver || stale) _maybeRefresh();
    _scheduleMidnight();
  }

  /// A timer can sleep through midnight while the app is backgrounded, so this
  /// is re-armed on resume as well.
  void _scheduleMidnight() {
    _midnightTimer?.cancel();
    final now = DateTime.now();
    final next = DateTime(now.year, now.month, now.day + 1);
    _midnightTimer = Timer(next.difference(now) + const Duration(seconds: 1), () {
      if (!mounted) return;
      if (_rolloverIfNewDay()) _maybeRefresh();
      _scheduleMidnight();
    });
  }

  /// When the date has changed since the screen last looked, moves the view
  /// on to the new "today" — but only if it was showing the old one; someone
  /// who deliberately browsed elsewhere stays where they are. Returns whether
  /// the date changed.
  bool _rolloverIfNewDay() {
    final today = dateKey(DateTime.now());
    if (today == _today) return false;
    final previous = _today;
    _today = today;
    if (_selectedDay == previous) {
      setState(() {
        _selectedDay = today;
        _anchor = today;
      });
    } else {
      // Still redraw: "today" highlighting in the calendars has moved.
      setState(() {});
    }
    return true;
  }

  /// Keeps the data controller aligned with the latest settings, then reloads
  /// the currently visible range.
  Future<void> _maybeRefresh() async {
    final settings = context.read<SettingsController>().settings;
    final data = context.read<ShiftDataController>();
    data.updateSettings(settings);
    // No token is fetched here: every request asks the auth layer for one and
    // gets a renewed token when the old one has run out.
    final auth = context.read<AuthController>();
    data.updateTokenProvider(auth.validAccessToken);
    if (settings.isConfigured) {
      final owner = _cacheOwner(settings, auth);
      if (owner != _cacheOwnerRead) {
        _cacheOwnerRead = owner;
        await data.restoreCache(owner);
        if (!mounted) return;
      }
    }
    final range = _visibleRange();
    await data.refresh(range.$1, range.$2);
    if (!mounted) return;
    await _settleScope();
    // Notices need the scope: a planner reads only their own.
    if (!mounted) return;
    unawaited(data.persistCache());
    await data.refreshNotices();
    if (mounted && !data.offline) {
      await data.refreshRequestCounts(planner: _isPlanner(data));
    }
  }

  /// Server plus user: a cache written for either of another is not shown.
  String _cacheOwner(AppSettings settings, AuthController auth) {
    final user = auth.userSubject ??
        auth.userEmail ??
        (settings.username.isNotEmpty
            ? settings.username
            : sha256.convert(utf8.encode(settings.bearerToken)).toString());
    return '${settings.baseUrl}|$user';
  }

  bool _isPlanner(ShiftDataController data) {
    final roles = _roles(data);
    return roles.contains('shift-planner') || roles.contains('shift-admin');
  }

  Future<void> _openRequests() async {
    final data = context.read<ShiftDataController>();
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => RequestsScreen(planner: _isPlanner(data)),
      ),
    );
    // A decision may have changed the roster, and the counts with it.
    if (mounted) _maybeRefresh();
  }

  /// Once employees are loaded, works out whose roster to show — the choice
  /// remembered for this user, else their own employee record (`/self`, else
  /// an e-mail match) — and, for a viewer, locks the scope to themself.
  /// Runs once per session; the user can change the choice afterwards.
  Future<void> _settleScope() {
    final auth = context.read<AuthController>();
    return context.read<ShiftDataController>().settleScope(
          email: auth.userEmail,
          subject: auth.userSubject,
          tokenRoles: auth.roles,
        );
  }

  /// The inclusive [from, to] range the current view needs. The month grids are
  /// padded to whole weeks so their leading/trailing days are covered, and the
  /// day view loads its whole week so stepping through days rarely refetches.
  (DateTime, DateTime) _visibleRange() {
    switch (_view) {
      case HomeView.week:
        final start = _anchor.subtract(Duration(days: _anchor.weekday - 1));
        return (dateKey(start), dateKey(start.add(const Duration(days: 6))));
      case HomeView.day:
        final start =
            _selectedDay.subtract(Duration(days: _selectedDay.weekday - 1));
        return (dateKey(start), dateKey(start.add(const Duration(days: 6))));
      case HomeView.month:
      case HomeView.wishes:
        final first = DateTime(_anchor.year, _anchor.month, 1);
        final gridStart = first.subtract(Duration(days: first.weekday - 1));
        return (
          dateKey(gridStart),
          dateKey(gridStart.add(const Duration(days: 41)))
        );
    }
  }

  /// The months the active view shows (padding days of the month grid left
  /// out): one, or two for a week across a month boundary.
  List<DateTime> _visibleMonths() {
    switch (_view) {
      case HomeView.day:
        return [DateTime(_selectedDay.year, _selectedDay.month)];
      case HomeView.week:
        final start = _anchor.subtract(Duration(days: _anchor.weekday - 1));
        final end = start.add(const Duration(days: 6));
        return {
          DateTime(start.year, start.month),
          DateTime(end.year, end.month),
        }.toList();
      case HomeView.month:
      case HomeView.wishes:
        return [DateTime(_anchor.year, _anchor.month)];
    }
  }

  /// The caller's `shift-*` roles: `/self`'s when the server gave them, else
  /// the token's.
  Set<String> _roles(ShiftDataController data) {
    final fromSelf = data.self?.roles ?? const <String>{};
    return fromSelf.isNotEmpty
        ? fromSelf
        : context.read<AuthController>().roles;
  }

  /// Opens a day from elsewhere (a change notice) in the day view.
  void _openDay(DateTime day) {
    setState(() {
      _selectedDay = dateKey(day);
      _anchor = _selectedDay;
      _view = HomeView.day;
    });
    _maybeRefresh();
  }

  /// Moves the visible range one step forward or back, by whatever unit the
  /// current view is built on.
  void _step(int direction) {
    setState(() {
      switch (_view) {
        case HomeView.month:
        case HomeView.wishes:
          _anchor = DateTime(_anchor.year, _anchor.month + direction, 1);
        case HomeView.week:
          _anchor = _anchor.add(Duration(days: 7 * direction));
        case HomeView.day:
          _selectedDay = dateKey(_selectedDay.add(Duration(days: direction)));
          _anchor = _selectedDay;
      }
    });
    _maybeRefresh();
  }

  void _goToday() {
    setState(() {
      _anchor = DateTime.now();
      _selectedDay = dateKey(DateTime.now());
    });
    _maybeRefresh();
  }

  /// Jumps to any date from the title: the day view shows it, the week and
  /// month views move to its week or month.
  Future<void> _pickDate() async {
    final initial = _view == HomeView.day ? _selectedDay : _anchor;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _anchor = picked;
      _selectedDay = dateKey(picked);
    });
    _maybeRefresh();
  }

  void _switchView(HomeView view) {
    if (_view == view) return;
    setState(() {
      _view = view;
      // Entering the day view from a calendar keeps the day you were looking
      // at; leaving it moves the calendar to that day's month/week.
      if (view == HomeView.day) {
        _anchor = _selectedDay;
      }
    });
    _maybeRefresh();
  }

  /// Selecting a day in a calendar view: the first tap selects it, a second tap
  /// on the already selected day opens it in the day view.
  void _selectDay(DateTime day) {
    final key = dateKey(day);
    if (key == _selectedDay) {
      _switchView(HomeView.day);
      return;
    }
    setState(() => _selectedDay = key);
  }

  /// Hands the visible range's confirmed shifts to the phone's calendar. The
  /// range is whatever the active view shows, so what gets exported is what the
  /// user is looking at.
  void _exportToCalendar(ShiftDataController data) {
    final range = _visibleRange();
    showCalendarExportSheet(context,
        data: data, from: range.$1, to: range.$2);
  }

  /// The planner/admin area. The roster may have changed there, so the
  /// calendars reload on the way back.
  Future<void> _openManagement() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const ManagementScreen()),
    );
    if (mounted) _maybeRefresh();
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const SettingsScreen()),
    );
    if (mounted) _maybeRefresh();
  }

  String _title(AppLocalizations l10n, String locale) {
    switch (_view) {
      case HomeView.week:
        final start = _anchor.subtract(Duration(days: _anchor.weekday - 1));
        final end = start.add(const Duration(days: 6));
        return start.month == end.month
            ? l10n.weekTitle(DateFormat.MMMM(locale).format(start),
                '${start.year}', isoWeekNumber(start))
            : l10n.weekSpanTitle(DateFormat.MMM(locale).format(start),
                DateFormat.MMM(locale).format(end), '${end.year}');
      case HomeView.day:
        return DateFormat.yMMMMEEEEd(locale).format(_selectedDay);
      case HomeView.month:
      case HomeView.wishes:
        return DateFormat.yMMMM(locale).format(_anchor);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<SettingsController>();
    // Re-sync data if credentials changed while listening.
    final key = settings.settings.toJson().toString();
    if (key != _lastSettingsKey) {
      _lastSettingsKey = key;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _maybeRefresh();
      });
    }

    final data = context.watch<ShiftDataController>();
    final l10n = context.l10n;

    return Scaffold(
      appBar: AppBar(
        // The employee picker lives in the title: it is a scope switch for
        // everything below, and it saves a whole row of chrome.
        title: _employeeSelector(context, data),
        titleSpacing: 0,
        actions: [
          ChangeNoticesBell(data: data, onOpenDay: _openDay),
          IconButton(
            key: const Key('requestsButton'),
            tooltip: l10n.reqTitle,
            onPressed: _openRequests,
            icon: Badge.count(
              count: data.requestCounts.total,
              isLabelVisible: data.requestCounts.total > 0,
              child: const Icon(Icons.assignment_outlined),
            ),
          ),
          IconButton(
            tooltip: l10n.today,
            icon: const Icon(Icons.today),
            onPressed: _goToday,
          ),
          IconButton(
            tooltip: l10n.refresh,
            icon: const Icon(Icons.refresh),
            onPressed: _maybeRefresh,
          ),
          PopupMenuButton<String>(
            onSelected: (value) {
              switch (value) {
                case 'calendar':
                  _exportToCalendar(data);
                case 'management':
                  _openManagement();
                case 'settings':
                  _openSettings();
                case _:
                  context.read<AuthController>().logout();
              }
            },
            itemBuilder: (context) => [
              // Only shift-planner and shift-admin get the management area;
              // the backend would refuse everyone else's writes anyway.
              if (context.read<AuthController>().canManage)
                PopupMenuItem(
                  value: 'management',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.admin_panel_settings_outlined),
                    title: Text(l10n.admManagement),
                  ),
                ),
              PopupMenuItem(
                value: 'calendar',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.event_available),
                  title: Text(l10n.addToCalendar),
                ),
              ),
              PopupMenuItem(
                value: 'settings',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.settings),
                  title: Text(l10n.settings),
                ),
              ),
              PopupMenuItem(
                value: 'logout',
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.logout),
                  title: Text(l10n.signOut),
                ),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          _toolbar(context),
          if (data.loading) const LinearProgressIndicator(minHeight: 2),
          if (data.error != null) _errorBanner(context, data.error!),
          if (_view != HomeView.wishes)
            for (final m in _visibleMonths())
              if (data.unpublishedFor(m)) UnpublishedMonthNotice(month: m),
          if (data.noOwnRecord && !_noRecordHintDismissed)
            NoOwnRecordHint(
              account: context.read<AuthController>().userEmail,
              viewer: data.scopeLocked,
              onDismiss: () => setState(() => _noRecordHintDismissed = true),
            ),
          Expanded(child: _viewBody(context, data)),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _view.index,
        onDestinationSelected: (i) => _switchView(HomeView.values[i]),
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.event_note_outlined),
            selectedIcon: const Icon(Icons.event_note),
            label: l10n.navDay,
          ),
          NavigationDestination(
            icon: const Icon(Icons.calendar_view_week_outlined),
            selectedIcon: const Icon(Icons.calendar_view_week),
            label: l10n.navWeek,
          ),
          NavigationDestination(
            icon: const Icon(Icons.calendar_month_outlined),
            selectedIcon: const Icon(Icons.calendar_month),
            label: l10n.navMonth,
          ),
          NavigationDestination(
            icon: const Icon(Icons.star_border_rounded),
            selectedIcon: const Icon(Icons.star_rounded),
            label: l10n.navWishes,
          ),
        ],
      ),
    );
  }

  /// Makes a sideways swipe step the visible range by one day, week or month
  /// (left = forward, right = back), unless turned off in the settings.
  Widget _swipeable(Widget child) {
    if (!context.watch<SettingsController>().settings.swipeNavigation) {
      return child;
    }
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragEnd: (details) {
        final v = details.primaryVelocity ?? 0;
        if (v.abs() < _swipeMinVelocity) return;
        _step(v < 0 ? 1 : -1);
      },
      child: child,
    );
  }

  /// The single view the bottom bar currently points at.
  Widget _viewBody(BuildContext context, ShiftDataController data) {
    switch (_view) {
      case HomeView.month:
        return _swipeable(
          _withLegend(
            data,
            MonthView(
              visibleMonth: _anchor,
              selectedDay: _selectedDay,
              data: data,
              onDaySelected: _selectDay,
              onDaysPainted: (days) => _editWishes(days, data),
            ),
          ),
        );
      case HomeView.week:
        return _swipeable(
          _withLegend(
            data,
            WeekView(
              visibleWeek: _anchor,
              selectedDay: _selectedDay,
              data: data,
              onDaySelected: _selectDay,
              onDaysPainted: (days) => _editWishes(days, data),
            ),
          ),
        );
      case HomeView.day:
        return LayoutBuilder(
          builder: (context, constraints) {
            _paneArea = constraints.maxHeight;
            return _swipeable(_dayPanes(context, data, constraints.maxHeight));
          },
        );
      case HomeView.wishes:
        return _pullToRefresh(
          WishPlannerView(visibleMonth: _anchor, data: data),
        );
    }
  }

  /// Pull-down-to-reload around a list. The list is made scrollable even when
  /// it is shorter than the screen, so the gesture always works.
  Widget _pullToRefresh(Widget list) {
    return RefreshIndicator(
      onRefresh: _maybeRefresh,
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context)
            .copyWith(physics: const AlwaysScrollableScrollPhysics()),
        child: list,
      ),
    );
  }

  /// A calendar over the legend for the day it has selected: tapping a date
  /// explains its colours right below the grid, without leaving the view.
  ///
  /// The legend takes only the height its rows need, and never more than a
  /// [_maxLegendShare] of the body — the calendar is still the point.
  Widget _withLegend(ShiftDataController data, Widget calendar) {
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Loose, not [Expanded]: a calendar that asks for less than the body
          // offers (the month grid keeps a fixed row height) is given just what
          // it asks for, so the legend sits under the grid rather than across
          // a gap from it.
          Flexible(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              child: calendar,
            ),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: constraints.maxHeight * _maxLegendShare,
            ),
            child: DayLegend(
              day: _selectedDay,
              data: data,
              onOpenDay: () => _switchView(HomeView.day),
            ),
          ),
        ],
      ),
    );
  }

  /// Day view: the summary on top, the full roster below, with a drag handle
  /// on the seam so either half can be given more room.
  Widget _dayPanes(
      BuildContext context, ShiftDataController data, double total) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ResizablePane(
          key: _summaryKey,
          // Until the user drags the handle the summary is as tall as its
          // content (up to what leaves the list its minimum), so the hero,
          // date header and wish chip are all visible.
          height: _summaryHeight == null ? null : _summaryFor(total),
          maxHeight: math.max(_minSummary, total - _minList),
          tooltip: context.l10n.resizeDayOverview,
          onResize: (delta) => setState(() {
            final current = _summaryHeight ??
                _summaryKey.currentContext?.size?.height ??
                _summaryFor(_paneArea);
            _summaryHeight = _summaryFor(_paneArea, requested: current + delta);
          }),
          onReset: () => setState(() => _summaryHeight = null),
          child: DayDetailSummary(
            day: _selectedDay,
            data: data,
            // Planners decide on swaps and may not ask for one.
            onOfferSwap: _isPlanner(data) || data.offline
                ? null
                : (plan) => offerSwap(context, plan),
          ),
        ),
        Expanded(
          child: ClipRect(
            child: _pullToRefresh(DayShiftList(day: _selectedDay, data: data)),
          ),
        ),
      ],
    );
  }

  /// Effective height of the summary pane for a pane area of [total]; the shift
  /// list keeps whatever is left. The lower bound wins when the window is too
  /// short for both minimums.
  double _summaryFor(double total, {double? requested}) {
    requested ??= _summaryHeight ?? total * _defaultSummaryShare;
    return requested
        .clamp(_minSummary, math.max(_minSummary, total - _minList))
        .toDouble();
  }

  /// Long pressing a calendar date — and dragging across its neighbours —
  /// opens the wish editor for every day the finger touched.
  void _editWishes(Set<DateTime> days, ShiftDataController data) {
    if (days.isEmpty) return;
    final sorted = days.toList()..sort();
    setState(() => _selectedDay = sorted.first);
    showShiftWishSheet(context, days: sorted, data: data);
  }

  /// The scope switch in the app bar: whose shifts everything below shows.
  /// Opens a searchable sheet; a viewer only gets their own shifts and the
  /// whole roster, read-only.
  Widget _employeeSelector(BuildContext context, ShiftDataController data) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final selected = data.selectedEmployee;
    final mine = selected != null && selected.id == data.ownEmployeeId;
    final who = selected == null
        ? (data.scopeLocked ? l10n.scopeEveryone : l10n.allEmployees)
        : mine
            ? l10n.scopeMyShifts
            : selected.name;
    final enabled = data.employees.isNotEmpty;

    return Semantics(
      button: true,
      enabled: enabled,
      label: l10n.scopePickerLabel(mine ? '$who (${selected.name})' : who),
      excludeSemantics: true,
      child: InkWell(
        key: const Key('employeeScopeButton'),
        onTap: enabled
            ? () => showEmployeeScopeSheet(
                  context,
                  data: data,
                  account: context.read<AuthController>().userEmail,
                )
            : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  selected == null ? Icons.groups_outlined : Icons.person_outline,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    who,
                    style: theme.textTheme.titleMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Icon(Icons.arrow_drop_down),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Range stepper for the active view: ‹ title ›.
  Widget _toolbar(BuildContext context) {
    final l10n = context.l10n;
    final data = context.watch<ShiftDataController>();
    final updated = data.lastUpdated;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 2),
      child: Row(
        children: [
          IconButton(
            tooltip: l10n.previous,
            icon: const Icon(Icons.chevron_left),
            onPressed: () => _step(-1),
          ),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                InkWell(
                  onTap: _pickDate,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    child: Tooltip(
                      message:
                          MaterialLocalizations.of(context).datePickerHelpText,
                      child: Text(
                        _title(l10n, context.dateLocale),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ),
                ),
                if (updated != null)
                  Text(
                    _updatedLabel(l10n, updated, data.offline),
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: Theme.of(context).colorScheme.outline,
                        ),
                  ),
                _monthStatusChips(context),
              ],
            ),
          ),
          IconButton(
            tooltip: l10n.next,
            icon: const Icon(Icons.chevron_right),
            onPressed: () => _step(1),
          ),
        ],
      ),
    );
  }

  /// "Updated 14:05", with the date once it is not from today, and marked
  /// when the server cannot be reached.
  String _updatedLabel(AppLocalizations l10n, DateTime updated, bool offline) {
    final locale = context.dateLocale;
    var time = DateFormat.Hm(locale).format(updated);
    if (dateKey(updated) != dateKey(DateTime.now())) {
      time = '${DateFormat.MMMd(locale).format(updated)}, $time';
    }
    return offline ? l10n.updatedOffline(time) : l10n.updatedAt(time);
  }

  /// The roster status of the visible month(s), when the backend reports
  /// it. Planners also see the publish deadline, and every chip opens the
  /// month's sheet with the actions the role allows.
  Widget _monthStatusChips(BuildContext context) {
    final data = context.watch<ShiftDataController>();
    final months = [
      for (final m in _visibleMonths()) ?data.rosterMonthFor(m),
    ];
    if (months.isEmpty) return const SizedBox.shrink();
    final roles = _roles(data);
    final isAdmin = roles.contains('shift-admin');
    final canPublish = isAdmin || roles.contains('shift-planner');
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Wrap(
        alignment: WrapAlignment.center,
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final m in months)
            RosterMonthChip(
              month: m,
              showMonthName: months.length > 1,
              showDeadline: canPublish,
              onTap: () => showRosterMonthSheet(
                context,
                data: data,
                month: m,
                canPublish: canPublish,
                isAdmin: isAdmin,
              ),
            ),
        ],
      ),
    );
  }

  Widget _errorBanner(BuildContext context, DataFailure failure) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = context.l10n;
    final toSettings = failure.reason == FailureReason.notConfigured ||
        failure.reason == FailureReason.unauthorized;
    final action = toSettings
        ? TextButton(onPressed: _openSettings, child: Text(l10n.settings))
        : TextButton(onPressed: _maybeRefresh, child: Text(l10n.retry));
    final message = Text(failureText(l10n, failure),
        style: TextStyle(color: scheme.onErrorContainer));
    // With large text a button beside the message leaves the message a
    // sliver of width and the banner grows taller than the screen, so the
    // button moves underneath it instead.
    final large = MediaQuery.textScalerOf(context).scale(14) > 14 * 1.3;
    return Container(
      width: double.infinity,
      color: scheme.errorContainer,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        crossAxisAlignment:
            large ? CrossAxisAlignment.start : CrossAxisAlignment.center,
        children: [
          Icon(Icons.warning_amber, size: 18, color: scheme.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: large
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      message,
                      Align(alignment: Alignment.centerRight, child: action),
                    ],
                  )
                : message,
          ),
          if (!large) action,
        ],
      ),
    );
  }
}
