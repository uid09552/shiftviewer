// The language preference is persisted like the rest of the settings, and maps
// to the locale MaterialApp renders in.

import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:shiftviewer/services/app_settings.dart';

void main() {
  test('language preference survives a JSON round trip', () {
    const settings = AppSettings(languageCode: 'de');
    final restored = AppSettings.fromJson(settings.toJson());
    expect(restored.languageCode, 'de');
    expect(restored.locale, const Locale('de'));
  });

  test('an unset or unknown language falls back to the device locale', () {
    expect(const AppSettings().locale, isNull);
    expect(const AppSettings(languageCode: 'fr').locale, isNull);
  });

  test('settings written before the language existed still load', () {
    final legacy = const AppSettings().toJson()..remove('languageCode');
    expect(AppSettings.fromJson(legacy).languageCode, '');
  });

  test('swipe navigation is on by default and survives a JSON round trip', () {
    expect(const AppSettings().swipeNavigation, isTrue);
    final off = const AppSettings(swipeNavigation: false);
    expect(AppSettings.fromJson(off.toJson()).swipeNavigation, isFalse);
    final legacy = const AppSettings().toJson()..remove('swipeNavigation');
    expect(AppSettings.fromJson(legacy).swipeNavigation, isTrue);
  });

  test('offline_access is requested by default', () {
    expect(const AppSettings().scopeList, contains('offline_access'));
    expect(AppSettings.initial().scopeList, contains('offline_access'));
  });

  test('settings written before offline_access gain it on load', () {
    final legacy = const AppSettings().toJson()
      ..['oidcScopes'] = 'openid profile email shift-org';
    expect(AppSettings.fromJson(legacy).scopeList, [
      'openid',
      'profile',
      'email',
      'shift-org',
      'offline_access',
    ]);
  });

  test('a scope set that already has offline_access is left alone', () {
    final stored = const AppSettings().toJson()
      ..['oidcScopes'] = 'offline_access openid';
    expect(AppSettings.fromJson(stored).oidcScopes, 'offline_access openid');
  });

  test('sign-out endpoints and post-logout redirect follow the settings', () {
    const native = AppSettings(
      oidcIssuer: 'https://idp.test/auth/realms/shift/',
      oidcRedirectUri: 'org.khmhmh.shiftviewer:/oauth2redirect',
    );
    expect(native.revocationEndpoint,
        'https://idp.test/auth/realms/shift/protocol/openid-connect/revoke');
    expect(native.postLogoutRedirectUri, 'org.khmhmh.shiftviewer:/logout');

    const web = AppSettings(
      oidcRedirectUri: 'http://localhost:8900/auth/callback',
    );
    expect(web.postLogoutRedirectUri, 'http://localhost:8900/');
  });

  test('a fresh install points at no server', () {
    expect(AppSettings.initial().isConfigured, isFalse);
    expect(const AppSettings().isConfigured, isFalse);
  });

  test('the issuer is derived from the API base when left empty', () {
    const s = AppSettings(baseUrl: 'https://idp.test:8443/api/v1');
    expect(s.effectiveIssuer, 'https://idp.test:8443/auth/realms/shift');
    expect(s.tokenEndpoint,
        'https://idp.test:8443/auth/realms/shift/protocol/openid-connect/token');
    const explicit = AppSettings(
      baseUrl: 'https://idp.test/api/v1',
      oidcIssuer: 'https://sso.test/realms/x',
    );
    expect(explicit.effectiveIssuer, 'https://sso.test/realms/x');
    expect(AppSettings.issuerFromBase('nonsense'), '');
  });
}
