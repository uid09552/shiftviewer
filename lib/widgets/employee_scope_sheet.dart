import 'package:flutter/material.dart';

import '../l10n/l10n_helpers.dart';
import '../models/models.dart';
import '../services/employee_scope.dart';
import '../services/shift_data_controller.dart';

/// What the scope sheet was closed with: an employee id, or null for everyone.
typedef ScopeChoice = ({String? employeeId});

/// Opens the "whose shifts" sheet and applies the choice to [data].
///
/// Planners and admins get every employee with a search field; a viewer's
/// scope is locked to their own shifts, with the whole roster as a read-only
/// alternative.
Future<void> showEmployeeScopeSheet(
  BuildContext context, {
  required ShiftDataController data,
  String? account,
}) async {
  final choice = await showModalBottomSheet<ScopeChoice>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => EmployeeScopeSheet(data: data, account: account),
  );
  if (choice != null) data.selectEmployee(choice.employeeId);
}

/// The body of [showEmployeeScopeSheet]. Pops a [ScopeChoice].
class EmployeeScopeSheet extends StatefulWidget {
  final ShiftDataController data;

  /// The signed-in account (e-mail or username), named in the hint shown
  /// when no employee record matches it.
  final String? account;

  const EmployeeScopeSheet({super.key, required this.data, this.account});

  @override
  State<EmployeeScopeSheet> createState() => _EmployeeScopeSheetState();
}

class _EmployeeScopeSheetState extends State<EmployeeScopeSheet> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _pick(String? id) => Navigator.of(context).pop((employeeId: id));

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final locked = data.scopeLocked;
    final own = data.ownEmployee;
    final selected = data.selectedEmployeeId;
    final others = locked
        ? const <Employee>[]
        : filterEmployees([
            for (final e in data.employees)
              if (e.id != own?.id) e,
          ], _query);
    final ownMatches = own != null && filterEmployees([own], _query).isNotEmpty;

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: locked ? 0.45 : 0.75,
      minChildSize: 0.3,
      maxChildSize: 0.95,
      builder: (context, controller) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              l10n.scopeSheetTitle,
              style: theme.textTheme.titleLarge,
            ),
          ),
          if (!locked)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                controller: _search,
                autofocus: false,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search),
                  hintText: l10n.scopeSearchHint,
                  border: const OutlineInputBorder(),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: MaterialLocalizations.of(
                            context,
                          ).deleteButtonTooltip,
                          icon: const Icon(Icons.clear),
                          onPressed: () => setState(() {
                            _search.clear();
                            _query = '';
                          }),
                        ),
                ),
                onChanged: (v) => setState(() => _query = v.trim()),
              ),
            ),
          Expanded(
            child: ListView(
              controller: controller,
              children: [
                if (data.noOwnRecord)
                  NoOwnRecordHint(account: widget.account, viewer: locked),
                if (own != null && ownMatches)
                  _tile(
                    context,
                    icon: Icons.person,
                    title: l10n.scopeMyShifts,
                    subtitle: own.name,
                    selected: selected == own.id,
                    onTap: () => _pick(own.id),
                  ),
                if (_query.isEmpty)
                  _tile(
                    context,
                    icon: Icons.groups_outlined,
                    title: locked ? l10n.scopeEveryone : l10n.allEmployees,
                    subtitle: locked
                        ? l10n.scopeEveryoneReadOnly
                        : l10n.scopeEveryoneAll,
                    trailing: locked
                        ? Icon(
                            Icons.visibility_outlined,
                            color: theme.colorScheme.outline,
                          )
                        : null,
                    selected: selected == null,
                    onTap: () => _pick(null),
                  ),
                if (!locked && others.isNotEmpty) const Divider(height: 1),
                for (final e in others)
                  _tile(
                    context,
                    icon: Icons.person_outline,
                    title: e.name,
                    subtitle: e.email.isEmpty ? null : e.email,
                    selected: selected == e.id,
                    onTap: () => _pick(e.id),
                  ),
                if (!locked &&
                    _query.isNotEmpty &&
                    others.isEmpty &&
                    !ownMatches)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      l10n.scopeNoMatches(_query),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.outline,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tile(
    BuildContext context, {
    required IconData icon,
    required String title,
    String? subtitle,
    Widget? trailing,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: subtitle == null
          ? null
          : Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      // A check, not only the tint, says which one is current.
      trailing: selected ? const Icon(Icons.check) : trailing,
      selected: selected,
      onTap: onTap,
    );
  }
}

/// Says that no employee record belongs to the signed-in account, and what to
/// do about it — instead of silently landing on the whole roster.
class NoOwnRecordHint extends StatelessWidget {
  final String? account;

  /// A viewer can only ask a planner; a planner can fix it themself.
  final bool viewer;

  /// Shown as a close button when set.
  final VoidCallback? onDismiss;

  const NoOwnRecordHint({
    super.key,
    this.account,
    required this.viewer,
    this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final who = account?.trim() ?? '';
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              Icons.person_search_outlined,
              color: scheme.onSecondaryContainer,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  who.isEmpty
                      ? l10n.scopeNoOwnRecordTitle
                      : l10n.scopeNoOwnRecordAccount(who),
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: scheme.onSecondaryContainer,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  viewer
                      ? l10n.scopeNoOwnRecordViewer
                      : l10n.scopeNoOwnRecordManager,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSecondaryContainer,
                  ),
                ),
              ],
            ),
          ),
          if (onDismiss != null)
            IconButton(
              tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
              icon: Icon(Icons.close, color: scheme.onSecondaryContainer),
              onPressed: onDismiss,
            )
          else
            const SizedBox(width: 8),
        ],
      ),
    );
  }
}
