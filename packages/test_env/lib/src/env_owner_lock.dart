// Who owns the shared test environment: the local backend, the fixed
// simulators, the Android emulator and any connected phones. Every PR's test
// session shares them, and a setup (database reset, builds)
// while another session is mid-test wipes that test's data. Not the heavy-job
// lock (heavy_lock.dart), which only keeps two builds from running at once:
// this one is held for the whole test, long after test_env has exited.
//
// The lock is one JSON file, <state dir>/owner.json:
//
//   {
//     "owner": "T-176",
//     "pr": 176,
//     "pid": 65627,
//     "taken_at": "2026-11-11T13:02:00.000Z",
//     "holds": ["database", "Sim A", "Sim B"]
//   }
//
// `pr` and `pid` may be null. `pid` is the owning Claude Code session, so the
// lock goes stale when that session ends, and never while it runs; a lock
// without one (taken from a plain terminal) goes stale after 6 hours. `holds` is only informational, the
// owner owns everything. No file means the environment is free.

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// After this long a lock without a known session pid counts as stale.
const envLockStaleAfter = Duration(hours: 6);

class EnvOwner {
  EnvOwner({
    required this.owner,
    this.pr,
    this.pid,
    required this.takenAt,
    this.holds = const [],
  });

  factory EnvOwner.fromJson(Map<String, dynamic> json) => EnvOwner(
    owner: json['owner'] as String,
    pr: json['pr'] as int?,
    pid: json['pid'] as int?,
    takenAt: DateTime.parse(json['taken_at'] as String),
    holds: [...(json['holds'] as List<dynamic>? ?? const []).cast()],
  );

  /// A name such as `T-176` or `PR 176`.
  final String owner;
  final int? pr;

  /// The owning session's process, when known.
  final int? pid;
  final DateTime takenAt;

  /// The database and the devices, e.g. `["database", "Sim A"]`.
  final List<String> holds;

  Map<String, Object?> toJson() => {
    'owner': owner,
    'pr': pr,
    'pid': pid,
    'taken_at': takenAt.toUtc().toIso8601String(),
    'holds': holds,
  };

  /// `T-176 (PR #176) since 14:02, 25 min ago, session pid 65627; holds
  /// database, Sim A`
  String describe(DateTime now) {
    final local = takenAt.toLocal();
    String two(int n) => '$n'.padLeft(2, '0');
    return '$owner${pr == null ? '' : ' (PR #$pr)'} '
        'since ${two(local.hour)}:${two(local.minute)}, '
        '${_duration(now.difference(takenAt))} ago'
        '${pid == null ? '' : ', session pid $pid'}'
        '${holds.isEmpty ? '' : '; holds ${holds.join(', ')}'}';
  }
}

/// The environment is held by someone else.
class EnvLockHeld implements Exception {
  EnvLockHeld(this.message);
  final String message;

  @override
  String toString() => message;
}

class EnvOwnerLock {
  EnvOwnerLock(
    this.file, {
    this.staleAfter = envLockStaleAfter,
    this.pollInterval = const Duration(seconds: 10),
    bool Function(int pid)? isAlive,
    DateTime Function()? clock,
  }) : _isAlive = isAlive ?? _processAlive,
       _clock = clock ?? DateTime.now;

  final File file;
  final Duration staleAfter;
  final Duration pollInterval;
  final bool Function(int pid) _isAlive;
  final DateTime Function() _clock;

  /// The current owner, or null when the environment is free. A file that
  /// isn't a valid lock comes back as an owner named `?`, which is stale.
  EnvOwner? read() {
    final String text;
    try {
      text = file.readAsStringSync();
    } on PathNotFoundException {
      return null;
    }
    try {
      return EnvOwner.fromJson(jsonDecode(text) as Map<String, dynamic>);
    } on Object {
      return EnvOwner(owner: '?', takenAt: DateTime(2000));
    }
  }

