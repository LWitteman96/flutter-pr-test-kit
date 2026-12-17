// One heavy job at a time on the machine: flutter test, Xcode and Gradle
// builds, simulator setups. Several at once (parallel test suites, builds
// during a test, six booted simulators) can push a laptop into swap.
//
// The lock is the folder <state dir>/heavy.lock holding the holder's PID and a
// description. `test_env --with-heavy-lock -- <command>` takes the same lock
// for any command and sets TEST_ENV_HEAVY_LOCK for it, so a tool it starts
// (test_env itself) doesn't wait for its own parent.

import 'dart:io';

import 'package:path/path.dart' as p;

const heavyLockEnv = 'TEST_ENV_HEAVY_LOCK';

/// Runs [job] holding the heavy-job lock folder [lock], waiting up to [wait]
/// for whoever holds it. A lock whose process is gone is stale and taken over.
/// Throws a [StateError] when the wait runs out.
Future<T> withHeavyLock<T>(
  Directory lock,
  String what,
  Future<T> Function() job, {
  Duration wait = const Duration(minutes: 30),
  void Function(String message)? log,
  Map<String, String>? environment,
}) async {
  if ((environment ?? Platform.environment)[heavyLockEnv] != null) {
    return job();
  }
  lock.parent.createSync(recursive: true);
  final deadline = DateTime.now().add(wait);
  var reported = false;
  while (true) {
    // mkdir fails when the folder exists: that is the atomic step (Dart's
    // createSync doesn't fail there).
    if (Process.runSync('mkdir', [lock.path]).exitCode == 0) break;
    if (!lock.existsSync()) continue;
    var holder = _holder(lock);
    if (holder.pid == null) {
      // Just created by someone else: give them a moment to write the PID.
      await Future<void>.delayed(const Duration(seconds: 1));
      holder = _holder(lock);
    }
    if (holder.pid == null || !_alive(holder.pid!)) {
      log?.call('Taking over a stale heavy-job lock (${holder.what})');
      lock.deleteSync(recursive: true);
      continue;
    }
    if (DateTime.now().isAfter(deadline)) {
      throw StateError(
        'Another heavy job is still running after '
        '${wait.inMinutes} min: ${holder.what} (PID ${holder.pid}). '
        'Lock: ${lock.path}',
      );
    }
    if (!reported) {
      log?.call(
        'Waiting for another heavy job: ${holder.what} '
        '(PID ${holder.pid})',
      );
      reported = true;
    }
    await Future<void>.delayed(const Duration(seconds: 10));
  }
  File(p.join(lock.path, 'pid')).writeAsStringSync('$pid\n');
  File(p.join(lock.path, 'what')).writeAsStringSync('$what\n');
  // Ctrl-C ends the process without running finally: release the lock first.
  final interrupt = ProcessSignal.sigint.watch().listen((_) {
    if (lock.existsSync()) lock.deleteSync(recursive: true);
    exit(130);
  });
  try {
    return await job();
  } finally {
    await interrupt.cancel();
    if (lock.existsSync()) lock.deleteSync(recursive: true);
  }
}

({int? pid, String what}) _holder(Directory lock) {
  String read(String name) {
    final file = File(p.join(lock.path, name));
    return file.existsSync() ? file.readAsStringSync().trim() : '';
  }

  final what = read('what');
  return (pid: int.tryParse(read('pid')), what: what.isEmpty ? '?' : what);
}

bool _alive(int pid) => Process.runSync('kill', ['-0', '$pid']).exitCode == 0;
