import 'package:intl/intl.dart';

import '../models/request_models.dart';
import 'api_client.dart';

/// Shift swaps, leave requests, open shifts and standing availability.
///
/// Wraps a [ShiftApiClient] like `AdminApi` does; the server enforces who may
/// do what, the app only hides what it would refuse.
class RequestsApi {
  final ShiftApiClient client;
  RequestsApi(this.client);

  static final DateFormat _fmt = DateFormat('yyyy-MM-dd');
  static String day(DateTime d) => _fmt.format(d);

  void close() => client.close();

  Future<List<T>> _list<T>(
    String path,
    T Function(Map<String, dynamic>) f, [
    Map<String, String>? query,
  ]) async {
    final data = await client.getJson(path, query);
    final list = data is List
        ? data
        : data is Map && data['data'] is List
        ? data['data'] as List
        : const [];
    return [
      for (final e in list)
        if (e is Map<String, dynamic>) f(e),
    ];
  }

  Future<int> _count(String path) async {
    final data = await client.getJson(path);
    return data is Map && data['count'] is num
        ? (data['count'] as num).toInt()
        : 0;
  }

  // ── Shift swaps ─────────────────────────────────────────────────────────

  Future<List<ShiftSwap>> swaps() => _list('/shift-swaps', ShiftSwap.fromJson);

  /// A planner's read carries the rule warnings of the exchange.
  Future<ShiftSwap> swap(String id) async => ShiftSwap.fromJson(
    await client.getJson('/shift-swaps/$id') as Map<String, dynamic>,
  );

  Future<int> pendingSwapCount() => _count('/shift-swaps/pending-count');

  Future<void> requestSwap({
    required String requesterId,
    required DateTime requesterDate,
    required String colleagueId,
    required DateTime colleagueDate,
  }) => client.sendJson('POST', '/shift-swaps', {
    'requester_id': requesterId,
    'requester_date': day(requesterDate),
    'colleague_id': colleagueId,
    'colleague_date': day(colleagueDate),
  });

  /// [action] is `accept`, `decline`, `cancel`, `approve` or `reject`.
  Future<void> swapAction(String id, String action, {String? changeReason}) =>
      client.sendJson(
        'POST',
        '/shift-swaps/$id/$action',
        null,
        null,
        changeReason,
      );

  // ── Leave ───────────────────────────────────────────────────────────────

  Future<List<LeaveRequest>> leaveRequests() =>
      _list('/leave-requests', LeaveRequest.fromJson);

  /// While pending, the single read carries the limit warnings.
  Future<LeaveRequest> leaveRequest(String id) async => LeaveRequest.fromJson(
    await client.getJson('/leave-requests/$id') as Map<String, dynamic>,
  );

  Future<int> pendingLeaveCount() => _count('/leave-requests/pending-count');

  Future<LeaveRequest?> requestLeave({
    required String employeeId,
    required DateTime start,
    required DateTime end,
    String? note,
  }) async {
    final data = await client.sendJson('POST', '/leave-requests', {
      'employee_id': employeeId,
      'start_date': day(start),
      'end_date': day(end),
      if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
    });
    return data is Map<String, dynamic> ? LeaveRequest.fromJson(data) : null;
  }

  /// [action] is `cancel`, `approve`, `reject` or `revoke`.
  Future<void> leaveAction(
    String id,
    String action, {
    String? comment,
    String? changeReason,
  }) => client.sendJson(
    'POST',
    '/leave-requests/$id/$action',
    action == 'cancel'
        ? null
        : {
            if (comment != null && comment.trim().isNotEmpty)
              'comment': comment.trim(),
          },
    null,
    changeReason,
  );

  Future<List<LeaveBlackout>> blackouts() =>
      _list('/leave-blackouts', LeaveBlackout.fromJson);

  Future<void> addBlackout(DateTime start, DateTime end, String reason) =>
      client.sendJson('POST', '/leave-blackouts', {
        'start_date': day(start),
        'end_date': day(end),
        if (reason.trim().isNotEmpty) 'reason': reason.trim(),
      });

  Future<void> deleteBlackout(String id) =>
      client.sendJson('DELETE', '/leave-blackouts/$id');

  Future<List<LeaveLimit>> leaveLimits() =>
      _list('/leave-limits', LeaveLimit.fromJson);

  /// Replaces all limits.
  Future<void> saveLeaveLimits(List<LeaveLimit> limits) =>
      client.sendJson('PUT', '/leave-limits', {
        'limits': [for (final l in limits) l.toJson()],
      });

  // ── Open shifts ─────────────────────────────────────────────────────────

  Future<List<OpenShift>> openShifts() =>
      _list('/open-shifts', OpenShift.fromJson);

  Future<int> openShiftCount() => _count('/open-shifts/count');

  /// At most 92 days.
  Future<List<OpenShiftGap>> openShiftGaps(DateTime from, DateTime to) => _list(
    '/open-shifts/gaps',
    OpenShiftGap.fromJson,
    {'from': day(from), 'to': day(to)},
  );

  Future<List<SlotCandidate>> slotCandidates(OpenShift slot) =>
      _list('/open-shifts/candidates', SlotCandidate.fromJson, {
        'date': day(slot.date),
        'shift_id': slot.shiftId,
        'workstation_id': ?slot.workstationId,
      });

  Future<void> offerShift({
    required DateTime date,
    required String shiftId,
    String? workstationId,
    String? note,
  }) => client.sendJson('POST', '/open-shifts', {
    'date': day(date),
    'shift_id': shiftId,
    'workstation_id': ?workstationId,
    if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
  });

  /// [action] is `volunteer`, `withdraw` or `close`.
  Future<void> openShiftAction(String id, String action) =>
      client.sendJson('POST', '/open-shifts/$id/$action');

  Future<void> assignOpenShift(
    String id,
    String employeeId, {
    String? changeReason,
  }) => client.sendJson(
    'POST',
    '/open-shifts/$id/assign',
    {'employee_id': employeeId},
    null,
    changeReason,
  );

  // ── Profile ─────────────────────────────────────────────────────────────

  Future<List<AvailabilityRule>> availabilityRules(String employeeId) => _list(
    '/employees/$employeeId/availability-rules',
    AvailabilityRule.fromJson,
  );
}
