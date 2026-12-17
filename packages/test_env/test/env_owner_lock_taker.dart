// A taker for the racing test in env_owner_lock_test.dart, run as its own
// process (the lock is per process): `dart env_owner_lock_taker.dart <dir>
// <i>`. It waits for <dir>/go, takes <dir>/test_env/owner.json as T-18<i>
// and prints `took` or `held`.
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:test_env/src/env_owner_lock.dart';

Future<void> main(List<String> args) async {
  final [dir, i] = args;
  // Wait for the others, so the takers really run at the same moment.
  File(p.join(dir, 'ready.$i')).createSync();
  while (!File(p.join(dir, 'go')).existsSync()) {
    sleep(const Duration(milliseconds: 1));
  }
  // pid 100 (T-176's session) is gone; every taker's own session is alive.
  try {
    await EnvOwnerLock(
      File(p.join(dir, 'test_env', 'owner.json')),
      isAlive: (pid) => pid != 100,
    ).take('T-18$i', pid: 1000 + int.parse(i));
    stdout.write('took');
  } on EnvLockHeld {
    stdout.write('held');
  }
}
