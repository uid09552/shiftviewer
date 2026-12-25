import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../l10n/l10n_helpers.dart';
import '../../models/models.dart';
import '../../models/request_models.dart';
import '../../services/shift_data_controller.dart';
import '../admin/admin_common.dart';
import 'request_common.dart';

String swapStatusLabel(AppLocalizations l10n, SwapStatus status) =>
    switch (status) {
      SwapStatus.pendingColleague => l10n.swapPendingColleague,
      SwapStatus.pendingPlanner => l10n.swapPendingPlanner,
      SwapStatus.approved => l10n.statusApproved,
      SwapStatus.rejected => l10n.statusRejected,
      SwapStatus.cancelled => l10n.statusCancelled,
      SwapStatus.expired => l10n.swapExpired,
      SwapStatus.stale => l10n.swapStale,
      SwapStatus.unknown => l10n.statusUnknown,
    };

/// Swap requests: the caller's own, or for a planner the approval queue.
class SwapsScreen extends StatefulWidget {
  final bool planner;
  const SwapsScreen({super.key, required this.planner});

  @override
  State<SwapsScreen> createState() => _SwapsScreenState();
}

class _SwapsScreenState extends State<SwapsScreen> with RequestsApiState {
  List<ShiftSwap> _swaps = const [];

  @override
  Future<void> fetch() async {
    var swaps = await api.swaps();
    if (widget.planner) {
      // The warnings only come with the single read.
      swaps = await Future.wait([
        for (final s in swaps)
          s.status == SwapStatus.pendingPlanner
              ? api.swap(s.id).catchError((Object _) => s)
              : Future.value(s),
      ]);
    }
    // What still needs someone comes first; the server sends newest first.
    _swaps = [
      ...swaps.where((s) => s.status.isPending),
      ...swaps.where((s) => !s.status.isPending),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.swapTitle)),
      body: body(
        () => _swaps.isEmpty
            ? AdminEmpty(
                widget.planner ? l10n.swapEmptyPlanner : l10n.swapEmpty,
                icon: Icons.swap_horiz,
              )
            : ListView(children: [for (final s in _swaps) _card(s)]),
      ),
    );
  }

  Widget _card(ShiftSwap swap) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final data = context.read<ShiftDataController>();
    final own = data.ownEmployeeId;

    String side(SwapSide s) => l10n.swapSide(
      data.employeeById(s.employeeId)?.name ?? s.employeeId,
      shortDay(context, s.date),
      data.shiftById(s.shiftId)?.name ?? l10n.unknownShift,
    );

    Widget button(String label, String action, {bool primary = false}) {
      Future<void> run() async {
        final prompt = ChangeReasonPrompt(context);
        await act(
          () => prompt.run(
            (reason) => api.swapAction(swap.id, action, changeReason: reason),
          ),
        );
      }

      return primary
          ? FilledButton(onPressed: busy ? null : run, child: Text(label))
          : OutlinedButton(onPressed: busy ? null : run, child: Text(label));
    }

    return RequestCard(
      actions: [
        if (widget.planner && swap.status == SwapStatus.pendingPlanner) ...[
          button(l10n.reqReject, 'reject'),
          button(l10n.reqApprove, 'approve', primary: true),
        ],
        if (!widget.planner &&
            swap.status == SwapStatus.pendingColleague &&
            swap.colleague.employeeId == own) ...[
          button(l10n.swapDecline, 'decline'),
          button(l10n.swapAccept, 'accept', primary: true),
        ],
        if (!widget.planner &&
            swap.status.isPending &&
            swap.requester.employeeId == own)
          button(l10n.swapCancel, 'cancel'),
      ],
      children: [
        Text(side(swap.requester), style: theme.textTheme.titleSmall),
        const Icon(Icons.swap_vert, size: 18),
        Text(side(swap.colleague), style: theme.textTheme.titleSmall),
        Align(
          alignment: Alignment.centerLeft,
          child: StatusChip(
            swapStatusLabel(l10n, swap.status),
            waiting: swap.status.isPending,
          ),
        ),
        for (final w in swap.warnings)
          for (final v in w.violations)
            Text(
              l10n.swapWarning(w.name, v),
              style: TextStyle(color: theme.colorScheme.error),
            ),
        if (swap.warningsError != null)
          Text(l10n.swapWarningsMissing(swap.warningsError!)),
      ],
    );
  }
}

