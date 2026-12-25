import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../l10n/l10n_helpers.dart';
import '../../services/api_client.dart';
import '../../services/requests_api.dart';
import '../../services/shift_data_controller.dart';
import '../admin/admin_common.dart';

/// Shared plumbing of the screens under "Requests".
mixin RequestsApiState<T extends StatefulWidget> on State<T> {
  RequestsApi? _api;
  RequestsApi get api =>
      _api ??= RequestsApi(context.read<ShiftDataController>().createClient());

  bool loading = true;
  Object? error;

  /// The backend answered 404: it does not have this feature.
  bool unavailable = false;

  /// A write is on its way, so buttons hold still.
  bool busy = false;

  /// Fetches what the screen shows and stores it in its fields.
  Future<void> fetch();

  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload() async {
    setState(() {
      loading = true;
      error = null;
      unavailable = false;
    });
    try {
      await fetch();
    } on ApiException catch (e) {
      if (e.statusCode == 404) {
        unavailable = true;
      } else {
        error = e;
      }
    } catch (e) {
      error = e;
    }
    if (mounted) setState(() => loading = false);
  }

  /// Runs a write, reports how it went and reloads. Returns whether it went
  /// through.
  Future<bool> act(Future<void> Function() write, {String? done}) async {
    if (busy) return false;
    setState(() => busy = true);
    var ok = false;
    try {
      await write();
      ok = true;
      if (mounted && done != null) showAdminMessage(context, done);
    } catch (e) {
      if (mounted) showAdminError(context, e);
    }
    if (!mounted) return ok;
    setState(() => busy = false);
    // Also after a refusal: it usually means the list is out of date.
    await reload();
    return ok;
  }

  Widget body(Widget Function() builder) => unavailable && !loading
      ? AdminEmpty(context.l10n.reqUnavailable, icon: Icons.cloud_off_outlined)
      : AdminLoadState(
          loading: loading,
          error: error,
          onRetry: reload,
          builder: builder,
        );

  @override
  void dispose() {
    _api?.close();
    super.dispose();
  }
}

String shortDay(BuildContext context, DateTime d) =>
    DateFormat.MMMEd(context.dateLocale).format(d);

/// A state as a small labelled chip.
class StatusChip extends StatelessWidget {
  final String label;
  final bool waiting;
  const StatusChip(this.label, {super.key, this.waiting = false});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Chip(
      visualDensity: VisualDensity.compact,
      backgroundColor: waiting ? scheme.tertiaryContainer : null,
      label: Text(label),
    );
  }
}

/// A card with a heading, some lines and a row of actions.
class RequestCard extends StatelessWidget {
  final List<Widget> children;
  final List<Widget> actions;
  const RequestCard({
    super.key,
    required this.children,
    this.actions = const [],
  });

  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...children,
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 8),
            OverflowBar(
              alignment: MainAxisAlignment.end,
              overflowAlignment: OverflowBarAlignment.end,
              spacing: 8,
              overflowSpacing: 4,
              children: actions,
            ),
          ],
        ],
      ),
    ),
  );
}

/// Asks for an optional comment on a decision; null when dismissed.
Future<String?> askComment(BuildContext context, String title) =>
    showDialog<String>(context: context, builder: (_) => _CommentDialog(title));

class _CommentDialog extends StatefulWidget {
  final String title;
  const _CommentDialog(this.title);

  @override
  State<_CommentDialog> createState() => _CommentDialogState();
}

class _CommentDialogState extends State<_CommentDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        maxLines: 3,
        minLines: 1,
        decoration: InputDecoration(labelText: l10n.reqCommentLabel),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: Text(l10n.reqConfirm),
        ),
      ],
    );
  }
}
