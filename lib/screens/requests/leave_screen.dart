import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../l10n/l10n_helpers.dart';
import '../../models/request_models.dart';
import '../../services/shift_data_controller.dart';
import '../admin/admin_common.dart';
import 'leave_rules_screen.dart';
import 'request_common.dart';

String leaveStatusLabel(AppLocalizations l10n, LeaveStatus status) =>
    switch (status) {
      LeaveStatus.pending => l10n.leavePending,
      LeaveStatus.approved => l10n.statusApproved,
      LeaveStatus.rejected => l10n.statusRejected,
      LeaveStatus.cancelled => l10n.statusCancelled,
      LeaveStatus.revoked => l10n.leaveRevoked,
      LeaveStatus.unknown => l10n.statusUnknown,
    };

String leaveWarningText(BuildContext context, LeaveWarning w) =>
    context.l10n.leaveLimitWarning(
      w.capability ?? context.l10n.leaveThisCapability,
      w.maxAbsent,
      w.dates.map((d) => shortDay(context, d)).join(', '),
    );

/// Leave requests: an employee asks and cancels; planners decide and revoke.
class LeaveScreen extends StatefulWidget {
  final bool planner;
  const LeaveScreen({super.key, required this.planner});

  @override
  State<LeaveScreen> createState() => _LeaveScreenState();
}

class _LeaveScreenState extends State<LeaveScreen> with RequestsApiState {
  List<LeaveRequest> _requests = const [];

  @override
  Future<void> fetch() async {
    var requests = await api.leaveRequests();
    if (widget.planner) {
      requests = await Future.wait([
        for (final r in requests)
          r.status == LeaveStatus.pending
              ? api.leaveRequest(r.id).catchError((Object _) => r)
              : Future.value(r),
      ]);
    }
    _requests = [
      ...requests.where((r) => r.status == LeaveStatus.pending),
      ...requests.where((r) => r.status != LeaveStatus.pending),
    ];
  }

  Future<void> _request(String employeeId) async {
    final form = await showDialog<_LeaveForm>(
      context: context,
      builder: (_) => _RequestLeaveDialog(blackouts: api.blackouts()),
    );
    if (form == null || !mounted) return;
    LeaveRequest? created;
    await act(
      () async => created = await api.requestLeave(
        employeeId: employeeId,
        start: form.range.start,
        end: form.range.end,
        note: form.note,
      ),
      done: context.l10n.leaveSent,
    );
    final warnings = created?.warnings ?? const [];
    if (warnings.isEmpty || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.l10n.leaveWarningsTitle),
        content: Text(warnings.map((w) => leaveWarningText(ctx, w)).join('\n')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(MaterialLocalizations.of(ctx).okButtonLabel),
          ),
        ],
      ),
    );
  }

  Future<void> _decide(
    LeaveRequest request,
    String action,
    String label,
  ) async {
    final comment = await askComment(context, label);
    if (comment == null || !mounted) return;
    final prompt = ChangeReasonPrompt(context);
    await act(
      () => prompt.run(
        (reason) => api.leaveAction(
          request.id,
          action,
          comment: comment,
          changeReason: reason,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final own = context.watch<ShiftDataController>().ownEmployeeId;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.leaveTitle),
        actions: [
          if (widget.planner)
            IconButton(
              tooltip: l10n.leaveRulesTitle,
              icon: const Icon(Icons.rule),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const LeaveRulesScreen()),
              ),
            ),
        ],
      ),
      // Planners decide on leave; the server refuses their own requests.
      floatingActionButton: widget.planner || own == null || unavailable
          ? null
          : FloatingActionButton.extended(
              onPressed: busy ? null : () => _request(own),
              icon: const Icon(Icons.add),
              label: Text(l10n.leaveRequest),
            ),
      body: body(
        () => _requests.isEmpty
            ? AdminEmpty(l10n.leaveEmpty, icon: Icons.beach_access_outlined)
            : ListView(
                padding: const EdgeInsets.only(bottom: 88),
                children: [for (final r in _requests) _card(r, own)],
              ),
      ),
    );
  }

  Widget _card(LeaveRequest r, String? own) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final data = context.read<ShiftDataController>();
    return RequestCard(
      actions: [
        if (widget.planner && r.status == LeaveStatus.pending) ...[
          OutlinedButton(
            onPressed: busy ? null : () => _decide(r, 'reject', l10n.reqReject),
            child: Text(l10n.reqReject),
          ),
          FilledButton(
            onPressed: busy
                ? null
                : () => _decide(r, 'approve', l10n.reqApprove),
            child: Text(l10n.reqApprove),
          ),
        ],
        if (widget.planner && r.status == LeaveStatus.approved)
          OutlinedButton(
            onPressed: busy
                ? null
                : () => _decide(r, 'revoke', l10n.leaveRevoke),
            child: Text(l10n.leaveRevoke),
          ),
        if (!widget.planner &&
            r.status == LeaveStatus.pending &&
            r.employeeId == own)
          OutlinedButton(
            onPressed: busy
                ? null
                : () => act(() => api.leaveAction(r.id, 'cancel')),
            child: Text(l10n.leaveCancel),
          ),
      ],
      children: [
        if (widget.planner)
          Text(
            data.employeeById(r.employeeId)?.name ?? r.employeeId,
            style: theme.textTheme.titleSmall,
          ),
        Text(
          formatRange(context, r.start, r.end),
          style: theme.textTheme.titleMedium,
        ),
        if (r.note != null) Text(r.note!),
        if (r.decisionComment != null)
          Text(l10n.leaveComment(r.decisionComment!)),
        Align(
          alignment: Alignment.centerLeft,
          child: StatusChip(
            leaveStatusLabel(l10n, r.status),
            waiting: r.status == LeaveStatus.pending,
          ),
        ),
        for (final w in r.warnings)
          Text(
            leaveWarningText(context, w),
            style: TextStyle(color: theme.colorScheme.error),
          ),
      ],
    );
  }
}

