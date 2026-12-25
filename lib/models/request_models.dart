/// Shift swaps, leave, open shifts and standing availability, as the backend's
/// REST schemas describe them. Unknown fields are ignored on decode.
library;

import 'package:flutter/foundation.dart';

DateTime _day(Object? raw) {
  final d = DateTime.parse(raw as String);
  return DateTime(d.year, d.month, d.day);
}

DateTime? _dayOrNull(Object? raw) =>
    raw is String && raw.isNotEmpty ? _day(raw) : null;

String? _text(Object? raw) =>
    raw is String && raw.trim().isNotEmpty ? raw.trim() : null;

int _int(Object? raw) => raw is num ? raw.toInt() : 0;

List<String> _strings(Object? raw) =>
    raw is List ? [for (final s in raw) '$s'] : const [];

List<T> _objects<T>(Object? raw, T Function(Map<String, dynamic>) f) => [
  if (raw is List)
    for (final e in raw)
      if (e is Map<String, dynamic>) f(e),
];

// ── Shift swaps ────────────────────────────────────────────────────────────

enum SwapStatus {
  pendingColleague,
  pendingPlanner,
  approved,
  rejected,
  cancelled,
  expired,
  stale,
  unknown;

  static SwapStatus parse(Object? raw) => switch (raw) {
    'pending_colleague' => pendingColleague,
    'pending_planner' => pendingPlanner,
    'approved' => approved,
    'rejected' => rejected,
    'cancelled' => cancelled,
    'expired' => expired,
    'stale' => stale,
    _ => unknown,
  };

  bool get isPending => this == pendingColleague || this == pendingPlanner;
}

/// One person's shift in a swap, as the roster held it when it was asked.
@immutable
class SwapSide {
  final String employeeId;
  final DateTime date;
  final String shiftId;

  const SwapSide({
    required this.employeeId,
    required this.date,
    required this.shiftId,
  });

  factory SwapSide.fromJson(Map<String, dynamic> json) => SwapSide(
    employeeId: json['employee_id'] as String? ?? '',
    date: _day(json['date']),
    shiftId: json['shift_id'] as String? ?? '',
  );
}

/// A rule the exchange would break for one person. Never blocks approval.
@immutable
class SwapWarning {
  final String name;
  final List<String> violations;
  const SwapWarning({required this.name, required this.violations});

  factory SwapWarning.fromJson(Map<String, dynamic> json) => SwapWarning(
    name: json['name'] as String? ?? '',
    violations: _strings(json['violations']),
  );
}

@immutable
class ShiftSwap {
  final String id;
  final SwapSide requester;
  final SwapSide colleague;
  final SwapStatus status;

  /// Only on the single read, for planners, while awaiting them.
  final List<SwapWarning> warnings;
  final String? warningsError;

  const ShiftSwap({
    required this.id,
    required this.requester,
    required this.colleague,
    required this.status,
    this.warnings = const [],
    this.warningsError,
  });

  factory ShiftSwap.fromJson(Map<String, dynamic> json) => ShiftSwap(
    id: json['id'] as String? ?? '',
    requester: SwapSide.fromJson(json['requester'] as Map<String, dynamic>),
    colleague: SwapSide.fromJson(json['colleague'] as Map<String, dynamic>),
    status: SwapStatus.parse(json['status']),
    warnings: _objects(json['warnings'], SwapWarning.fromJson),
    warningsError: _text(json['warnings_error']),
  );
}

// ── Leave ──────────────────────────────────────────────────────────────────

enum LeaveStatus {
  pending,
  approved,
  rejected,
  cancelled,
  revoked,
  unknown;

  static LeaveStatus parse(Object? raw) =>
      values.firstWhere((s) => s.name == raw, orElse: () => unknown);
}

/// A leave limit the request would exceed: a warning, never a refusal.
@immutable
class LeaveWarning {
  final String? capability;
  final int maxAbsent;
  final List<DateTime> dates;
  const LeaveWarning({
    this.capability,
    required this.maxAbsent,
    this.dates = const [],
  });

  factory LeaveWarning.fromJson(Map<String, dynamic> json) => LeaveWarning(
    capability: _text(json['capability']),
    maxAbsent: _int(json['max_absent']),
    dates: [for (final d in _strings(json['dates'])) _day(d)],
  );
}

@immutable
class LeaveRequest {
  final String id;
  final String employeeId;
  final DateTime start;
  final DateTime end;
  final String? note;
  final LeaveStatus status;
  final String? decisionComment;
  final List<LeaveWarning> warnings;

  const LeaveRequest({
    required this.id,
    required this.employeeId,
    required this.start,
    required this.end,
    required this.status,
    this.note,
    this.decisionComment,
    this.warnings = const [],
  });

  factory LeaveRequest.fromJson(Map<String, dynamic> json) => LeaveRequest(
    id: json['id'] as String? ?? '',
    employeeId: json['employee_id'] as String? ?? '',
    start: _day(json['start_date']),
    end: _day(json['end_date']),
    note: _text(json['note']),
    status: LeaveStatus.parse(json['status']),
    decisionComment: _text(json['decision_comment']),
    warnings: _objects(json['warnings'], LeaveWarning.fromJson),
  );
}

