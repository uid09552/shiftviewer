import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../l10n/l10n_helpers.dart';
import '../../models/admin_models.dart';
import '../../models/models.dart';
import '../../models/request_models.dart';
import '../../services/admin_api.dart';
import '../../services/month_stats.dart';
import '../../services/shift_data_controller.dart';
import '../admin/admin_common.dart';
import 'request_common.dart';

/// Hours against the target, personal limits, capabilities, standing
/// availability and unavailability of the selected (else own) employee.
///
/// Each section stands alone: one the server refuses is left out.
class ProfileScreen extends StatefulWidget {
  final bool planner;
  const ProfileScreen({super.key, required this.planner});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> with RequestsApiState {
  late DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  Employee? _employee;
  List<ConfirmedShiftPlan>? _plans;
  List<Capability>? _capabilities;
  PersonalLimits? _limits;
  List<AvailabilityRule>? _rules;
  List<Unavailability>? _unavailable;
  bool _unpublished = false;

  /// A viewer only ever sees themself; a planner whoever is selected.
  String? get _employeeId {
    final data = context.read<ShiftDataController>();
    return widget.planner
        ? data.selectedEmployeeId ?? data.ownEmployeeId
        : data.ownEmployeeId;
  }

  @override
  Future<void> fetch() async {
    final id = _employeeId;
    if (id == null) return;
    final month = _month;
    final last = DateTime(month.year, month.month + 1, 0);
    final admin = AdminApi(api.client);
    Future<T?> optional<T>(Future<T> call) =>
        call.then<T?>((v) => v).catchError((Object _) => null);

    final employee = api.client.getEmployee(id);
    final plans = optional(
      api.client.employeeConfirmedShiftPlans(id, month, last),
    );
    final months = optional(api.client.rosterMonths(from: month, to: month));
    final capabilities = optional(admin.employeeCapabilities(id));
    final limits = optional(admin.personalLimits(id));
    final rules = optional(api.availabilityRules(id));
    final unavailable = optional(admin.unavailabilities(id));

    final loaded = await employee;
    final loadedPlans = await plans;
    final status = await months;
    final loadedCapabilities = await capabilities;
    final loadedLimits = await limits;
    final loadedRules = await rules;
    final loadedUnavailable = await unavailable;
    if (month != _month) return;

    _employee = loaded;
    _plans = loadedPlans;
    _capabilities = loadedCapabilities;
    _limits = loadedLimits;
    _rules = loadedRules;
    _unavailable = loadedUnavailable;
    _unpublished =
        !widget.planner &&
        status != null &&
        status.any((m) => m.status == RosterMonthStatus.draft);
  }

  void _step(int by) {
    _month = DateTime(_month.year, _month.month + by);
    reload();
  }

  Future<void> _addUnavailability(String id) async {
    final today = dateKey(DateTime.now());
    final picked = await showDatePicker(
      context: context,
      initialDate: today,
      firstDate: today,
      lastDate: today.add(const Duration(days: 730)),
    );
    if (picked == null || !mounted) return;
    final prompt = ChangeReasonPrompt(context);
    await act(
      () => prompt.run(
        (reason) => api.client.sendJson(
          'POST',
          '/unavailabilities',
          {'employee_id': id, 'unavailable_date': AdminApi.day(picked)},
          null,
          reason,
        ),
      ),
    );
  }

  Future<void> _removeUnavailability(Unavailability u) async {
    final prompt = ChangeReasonPrompt(context);
    await act(
      () => prompt.run(
        (reason) => api.client.sendJson(
          'DELETE',
          '/unavailabilities/${u.id}',
          null,
          null,
          reason,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final employee = _employee;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.profileTitle)),
      body: _employeeId == null
          ? AdminEmpty(l10n.profileNoRecord, icon: Icons.person_off_outlined)
          : body(
              () => employee == null
                  ? const Center(child: CircularProgressIndicator())
                  : _content(employee),
            ),
    );
  }

  Widget _content(Employee employee) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final data = context.read<ShiftDataController>();
    final locale = context.dateLocale;
    final plans = _plans;
    final stats = plans == null
        ? null
        : MonthStats.compute(
            month: _month,
            plans: plans,
            shiftById: data.shiftById,
            employee: employee,
          );
    final today = dateKey(DateTime.now());
    final upcoming = [
      for (final u in _unavailable ?? const <Unavailability>[])
        if (!u.date.isBefore(today)) u,
    ]..sort((a, b) => a.date.compareTo(b.date));

    return ListView(
      children: [
        ListTile(title: Text(employee.name, style: theme.textTheme.titleLarge)),
        Row(
          children: [
            IconButton(
              tooltip: l10n.previous,
              icon: const Icon(Icons.chevron_left),
              onPressed: () => _step(-1),
            ),
            Expanded(
              child: Text(
                DateFormat.yMMMM(locale).format(_month),
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium,
              ),
            ),
            IconButton(
              tooltip: l10n.next,
              icon: const Icon(Icons.chevron_right),
              onPressed: () => _step(1),
            ),
          ],
        ),
        if (_unpublished)
          ListTile(
            leading: const Icon(Icons.hourglass_empty_rounded),
            title: Text(l10n.rosterNotPublishedTitle),
          )
        else if (stats != null) ...[
          ListTile(
            title: Text(
              stats.targetHours == null
                  ? l10n.profileHours(_number(stats.hours))
                  : l10n.profileHoursOfTarget(
                      _number(stats.hours),
                      _number(stats.targetHours!),
                    ),
            ),
            subtitle: stats.targetHours == null
                ? null
                : LinearProgressIndicator(
                    value: (stats.hours / stats.targetHours!).clamp(0.0, 1.0),
                  ),
          ),
          ListTile(
            title: Text(l10n.profileNights),
            trailing: Text(_ofLimit(stats.nights, _limits?.maxNightsPerMonth)),
            subtitle: _limits?.noNightShifts == true
                ? Text(l10n.profileNoNights)
                : null,
          ),
          ListTile(
            title: Text(l10n.profileWeekends),
            trailing: Text(
              _ofLimit(stats.weekends, _limits?.maxWeekendsPerMonth),
            ),
          ),
        ],
        if (_capabilities != null) ...[
          AdminSectionHeader(l10n.profileCapabilities),
          if (_capabilities!.isEmpty) ListTile(title: Text(l10n.profileNone)),
          for (final c in _capabilities!) _capability(l10n, c, today),
        ],
        if (_rules != null) ...[
          AdminSectionHeader(l10n.profileRules),
          if (_rules!.isEmpty) ListTile(title: Text(l10n.profileNone)),
          for (final r in _rules!) _rule(r),
        ],
        if (_unavailable != null) ...[
          AdminSectionHeader(
            l10n.profileUnavailability,
            // The backend lets only planners and admins write these.
            subtitle: widget.planner ? null : l10n.profileUnavailabilityHint,
            trailing: widget.planner
                ? IconButton(
                    tooltip: l10n.profileUnavailabilityAdd,
                    icon: const Icon(Icons.add),
                    onPressed: busy
                        ? null
                        : () => _addUnavailability(employee.id),
                  )
                : null,
          ),
          if (upcoming.isEmpty) ListTile(title: Text(l10n.profileNone)),
          for (final u in upcoming)
            ListTile(
              title: Text(DateFormat.yMMMEd(locale).format(u.date)),
              subtitle: Text(
                [
                  ?data.shiftById(u.shiftId)?.name,
                  if (u.isSoftPreference) l10n.profileSoft,
                ].join(' · '),
              ),
              trailing: widget.planner
                  ? IconButton(
                      tooltip: l10n.delete,
                      icon: const Icon(Icons.delete_outline),
                      onPressed: busy ? null : () => _removeUnavailability(u),
                    )
                  : null,
            ),
        ],
        const SizedBox(height: 24),
      ],
    );
  }

