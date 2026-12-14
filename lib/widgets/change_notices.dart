import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/app_localizations.dart';
import '../l10n/l10n_helpers.dart';
import '../models/models.dart';
import '../services/shift_data_controller.dart';

/// One side of a change in words: the shift, the absence, or "nothing
/// planned" when the day had (or now has) no entry.
String rosterEntryLabel(AppLocalizations l10n, RosterEntryView? entry) {
  if (entry == null) return l10n.rosterCellEmpty;
  if (entry.shiftName != null) return entry.shiftName!;
  if (entry.absenceType != null) return absenceLabel(l10n, entry.absenceType);
  if (entry.shiftId != null) return l10n.unknownShift;
  return l10n.rosterCellEmpty;
}

/// What changed, without the date: "Early → Late (ICU)", or with the
/// workstation per side when it moved: "Early (ICU) → Late (ER)".
String noticeChangeText(AppLocalizations l10n, RosterChangeNotice notice) {
  final before = rosterEntryLabel(l10n, notice.before);
  final after = rosterEntryLabel(l10n, notice.after);
  final wsBefore = notice.before?.workstationName;
  final wsAfter = notice.after?.workstationName;
  if (wsBefore != null && wsAfter != null && wsBefore != wsAfter) {
    return '$before ($wsBefore) → $after ($wsAfter)';
  }
  final ws = wsAfter ?? wsBefore;
  return ws == null ? '$before → $after' : '$before → $after ($ws)';
}

/// The notice on one line: "Tue 24 Nov: Early → Late (ICU)".
String noticeSummary(BuildContext context, RosterChangeNotice notice) {
  final date = DateFormat('EEE d MMM', context.dateLocale).format(notice.date);
  return '$date: ${noticeChangeText(context.l10n, notice)}';
}

/// The app bar's bell: the number of unread roster changes on a badge, which
/// opens [showChangeNoticesSheet]. Hidden on a backend without notices.
class ChangeNoticesBell extends StatelessWidget {
  final ShiftDataController data;

  /// Called with a notice's day when the user asks to see it.
  final ValueChanged<DateTime>? onOpenDay;

  const ChangeNoticesBell({super.key, required this.data, this.onOpenDay});

  @override
  Widget build(BuildContext context) {
    if (!data.noticesAvailable) return const SizedBox.shrink();
    final count = data.unreadNoticeCount;
    final label = context.l10n.noticesTooltip(count);
    return IconButton(
      key: const Key('changeNoticesBell'),
      tooltip: label,
      onPressed: () {
        showChangeNoticesSheet(context, data: data, onOpenDay: onOpenDay);
        // Opening the list is a good moment to catch up with the server.
        data.refreshNotices();
      },
      icon: Badge(
        isLabelVisible: count > 0,
        label: Text(count > 99 ? '99+' : '$count'),
        child: Icon(
          count > 0
              ? Icons.notifications_active_outlined
              : Icons.notifications_none_outlined,
        ),
      ),
    );
  }
}

/// Lists the caller's unread roster changes, newest first, each with a
/// "mark as read" action, plus "mark all as read".
Future<void> showChangeNoticesSheet(
  BuildContext context, {
  required ShiftDataController data,
  ValueChanged<DateTime>? onOpenDay,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
      minChildSize: 0.3,
      maxChildSize: 0.95,
      builder: (context, controller) => ChangeNoticesList(
        data: data,
        scrollController: controller,
        onOpenDay: onOpenDay == null
            ? null
            : (day) {
                Navigator.of(sheetContext).pop();
                onOpenDay(day);
              },
      ),
    ),
  );
}

/// The body of the change-notice sheet; kept apart so it can be tested
/// without a modal route.
class ChangeNoticesList extends StatefulWidget {
  final ShiftDataController data;
  final ScrollController? scrollController;
  final ValueChanged<DateTime>? onOpenDay;

