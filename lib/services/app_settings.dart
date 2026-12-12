import 'dart:convert';
import 'dart:io';

import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'secret_store.dart';

/// User-configurable connection + login settings for the shift API.
@immutable
class AppSettings {
  /// Custom URI scheme for the native OIDC redirect (must match the Android
  /// `appAuthRedirectScheme` manifest placeholder and the Keycloak client).
  static const nativeRedirectScheme = 'org.khmhmh.shiftviewer';
  static const nativeRedirectUri = '$nativeRedirectScheme:/oauth2redirect';

  /// Web redirect used when the app is not served from a browser origin
  /// (tests); the web build derives it from the origin it is served from, see
  /// [defaultWebRedirectUri].
  static const webRedirectUri = 'http://localhost:8900/auth/callback';

  /// Backend/IdP defaults for white-label builds, set at build time with
  /// `--dart-define=SHIFT_API_BASE=https://host/api/v1` (and optionally
  /// `SHIFT_OIDC_ISSUER`). Empty by default: a fresh install talks to no
  /// server until the user enters one.
  static const defaultApiBase = String.fromEnvironment('SHIFT_API_BASE');
  static const defaultIssuer = String.fromEnvironment('SHIFT_OIDC_ISSUER');

  /// Web redirect relative to the origin the app is served from.
  static String get defaultWebRedirectUri =>
      kIsWeb ? '${Uri.base.origin}/auth/callback' : webRedirectUri;

