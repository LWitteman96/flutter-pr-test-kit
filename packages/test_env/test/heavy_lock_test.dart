import 'dart:io';

import 'package:test/test.dart';
import 'package:path/path.dart' as p;

import 'package:test_env/src/heavy_lock.dart';

// Not Platform.environment: under --with-heavy-lock it says the lock is
// already held.
Future<T> _lock<T>(
  String appRoot,
  String what,
  Future<T> Function() job, {
  Duration wait = const Duration(minutes: 30),
  void Function(String)? log,
}) => withHeavyLock(
  Directory(p.join(appRoot, 'heavy.lock')),
  what,
  job,
  wait: wait,
  log: log,
  environment: const {},
);

void main() {
  late Directory appRoot;
  late Directory lock;

  setUp(() {
    appRoot = Directory.systemTemp.createTempSync('heavy_lock_test');
    lock = Directory(p.join(appRoot.path, 'heavy.lock'));
  });
  tearDown(() => appRoot.deleteSync(recursive: true));

  void holdLock(int pid) {
    lock.createSync(recursive: true);
    File(p.join(lock.path, 'pid')).writeAsStringSync('$pid');
    File(p.join(lock.path, 'what')).writeAsStringSync('flutter test');
  }

  test('holds the lock during the job and releases it after', () async {
    final during = await _lock(
      appRoot.path,
      'job',
      () async => lock.existsSync(),
    );

    expect(during, isTrue);
    expect(lock.existsSync(), isFalse);
  });

  test('releases the lock when the job throws', () async {
    await expectLater(
      _lock(appRoot.path, 'job', () async => throw StateError('x')),
      throwsStateError,
    );

    expect(lock.existsSync(), isFalse);
  });

  test('takes over a lock whose process is gone', () async {
    final dead = await Process.start('true', const []);
    await dead.exitCode;
    holdLock(dead.pid);
    final messages = <String>[];

    final ran = await _lock(
      appRoot.path,
      'job',
      () async => true,
      log: messages.add,
    );

    expect(ran, isTrue);
    expect(messages.single, contains('stale'));
  });

  test('gives up when a live process keeps the lock', () async {
    holdLock(pid); // This test process: alive.

    await expectLater(
      _lock(appRoot.path, 'job', () async => true, wait: Duration.zero),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('flutter test'),
        ),
      ),
    );
    expect(lock.existsSync(), isTrue);
  });
}
