import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/app_localizations.dart';
import '../l10n/l10n_helpers.dart';
import '../models/admin_models.dart';
import '../services/shift_data_controller.dart';

/// Display name of a roster month's lifecycle state.
String rosterMonthStatusLabel(AppLocalizations l10n, RosterMonthStatus s) =>
    switch (s) {
      RosterMonthStatus.draft => l10n.admMonthDraft,
      RosterMonthStatus.published => l10n.admMonthPublished,
      RosterMonthStatus.locked => l10n.admMonthLocked,
    };

/// The publish-deadline warning of a draft month, or null when there is
/// none: "publish due in 5 days", "publish was due on …", "publishing
/// overdue". Only planners and admins can act on it, so only they see it.
String? rosterMonthDeadlineText(
  BuildContext context,
  RosterMonth month, {
  DateTime? today,
}) {
  final l10n = context.l10n;
  switch (month.deadline) {
    case null:
      return null;
    case RosterMonthDeadline.overdue:
      return l10n.monthStatusOverdue;
    case RosterMonthDeadline.due:
      final days = month.daysUntilPublishBy(today ?? DateTime.now());
      if (days == null) return l10n.monthStatusDueInDays(0);
      if (days < 0) {
        return l10n.monthStatusDuePassed(
          DateFormat.yMMMd(context.dateLocale).format(month.publishBy!),
        );
      }
      return l10n.monthStatusDueInDays(days);
  }
}

/// Status text with the deadline warning when [showDeadline] is set:
/// "Draft · publish due in 5 days".
String rosterMonthStatusText(
  BuildContext context,
  RosterMonth month, {
  bool showDeadline = false,
}) {
  final status = rosterMonthStatusLabel(context.l10n, month.status);
  final deadline = showDeadline ? rosterMonthDeadlineText(context, month) : null;
  return deadline == null ? status : '$status · $deadline';
}

/// Icon and colour of a month status, so the state is told by shape and word
/// as well as colour.
({IconData icon, Color color}) rosterMonthStyle(
  BuildContext context,
  RosterMonth month, {
  bool showDeadline = false,
}) {
  final scheme = Theme.of(context).colorScheme;
  if (showDeadline && month.deadline != null) {
    return (icon: Icons.warning_amber_rounded, color: scheme.error);
  }
  return switch (month.status) {
    RosterMonthStatus.draft => (
        icon: Icons.edit_calendar_outlined,
        color: scheme.onSurfaceVariant,
      ),
    RosterMonthStatus.published => (
        icon: Icons.check_circle_outline,
        color: scheme.primary,
      ),
    RosterMonthStatus.locked => (icon: Icons.lock_outline, color: scheme.tertiary),
  };
}

/// Compact badge for the toolbar: the visible month's roster status, and for
/// planners the publish deadline. Tapping it opens [showRosterMonthSheet].
class RosterMonthChip extends StatelessWidget {
  final RosterMonth month;

  /// Prefix the month's name; used when the visible range spans two months.
  final bool showMonthName;

  /// Show the publish deadline warning (planners and admins).
  final bool showDeadline;
  final VoidCallback? onTap;