  /// Guesses the OIDC issuer from an API base such as
  /// `https://host/api/v1` -> `https://host/auth/realms/shift` (the gateway
  /// layout). Empty when [baseUrl] is not a URL.
  static String issuerFromBase(String baseUrl) {
    final uri = Uri.tryParse(baseUrl.trim());
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return '';
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: '/auth/realms/shift',
    ).toString();
  }

  /// Default OAuth scopes: the standard OIDC set, the backend's `shift-org`
  /// scope, and `offline_access` so Keycloak issues an offline refresh token —
  /// a session then survives the SSO session timeout instead of ending with it.
  static const defaultScopes = 'openid profile email shift-org offline_access';

  /// Base URL of the API, e.g. `http://localhost/api/v1`.
  final String baseUrl;

  /// Username for HTTP basic auth (optional).
  final String username;

  /// Password for HTTP basic auth (optional).
  final String password;

  /// Bearer / OIDC access token (optional). Takes precedence over basic auth.
  final String bearerToken;

  /// Employee whose roster is displayed in the calendar (optional).
  final String employeeId;

  // ---- OIDC / PKCE login ----

  /// OIDC issuer (realm) URL, e.g. `http://localhost/auth/realms/shift`.
  final String oidcIssuer;

  /// OAuth client id. Public PKCE client for this app.
  final String oidcClientId;

  /// Redirect URI registered in Keycloak for this app.
  final String oidcRedirectUri;

  /// Space-separated OAuth scopes. Not shown in the UI; see [defaultScopes].
  final String oidcScopes;

  // ---- Appearance ----

  /// UI language as an ISO code (`en`, `de`), or empty to follow the device
  /// locale. Codes outside [supportedLanguageCodes] fall back to the device.
  final String languageCode;

  /// Languages the app ships translations for.
  static const supportedLanguageCodes = ['en', 'de'];

  /// Whether swiping sideways on the day/week/month views steps to the
  /// previous/next day, week or month.
  final bool swipeNavigation;

  const AppSettings({
    this.baseUrl = defaultApiBase,
    this.username = '',
    this.password = '',
    this.bearerToken = '',
    this.employeeId = '',
    this.oidcIssuer = defaultIssuer,
    this.oidcClientId = 'shift-app',
    this.oidcRedirectUri = nativeRedirectUri,
    this.oidcScopes = defaultScopes,
    this.languageCode = '',
    this.swipeNavigation = true,
  });

  /// First-run defaults. Backend + IdP are served over HTTPS at
  /// [defaultIssuer]/[defaultApiBase]; the redirect is a custom scheme on
  /// native and an HTTP loopback callback on web.
  factory AppSettings.initial() {
    return AppSettings(
      baseUrl: defaultApiBase,
      oidcIssuer: defaultIssuer,
      oidcClientId: 'shift-app',
      oidcRedirectUri: kIsWeb ? defaultWebRedirectUri : nativeRedirectUri,
      oidcScopes: defaultScopes,
    );
  }

  bool get isConfigured => baseUrl.trim().isNotEmpty;

  /// Whether enough is set to attempt an OIDC login.
  bool get isOidcConfigured =>
      _issuerBase().isNotEmpty &&
      oidcClientId.trim().isNotEmpty &&
      oidcRedirectUri.trim().isNotEmpty;

  /// The locale to render in, or null to follow the device.
  Locale? get locale => supportedLanguageCodes.contains(languageCode)
      ? Locale(languageCode)
      : null;

  List<String> get scopeList =>
      oidcScopes.split(' ').where((s) => s.trim().isNotEmpty).toList();

  String get authorizationEndpoint =>
      '${_issuerBase()}/protocol/openid-connect/auth';
  String get tokenEndpoint => '${_issuerBase()}/protocol/openid-connect/token';
  String get endSessionEndpoint =>
      '${_issuerBase()}/protocol/openid-connect/logout';
  String get revocationEndpoint =>
      '${_issuerBase()}/protocol/openid-connect/revoke';

  /// Where the identity provider sends the browser after ending its session.
  /// It has to be registered in Keycloak under the client's *Valid post logout
  /// redirect URIs*. Native apps reuse the login redirect's custom scheme; the
  /// web build returns to the root of the origin it is served from.
  String get postLogoutRedirectUri {
    final redirect = Uri.tryParse(oidcRedirectUri.trim());
    if (redirect == null || redirect.scheme.isEmpty) return '';
    if (redirect.scheme == 'http' || redirect.scheme == 'https') {
      return Uri(
        scheme: redirect.scheme,
        host: redirect.host,
        port: redirect.hasPort ? redirect.port : null,
        path: '/',
      ).toString();
    }
    return '${redirect.scheme}:/logout';
  }

  /// The configured issuer, else one derived from [baseUrl].
  String get effectiveIssuer => oidcIssuer.trim().isNotEmpty
      ? oidcIssuer.trim()
      : issuerFromBase(baseUrl);

  String _issuerBase() => effectiveIssuer.replaceAll(RegExp(r'/+$'), '');

  AppSettings copyWith({
    String? baseUrl,
    String? username,
    String? password,
    String? bearerToken,
    String? employeeId,
    String? oidcIssuer,
    String? oidcClientId,
    String? oidcRedirectUri,
    String? oidcScopes,
    String? languageCode,
    bool? swipeNavigation,
  }) {
    return AppSettings(
      baseUrl: baseUrl ?? this.baseUrl,
      username: username ?? this.username,
      password: password ?? this.password,
      bearerToken: bearerToken ?? this.bearerToken,
      employeeId: employeeId ?? this.employeeId,
      oidcIssuer: oidcIssuer ?? this.oidcIssuer,
      oidcClientId: oidcClientId ?? this.oidcClientId,
      oidcRedirectUri: oidcRedirectUri ?? this.oidcRedirectUri,
      oidcScopes: oidcScopes ?? this.oidcScopes,
      languageCode: languageCode ?? this.languageCode,
      swipeNavigation: swipeNavigation ?? this.swipeNavigation,
    );
  }

  Map<String, dynamic> toJson() => {
        'baseUrl': baseUrl,
        'username': username,
        'password': password,
        'bearerToken': bearerToken,
        'employeeId': employeeId,
        'oidcIssuer': oidcIssuer,
        'oidcClientId': oidcClientId,
        'oidcRedirectUri': oidcRedirectUri,
        'oidcScopes': oidcScopes,
        'languageCode': languageCode,
        'swipeNavigation': swipeNavigation,
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final def = AppSettings.initial();
    return AppSettings(
      baseUrl: json['baseUrl'] as String? ?? def.baseUrl,
      username: json['username'] as String? ?? '',
      password: json['password'] as String? ?? '',
      bearerToken: json['bearerToken'] as String? ?? '',
      employeeId: json['employeeId'] as String? ?? '',
      oidcIssuer: json['oidcIssuer'] as String? ?? def.oidcIssuer,
      oidcClientId: json['oidcClientId'] as String? ?? def.oidcClientId,
      oidcRedirectUri: json['oidcRedirectUri'] as String? ?? def.oidcRedirectUri,
      oidcScopes: _withOfflineAccess(json['oidcScopes'] as String?, def),
      languageCode: json['languageCode'] as String? ?? '',
      swipeNavigation: json['swipeNavigation'] as bool? ?? true,
    );
  }

  /// Scopes are persisted but never editable in the UI, so a settings file
  /// written before `offline_access` was added would otherwise pin the app to
  /// the old scope set forever. Add it back on read.
  static String _withOfflineAccess(String? stored, AppSettings def) {
    final scopes = stored?.trim();
    if (scopes == null || scopes.isEmpty) return def.oidcScopes;
    if (scopes.split(' ').contains('offline_access')) return scopes;
    return '$scopes offline_access';
  }
}