  const ChangeNoticesList({
    super.key,
    required this.data,
    this.scrollController,
    this.onOpenDay,
  });

  @override
  State<ChangeNoticesList> createState() => _ChangeNoticesListState();
}

class _ChangeNoticesListState extends State<ChangeNoticesList> {
  /// Ids being acknowledged right now; `*` stands for "all".
  final Set<String> _busy = {};

  Future<void> _acknowledge(List<String>? ids) async {
    final key = ids == null ? {'*'} : ids.toSet();
    setState(() => _busy.addAll(key));
    final failure = await widget.data.acknowledgeNotices(ids);
    if (!mounted) return;
    setState(() => _busy.removeAll(key));
    if (failure != null) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(failureText(context.l10n, failure))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.data,
      builder: (context, _) => _content(context),
    );
  }

  Widget _content(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final notices = widget.data.unreadNotices;
    final unlisted = widget.data.unreadNoticeCount - notices.length;
    final busyAll = _busy.contains('*');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(l10n.noticesTitle,
                      style: theme.textTheme.titleLarge),
                ),
              ),
              if (widget.data.unreadNoticeCount > 0)
                TextButton.icon(
                  key: const Key('noticesMarkAllRead'),
                  onPressed: busyAll ? null : () => _acknowledge(null),
                  icon: const Icon(Icons.done_all),
                  label: Text(l10n.noticesMarkAllRead),
                ),
            ],
          ),
        ),
        if (busyAll || _busy.isNotEmpty)
          const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: notices.isEmpty && unlisted <= 0
              ? ListView(
                  controller: widget.scrollController,
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        children: [
                          Icon(Icons.mark_email_read_outlined,
                              size: 40, color: theme.colorScheme.outline),
                          const SizedBox(height: 12),
                          Text(
                            l10n.noticesEmpty,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium,
                          ),
                        ],
                      ),
                    ),
                  ],
                )
              : ListView(
                  controller: widget.scrollController,
                  children: [
                    for (final n in notices) _tile(context, n),
                    if (unlisted > 0)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          l10n.noticesMoreUnread(unlisted),
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _tile(BuildContext context, RosterChangeNotice n) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final when = DateFormat.yMMMd(context.dateLocale)
        .add_Hm()
        .format(n.createdAt);
    final meta = [
      l10n.noticeSource(n.source),
      if (n.actor != null) l10n.noticeBy(n.actor!),
      l10n.noticeChangedAt(when),
    ].join(' · ');
    final busy = _busy.contains(n.id) || _busy.contains('*');
    final tile = ListTile(
      key: ValueKey('notice-${n.id}'),
      leading: const Icon(Icons.swap_horiz),
      title: Text(noticeSummary(context, n)),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(meta),
          if (n.reason != null)
            Text(l10n.noticeReason(n.reason!),
                style: theme.textTheme.bodySmall
                    ?.copyWith(fontStyle: FontStyle.italic)),
        ],
      ),
      isThreeLine: n.reason != null,
      onTap: widget.onOpenDay == null ? null : () => widget.onOpenDay!(n.date),
      trailing: IconButton(
        key: ValueKey('noticeMarkRead-${n.id}'),
        tooltip: l10n.noticesMarkRead,
        icon: const Icon(Icons.check),
        onPressed: busy ? null : () => _acknowledge([n.id]),
      ),
    );
    return widget.onOpenDay == null
        ? tile
        : Semantics(onTapHint: l10n.noticeShowDay, child: tile);
  }
}

/// A small marker for a calendar day that changed since the user last
/// acknowledged — an icon, never colour alone, and spoken in the day label.
class ChangedDayMarker extends StatelessWidget {
  final double size;

  const ChangedDayMarker({super.key, this.size = 9});

  @override
  Widget build(BuildContext context) => Icon(
        Icons.change_circle,
        key: const Key('changedDayMarker'),
        size: size,
        color: Theme.of(context).colorScheme.error,
      );
}
