import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/l10n_helpers.dart';
import '../services/shift_data_controller.dart';

/// The spoken label of a calendar day cell: the date, every shift planned,
/// a holiday and a wish — so the cell is not just a number and a colour.
String daySemanticsLabel(BuildContext context, ShiftDataController data,
    DateTime day) {
  final parts = <String>[
    DateFormat.MMMMEEEEd(context.dateLocale).format(day),
  ];
  for (final p in data.plansForDay(day)) {
    final name = data.shiftById(p.shiftId)?.name;
    if (name != null && p.isPresent) parts.add(name);
  }
  final holiday = data.holidayOn(day);
  if (holiday != null) parts.add(holiday.name);
  final wish = data.wishForDay(day);
  if (wish != null) {
    parts.add(context.l10n.wishFor(data.shiftById(wish.shiftId)?.name ?? ''));
  }
  return parts.join(', ');
}
