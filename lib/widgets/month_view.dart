import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/shift_data_controller.dart';
import 'change_notices.dart';
import 'day_paint_selection.dart';
import 'day_semantics.dart';
import 'weekday_header.dart';

/// A month grid (Mon–Sun) with shift markers. Selecting a day calls
/// [onDaySelected]; long pressing one — and dragging across more of them —
/// calls [onDaysPainted], which the home screen uses to open the shift wish
/// editor for every day the finger touched.
class MonthView extends StatelessWidget {
  final DateTime visibleMonth; // any day within the month to show
  final DateTime? selectedDay;
  final ShiftDataController data;
  final ValueChanged<DateTime> onDaySelected;
  final ValueChanged<Set<DateTime>>? onDaysPainted;

  const MonthView({
    super.key,
    required this.visibleMonth,
    required this.selectedDay,
    required this.data,
    required this.onDaySelected,
    this.onDaysPainted,
  });

  /// Height of a week row. The grid keeps this size instead of stretching to
  /// whatever the window offers: a date cell holds a number and a few dots, so
  /// a taller row is empty space, not more to read. It only shrinks below this
  /// when the month would otherwise not fit.
  static const double _rowHeight = 52;

  /// Widest a single day cell gets, so the grid stays calendar-shaped on a wide
  /// window rather than stretching into a band of flat, far-apart cells.
  static const double _cellWidth = 76;

  @override
  Widget build(BuildContext context) {
    final firstOfMonth = DateTime(visibleMonth.year, visibleMonth.month, 1);
    // Weekday: Mon=1..Sun=7 -> leading blanks before the 1st.
    final leading = firstOfMonth.weekday - 1;
    final gridStart = firstOfMonth.subtract(Duration(days: leading));
    final daysInMonth = DateTime(visibleMonth.year, visibleMonth.month + 1, 0).day;
    // Only render the weeks the month actually spans (4–6) for more room per row.
    final weeks = ((leading + daysInMonth) / 7).ceil();
    final today = dateKey(DateTime.now());

    // Larger text gets taller rows (up to twice the size), so the date and
    // its markers are not just scaled back down to the old box.
    final wanted = MediaQuery.textScalerOf(context)
        .scale(_rowHeight)
        .clamp(_rowHeight, _rowHeight * 2)
        .toDouble();

    Widget rows(double rowHeight) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (int week = 0; week < weeks; week++)
              SizedBox(
                height: rowHeight,
                child: Row(
                  children: [
                    for (int d = 0; d < 7; d++)
                      Expanded(
                        child: _buildDayCell(
                          context,
                          gridStart.add(Duration(days: week * 7 + d)),
                          today,
                        ),
                      ),
                  ],
                ),
              ),
          ],
        );

    return LayoutBuilder(
      builder: (context, constraints) {
        final grid = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const WeekdayHeader(),
            // The rows get whatever the weekday labels leave — measured, not
            // guessed, since the labels grow with the text size.
            if (constraints.maxHeight.isFinite)
              Flexible(
                child: LayoutBuilder(
                  builder: (context, forRows) => rows(
                    math.min(wanted, forRows.maxHeight / weeks),
                  ),
                ),
              )
            else
              rows(wanted),
          ],
        );

        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _cellWidth * 7),
            child: onDaysPainted == null
                ? grid
                : DayPaintArea(onCommit: onDaysPainted!, child: grid),
          ),
        );
      },
    );
  }

  Widget _buildDayCell(BuildContext context, DateTime day, DateTime today) {
    final theme = Theme.of(context);
    final inMonth = day.month == visibleMonth.month;
    final isToday = dateKey(day) == today;
    final isSelected = selectedDay != null && dateKey(day) == dateKey(selectedDay!);
    final holiday = data.holidayOn(day);
    final plans = data.plansForDay(day);

    // Distinct shift colours for the day's markers (max 4 dots shown). An
    // absence gets an icon of its own kind rather than a colour.
    final colors = <Color>[];
    String? absence;
    var absent = false;
    for (final p in plans) {
      if (!p.isPresent) {
        if (!absent) absence = p.absenceType;
        absent = true;
        continue;
      }
      final shift = data.shiftById(p.shiftId);
      if (shift != null && !colors.contains(shift.displayColor)) {
        colors.add(shift.displayColor);
      }
    }

    // A star in the wished shift's colour marks the days the selected employee
    // asked for something.
    final wish = data.wishForDay(day);
    final wishColor = wish == null
        ? null
        : data.shiftById(wish.shiftId)?.displayColor ??
            theme.colorScheme.primary;

    final cell = Padding(
      padding: const EdgeInsets.all(2),
      child: PaintableDay(
        day: dateKey(day),
        child: Material(
          color: isSelected
              ? theme.colorScheme.primaryContainer
              : holiday != null
                  ? theme.colorScheme.errorContainer.withValues(alpha: 0.35)
                  : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: Semantics(
            button: true,
            selected: isSelected,
            label: daySemanticsLabel(context, data, day),
            excludeSemantics: true,
            onTap: () => onDaySelected(day),
            child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => onDaySelected(day),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: isToday
                    ? Border.all(color: theme.colorScheme.primary, width: 1.5)
                    : null,
              ),
              padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 2),
              alignment: Alignment.center,
              clipBehavior: Clip.hardEdge,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${day.day}',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: holiday != null
                            ? theme.colorScheme.error
                            : inMonth
                                ? theme.colorScheme.onSurface
                                : theme.colorScheme.outline,
                        fontWeight:
                            isToday ? FontWeight.bold : FontWeight.normal,
                      ),
                    ),
                    const SizedBox(height: 3),
                    _MarkerDots(
                      colors: colors,
                      wishColor: wishColor,
                      absenceIcon: absent ? absenceIcon(absence) : null,
                      changed: data.unreadNoticesForDay(day).isNotEmpty,
                    ),
                  ],
                ),
              ),
            ),
            ),
          ),
        ),
      ),
    );
    return holiday == null
        ? cell
        : Tooltip(message: holiday.name, child: cell);
  }
}

class _MarkerDots extends StatelessWidget {
  final List<Color> colors;

  /// Colour of the wished shift, or null when the day carries no wish.
  final Color? wishColor;

  /// The kind of absence on the day, or null when nobody in scope is away.
  final IconData? absenceIcon;

  /// The day has roster changes the user has not acknowledged yet.
  final bool changed;

  const _MarkerDots({
    required this.colors,
    this.wishColor,
    this.absenceIcon,
    this.changed = false,
  });

  @override
  Widget build(BuildContext context) {
    if (colors.isEmpty &&
        wishColor == null &&
        absenceIcon == null &&
        !changed) {
      return const SizedBox(height: 8);
    }
    final shown = colors.take(4).toList();
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final c in shown)
          Container(
            width: 6,
            height: 6,
            margin: const EdgeInsets.symmetric(horizontal: 1),
            decoration: BoxDecoration(color: c, shape: BoxShape.circle),
          ),
        if (absenceIcon != null)
          Icon(absenceIcon, size: 9,
              color: Theme.of(context).colorScheme.onSurfaceVariant),
        if (wishColor != null)
          Padding(
            padding: const EdgeInsets.only(left: 1),
            child: Icon(Icons.star_rounded, size: 9, color: wishColor),
          ),
        if (changed)
          const Padding(
            padding: EdgeInsets.only(left: 1),
            child: ChangedDayMarker(),
          ),
      ],
    );
  }
}