/// Asks which colleague's shift to take in exchange for [plan] and sends the
/// request.
Future<void> offerSwap(BuildContext context, ConfirmedShiftPlan plan) async {
  final sent = await Navigator.of(
    context,
  ).push<bool>(MaterialPageRoute(builder: (_) => OfferSwapScreen(plan: plan)));
  if (sent == true && context.mounted) {
    showAdminMessage(context, context.l10n.swapSent);
  }
}

class OfferSwapScreen extends StatefulWidget {
  final ConfirmedShiftPlan plan;
  const OfferSwapScreen({super.key, required this.plan});

  @override
  State<OfferSwapScreen> createState() => _OfferSwapScreenState();
}

class _OfferSwapScreenState extends State<OfferSwapScreen>
    with RequestsApiState {
  late DateTime _date = dateKey(widget.plan.date);
  List<ConfirmedShiftPlan> _others = const [];
  bool _sending = false;

  @override
  Future<void> fetch() async {
    final date = _date;
    final plans = await api.client.confirmedShiftPlans(date, date);
    if (date != _date) return;
    _others = [
      for (final p in plans)
        if (p.isPresent &&
            p.shiftId != null &&
            p.employeeId != widget.plan.employeeId &&
            // Trading a shift for the same one on the same day is no swap.
            !(date == dateKey(widget.plan.date) &&
                p.shiftId == widget.plan.shiftId))
          p,
    ];
  }

  Future<void> _pickDate() async {
    final today = dateKey(DateTime.now());
    final picked = await showDatePicker(
      context: context,
      initialDate: _date.isBefore(today) ? today : _date,
      firstDate: today,
      lastDate: today.add(const Duration(days: 365)),
    );
    if (picked == null || !mounted) return;
    _date = dateKey(picked);
    await reload();
  }

  Future<void> _send(ConfirmedShiftPlan other, String name) async {
    final l10n = context.l10n;
    final ok = await confirmAction(
      context,
      title: l10n.swapOffer,
      message: l10n.swapConfirm(
        shortDay(context, widget.plan.date),
        name,
        shortDay(context, _date),
      ),
      confirmLabel: l10n.swapSend,
      destructive: false,
    );
    if (!ok || !mounted || _sending) return;
    _sending = true;
    try {
      await api.requestSwap(
        requesterId: widget.plan.employeeId,
        requesterDate: widget.plan.date,
        colleagueId: other.employeeId,
        colleagueDate: _date,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showAdminError(context, e);
    } finally {
      _sending = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final data = context.read<ShiftDataController>();
    return Scaffold(
      appBar: AppBar(title: Text(l10n.swapOffer)),
      body: Column(
        children: [
          ListTile(
            title: Text(
              l10n.swapYourShift(
                shortDay(context, widget.plan.date),
                data.shiftById(widget.plan.shiftId)?.name ?? l10n.unknownShift,
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.event),
            title: Text(l10n.swapTheirDay(shortDay(context, _date))),
            trailing: const Icon(Icons.edit_calendar_outlined),
            onTap: _pickDate,
          ),
          const Divider(height: 1),
          Expanded(
            child: body(
              () => _others.isEmpty
                  ? AdminEmpty(l10n.swapNobody, icon: Icons.person_off_outlined)
                  : ListView(
                      children: [
                        for (final p in _others)
                          Builder(
                            builder: (context) {
                              final name =
                                  data.employeeById(p.employeeId)?.name ??
                                  p.employeeId;
                              return ListTile(
                                title: Text(name),
                                subtitle: Text(
                                  data.shiftById(p.shiftId)?.name ??
                                      l10n.unknownShift,
                                ),
                                onTap: () => _send(p, name),
                              );
                            },
                          ),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