  /// Why [holder]'s lock is stale, or null when it is in use.
  String? staleReason(EnvOwner holder) {
    if (holder.owner == '?') return '${file.path} is not a valid lock';
    final pid = holder.pid;
    if (pid != null) {
      return _isAlive(pid) ? null : 'its session (pid $pid) is gone';
    }
    final age = _clock().difference(holder.takenAt);
    if (age > staleAfter) {
      return 'it was taken ${_duration(age)} ago, without a session pid';
    }
    return null;
  }

  /// Whether [holder] is [owner] or the session [pid].
  bool isOwner(EnvOwner holder, {String? owner, int? pid}) =>
      (owner != null && holder.owner == owner) ||
      (pid != null && holder.pid == pid);

  /// Takes the environment for [owner]. When it already holds it, refreshes
  /// the lock (the PR, the pid when known, and the time; [holds] replace the
  /// old ones, or are added to them with [merge]). A stale lock is taken
  /// over. A lock in use by someone else is taken only with [force];
  /// otherwise this waits up to [wait] for it, or throws [EnvLockHeld]
  /// straight away without one.
  Future<EnvOwner> take(
    String owner, {
    int? pr,
    int? pid,
    List<String> holds = const [],
    bool merge = false,
    bool force = false,
    Duration? wait,
    void Function(String message)? log,
  }) async {
    file.parent.createSync(recursive: true);
    final deadline = wait == null ? null : _clock().add(wait);
    var reported = false;
    while (true) {
      // Read, decide and write under the mutex, so two sessions that both
      // judge the same lock stale can't both take it over.
      final (taken, busy) = _locked(() {
        final holder = read();
        EnvOwner mine(List<String> kept, {int? knownPid}) => EnvOwner(
          owner: owner,
          pr: pr,
          pid: pid ?? knownPid,
          takenAt: _clock(),
          holds: [...kept, ...holds.where((h) => !kept.contains(h))],
        );
        if (holder == null) return (_write(mine(const [])), null);
        if (isOwner(holder, owner: owner, pid: pid)) {
          return (
            _write(mine(merge ? holder.holds : const [], knownPid: holder.pid)),
            null,
          );
        }
        final stale = staleReason(holder);
        if (stale != null) {
          log?.call(
            'Taking over a stale test environment lock from '
            '${holder.owner}: $stale',
          );
          return (_write(mine(const [])), null);
        }
        if (force) {
          log?.call(
            '⚠️  --force: TAKING THE TEST ENVIRONMENT FROM '
            '${holder.describe(_clock())}. Their database and devices are '
            'now $owner\'s; tell them.',
          );
          return (_write(mine(const [])), null);
        }
        return (null, holder);
      });
      if (taken != null) return taken;
      final inUse =
          'The test environment is in use by '
          '${busy!.describe(_clock())}.';
      if (deadline == null) {
        throw EnvLockHeld(
          '$inUse Wait for it with --wait [minutes], ask its '
          'owner to run --stop, or take it with --force if it is stale. '
          'Lock: ${file.path}',
        );
      }
      if (_clock().isAfter(deadline)) {
        throw EnvLockHeld(
          '$inUse Gave up after waiting '
          '${_duration(wait!)}. Lock: ${file.path}',
        );
      }
      if (!reported) {
        log?.call('$inUse Waiting up to ${_duration(wait!)}');
        reported = true;
      }
      await Future<void>.delayed(pollInterval);
    }
  }

  /// Throws [EnvLockHeld] unless [owner] (or the session [pid]) may release
  /// the environment: it holds it, it is free or stale, or with [force].
  void checkRelease({String? owner, int? pid, bool force = false}) =>
      _checkRelease(read(), owner: owner, pid: pid, force: force);

  void _checkRelease(
    EnvOwner? holder, {
    String? owner,
    int? pid,
    bool force = false,
  }) {
    if (holder == null || force || staleReason(holder) != null) return;
    if (isOwner(holder, owner: owner, pid: pid)) return;
    throw EnvLockHeld(
      'The test environment is in use by '
      '${holder.describe(_clock())}, not '
      '${owner ?? 'this session'}. Only its owner stops it '
      '(--owner <name>), or use --force. Lock: ${file.path}',
    );
  }