  const RosterMonthChip({
    super.key,
    required this.month,
    this.showMonthName = false,
    this.showDeadline = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final style = rosterMonthStyle(context, month, showDeadline: showDeadline);
    final status =
        rosterMonthStatusText(context, month, showDeadline: showDeadline);
    final monthName =
        DateFormat.yMMMM(context.dateLocale).format(month.firstDay);
    final text = showMonthName
        ? l10n.rosterMonthChipLabel(
            DateFormat.MMM(context.dateLocale).format(month.firstDay), status)
        : status;
    return Semantics(
      button: onTap != null,
      label: l10n.rosterMonthSemantics(monthName, status),
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        key: ValueKey('rosterMonthChip-${month.key}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          // A comfortable target despite the small type.
          constraints: const BoxConstraints(minHeight: 32),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: style.color.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: style.color.withValues(alpha: 0.5)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(style.icon, size: 14, color: style.color),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: style.color,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The empty state a `shift-viewer` gets for a month that is not published:
/// the server hands them no entries for it, which must not read as "you are
/// off all month".
class UnpublishedMonthNotice extends StatelessWidget {
  final DateTime month;

  const UnpublishedMonthNotice({super.key, required this.month});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        key: const Key('unpublishedMonthNotice'),
        width: double.infinity,
        color: scheme.secondaryContainer,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.hourglass_empty_rounded,
                size: 18, color: scheme.onSecondaryContainer),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.rosterNotPublishedTitle,
                    style: theme.textTheme.titleSmall
                        ?.copyWith(color: scheme.onSecondaryContainer),
                  ),
                  Text(
                    l10n.rosterNotPublishedDetail(
                      DateFormat.yMMMM(context.dateLocale).format(month),
                    ),
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: scheme.onSecondaryContainer),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens the month's status sheet: what the state means, who published or
/// locked it and when, the publish deadline, and the actions the user's role
/// allows — publish for planners, unpublish / unlock / lock for admins. The
/// server checks the roles again; the sheet only hides what it would refuse.
Future<void> showRosterMonthSheet(
  BuildContext context, {
  required ShiftDataController data,
  required RosterMonth month,
  required bool canPublish,
  required bool isAdmin,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _RosterMonthSheet(
      data: data,
      monthKey: month.key,
      initial: month,
      canPublish: canPublish,
      isAdmin: isAdmin,
    ),
  );
}

class _RosterMonthSheet extends StatefulWidget {
  final ShiftDataController data;
  final String monthKey;
  final RosterMonth initial;
  final bool canPublish;
  final bool isAdmin;

  const _RosterMonthSheet({
    required this.data,
    required this.monthKey,
    required this.initial,
    required this.canPublish,
    required this.isAdmin,
  });

  @override
  State<_RosterMonthSheet> createState() => _RosterMonthSheetState();
}

class _RosterMonthSheetState extends State<_RosterMonthSheet> {
  bool _busy = false;

  RosterMonth get _month =>
      widget.data.rosterMonthFor(widget.initial.firstDay) ?? widget.initial;

  String _monthName(BuildContext context) =>
      DateFormat.yMMMM(context.dateLocale).format(_month.firstDay);

  Future<void> _run(RosterMonthAction action) async {
    final l10n = context.l10n;
    final name = _monthName(context);
    String? reason;
    switch (action) {
      case RosterMonthAction.publish:
        if (!await _confirm(l10n.rosterMonthPublishConfirmTitle(name),
            l10n.rosterMonthPublishConfirmMessage, l10n.rosterMonthPublish)) {
          return;
        }
      case RosterMonthAction.lock:
        if (!await _confirm(l10n.rosterMonthLockConfirmTitle(name),
            l10n.rosterMonthLockConfirmMessage, l10n.rosterMonthLock)) {
          return;
        }
      case RosterMonthAction.unpublish:
        reason = await askMonthReason(
          context,
          title: l10n.rosterMonthUnpublishTitle(name),
          message: l10n.rosterMonthUnpublishMessage,
          confirmLabel: l10n.rosterMonthUnpublish,
        );
        if (reason == null) return;
      case RosterMonthAction.unlock:
        reason = await askMonthReason(
          context,
          title: l10n.rosterMonthUnlockTitle(name),
          message: l10n.rosterMonthUnlockMessage,
          confirmLabel: l10n.rosterMonthUnlock,
        );
        if (reason == null) return;
    }
    if (!mounted) return;
    setState(() => _busy = true);
    final failure =
        await widget.data.changeRosterMonth(_month, action, reason: reason);
    if (!mounted) return;
    setState(() => _busy = false);
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (failure != null) {
      messenger?.showSnackBar(
        SnackBar(content: Text(failureText(l10n, failure))),
      );
      return;
    }
    messenger?.showSnackBar(SnackBar(
      content: Text(l10n.rosterMonthChanged(
        name,
        rosterMonthStatusLabel(l10n, _month.status),
      )),
    ));
  }

  Future<bool> _confirm(String title, String message, String confirm) async {
    final l10n = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirm),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  @override
  Widget build(BuildContext context) {
    // The status changes in place after an action.
    return ListenableBuilder(
      listenable: widget.data,
      builder: (context, _) => _content(context),
    );
  }

  Widget _content(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final month = _month;
    final manager = widget.canPublish || widget.isAdmin;
    final style = rosterMonthStyle(context, month, showDeadline: manager);
    final fmtDay = DateFormat.yMMMd(context.dateLocale);
    final fmtTime = DateFormat.yMMMd(context.dateLocale).add_Hm();
    final today = DateTime.now();

    final details = <String>[
      switch (month.status) {
        RosterMonthStatus.draft => l10n.rosterMonthDraftDetail,
        RosterMonthStatus.published => l10n.rosterMonthPublishedDetail,
        RosterMonthStatus.locked => l10n.rosterMonthLockedDetail,
      },
      if (month.reopened && month.status == RosterMonthStatus.published)
        l10n.rosterMonthReopened,
      if (month.publishedAt != null && month.status != RosterMonthStatus.draft)
        month.publishedBy == null
            ? l10n.rosterMonthPublishedOn(fmtTime.format(month.publishedAt!))
            : l10n.rosterMonthPublishedOnBy(
                fmtTime.format(month.publishedAt!), month.publishedBy!),
      if (month.lockedAt != null && month.status == RosterMonthStatus.locked)
        month.lockedBy == null
            ? l10n.rosterMonthLockedOn(fmtTime.format(month.lockedAt!))
            : l10n.rosterMonthLockedOnBy(
                fmtTime.format(month.lockedAt!), month.lockedBy!),
      if (manager &&
          month.status == RosterMonthStatus.draft &&
          month.publishBy != null)
        l10n.rosterMonthPublishBy(fmtDay.format(month.publishBy!)),
    ];

    final actions = <Widget>[
      if (widget.canPublish && month.status == RosterMonthStatus.draft)
        FilledButton.icon(
          key: const Key('rosterMonthPublish'),
          onPressed: _busy ? null : () => _run(RosterMonthAction.publish),
          icon: const Icon(Icons.publish),
          label: Text(l10n.rosterMonthPublish),
        ),
      if (widget.isAdmin && month.status == RosterMonthStatus.published) ...[
        if (month.hasEnded(today))
          FilledButton.icon(
            key: const Key('rosterMonthLock'),
            onPressed: _busy ? null : () => _run(RosterMonthAction.lock),
            icon: const Icon(Icons.lock_outline),
            label: Text(l10n.rosterMonthLock),
          ),
        OutlinedButton.icon(
          key: const Key('rosterMonthUnpublish'),
          onPressed: _busy ? null : () => _run(RosterMonthAction.unpublish),
          icon: const Icon(Icons.undo),
          label: Text(l10n.rosterMonthUnpublish),
        ),
      ],
      if (widget.isAdmin && month.status == RosterMonthStatus.locked)
        OutlinedButton.icon(
          key: const Key('rosterMonthUnlock'),
          onPressed: _busy ? null : () => _run(RosterMonthAction.unlock),
          icon: const Icon(Icons.lock_open),
          label: Text(l10n.rosterMonthUnlock),
        ),
    ];

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.rosterMonthTitle(_monthName(context)),
                style: theme.textTheme.titleLarge),
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(style.icon, color: style.color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    rosterMonthStatusText(context, month,
                        showDeadline: manager),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final line in details)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(line, style: theme.textTheme.bodyMedium),
              ),
            if (_busy) const LinearProgressIndicator(),
            if (actions.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(spacing: 12, runSpacing: 8, children: actions),
            ],
          ],
        ),
      ),
    );
  }
}

/// Asks for the reason a month status change requires (`X-Change-Reason`).
/// Resolves to the trimmed reason, or null when dismissed.
Future<String?> askMonthReason(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
}) =>
    showDialog<String>(
      context: context,
      builder: (_) => _ReasonDialog(
        title: title,
        message: message,
        confirmLabel: confirmLabel,
      ),
    );

/// Owns its text controller, so it lives exactly as long as the dialog —
/// including the closing animation, which still reads it.
class _ReasonDialog extends StatefulWidget {
  final String title;
  final String message;
  final String confirmLabel;

  const _ReasonDialog({
    required this.title,
    required this.message,
    required this.confirmLabel,
  });

  @override
  State<_ReasonDialog> createState() => _ReasonDialogState();
}

class _ReasonDialogState extends State<_ReasonDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final reason = _controller.text.trim();
    return AlertDialog(
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.message),
            const SizedBox(height: 12),
            TextField(
              key: const Key('monthReasonField'),
              controller: _controller,
              autofocus: true,
              maxLines: 3,
              minLines: 1,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                labelText: '${l10n.admReasonLabel} *',
                border: const OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed:
              reason.isEmpty ? null : () => Navigator.pop(context, reason),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