  String _number(double v) => NumberFormat('0.#', context.dateLocale).format(v);

  String _ofLimit(int count, int? limit) =>
      limit == null ? '$count' : context.l10n.profileOfLimit(count, limit);

  /// Lapsed, or lapsing within 60 days, is called out.
  Widget _capability(AppLocalizations l10n, Capability c, DateTime today) {
    final until = c.validUntil;
    final scheme = Theme.of(context).colorScheme;
    final lapsed = until != null && until.isBefore(today);
    final soon =
        until != null &&
        !lapsed &&
        !until.isAfter(today.add(const Duration(days: 60)));
    final date = until == null
        ? null
        : DateFormat.yMMMd(context.dateLocale).format(until);
    return ListTile(
      leading: Icon(
        lapsed || soon ? Icons.warning_amber : Icons.verified_outlined,
        color: lapsed || soon ? scheme.error : null,
      ),
      title: Text(c.name),
      subtitle: date == null
          ? null
          : Text(
              lapsed
                  ? l10n.profileExpired(date)
                  : soon
                  ? l10n.profileExpiresSoon(date)
                  : l10n.profileValidUntil(date),
              style: lapsed || soon ? TextStyle(color: scheme.error) : null,
            ),
    );
  }

  Widget _rule(AvailabilityRule r) {
    final l10n = context.l10n;
    final data = context.read<ShiftDataController>();
    final locale = context.dateLocale;
    // 2024-01-01 was a Monday.
    final what = r.kind.endsWith('weekdays')
        ? r.weekdays
              .map((d) => DateFormat.E(locale).format(DateTime(2024, 1, 1 + d)))
              .join(', ')
        : r.shiftIds
              .map((id) => data.shiftById(id)?.name ?? l10n.unknownShift)
              .join(', ');
    final title = switch (r.kind) {
      'only_shifts' || 'only_weekdays' => l10n.profileRuleOnly(what),
      'not_shifts' || 'not_weekdays' => l10n.profileRuleNot(what),
      _ => r.kind,
    };
    final date = DateFormat.yMMMd(locale);
    return ListTile(
      title: Text(title),
      subtitle: Text(
        [
          r.hard ? l10n.profileHard : l10n.profileSoft,
          if (r.validFrom != null) l10n.profileFrom(date.format(r.validFrom!)),
          if (r.validUntil != null)
            l10n.profileValidUntil(date.format(r.validUntil!)),
          ?r.note,
        ].join(' · '),
      ),
    );
  }
}
