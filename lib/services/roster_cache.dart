import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/models.dart';

/// The last roster that loaded, kept so a cold start without a connection
/// still shows tomorrow's shift.
///
/// It holds what the calendars themselves show and no more: colleagues'
/// e-mail addresses are left out, and capabilities are never written.
@immutable
class RosterSnapshot {
  /// Server and user this belongs to; anyone else gets nothing.
  final String owner;
  final DateTime from;
  final DateTime to;
  final DateTime updatedAt;
  final String? ownEmployeeId;
  final String? selectedEmployeeId;
  final List<Shift> shifts;
  final List<Employee> employees;
  final List<Workstation> workstations;
  final List<ConfirmedShiftPlan> plans;
  final List<ShiftWish> wishes;

  const RosterSnapshot({
    required this.owner,
    required this.from,
    required this.to,
    required this.updatedAt,
    this.ownEmployeeId,
    this.selectedEmployeeId,
    this.shifts = const [],
    this.employees = const [],
    this.workstations = const [],
    this.plans = const [],
    this.wishes = const [],
  });

  String encode() => jsonEncode({
    'version': 1,
    'owner': owner,
    'from': _day(from),
    'to': _day(to),
    'updated_at': updatedAt.toIso8601String(),
    'own_employee_id': ownEmployeeId,
    'selected_employee_id': selectedEmployeeId,
    'shifts': [
      for (final s in shifts)
        {
          'id': s.id,
          'name': s.name,
          'short_name': s.shortName,
          'color': s.color,
          'order': s.order,
          'weekday_times': [
            for (final t in s.weekdayTimes)
              {
                'weekday': t.weekday,
                'start_time': t.startTime,
                'end_time': t.endTime,
                'min_employees': t.minEmployees,
                'max_employees': t.maxEmployees,
                'free_days_after_shift': t.freeDaysAfterShift,
              },
          ],
        },
    ],
    'employees': [
      for (final e in employees)
        {
          'id': e.id,
          'name': e.name,
          'email': e.id == ownEmployeeId ? e.email : '',
          'weekly_working_hours': e.weeklyWorkingHours,
          'effective_weekly_working_hours': e.effectiveWeeklyHours,
        },
    ],
    'workstations': [
      for (final w in workstations)
        {
          'id': w.id,
          'name': w.name,
          'available': w.available,
          'active_shift_ids': w.activeShiftIds,
          'priority': w.priority,
          'min_employees': w.minEmployees,
          'max_employees': w.maxEmployees,
        },
    ],
    'plans': [
      for (final p in plans)
        {
          'id': p.id,
          'employee_id': p.employeeId,
          'shift_id': p.shiftId,
          'workstation_id': p.workstationId,
          'date': _day(p.date),
          'is_present': p.isPresent,
          'absence_type': p.absenceType,
          'creation_type': p.creationType,
        },
    ],
    'wishes': [
      for (final w in wishes)
        {
          'id': w.id,
          'employee_id': w.employeeId,
          'shift_id': w.shiftId,
          'wish_date': _day(w.date),
        },
    ],
  });

  /// Null for anything unreadable: a damaged cache is no cache.
  static RosterSnapshot? tryDecode(String text) {
    try {
      final json = jsonDecode(text) as Map<String, dynamic>;
      if (json['version'] != 1) return null;
      List<T> list<T>(String key, T Function(Map<String, dynamic>) f) => [
        for (final e in json[key] as List<dynamic>)
          f(e as Map<String, dynamic>),
      ];
      return RosterSnapshot(
        owner: json['owner'] as String,
        from: DateTime.parse(json['from'] as String),
        to: DateTime.parse(json['to'] as String),
        updatedAt: DateTime.parse(json['updated_at'] as String),
        ownEmployeeId: json['own_employee_id'] as String?,
        selectedEmployeeId: json['selected_employee_id'] as String?,
        shifts: list('shifts', Shift.fromJson),
        employees: list('employees', Employee.fromJson),
        workstations: list('workstations', Workstation.fromJson),
        plans: list('plans', ConfirmedShiftPlan.fromJson),
        wishes: list('wishes', ShiftWish.fromJson),
      );
    } catch (e) {
      debugPrint('[cache] unreadable roster cache: $e');
      return null;
    }
  }

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

/// Where the one [RosterSnapshot] lives.
abstract class RosterCache {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> clear();
}

/// In memory only, for tests.
class MemoryRosterCache implements RosterCache {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String next) async => value = next;
  @override
  Future<void> clear() async => value = null;
}

/// A file in the app's private support directory. The web build keeps none.
/// Failures are absorbed: a missing cache costs a spinner, not an error.
class FileRosterCache implements RosterCache {
  Future<File?> _file() async {
    if (kIsWeb) return null;
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/shiftviewer_roster.json');
  }

  @override
  Future<String?> read() async {
    try {
      final file = await _file();
      if (file == null || !await file.exists()) return null;
      return await file.readAsString();
    } catch (e) {
      debugPrint('[cache] read failed: $e');
      return null;
    }
  }

  @override
  Future<void> write(String value) async {
    try {
      await (await _file())?.writeAsString(value);
    } catch (e) {
      debugPrint('[cache] write failed: $e');
    }
  }

  @override
  Future<void> clear() async {
    try {
      final file = await _file();
      if (file != null && await file.exists()) await file.delete();
    } catch (e) {
      debugPrint('[cache] clear failed: $e');
    }
  }
}
