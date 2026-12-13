import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/models.dart';

/// Whose roster the calendars show — the signed-in person's own employee
/// record, and what a role may pick instead.
///
/// The backend refuses a `shift-viewer`'s writes for anyone else, so offering
/// them a colleague only leads to confusing refusals in the wish sheet. A
/// viewer's scope is therefore their own shifts, with "everyone" as a
/// read-only look at the whole roster.

/// Roles that may act on behalf of other employees.
const _managingRoles = {'shift-planner', 'shift-admin'};

/// Whether [roles] are known and limit the user to their own data. Unknown
/// roles (basic auth, a token without realm roles) do not lock anything: the
/// server is the authority and still refuses what it must.
bool isViewerOnly(Set<String> roles) =>
    roles.isNotEmpty && roles.intersection(_managingRoles).isEmpty;

/// The signed-in user's own employee among [employees], or null when none can
/// be told apart.
///
/// Tried in order: the server's own match (`/self`), the employee id entered
/// in Settings, then an e-mail match against the token's e-mail claim. An id
/// that is not in [employees] does not count.
String? resolveOwnEmployeeId({
  required List<Employee> employees,
  UserInfo? self,
  String configuredId = '',
  String? email,
}) {
  bool known(String? id) =>
      id != null && id.isNotEmpty && employees.any((e) => e.id == id);

  if (known(self?.employeeId)) return self!.employeeId;
  final configured = configuredId.trim();
  if (known(configured)) return configured;

  final wanted = {
    for (final m in [email, self?.email, self?.preferredUsername])
      if (m != null && m.trim().isNotEmpty) m.trim().toLowerCase(),
  };
  if (wanted.isEmpty) return null;
  for (final e in employees) {
    if (wanted.contains(e.email.trim().toLowerCase())) return e.id;
  }
  return null;
}

/// [employees] whose name or e-mail contains every word of [query], ignoring
/// case. An empty query keeps everyone.
List<Employee> filterEmployees(List<Employee> employees, String query) {
  final words = query
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.isEmpty) return employees;
  return employees.where((e) {
    final hay = '${e.name} ${e.email}'.toLowerCase();
    return words.every(hay.contains);
  }).toList();
}

/// A stable key for "this user on this device", to remember their choice
/// under: the token subject, else the e-mail or username.
String? scopeUserKey({UserInfo? self, String? subject, String? email}) {
  for (final k in [
    self?.sub,
    subject,
    self?.email,
    email,
    self?.preferredUsername,
  ]) {
    if (k != null && k.trim().isNotEmpty) return k.trim();
  }
  return null;
}

/// Remembers per user what the calendars were scoped to, so a cold start
/// lands on the same view.
abstract class ScopeStore {
  /// Value stored under [key], or null when there is none.
  Future<String?> read(String key);

  /// Stores [value] under [key]; null removes it.
  Future<void> write(String key, String? value);
}

/// Stored scope value for "all employees" — any other value is an employee id.
const scopeEveryone = '*';

/// Keeps the values for the running process only, for tests and platforms
/// without a documents directory.
class MemoryScopeStore implements ScopeStore {
  final Map<String, String> values;
  MemoryScopeStore([Map<String, String>? initial]) : values = initial ?? {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

/// A small JSON file in the app documents directory, next to the settings.
/// Every failure is absorbed: forgetting a choice is a nuisance, not an error.
class FileScopeStore implements ScopeStore {
  Map<String, String>? _cache;

  Future<File?> _file() async {
    if (kIsWeb) return null;
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/shiftviewer_scope.json');
  }

  Future<Map<String, String>> _load() async {
    final cached = _cache;
    if (cached != null) return cached;
    final values = <String, String>{};
    try {
      final file = await _file();
      if (file != null && await file.exists()) {
        final json = jsonDecode(await file.readAsString());
        if (json is Map) {
          json.forEach((k, v) {
            if (v is String) values['$k'] = v;
          });
        }
      }
    } catch (e) {
      debugPrint('[scope] could not read the remembered scope: $e');
    }
    return _cache = values;
  }

  @override
  Future<String?> read(String key) async => (await _load())[key];

  @override
  Future<void> write(String key, String? value) async {
    final values = await _load();
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
    try {
      final file = await _file();
      await file?.writeAsString(jsonEncode(values));
    } catch (e) {
      debugPrint('[scope] could not remember the scope: $e');
    }
  }
}