class _LeaveForm {
  final DateTimeRange range;
  final String note;
  const _LeaveForm(this.range, this.note);
}

class _RequestLeaveDialog extends StatefulWidget {
  final Future<List<LeaveBlackout>> blackouts;
  const _RequestLeaveDialog({required this.blackouts});

  @override
  State<_RequestLeaveDialog> createState() => _RequestLeaveDialogState();
}

class _RequestLeaveDialogState extends State<_RequestLeaveDialog> {
  DateTimeRange? _range;
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final today = dateKey(DateTime.now());
    final picked = await showDateRangePicker(
      context: context,
      firstDate: today,
      lastDate: DateTime(today.year + 2, today.month, today.day),
      initialDateRange: _range,
    );
    if (picked != null && mounted) setState(() => _range = picked);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final range = _range;
    return AlertDialog(
      title: Text(l10n.leaveRequest),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          OutlinedButton.icon(
            onPressed: _pick,
            icon: const Icon(Icons.date_range),
            label: Text(
              range == null
                  ? l10n.leavePickDates
                  : formatRange(context, range.start, range.end),
            ),
          ),
          TextField(
            controller: _note,
            decoration: InputDecoration(labelText: l10n.reqNoteLabel),
          ),
          FutureBuilder<List<LeaveBlackout>>(
            future: widget.blackouts,
            builder: (context, snapshot) {
              final today = dateKey(DateTime.now());
              final ahead = [
                for (final b in snapshot.data ?? const <LeaveBlackout>[])
                  if (!b.end.isBefore(today)) b,
              ];
              if (ahead.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l10n.leaveBlackouts),
                    for (final b in ahead)
                      Text(
                        [
                          formatRange(context, b.start, b.end),
                          ?b.reason,
                        ].join(' · '),
                      ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: range == null
              ? null
              : () => Navigator.pop(
                  context,
                  _LeaveForm(range, _note.text.trim()),
                ),
          child: Text(l10n.leaveSend),
        ),
      ],
    );
  }
}
