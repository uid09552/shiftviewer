import '../models/models.dart';

/// What one employee works in one month, counted as the web app counts it.
class MonthStats {
  final double hours;

  /// Null when the employee has no hour target.
  final double? targetHours;

  /// Shifts that run past midnight.
  final int nights;

  /// Weekends with a shift on Saturday, Sunday or both.
  final int weekends;

  const MonthStats({
    required this.hours,
    required this.targetHours,
    required this.nights,
    required this.weekends,
  });

  /// [month] is any day of it; [plans] are the employee's confirmed entries.
  factory MonthStats.compute({
    required DateTime month,
    required Iterable<ConfirmedShiftPlan> plans,
    required Shift? Function(String id) shiftById,
    required Employee employee,
  }) {
    var hours = 0.0;
    var nights = 0;
    final weekends = <DateTime>{};
    for (final p in plans) {
      final id = p.shiftId;
      if (!p.isPresent || id == null) continue;
      if (p.date.year != month.year || p.date.month != month.month) continue;
      final shift = shiftById(id);
      final times =
          shift?.timesFor(p.date) ??
          (shift == null || shift.weekdayTimes.isEmpty
              ? null
              : shift.weekdayTimes.first);
      if (times != null) {
        hours += times.hours;
        // "HH:MM" strings order like the times they name.
        if (times.endTime.compareTo(times.startTime) <= 0) nights++;
      }
      if (p.date.weekday >= DateTime.saturday) {
        weekends.add(
          DateTime(
            p.date.year,
            p.date.month,
            p.date.day - (p.date.weekday - DateTime.saturday),
          ),
        );
      }
    }
    return MonthStats(
      hours: hours,
      targetHours: targetFor(employee, month),
      nights: nights,
      weekends: weekends.length,
    );
  }

  /// Weekly hours scaled to the length of the month (× days / 7). A backend
  /// without weekly hours gives the monthly figure; with neither, 40 h a week.
  static double? targetFor(Employee employee, DateTime month) {
    final days = DateTime(month.year, month.month + 1, 0).day;
    var weekly = employee.weeklyWorkingHours;
    if (weekly == null) {
      if (employee.monthlyWorkingHours > 0) return employee.monthlyWorkingHours;
      weekly = 40;
    }
    if (weekly <= 0) return null;
    return (weekly * days * 10 / 7).round() / 10;
  }
}
