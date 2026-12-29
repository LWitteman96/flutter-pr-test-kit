// Debug-only sign-in as a seeded test account, for the flutter-pr-test-kit.
//
// test_env tells the app which account to use in one of two ways:
// - simulators: it writes the account name to a `dev_login` file in the app's
//   temp folder before launch, so every simulator shares one build;
// - phones: it passes `--dart-define=DEV_LOGIN=<account>`.
//
// Call `devLoginAccount()` and `signInAsSeededAccount()` from the debug or dev
// entry point ONLY (for example lib/main_dev.dart), never from a release or
// production entry point. Add a test that proves release builds can't reach it:
// kDebugMode is always true in tests, so pass `debug: false` and a fake
// `signIn`, and expect no sign-in.
//
// Adapt `_signIn` to your auth client, and `seededAccounts` to your seed.

import 'dart:io';

import 'package:flutter/foundation.dart';

const _devLoginDefine = String.fromEnvironment('DEV_LOGIN');

/// Seeded accounts: name -> email. All share [seededPassword]. Keep in sync
/// with the seed and with `accounts:` in test_env.yaml.
const seededAccounts = <String, String>{
  'alice': 'alice@example.test',
  'bob': 'bob@example.test',
  'moderator': 'moderator@example.test',
  'admin': 'admin@example.test',
};

/// Local test data only. Never a real password.
const seededPassword = 'password123';

/// The account to sign in as, or '' for none. The define wins; otherwise the
/// `dev_login` file is read once and deleted, so a later normal launch starts
/// the way the user left it.
/// [debug] and [define] exist for tests only.
String devLoginAccount({
  bool debug = kDebugMode,
  String define = _devLoginDefine,
}) {
  if (!debug) return '';
  if (define.isNotEmpty || kIsWeb) return define;
  final file = File('${Directory.systemTemp.path}/dev_login');
  try {
    if (!file.existsSync()) return '';
    final name = file.readAsStringSync().trim();
    file.deleteSync();
    return name;
  } on FileSystemException {
    return '';
  }
}

/// Signs in as [name]. Never throws: on failure the app starts signed out, as
/// it would without DEV_LOGIN. [debug] and [signIn] exist for tests only.
Future<void> signInAsSeededAccount(
  String name, {
  bool debug = kDebugMode,
  Future<void> Function(String email, String password) signIn = _signIn,
}) async {
  if (!debug || name.isEmpty) return;
  final email = seededAccounts[name];
  if (email == null) {
    debugPrint('DEV_LOGIN=$name is not a seeded account '
        '(${seededAccounts.keys.join(', ')})');
    return;
  }
  try {
    await signIn(email, seededPassword);
    debugPrint('DEV_LOGIN: signed in as $name');
  } catch (error) {
    debugPrint('DEV_LOGIN: could not sign in as $name. Is the local backend '
        'reset with the seed? $error');
  }
}

Future<void> _signIn(String email, String password) async {
  // Replace with your auth client, for example with Supabase:
  //   final auth = Supabase.instance.client.auth;
  //   if (auth.currentUser?.email == email) return;
  //   if (auth.currentSession != null) await auth.signOut();
  //   await auth.signInWithPassword(email: email, password: password);
  throw UnimplementedError('Wire _signIn to your auth client');
}