  /// Frees the environment, checking first as [checkRelease] does. Returns
  /// who held it.
  EnvOwner? release({String? owner, int? pid, bool force = false}) {
    if (!file.parent.existsSync()) return null;
    return _locked(() {
      final holder = read();
      _checkRelease(holder, owner: owner, pid: pid, force: force);
      if (holder != null) file.deleteSync();
      return holder;
    });
  }

  /// One line for `--status`: who holds the environment, or that it is free.
  String status() {
    final holder = read();
    if (holder == null) return 'The test environment is free';
    final stale = staleReason(holder);
    final age = _clock().difference(holder.takenAt);
    return 'The test environment is held by ${holder.describe(_clock())}'
        '${stale != null ? '\nStale: $stale. Anyone may take it.' : ''}'
        '${stale == null && age > staleAfter ? '\nHeld for ${_duration(age)}, '
                  'but its session is still running: not stale. Ask its owner; '
                  '--force only if it is really idle.' : ''}';
  }

  String _encode(EnvOwner owner) =>
      '${const JsonEncoder.withIndent('  ').convert(owner.toJson())}\n';

  /// Writes the lock in full next to it, then renames it into place, so
  /// nobody reads a half-written lock. Only called under [_locked].
  EnvOwner _write(EnvOwner owner) {
    (_temp()..writeAsStringSync(_encode(owner))).renameSync(file.path);
    return owner;
  }

  /// Runs [job] holding an OS lock on `owner.json.mutex`, for the few
  /// milliseconds a read, decide and write takes. The kernel drops the lock
  /// when its process dies, so a crash leaves nothing to clean up; the file
  /// itself stays (deleting it would let two processes lock two different
  /// files). The lock is per process: isolates of one process all get it.
  T _locked<T>(T Function() job) {
    final mutex = File('${file.path}.mutex').openSync(mode: FileMode.append)
      ..lockSync(FileLock.blockingExclusive);
    try {
      return job();
    } finally {
      mutex.closeSync();
    }
  }

  File _temp() =>
      File(p.join(file.parent.path, '.${p.basename(file.path)}.$pid.tmp'));
}

/// The name a command takes or frees the lock under: [given] (`--owner`,
/// `--claim` or `$TEST_ENV_OWNER`), else the name [holder] has when it is this
/// [session] (each command of a session runs in a new shell, so an export
/// doesn't last), else `PR <pr>`. Null when none applies.
String? envOwnerName({
  String? given,
  EnvOwner? holder,
  int? session,
  int? pr,
}) =>
    given ??
    (session != null && holder?.pid == session ? holder!.owner : null) ??
    (pr == null ? null : 'PR $pr');

/// The Claude Code session this process runs in (its nearest `claude`
/// ancestor), so the lock goes stale when the session ends. Null when run by
/// hand from a terminal: then only the age makes it stale.
int? claudeSessionPid() {
  var current = pid;
  for (var depth = 0; depth < 20 && current > 1; depth++) {
    final result = Process.runSync('ps', [
      '-o',
      'ppid=,comm=',
      '-p',
      '$current',
    ]);
    final match = RegExp(
      r'^\s*(\d+)\s+(.+)$',
    ).firstMatch('${result.stdout}'.trim());
    if (result.exitCode != 0 || match == null) return null;
    if (current != pid && p.basename(match.group(2)!.trim()) == 'claude') {
      return current;
    }
    current = int.parse(match.group(1)!);
  }
  return null;
}

String _duration(Duration duration) {
  final minutes = duration.inMinutes;
  if (minutes < 60) return '$minutes min';
  final rest = minutes % 60;
  return '${minutes ~/ 60} h${rest == 0 ? '' : ' $rest min'}';
}

bool _processAlive(int pid) =>
    Process.runSync('kill', ['-0', '$pid']).exitCode == 0;
