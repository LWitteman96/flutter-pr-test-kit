import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:path/path.dart' as p;

import 'package:test_env/src/env_owner_lock.dart';

void main() {
  late Directory dir;
  late File file;
  late DateTime now;
  late Set<int> alive;

  EnvOwnerLock lock({Duration poll = const Duration(milliseconds: 10)}) =>
      EnvOwnerLock(
        file,
        pollInterval: poll,
        isAlive: alive.contains,
        clock: () => now,
      );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('env_owner_lock_test');
    file = File(p.join(dir.path, 'test_env', 'owner.json'));
    now = DateTime(2026, 11, 11, 14);
    alive = {100, 200};
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<EnvOwner> takeAs176() => lock().take(
    'T-176',
    pr: 176,
    pid: 100,
    holds: const ['database', 'Sim A'],
  );

  test('takes a free environment and writes the documented file', () async {
    await takeAs176();

    expect(jsonDecode(file.readAsStringSync()), {
      'owner': 'T-176',
      'pr': 176,
      'pid': 100,
      'taken_at': now.toUtc().toIso8601String(),
      'holds': ['database', 'Sim A'],
    });
    expect(
      dir
          .listSync(recursive: true)
          .whereType<File>()
          .map((f) => p.basename(f.path)),
      unorderedEquals(['owner.json', 'owner.json.mutex']),
      reason: 'no temporary files left behind',
    );
  });

  test(
    'refuses when someone else holds it, naming who and since when',
    () async {
      await takeAs176();
      now = now.add(const Duration(minutes: 25));

      await expectLater(
        lock().take('T-180', pr: 180, pid: 200),
        throwsA(
          isA<EnvLockHeld>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('T-176 (PR #176)'),
              contains('since'),
              contains('25 min ago'),
              contains('--force'),
            ),
          ),
        ),
      );
      expect(lock().read()!.owner, 'T-176');
    },
  );

  test('the same owner takes it again, by name or by session pid', () async {
    await takeAs176();

    final byName = await lock().take('T-176', pr: 176, holds: const ['iPhone']);
    expect(byName.holds, ['iPhone']);
    expect(byName.pid, 100, reason: 'keeps the session pid it knew');
    final byPid = await lock().take(
      'PR 176',
      pid: 100,
      holds: const ['database'],
      merge: true,
    );
    expect(byPid.owner, 'PR 176');
    expect(byPid.holds, ['iPhone', 'database']);
  });

  test('waits for the lock and takes it once it is released', () async {
    await takeAs176();
    final messages = <String>[];

    final waiting = lock().take(
      'T-180',
      pid: 200,
      wait: const Duration(minutes: 1),
      log: messages.add,
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    lock().release(owner: 'T-176');

    expect((await waiting).owner, 'T-180');
    expect(messages.single, contains('Waiting up to 1 min'));
  });

  test('gives up when the wait runs out', () async {
    await takeAs176();
    final waiting = lock(
      poll: const Duration(milliseconds: 1),
    ).take('T-180', wait: const Duration(minutes: 5));
    now = now.add(const Duration(minutes: 6));

    await expectLater(
      waiting,
      throwsA(
        isA<EnvLockHeld>().having(
          (e) => e.message,
          'message',
          contains('5 min'),
        ),
      ),
    );
  });

  test('--force takes a lock in use, with a loud warning', () async {
    await takeAs176();
    final messages = <String>[];

    final taken = await lock().take(
      'T-180',
      pr: 180,
      force: true,
      log: messages.add,
    );

    expect(taken.owner, 'T-180');
    expect(lock().read()!.pr, 180);
    expect(messages.single, allOf(contains('--force'), contains('T-176')));
  });

  test('takes over a lock whose session is gone', () async {
    await takeAs176();
    alive.remove(100);
    final messages = <String>[];

    final taken = await lock().take('T-180', log: messages.add);

    expect(taken.owner, 'T-180');
    expect(messages.single, contains('session (pid 100) is gone'));
  });

  test('of processes racing for one stale lock, over a mutex a crashed process '
      'left behind, only one takes it', () async {
    // A crash inside the few milliseconds the mutex is held is rare, and so
    // is two takers breaking it at once: race a few rounds.
    for (var r = 0; r < 3; r++) {
      final round = Directory(p.join(dir.path, 'round$r'))..createSync();
      file = File(p.join(round.path, 'test_env', 'owner.json'));
      await takeAs176();
      // An old mutex file, as from a process killed while it held it.
      File('${file.path}.mutex')
        ..writeAsStringSync('')
        ..setLastModifiedSync(
          DateTime.now().subtract(const Duration(hours: 1)),
        );
      const takers = 12;
      final processes = [
        for (var i = 1; i <= takers; i++)
          await Process.start('dart', [
            'test/env_owner_lock_taker.dart',
            round.path,
            '$i',
          ]),
      ];
      final outputs = [
        for (final process in processes)
          (
            process.stdout.transform(utf8.decoder).join(),
            process.stderr.transform(utf8.decoder).join(),
          ),
      ];
      while (round.listSync().where((f) => f.path.contains('ready.')).length <
          takers) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      File(p.join(round.path, 'go')).createSync();

      final results = [
        for (final (i, process) in processes.indexed)
          (
            exitCode: await process.exitCode,
            out: await outputs[i].$1,
            err: await outputs[i].$2,
          ),
      ];
      expect(
        results.where((r) => r.exitCode != 0).map((r) => r.err),
        isEmpty,
        reason: 'no taker crashed',
      );
      expect(results.where((r) => r.out == 'took'), hasLength(1));
      expect(lock().read()!.owner, isNot('T-176'));
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('takes over a lock without a pid older than the limit', () async {
    await lock().take('alex');
    now = now.add(envLockStaleAfter + const Duration(minutes: 1));
    final messages = <String>[];

    expect((await lock().take('T-180', log: messages.add)).owner, 'T-180');
    expect(messages.single, contains('taken 6 h 1 min ago'));
  });

  test('a lock whose session is alive is never stale, however old', () async {
    await takeAs176();
    now = now.add(const Duration(days: 2));

    await expectLater(lock().take('T-180'), throwsA(isA<EnvLockHeld>()));
    expect(() => lock().release(owner: 'T-180'), throwsA(isA<EnvLockHeld>()));
    expect(
      lock().status(),
      endsWith(
        'Held for 48 h, but its session is still running: not '
        'stale. Ask its owner; --force only if it is really idle.',
      ),
    );
  });

  test('a lock without a pid is in use until it is old', () async {
    await lock().take('alex');
    now = now.add(const Duration(hours: 5));

    await expectLater(lock().take('T-180'), throwsA(isA<EnvLockHeld>()));
  });

  test('a file that is not a valid lock is stale', () async {
    file
      ..createSync(recursive: true)
      ..writeAsStringSync('{"owner": ');

    expect((await lock().take('T-180')).owner, 'T-180');
  });

  group('release', () {
    test('only by the owner, by name or session pid', () async {
      await takeAs176();

      expect(
        () => lock().release(owner: 'T-180', pid: 200),
        throwsA(isA<EnvLockHeld>()),
      );
      expect(() => lock().release(), throwsA(isA<EnvLockHeld>()));
      expect(lock().read(), isNotNull);

      expect(lock().release(pid: 100)!.owner, 'T-176');
      expect(file.existsSync(), isFalse);
    });

    test('by anyone with force, or when it is stale', () async {
      await takeAs176();
      expect(lock().release(owner: 'T-180', force: true)!.owner, 'T-176');

      await takeAs176();
      alive.remove(100);
      expect(lock().release(owner: 'T-180')!.owner, 'T-176');
    });

    test('of a free environment does nothing', () {
      expect(lock().release(), isNull);
    });
  });

  group('envOwnerName', () {
    final holder = EnvOwner(owner: 'T-176', pid: 100, takenAt: DateTime(2026));

    test('a given name wins', () {
      expect(
        envOwnerName(given: 'T-180', holder: holder, session: 100, pr: 180),
        'T-180',
      );
    });

    test('else the name this session holds the lock under', () {
      expect(envOwnerName(holder: holder, session: 100), 'T-176');
      expect(envOwnerName(holder: holder, session: 100, pr: 176), 'T-176');
    });

    test('else PR <pr>, or none', () {
      expect(envOwnerName(holder: holder, session: 200, pr: 180), 'PR 180');
      expect(envOwnerName(holder: holder, session: 200), isNull);
      expect(envOwnerName(holder: holder), isNull);
    });
  });

  group('status', () {
    test('free', () {
      expect(lock().status(), 'The test environment is free');
    });

    test('held', () async {
      await takeAs176();
      now = now.add(const Duration(hours: 2, minutes: 5));

      expect(
        lock().status(),
        'The test environment is held by T-176 (PR #176) since 14:00, '
        '2 h 5 min ago, session pid 100; holds database, Sim A',
      );
    });

    test('stale', () async {
      await takeAs176();
      alive.remove(100);

      expect(
        lock().status(),
        endsWith('\nStale: its session (pid 100) is gone. Anyone may take it.'),
      );
    });
  });
}