@immutable
class LeaveBlackout {
  final String id;
  final DateTime start;
  final DateTime end;
  final String? reason;
  const LeaveBlackout({
    required this.id,
    required this.start,
    required this.end,
    this.reason,
  });

  factory LeaveBlackout.fromJson(Map<String, dynamic> json) => LeaveBlackout(
    id: json['id'] as String? ?? '',
    start: _day(json['start_date']),
    end: _day(json['end_date']),
    reason: _text(json['reason']),
  );
}

/// At most [maxAbsent] holders of a capability absent on one day.
@immutable
class LeaveLimit {
  final String capabilityId;
  final int maxAbsent;
  const LeaveLimit({required this.capabilityId, required this.maxAbsent});

  factory LeaveLimit.fromJson(Map<String, dynamic> json) => LeaveLimit(
    capabilityId: json['capability_id'] as String? ?? '',
    maxAbsent: _int(json['max_absent']),
  );

  Map<String, dynamic> toJson() => {
    'capability_id': capabilityId,
    'max_absent': maxAbsent,
  };
}

// ── Open shifts ────────────────────────────────────────────────────────────

enum OpenShiftStatus {
  open,
  filled,
  closed,
  unknown;

  static OpenShiftStatus parse(Object? raw) =>
      values.firstWhere((s) => s.name == raw, orElse: () => unknown);
}

/// Whether one person may take a slot, with every reason they may not.
@immutable
class SlotCandidate {
  final String employeeId;
  final bool eligible;
  final List<String> reasons;
  const SlotCandidate({
    required this.employeeId,
    required this.eligible,
    this.reasons = const [],
  });

  factory SlotCandidate.fromJson(Map<String, dynamic> json) => SlotCandidate(
    employeeId: json['employee_id'] as String? ?? '',
    eligible: json['eligible'] as bool? ?? false,
    reasons: _strings(json['reasons']),
  );
}

@immutable
class OpenShift {
  final String id;
  final DateTime date;
  final String shiftId;
  final String? workstationId;
  final String? note;
  final OpenShiftStatus status;
  final int volunteerCount;

  /// About the caller; null for planners, who get [volunteers] instead.
  final bool? eligible;
  final List<String> reasons;
  final bool volunteered;
  final List<SlotCandidate> volunteers;

  const OpenShift({
    required this.id,
    required this.date,
    required this.shiftId,
    required this.status,
    this.workstationId,
    this.note,
    this.volunteerCount = 0,
    this.eligible,
    this.reasons = const [],
    this.volunteered = false,
    this.volunteers = const [],
  });

  factory OpenShift.fromJson(Map<String, dynamic> json) => OpenShift(
    id: json['id'] as String? ?? '',
    date: _day(json['date']),
    shiftId: json['shift_id'] as String? ?? '',
    workstationId: json['workstation_id'] as String?,
    note: _text(json['note']),
    status: OpenShiftStatus.parse(json['status']),
    volunteerCount: _int(json['volunteer_count']),
    eligible: json['eligible'] as bool?,
    reasons: _strings(json['reasons']),
    volunteered: json['volunteered'] as bool? ?? false,
    volunteers: _objects(json['volunteers'], SlotCandidate.fromJson),
  );
}

/// A slot below its ward's minimum staffing with no offer yet.
@immutable
class OpenShiftGap {
  final DateTime date;
  final String shiftId;
  final String workstationId;
  final int short;
  final int minEmployees;
  const OpenShiftGap({
    required this.date,
    required this.shiftId,
    required this.workstationId,
    required this.short,
    required this.minEmployees,
  });

  factory OpenShiftGap.fromJson(Map<String, dynamic> json) => OpenShiftGap(
    date: _day(json['date']),
    shiftId: json['shift_id'] as String? ?? '',
    workstationId: json['workstation_id'] as String? ?? '',
    short: _int(json['short']),
    minEmployees: _int(json['min_employees']),
  );
}

// ── Standing availability ──────────────────────────────────────────────────

@immutable
class AvailabilityRule {
  /// `only_shifts`, `not_shifts`, `only_weekdays` or `not_weekdays`.
  final String kind;
  final List<String> shiftIds;

  /// 0 = Monday.
  final List<int> weekdays;
  final bool hard;
  final DateTime? validFrom;
  final DateTime? validUntil;
  final String? note;

  const AvailabilityRule({
    required this.kind,
    this.shiftIds = const [],
    this.weekdays = const [],
    this.hard = true,
    this.validFrom,
    this.validUntil,
    this.note,
  });

  factory AvailabilityRule.fromJson(Map<String, dynamic> json) =>
      AvailabilityRule(
        kind: json['kind'] as String? ?? '',
        shiftIds: _strings(json['shift_ids']),
        weekdays: [
          if (json['weekdays'] is List)
            for (final d in json['weekdays'] as List)
              if (d is num && d >= 0 && d <= 6) d.toInt(),
        ],
        hard: json['mode'] != 'soft',
        validFrom: _dayOrNull(json['valid_from']),
        validUntil: _dayOrNull(json['valid_until']),
        note: _text(json['note']),
      );
}