/// Holds [AppSettings] in memory and persists them to a JSON file in the app
/// documents directory. Notifies listeners on change so the UI can rebuild.
///
/// The manual password and bearer token are credentials, so they are kept in
/// the platform keystore ([SecretStore]) and left out of the JSON file;
/// values an older version wrote into the file are moved on first load.
class SettingsController extends ChangeNotifier {
  SettingsController({SecretStore? secrets, AppSettings? initial})
      : _secrets = secrets,
        _settings = initial ?? AppSettings.initial();

  static const _kPassword = 'settings_password';
  static const _kBearer = 'settings_bearer_token';

  SecretStore? _secrets;
  SecretStore get _secretStore => _secrets ??= PlatformSecretStore();

  AppSettings _settings;
  bool _loaded = false;

  AppSettings get settings => _settings;
  bool get isLoaded => _loaded;

  Future<File> _settingsFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/shiftviewer_settings.json');
  }

  Future<void> load() async {
    try {
      final file = await _settingsFile();
      if (await file.exists()) {
        final data = jsonDecode(await file.readAsString());
        final json = data as Map<String, dynamic>;
        _settings = AppSettings.fromJson(json);
        _settings = await _withSecrets(_settings, json);
      }
    } catch (e) {
      debugPrint('Failed to load settings: $e');
    } finally {
      _loaded = true;
      notifyListeners();
    }
  }

  Future<void> save(AppSettings settings) async {
    _settings = settings;
    notifyListeners();
    try {
      final json = settings.toJson();
      // A credential stays in the file only if the keystore refused it, so
      // that it is not lost; otherwise the file carries no secrets.
      if (await _storeSecret(_kPassword, settings.password)) {
        json.remove('password');
      }
      if (await _storeSecret(_kBearer, settings.bearerToken)) {
        json.remove('bearerToken');
      }
      final file = await _settingsFile();
      await file.writeAsString(jsonEncode(json));
    } catch (e) {
      debugPrint('Failed to save settings: $e');
    }
  }

  /// Fills in the password and bearer token from the keystore, and moves any
  /// still sitting in the settings file (written by an older version) there.
  Future<AppSettings> _withSecrets(
    AppSettings loaded,
    Map<String, dynamic> json,
  ) async {
    var password = await _readSecret(_kPassword);
    var bearer = await _readSecret(_kBearer);
    var migrated = false;
    if (password == null && loaded.password.isNotEmpty) {
      migrated |= await _storeSecret(_kPassword, loaded.password);
      password = loaded.password;
    }
    if (bearer == null && loaded.bearerToken.isNotEmpty) {
      migrated |= await _storeSecret(_kBearer, loaded.bearerToken);
      bearer = loaded.bearerToken;
    }
    final result = loaded.copyWith(
      password: password ?? loaded.password,
      bearerToken: bearer ?? loaded.bearerToken,
    );
    if (migrated) {
      // Rewrite the file without the secrets that now live in the keystore.
      await save(result);
    }
    return result;
  }

  Future<String?> _readSecret(String key) async {
    if (kIsWeb) return null;
    try {
      final value = await _secretStore.read(key);
      return (value == null || value.isEmpty) ? null : value;
    } catch (e) {
      debugPrint('Failed to read $key from the keystore: $e');
      return null;
    }
  }

  /// Stores (or, when empty, removes) [value]; false if the keystore failed.
  Future<bool> _storeSecret(String key, String value) async {
    // The web build keeps no settings file either, so nothing is persisted.
    if (kIsWeb) return false;
    try {
      if (value.isEmpty) {
        await _secretStore.delete(key);
      } else {
        await _secretStore.write(key, value);
      }
      return true;
    } catch (e) {
      debugPrint('Failed to store $key in the keystore: $e');
      return false;
    }
  }
}
