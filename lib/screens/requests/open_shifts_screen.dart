import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/l10n_helpers.dart';
import '../../models/request_models.dart';
import '../../services/shift_data_controller.dart';
import '../admin/admin_common.dart';
import 'request_common.dart';

/// Offered slots. Employees volunteer; planners offer, assign, close and see
/// where a ward is short.
class OpenShiftsScreen extends StatefulWidget {
  final bool planner;
  const OpenShiftsScreen({super.key, required this.planner});

  @override
  State<OpenShiftsScreen> createState() => _OpenShiftsScreenState();
}

class _OpenShiftsScreenState extends State<OpenShiftsScreen>
    with RequestsApiState {
  List<OpenShift> _offers = const [];
  List<OpenShiftGap> _gaps = const [];

  /// How far ahead the gap list looks.
  static const _gapDays = 28;

  @override
  Future<void> fetch() async {
    final today = dateKey(DateTime.now());
    final results = await Future.wait<Object>([
      api.openShifts(),
      if (widget.planner)
        api.openShiftGaps(
          today,
          DateTime(today.year, today.month, today.day + _gapDays),
        ),
    ]);
    _offers = results[0] as List<OpenShift>;
    if (widget.planner) _gaps = results[1] as List<OpenShiftGap>;
  }

  String _slot(DateTime date, String shiftId, String? workstationId) {
    final data = context.read<ShiftDataController>();
    return [
      shortDay(context, date),
      data.shiftById(shiftId)?.name ?? context.l10n.unknownShift,
      ?data.workstationById(workstationId)?.name,
    ].join(' · ');
  }

  Future<void> _assign(OpenShift slot, String employeeId) async {
    final prompt = ChangeReasonPrompt(context);
    await act(
      () => prompt.run(
        (reason) =>
            api.assignOpenShift(slot.id, employeeId, changeReason: reason),
      ),
      done: context.l10n.openAssigned,
    );
  }

  Future<void> _assignSomeone(OpenShift slot) async {
    final List<SlotCandidate> candidates;
    try {
      candidates = await api.slotCandidates(slot);
    } catch (e) {
      if (mounted) showAdminError(context, e);
      return;
    }
    if (!mounted) return;
    final data = context.read<ShiftDataController>();
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.7,
          ),
          child: ListView(
            shrinkWrap: true,
            children: [
              // Those who may take it first.
              for (final c in [
                ...candidates.where((c) => c.eligible),
                ...candidates.where((c) => !c.eligible),
              ])
                ListTile(
                  enabled: c.eligible,
                  title: Text(
                    data.employeeById(c.employeeId)?.name ?? c.employeeId,
                  ),
                  subtitle: c.eligible ? null : Text(c.reasons.join('\n')),
                  onTap: () => Navigator.pop(ctx, c.employeeId),
                ),
            ],
          ),
        ),
      ),
    );
    if (picked != null && mounted) await _assign(slot, picked);
  }

  Future<void> _offer(OpenShiftGap gap) => act(
    () => api.offerShift(
      date: gap.date,
      shiftId: gap.shiftId,
      workstationId: gap.workstationId,
    ),
    done: context.l10n.openOffered,
  );

  /// A slot that is not a gap: any date and shift, optionally on a ward.
  Future<void> _offerNew() async {
    final form = await showDialog<_Offer>(
      context: context,
      builder: (_) => const _OfferDialog(),
    );
    if (form == null || !mounted) return;
    await act(
      () => api.offerShift(
        date: form.date,
        shiftId: form.shiftId,
        workstationId: form.workstationId,
        note: form.note,
      ),
      done: context.l10n.openOffered,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final offers = body(
      () => _offers.isEmpty
          ? AdminEmpty(l10n.openEmpty, icon: Icons.work_outline)
          : ListView(
              padding: const EdgeInsets.only(bottom: 88),
              children: [for (final o in _offers) _card(o)],
            ),
    );
    if (!widget.planner) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.openTitle)),
        body: offers,
      );
    }
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(l10n.openTitle),
          bottom: TabBar(
            tabs: [
              Tab(text: l10n.openOffers),
              Tab(text: l10n.openGaps),
            ],
          ),
        ),
        floatingActionButton: unavailable
            ? null
            : FloatingActionButton.extended(
                onPressed: busy ? null : _offerNew,
                icon: const Icon(Icons.add),
                label: Text(l10n.openOffer),
              ),
        body: TabBarView(
          children: [
            offers,
            body(
              () => _gaps.isEmpty
                  ? AdminEmpty(
                      l10n.openNoGaps(_gapDays),
                      icon: Icons.check_circle_outline,
                    )
                  : ListView(
                      padding: const EdgeInsets.only(bottom: 88),
                      children: [
                        for (final g in _gaps)
                          ListTile(
                            title: Text(
                              _slot(g.date, g.shiftId, g.workstationId),
                            ),
                            subtitle: Text(
                              l10n.openShort(g.short, g.minEmployees),
                            ),
                            trailing: TextButton(
                              onPressed: busy ? null : () => _offer(g),
                              child: Text(l10n.openOffer),
                            ),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _card(OpenShift o) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final data = context.read<ShiftDataController>();
    return RequestCard(
      actions: [
        if (!widget.planner && o.volunteered)
          OutlinedButton(
            onPressed: busy
                ? null
                : () => act(() => api.openShiftAction(o.id, 'withdraw')),
            child: Text(l10n.openWithdraw),
          ),
        if (!widget.planner && !o.volunteered && o.eligible == true)
          FilledButton(
            onPressed: busy
                ? null
                : () => act(() => api.openShiftAction(o.id, 'volunteer')),
            child: Text(l10n.openVolunteer),
          ),
        if (widget.planner && o.status == OpenShiftStatus.open) ...[
          TextButton(
            onPressed: busy
                ? null
                : () => act(() => api.openShiftAction(o.id, 'close')),
            child: Text(l10n.openClose),
          ),
          OutlinedButton(
            onPressed: busy ? null : () => _assignSomeone(o),
            child: Text(l10n.openAssignSomeone),
          ),
        ],
      ],
      children: [
        Text(
          _slot(o.date, o.shiftId, o.workstationId),
          style: theme.textTheme.titleSmall,
        ),
        if (o.note != null) Text(o.note!),
        Text(l10n.openVolunteers(o.volunteerCount)),
        if (!widget.planner && o.volunteered) Text(l10n.openYouVolunteered),
        if (!widget.planner && o.eligible == false) ...[
          Text(
            l10n.openNotEligible,
            style: TextStyle(color: theme.colorScheme.error),
          ),
          for (final r in o.reasons) Text('• $r'),
        ],
        if (widget.planner)
          for (final v in o.volunteers)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                data.employeeById(v.employeeId)?.name ?? v.employeeId,
              ),
              subtitle: v.eligible ? null : Text(v.reasons.join('\n')),
              trailing: FilledButton.tonal(
                onPressed: busy || !v.eligible
                    ? null
                    : () => _assign(o, v.employeeId),
                child: Text(l10n.openAssign),
              ),
            ),
      ],
    );
  }
}

class _Offer {
  final DateTime date;
  final String shiftId;
  final String? workstationId;
  final String note;
  const _Offer(this.date, this.shiftId, this.workstationId, this.note);
}

class _OfferDialog extends StatefulWidget {
  const _OfferDialog();

  @override
  State<_OfferDialog> createState() => _OfferDialogState();
}

class _OfferDialogState extends State<_OfferDialog> {
  DateTime _date = dateKey(DateTime.now());
  String? _shiftId;
  String? _workstationId;
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final today = dateKey(DateTime.now());
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: today,
      lastDate: today.add(const Duration(days: 365)),
    );
    if (picked != null && mounted) setState(() => _date = picked);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final data = context.read<ShiftDataController>();
    final shiftId = _shiftId;
    return AlertDialog(
      title: Text(l10n.openOffer),
      scrollable: true,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          OutlinedButton.icon(
            onPressed: _pickDate,
            icon: const Icon(Icons.event),
            label: Text(shortDay(context, _date)),
          ),
          DropdownButtonFormField<String>(
            isExpanded: true,
            decoration: InputDecoration(labelText: l10n.openShiftLabel),
            items: [
              for (final s in data.shifts)
                DropdownMenuItem(value: s.id, child: Text(s.name)),
            ],
            onChanged: (v) => setState(() => _shiftId = v),
          ),
          DropdownButtonFormField<String?>(
            isExpanded: true,
            decoration: InputDecoration(labelText: l10n.openWardLabel),
            items: [
              DropdownMenuItem(value: null, child: Text(l10n.noWorkstation)),
              for (final w in data.workstations)
                DropdownMenuItem(value: w.id, child: Text(w.name)),
            ],
            onChanged: (v) => _workstationId = v,
          ),
          TextField(
            controller: _note,
            decoration: InputDecoration(labelText: l10n.reqNoteLabel),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: shiftId == null
              ? null
              : () => Navigator.pop(
                  context,
                  _Offer(_date, shiftId, _workstationId, _note.text.trim()),
                ),
          child: Text(l10n.openOffer),
        ),
      ],
    );
  }
}
