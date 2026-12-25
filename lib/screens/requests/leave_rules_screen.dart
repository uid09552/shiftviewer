import 'package:flutter/material.dart';

import '../../l10n/l10n_helpers.dart';
import '../../models/models.dart';
import '../../models/request_models.dart';
import '../admin/admin_common.dart';
import 'request_common.dart';

/// Planners: periods without leave, and how many holders of a capability may
/// be away at once.
class LeaveRulesScreen extends StatefulWidget {
  const LeaveRulesScreen({super.key});

  @override
  State<LeaveRulesScreen> createState() => _LeaveRulesScreenState();
}

class _LeaveRulesScreenState extends State<LeaveRulesScreen>
    with RequestsApiState {
  List<LeaveBlackout> _blackouts = const [];
  List<LeaveLimit> _limits = const [];
  List<Capability> _capabilities = const [];

  @override
  Future<void> fetch() async {
    final results = await Future.wait<Object>([
      api.blackouts(),
      api.leaveLimits(),
      api.client.getJson('/capabilities').then((data) {
        final list = data is Map ? data['data'] : data;
        return [
          for (final c in list as List? ?? const [])
            Capability.fromJson(c as Map<String, dynamic>),
        ];
      }),
    ]);
    _blackouts = results[0] as List<LeaveBlackout>;
    _limits = results[1] as List<LeaveLimit>;
    _capabilities = results[2] as List<Capability>;
  }

  Future<void> _addBlackout() async {
    final range = await pickDateRange(context);
    if (range == null || !mounted) return;
    final reason = await askComment(context, context.l10n.leaveBlackoutReason);
    if (reason == null || !mounted) return;
    await act(() => api.addBlackout(range.start, range.end, reason));
  }

  /// The server replaces all limits at once; 0 is a limit too (nobody away),
  /// so removing one is its own action.
  Future<void> _setLimit(String capabilityId, int? max) => act(
    () => api.saveLeaveLimits([
      for (final l in _limits)
        if (l.capabilityId != capabilityId) l,
      if (max != null) LeaveLimit(capabilityId: capabilityId, maxAbsent: max),
    ]),
  );

  String _name(String id) => _capabilities
      .firstWhere(
        (c) => c.id == id,
        orElse: () => Capability(id: id, name: id),
      )
      .name;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.leaveRulesTitle)),
      body: body(() {
        final unlimited = [
          for (final c in _capabilities)
            if (!_limits.any((l) => l.capabilityId == c.id)) c,
        ];
        return ListView(
          children: [
            AdminSectionHeader(
              l10n.leaveBlackouts,
              trailing: IconButton(
                tooltip: l10n.leaveBlackoutAdd,
                icon: const Icon(Icons.add),
                onPressed: busy ? null : _addBlackout,
              ),
            ),
            for (final b in _blackouts)
              ListTile(
                title: Text(formatRange(context, b.start, b.end)),
                subtitle: b.reason == null ? null : Text(b.reason!),
                trailing: IconButton(
                  tooltip: l10n.delete,
                  icon: const Icon(Icons.delete_outline),
                  onPressed: busy
                      ? null
                      : () => act(() => api.deleteBlackout(b.id)),
                ),
              ),
            AdminSectionHeader(
              l10n.leaveLimits,
              trailing: PopupMenuButton<String>(
                tooltip: l10n.leaveLimitAdd,
                icon: const Icon(Icons.add),
                enabled: !busy && unlimited.isNotEmpty,
                onSelected: (id) => _setLimit(id, 1),
                itemBuilder: (_) => [
                  for (final c in unlimited)
                    PopupMenuItem(value: c.id, child: Text(c.name)),
                ],
              ),
            ),
            for (final l in _limits) ...[
              IntStepper(
                label: _name(l.capabilityId),
                hint: l10n.leaveLimitHint,
                value: l.maxAbsent,
                onChanged: (v) => _setLimit(l.capabilityId, v),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: busy
                      ? null
                      : () => _setLimit(l.capabilityId, null),
                  child: Text(l10n.leaveLimitRemove),
                ),
              ),
            ],
          ],
        );
      }),
    );
  }
}
