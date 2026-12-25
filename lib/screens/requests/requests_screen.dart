import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/l10n_helpers.dart';
import '../../services/shift_data_controller.dart';
import 'leave_screen.dart';
import 'open_shifts_screen.dart';
import 'profile_screen.dart';
import 'swaps_screen.dart';

/// The way to swaps, leave, open shifts and one's own profile.
class RequestsScreen extends StatelessWidget {
  final bool planner;
  const RequestsScreen({super.key, required this.planner});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final data = context.watch<ShiftDataController>();
    final counts = data.requestCounts;

    Widget entry(
      IconData icon,
      String title,
      Widget Function() screen, [
      int? count,
    ]) => ListTile(
      leading: Icon(icon),
      title: Text(title),
      trailing: count != null && count > 0
          ? Badge.count(count: count)
          : const Icon(Icons.chevron_right),
      onTap: () async {
        await Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => screen()));
        await data.refreshRequestCounts(planner: planner);
      },
    );

    return Scaffold(
      appBar: AppBar(title: Text(l10n.reqTitle)),
      body: ListView(
        children: [
          entry(
            Icons.swap_horiz,
            l10n.swapTitle,
            () => SwapsScreen(planner: planner),
            counts.swaps,
          ),
          entry(
            Icons.beach_access_outlined,
            l10n.leaveTitle,
            () => LeaveScreen(planner: planner),
            counts.leave,
          ),
          entry(
            Icons.work_outline,
            l10n.openTitle,
            () => OpenShiftsScreen(planner: planner),
            counts.openShifts,
          ),
          entry(
            Icons.badge_outlined,
            l10n.profileTitle,
            () => ProfileScreen(planner: planner),
          ),
        ],
      ),
    );
  }
}
