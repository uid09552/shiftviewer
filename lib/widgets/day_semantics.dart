import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/app_localizations.dart';
import '../l10n/l10n_helpers.dart';
import '../models/models.dart';
import '../services/shift_data_controller.dart';

/// The spoken label of a calendar day cell: the date, what is planned, a
/// holiday and a wish — so the cell is not just a number and a colour.
///
/// With one employee in scope every plan is spelled out ("Early, ICU" or
/// "Sick"); with everyone in scope the day is summed up per shift and
/// absence, since a list of every colleague would never end.
String daySemanticsLabel(
  BuildContext context,
  ShiftDataController data,
  DateTime day,
) {
  final l10n = context.l10n;
  final parts = <String>[DateFormat.MMMMEEEEd(context.dateLocale).format(day)];
  final plans = data.plansForDay(day);
  if (data.selectedEmployeeId != null) {
    for (final p in plans) {
      parts.add(
        planSemantics(
          l10n,
          p,
          shift: data.shiftById(p.shiftId),
          workstation: data.workstationById(p.workstationId),
        ),
      );
    }
  } else {
    final working = <String, int>{};
    final away = <String, int>{};
    for (final p in plans) {
      if (p.isPresent) {
        final what = data.shiftById(p.shiftId)?.name ?? l10n.unknownShift;
        working[what] = (working[what] ?? 0) + 1;
      } else {
        final what = absenceLabel(l10n, p.absenceType);
        away[what] = (away[what] ?? 0) + 1;
      }
    }
    working.forEach((what, n) => parts.add('$what: ${l10n.workingCount(n)}'));
    away.forEach((what, n) => parts.add('$what: $n'));
  }
  if (plans.isEmpty && data.unpublishedFor(day)) {
    parts.add(l10n.rosterNotPublishedTitle);
  }
  final holiday = data.holidayOn(day);
  if (holiday != null) parts.add(holiday.name);
  final wish = data.wishForDay(day);
  if (wish != null) {
    parts.add(
      l10n.wishFor(data.shiftById(wish.shiftId)?.name ?? l10n.unknownShift),
    );
  }
  final changes = data.unreadNoticesForDay(day).length;
  if (changes > 0) parts.add(l10n.noticeDayUnread(changes));
  return parts.join(', ');
}

/// One plan in words: the absence, or the shift and its workstation.
String planSemantics(
  AppLocalizations l10n,
  ConfirmedShiftPlan plan, {
  Shift? shift,
  Workstation? workstation,
}) {
  if (!plan.isPresent) return absenceLabel(l10n, plan.absenceType);
  return [
    shift?.name ?? l10n.unknownShift,
    if (workstation != null) workstation.name,
  ].join(', ');
}

/// An icon per absence type, drawn next to the colour so the kind of absence
/// does not rest on colour alone (red for sick is invisible to many).
IconData absenceIcon(String? type) => switch (type) {
  'sick' => Icons.sick_outlined,
  'day_off' => Icons.beach_access_outlined,
  'holiday' => Icons.celebration_outlined,
  'unavailable' => Icons.block,
  'free' => Icons.bedtime_outlined,
  _ => Icons.person_off_outlined,
};
