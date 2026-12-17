// Sets up the manual test of a pull request from its test setup block:
//
//   test_env <pr>               set it up (worktree, backend, simulators or
//                               devices, builds)
//   test_env <pr> --check       only read and validate the block
//   test_env <pr> --erase       set it up, erasing the simulators first (only
//                               when one is broken)
//   test_env --check-config     only validate test_env.yaml
//   test_env --stop             stop the running builds and shut down the
//                               simulators and the Android emulator
//   test_env --reset            reset the backend's database to this
//                               checkout's migrations + seed
//   test_env --claim <owner>    take the environment without a setup
//   test_env --status           who holds the environment
//   test_env --with-heavy-lock [--wait <min>] -- <command...>
//                               run any heavy command under the heavy-job lock
//
// The setup, --reset and --claim take the environment owner lock
// (<state dir>/owner.json, env_owner_lock.dart) and --stop frees it, so test
// sessions take turns: --owner <name> (default $TEST_ENV_OWNER, else the name
// this session holds it under, else "PR <pr>"), --wait [minutes] to wait for
// it, --force to take it anyway.
//
// Run it from any checkout of the app that has test_env.yaml: it works on the
// PR's own worktree, which it creates when needed. Logs, screenshots and the
// PIDs of the running builds go to the state dir. See README.md.

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'config.dart';
import 'env_owner_lock.dart';
import 'heavy_lock.dart';
import 'setup_block.dart';

const configFileName = 'test_env.yaml';
const _readyLine = 'Flutter run key commands';

late final String _project;
late final TestEnvConfig _config;
late final String _stateDir;

/// The environment owner lock, and who this run takes it as.
late final EnvOwnerLock _ownerLock;
late final ({String? owner, int? pid, bool force, Duration? wait}) _me;

const _usage =
    'Usage: test_env <pr number> [--check | --erase]\n'
    '       test_env --stop | --reset [--backend <name>] | --claim <owner> | '
    '--status | --check-config\n'
    '       test_env --with-heavy-lock [--wait <minutes>] -- <command...>\n'
    '  [--owner <name>] [--wait [minutes]] [--force]';

Future<int> run(List<String> args) async {
  try {
    if (args.contains('--help') || args.contains('-h')) {
      stdout.writeln(_usage);
      return 0;
    }
    _project = _findProject();
    _config = _loadConfig();
    if (args.contains('--check-config')) {
      _info(
        'OK: $configFileName in $_project: backends '
        '${_config.backends.keys.join(', ')} (default '
        '${_config.defaultBackend}), simulators '
        '${_config.simulators.join(', ')}'
        '${_config.emulator == null ? '' : ', emulator ${_config.emulator!.avd}'}'
        ', ${_config.accounts.length} account(s)',
      );
      return 0;
    }
    _stateDir = await _resolveStateDir();
    Directory(_stateDir).createSync(recursive: true);
    if (args.firstOrNull == '--with-heavy-lock') {
      return await _withHeavyLockCommand(args.skip(1).toList());
    }
    _ownerLock = EnvOwnerLock(File(p.join(_stateDir, 'owner.json')));

    String? value(String option) {
      final index = args.indexOf(option);
      if (index < 0 || index + 1 >= args.length) return null;
      final next = args[index + 1];
      return next.startsWith('--') ? null : next;
    }

    final waitMinutes = int.tryParse(value('--wait') ?? '');
    final positional = [
      for (final (index, arg) in args.indexed)
        if (!arg.startsWith('--') &&
            !(index > 0 &&
                {
                  '--owner',
                  '--claim',
                  '--backend',
                }.contains(args[index - 1])) &&
            !(index > 0 && args[index - 1] == '--wait' && waitMinutes != null))
          arg,
    ];
    final pr = int.tryParse(positional.firstOrNull ?? '');

    if (args.contains('--status') || args.contains('--who')) {
      stdout.writeln(_ownerLock.status());
      return 0;
    }
    final session = claudeSessionPid();
    _me = (
      owner: envOwnerName(
        given:
            value('--owner') ??
            value('--claim') ??
            Platform.environment['TEST_ENV_OWNER'],
        holder: _ownerLock.read(),
        session: session,
        pr: pr,
      ),
      pid: session,
      force: args.contains('--force'),
      wait: args.contains('--wait')
          ? Duration(minutes: waitMinutes ?? 30)
          : null,
    );
    if (args.contains('--stop')) {
      _ownerLock.checkRelease(owner: _me.owner, pid: _me.pid, force: _me.force);
      await _stopBuilds(shutDownSimulators: true);
      final released = _ownerLock.release(
        owner: _me.owner,
        pid: _me.pid,
        force: _me.force,
      );
      if (released != null) _info('Released the test environment');
      return 0;
    }
    if (args.contains('--claim')) {
      await _takeEnvironment(pr, const ['database', 'devices']);
      return 0;
    }
    if (args.contains('--reset')) {
      final name = value('--backend') ?? _config.defaultBackend;
      final backend = _config.backends[name];
      if (backend == null) _fail('No backend "$name" in $configFileName');
      if (backend.reset == null) _fail('Backend $name has no reset command');
      await _takeEnvironment(pr, const ['database'], merge: true);
      await _resetDatabase(_project, backend, const []);
      return 0;
    }
    if (pr == null || positional.length > 1) _fail(_usage);
    await _setUp(
      pr,
      checkOnly: args.contains('--check'),
      erase: args.contains('--erase'),
    );
    return 0;
  } on _Failure catch (failure) {
    stderr.writeln('\n✖ ${failure.message}');
    return 1;
  } on EnvLockHeld catch (held) {
    stderr.writeln('\n✖ ${held.message}');
    return 1;
  }
}

/// `--with-heavy-lock [--wait <min>] -- <command...>`: runs the command under
/// the heavy-job lock and returns its exit code (75 when the wait runs out).
Future<int> _withHeavyLockCommand(List<String> args) async {
  var wait = const Duration(minutes: 30);
  if (args.firstOrNull == '--wait' && args.length > 1) {
    wait = Duration(minutes: int.tryParse(args[1]) ?? 30);
    args = args.skip(2).toList();
  }
  if (args.firstOrNull == '--') args = args.skip(1).toList();
  if (args.isEmpty) _fail(_usage);
  final lock = _heavyLock();
  try {
    return await withHeavyLock(
      lock,
      args.join(' '),
      () async {
        final process = await Process.start(
          args.first,
          args.skip(1).toList(),
          mode: ProcessStartMode.inheritStdio,
          environment: {heavyLockEnv: lock.path},
        );
        return process.exitCode;
      },
      wait: wait,
      log: (message) => stderr.writeln(message),
    );
  } on StateError catch (error) {
    stderr.writeln(error.message);
    return 75;
  }
}

/// Takes the environment owner lock before anything that touches the shared
/// backend or devices.
Future<void> _takeEnvironment(
  int? pr,
  List<String> holds, {
  bool merge = false,
}) async {
  final owner = _me.owner;
  if (owner == null) {
    _fail(
      'Who takes the test environment? Pass --owner <name> (e.g. '
      'T-12) or set TEST_ENV_OWNER.',
    );
  }
  _step('Test environment for $owner');
  final taken = await _ownerLock.take(
    owner,
    pr: pr,
    pid: _me.pid,
    holds: holds,
    merge: merge,
    force: _me.force,
    wait: _me.wait,
    log: _info,
  );
  _info(
    'Yours: ${taken.describe(DateTime.now())}. '
    'Free it with: test_env --stop --owner $owner',
  );
}

// ---------------------------------------------------------------------------
// The setup
// ---------------------------------------------------------------------------

Future<void> _setUp(
  int pr, {
  required bool checkOnly,
  required bool erase,
}) async {
  _step('Reading the test setup of PR #$pr');
  final view =
      jsonDecode(
            await _out('gh', [
              'pr', 'view', '$pr', //
              if (_config.repo != null) ...['--repo', _config.repo!],
              '--json', 'headRefName,body',
            ], workingDirectory: _project),
          )
          as Map<String, dynamic>;
  final body = view['body'] as String? ?? '';
  final yaml = extractTestSetupYaml(body);
  if (yaml == null) {
    _fail(
      'PR #$pr has no test setup block (a ```yaml fence starting with '
      '"$testSetupMarker" in the PR body).',
    );
  }
  final TestSetup setup;
  try {
    setup = parseTestSetup(yaml);
  } on FormatException catch (error) {
    _fail('PR #$pr: ${error.message}');
  }
  if (setup.branch != view['headRefName']) {
    _fail(
      'The setup names branch ${setup.branch}, but PR #$pr is '
      '${view['headRefName']}',
    );
  }

  await _git(['fetch', '-q', 'origin', setup.branch]);
  final problems = validateTestSetup(
    setup,
    _config,
    scenarioExists: (name) => _existsOnBranch(
      setup.branch,
      _scenarioPath(setup.backendIn(_config), name),
    ),
  );
  if (problems.isEmpty) {
    for (final file in setup.backendIn(_config).requiredFiles) {
      if (!_existsOnBranch(setup.branch, file)) {
        problems.add(
          '${setup.branch} has no $file yet: merge the main '
          'branch into it first',
        );
      }
    }
  }
  if (problems.isNotEmpty) {
    _fail(
      'The test setup of PR #$pr has problems:\n'
      '${problems.map((problem) => '  - $problem').join('\n')}',
    );
  }
  final backend = setup.backendIn(_config);
  final reset = setup.resetsDatabase(_config);
  _info(
    'OK: ${setup.devices.length} device(s), backend ${backend.name}'
    '${setup.scenarios.isEmpty ? '' : ', scenarios ${setup.scenarios.join(', ')}'}'
    ', android ${setup.android.yamlName}',
  );
  if (checkOnly) return;
  final simulators = setup.devices
      .where((device) => device.kind == TestDeviceKind.iosSimulator)
      .toList();

  await _takeEnvironment(pr, [
    if (backend.isManaged) 'database',
    for (final device in setup.devices)
      switch (device.kind) {
        TestDeviceKind.iosSimulator =>
          _config.simulators[simulators.indexOf(device)],
        TestDeviceKind.androidEmulator => _config.emulator!.avd,
        TestDeviceKind.iosDevice => 'iPhone',
        TestDeviceKind.androidDevice => 'Android phone',
      },
  ]);
  await _heavy('test_env $pr (setup)', () async {
    await _stopBuilds(quiet: true);
    // Every booted simulator costs CPU and memory (six once took ~720% CPU
    // and ~21 GB): shut down this project's fixed simulators the setup
    // doesn't use (any other booted one with shut_down_other_simulators).
    // Other projects' simulators may be mid-test.
    final simulatorNames = {
      for (final (index, device) in simulators.indexed)
        device: _config.simulators[index],
    };
    if (Platform.isMacOS) {
      await _shutDownOtherSimulators({
        for (final name in simulatorNames.values) await _simulator(name),
      });
    }
    if (!setup.devices.any(
      (device) => device.kind == TestDeviceKind.androidEmulator,
    )) {
      await _shutDownEmulator();
    }

    final worktree = await _prepareWorktree(setup.branch);
    // Built before the devices, so it is built once, not per simulator.
    final app = simulators.isNotEmpty && _sharesOneBuild(backend)
        ? await _simulatorApp(worktree, backend)
        : null;

    if (reset) {
      await _resetDatabase(worktree, backend, setup.scenarios);
    } else {
      await _ensureBackend(worktree, backend);
      for (final scenario in setup.scenarios) {
        await _applyScenario(worktree, backend, scenario);
      }
    }
    for (final MapEntry(:key, :value) in setup.flags.entries) {
      _info('Feature flag $key = $value');
      await _sh(
        _fill(backend.setFlag!, {'key': key, 'value': '$value'}),
        workingDirectory: worktree,
      );
    }

    final targets = <_Target>[];
    for (final device in setup.devices) {
      targets.add(
        await _prepareDevice(
          device,
          setup,
          backend,
          simulatorName: simulatorNames[device],
          erase: erase,
        ),
      );
    }
    // For --stop, which shuts them down again.
    File(p.join(_stateDir, 'simulators')).writeAsStringSync(
      targets
          .where((t) => t.device.kind == TestDeviceKind.iosSimulator)
          .map((t) => '${t.id}\n')
          .join(),
    );
    _openDeviceViewer(targets);

    final upgradeFrom = setup.upgradeFrom;
    if (upgradeFrom != null) {
      for (final target in targets) {
        await _installUpgradeBase(upgradeFrom, target, backend);
      }
    }
    // The simulators share the one app. The first attach compiles it for hot
    // reload and the others reuse that, so the first starts alone and the
    // rest together. Phones and the emulator build their own with flutter run
    // (their account and backend address are compiled in), one at a time.
    bool onSimulator(_Target t) =>
        app != null && t.device.kind == TestDeviceKind.iosSimulator;
    final simulatorTargets = targets.where(onSimulator).toList();
    if (simulatorTargets.isNotEmpty) {
      await _runPrebuilt(worktree, app!, simulatorTargets.first, backend);
      await Future.wait([
        for (final target in simulatorTargets.skip(1))
          _runPrebuilt(worktree, app, target, backend),
      ]);
    }
    for (final target in targets.where((t) => !onSimulator(t))) {
      await _runBuild(worktree, target, backend);
    }

    _summary(pr, setup, backend, targets, body);
  });
}

/// Runs [job] holding the heavy-job lock: one test suite, build or simulator
/// setup at a time on the machine.
Future<void> _heavy(String what, Future<void> Function() job) async {
  try {
    await withHeavyLock(_heavyLock(), what, job, log: _info);
  } on StateError catch (error) {
    _fail(error.message);
  }
}

/// The PR's worktree, created when missing. Refuses to touch one with
/// uncommitted or unpushed work: that is someone working in it.
Future<String> _prepareWorktree(String branch) async {
  _step('Worktree for $branch');
  final path = await _worktreeOf(branch) ?? await _createWorktree(branch);
  final dirty = await _out('git', ['-C', path, 'status', '--porcelain']);
  if (dirty.trim().isNotEmpty) {
    _fail(
      '$path has uncommitted changes. Commit or move them first; the '
      'setup never touches work in progress.',
    );
  }
  final unpushed = await _out('git', [
    '-C',
    path,
    'rev-list',
    '--count',
    '@{u}..HEAD',
  ]);
  if (unpushed.trim() != '0') {
    _fail('$path has ${unpushed.trim()} unpushed commit(s). Push them first.');
  }
  await _run('git', ['-C', path, 'pull', '-q', '--ff-only']);
  _info(path);
  return path;
}

Future<String?> _worktreeOf(String branch) async {
  String? current;
  for (final line in LineSplitter.split(
    await _git(['worktree', 'list', '--porcelain']),
  )) {
    if (line.startsWith('worktree ')) current = line.substring(9);
    if (line == 'branch refs/heads/$branch') return current;
  }
  return null;
}

Future<String> _createWorktree(String branch) async {
  final path = p.normalize(
    p.join(
      _project,
      _config.worktreePath.replaceAll('{branch}', branch.replaceAll('/', '_')),
    ),
  );
  _info('Creating it at $path');
  await _sh(
    _fill(_config.worktreeCreate, {'branch': branch, 'path': path}),
    workingDirectory: _project,
  );
  final created = await _worktreeOf(branch);
  if (created == null) {
    _fail('worktree.create ran, but git has no worktree for $branch');
  }
  return created;
}

// ---------------------------------------------------------------------------
// The backend
// ---------------------------------------------------------------------------

/// The backend's reset (migrations + seed), its after_reset commands, then
/// [scenarios]. The backend is shared by all worktrees.
Future<void> _resetDatabase(
  String worktree,
  BackendConfig backend,
  List<String> scenarios,
) async {
  _step('Database (${backend.name}): reset from ${p.basename(worktree)}');
  await _ensureBackend(worktree, backend);
  await _sh(backend.reset!, workingDirectory: worktree);
  await _ensureBackend(worktree, backend);
  for (final command in backend.afterReset) {
    await _sh(command, workingDirectory: worktree);
  }
  for (final scenario in scenarios) {
    await _applyScenario(worktree, backend, scenario);
  }
}

/// Starts the backend when its status command fails and restarts it when
/// the status matches restart_if_status_matches, then waits for its health
/// URL. Does nothing for a backend without a start command.
Future<void> _ensureBackend(String worktree, BackendConfig backend) async {
  final start = backend.start;
  if (start == null) return;
  final status = backend.status;
  if (status == null) {
    await _sh(start, workingDirectory: worktree);
  } else {
    final result = await Process.run('/bin/sh', [
      '-c',
      status,
    ], workingDirectory: worktree);
    final output = '${result.stdout}${result.stderr}';
    if (result.exitCode != 0) {
      _info('Starting the ${backend.name} backend');
      await _sh(start, workingDirectory: worktree);
    } else if (backend.restartIfStatusMatches?.hasMatch(output) ?? false) {
      _info('Restarting the ${backend.name} backend');
      if (backend.stop != null) {
        await _sh(backend.stop!, workingDirectory: worktree);
      }
      await _sh(start, workingDirectory: worktree);
    }
  }
  final health = backend.healthUrl ?? backend.apiUrl;
  if (health == null) return;
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
  for (var attempt = 0; attempt < 60; attempt++) {
    try {
      final request = await client.getUrl(Uri.parse(health));
      final response = await request.close();
      await response.drain<void>();
      if (response.statusCode < 500) {
        client.close();
        return;
      }
    } on Exception {
      // Not up yet.
    }
    await Future<void>.delayed(const Duration(seconds: 2));
  }
  client.close();
  _fail('The ${backend.name} backend ($health) did not come up');
}

String _scenarioPath(BackendConfig backend, String name) =>
    p.join(backend.scenariosDir ?? '', '$name.sql');

Future<void> _applyScenario(
  String worktree,
  BackendConfig backend,
  String name,
) async {
  final relative = _scenarioPath(backend, name);
  _info('Applying $relative');
  if (!File(p.join(worktree, relative)).existsSync()) {
    _fail('$relative not found in $worktree');
  }
  await _sh(
    _fill(backend.applyScenario!, {'file': relative}),
    workingDirectory: worktree,
  );
}

// ---------------------------------------------------------------------------
// Devices
// ---------------------------------------------------------------------------

class _Target {
  _Target(this.device, this.id, this.label);
  final TestDevice device;
  final String id;
  final String label;
  String? screenshot;
}

/// Boots [device]'s simulator ([simulatorName], one of the fixed ones) or
/// finds its phone. `install: fresh` uninstalls the app, which clears its data
/// without erasing the simulator: after an erase, iOS's first-boot services
/// keep a simulator busy for minutes. [erase] (`--erase`) is for a broken one.
Future<_Target> _prepareDevice(
  TestDevice device,
  TestSetup setup,
  BackendConfig backend, {
  required String? simulatorName,
  required bool erase,
}) async {
  final fresh = setup.freshInstall;
  _step('Device ${device.name} (${device.kind.yamlName})');
  switch (device.kind) {
    case TestDeviceKind.iosSimulator:
      if (!Platform.isMacOS) _fail('iOS simulators need macOS');
      final name = simulatorName!;
      final id = await _simulator(name);
      final state = await _simulatorState(id);
      if (erase) {
        _info('Erasing $name (--erase)');
        if (state == 'Booted') await _run('xcrun', ['simctl', 'shutdown', id]);
        await _run('xcrun', ['simctl', 'erase', id]);
      }
      if (erase || state != 'Booted') {
        await _run('xcrun', ['simctl', 'boot', id]);
      }
      // Waits until the simulator has finished booting (quietly: it reports
      // its status every second).
      await _out('xcrun', ['simctl', 'bootstatus', id, '-b']);
      final bundleId = _config.bundleIdFor(backend.flavor);
      if (fresh && bundleId != null) {
        _info('Uninstalling the app from $name (install: fresh)');
        // Fails harmlessly when the app isn't installed.
        await Process.run('xcrun', ['simctl', 'uninstall', id, bundleId]);
      } else if (fresh) {
        _info('No app.ios_bundle_id: the app is not uninstalled first');
      }
      return _Target(device, id, '$name (simulator)');
    case TestDeviceKind.iosDevice:
    case TestDeviceKind.androidDevice:
      final wantAndroid = device.kind == TestDeviceKind.androidDevice;
      final devices =
          jsonDecode(await _out('flutter', ['devices', '--machine']))
              as List<dynamic>;
      final match = devices.cast<Map<String, dynamic>>().where(
        (d) =>
            d['emulator'] != true &&
            (d['targetPlatform'] as String).startsWith(
              wantAndroid ? 'android' : 'ios',
            ),
      );
      if (match.isEmpty) {
        _fail(
          'No ${wantAndroid ? 'Android' : 'iOS'} phone is connected for '
          'device ${device.name}. Connect it by USB (and unlock it).',
        );
      }
      final found = match.first;
      final id = found['id'] as String;
      if (wantAndroid) await _adbReverse(id, backend);
      if (fresh) {
        _info(
          'Physical device: not erased (uninstall the app by hand for a '
          'fresh install)',
        );
      }
      return _Target(device, id, '${found['name']} (phone)');
    case TestDeviceKind.androidEmulator:
      final avd = _config.emulator!.avd;
      final serial = await _bootEmulator();
      // The emulator's touches count as a stylus: without this, the keyboard's
      // handwriting prompt opens over the first text field and takes the input.
      await _run('adb', [
        '-s', serial, 'shell', //
        'settings', 'put', 'secure', 'stylus_handwriting_enabled', '0',
      ]);
      await _adbReverse(serial, backend);
      final package = _config.packageFor(backend.flavor);
      if (fresh && package != null) {
        _info('Uninstalling the app from $avd (install: fresh)');
        // Fails harmlessly when the app isn't installed.
        await Process.run('adb', ['-s', serial, 'uninstall', package]);
      } else if (fresh) {
        _info('No app.android_package: the app is not uninstalled first');
      }
      return _Target(device, serial, '$avd (emulator)');
  }
}

/// 127.0.0.1 on an Android device is the device itself: reverse the backend's
/// ports so it reaches this machine through USB (which keeps working in
/// airplane mode, for offline tests).
Future<void> _adbReverse(String serial, BackendConfig backend) async {
  for (final port in backend.adbReverse) {
    await _run('adb', ['-s', serial, 'reverse', 'tcp:$port', 'tcp:$port']);
  }
}

String _androidSdk() =>
    Platform.environment['ANDROID_HOME'] ??
    Platform.environment['ANDROID_SDK_ROOT'] ??
    (Platform.isMacOS
        ? p.join(Platform.environment['HOME']!, 'Library', 'Android', 'sdk')
        : p.join(Platform.environment['HOME']!, 'Android', 'Sdk'));

String _emulatorBinary() => p.join(_androidSdk(), 'emulator', 'emulator');

/// The adb serial of the fixed emulator once it has finished booting, on
/// whichever port it runs.
Future<String?> _runningEmulator() async {
  final avd = _config.emulator?.avd;
  if (avd == null) return null;
  final ProcessResult devices;
  try {
    devices = await Process.run('adb', ['devices']);
  } on ProcessException {
    return null; // No Android SDK.
  }
  for (final line in LineSplitter.split('${devices.stdout}')) {
    final match = RegExp(r'^(emulator-\d+)\s+device$').firstMatch(line);
    if (match == null) continue;
    final serial = match.group(1)!;
    final name = await Process.run('adb', ['-s', serial, 'emu', 'avd', 'name']);
    if (!LineSplitter.split(
      '${name.stdout}',
    ).map((line) => line.trim()).contains(avd)) {
      continue;
    }
    final booted = await Process.run('adb', [
      '-s',
      serial,
      'shell',
      'getprop',
      'sys.boot_completed',
    ]);
    if ('${booted.stdout}'.trim() == '1') return serial;
  }
  return null;
}

/// Boots the fixed emulator unless it's running. A cold boot is quick, so
/// snapshots aren't worth it: a restored emulator has lost its `adb reverse`.
Future<String> _bootEmulator() async {
  final emulator = _config.emulator!;
  final running = await _runningEmulator();
  if (running != null) {
    _info('${emulator.avd} is already running');
    return running;
  }
  await _ensureAvd();
  _info('Booting ${emulator.avd}');
  final log = File(p.join(_stateDir, 'emulator.log'));
  final command = [
    _emulatorBinary(), '-avd', emulator.avd, //
    '-port', '${emulator.port}', '-no-snapshot', '-no-boot-anim', '-no-audio',
  ].map(shellQuote).join(' ');
  await Process.run('/bin/sh', [
    '-c',
    'nohup $command > ${shellQuote(log.path)} 2>&1 < /dev/null &',
  ]);
  for (var attempt = 0; attempt < 60; attempt++) {
    final serial = await _runningEmulator();
    if (serial != null) return serial;
    if (log.existsSync() && log.readAsStringSync().contains('FATAL')) break;
    await Future<void>.delayed(const Duration(seconds: 2));
  }
  _fail(
    '${emulator.avd} did not boot (is it already open in Android '
    'Studio?). Log: ${log.path}',
  );
}

/// Creates the fixed AVD when it's missing, on the newest installed Google APIs
/// image (the tests don't need the Play Store).
Future<void> _ensureAvd() async {
  final emulator = _config.emulator!;
  final avds = await _out(_emulatorBinary(), ['-list-avds']);
  if (LineSplitter.split(avds).contains(emulator.avd)) return;
  final images = Directory(p.join(_androidSdk(), 'system-images'));
  int api(String id) =>
      int.parse(RegExp(r'android-(\d+)').firstMatch(id)!.group(1)!);
  final abi = Platform.version.contains('arm64') ? 'arm64-v8a' : 'x86_64';
  final ids = [
    if (images.existsSync())
      for (final entity in images.listSync(recursive: true))
        if (entity is Directory &&
            RegExp(
              'android-\\d[^/]*/google_apis(_ps16k)?/$abi\$',
            ).hasMatch(entity.path))
          p.split(p.relative(entity.path, from: _androidSdk())).join(';'),
  ]..sort((a, b) => api(a).compareTo(api(b)));
  if (ids.isEmpty) {
    _fail(
      'No Google APIs $abi system image is installed: add one with '
      'Android Studio > Device Manager',
    );
  }
  final tools = Directory(p.join(_androidSdk(), 'cmdline-tools'));
  final avdmanager = [
    if (tools.existsSync())
      for (final version in tools.listSync().whereType<Directory>())
        p.join(version.path, 'bin', 'avdmanager'),
  ].where((path) => File(path).existsSync()).firstOrNull;
  if (avdmanager == null) {
    _fail('avdmanager not found: install the Android SDK command-line tools');
  }
  _info('Creating AVD ${emulator.avd} (${ids.last})');
  const studioJava =
      '/Applications/Android Studio.app/Contents/jbr/Contents/Home';
  // "no" answers its question about a custom hardware profile.
  await Process.run(
    '/bin/sh',
    [
      '-c',
      'echo no | ${shellQuote(avdmanager)} create avd '
          '-n ${shellQuote(emulator.avd)} -d ${shellQuote(emulator.device)} '
          '-k ${shellQuote(ids.last)}',
    ],
    environment: {
      if (Platform.environment['JAVA_HOME'] == null &&
          Directory(studioJava).existsSync())
        'JAVA_HOME': studioJava,
    },
  );
  final created = await _out(_emulatorBinary(), ['-list-avds']);
  if (!LineSplitter.split(created).contains(emulator.avd)) {
    _fail('Could not create AVD ${emulator.avd}');
  }
}

/// Shuts down the fixed emulator when it's running.
Future<void> _shutDownEmulator({bool quiet = false}) async {
  final serial = await _runningEmulator();
  if (serial == null) return;
  await Process.run('adb', ['-s', serial, 'emu', 'kill']);
  for (var attempt = 0; attempt < 20; attempt++) {
    if (await _runningEmulator() == null) break;
    await Future<void>.delayed(const Duration(seconds: 1));
  }
  if (!quiet) _info('Shut down ${_config.emulator!.avd}');
}

/// Shuts down the booted simulators [simulatorsToShutDown] picks.
Future<void> _shutDownOtherSimulators(Set<String> keep) async {
  final list =
      jsonDecode(await _out('xcrun', ['simctl', 'list', '-j', 'devices']))
          as Map<String, dynamic>;
  for (final device in simulatorsToShutDown(
    list,
    keep: keep,
    own: _config.simulators.toSet(),
    all: _config.shutDownOtherSimulators,
  )) {
    _info('Shutting down simulator ${device.name} (not in this setup)');
    await _out('xcrun', ['simctl', 'shutdown', device.udid]);
  }
}

/// The booted simulators in simctl's device [list] that a setup shuts down:
/// those named in [own] (devices.ios_simulators) whose UDID isn't in [keep],
/// or with [all] every booted one not in [keep], also ones started by hand or
/// by another project's setup.
List<({String udid, String name})> simulatorsToShutDown(
  Map<String, dynamic> list, {
  required Set<String> keep,
  required Set<String> own,
  required bool all,
}) => [
  for (final devices in (list['devices'] as Map<String, dynamic>).values)
    for (final device
        in (devices as List<dynamic>).cast<Map<String, dynamic>>())
      if (device['state'] == 'Booted' &&
          !keep.contains(device['udid']) &&
          (all || own.contains(device['name'])))
        (udid: device['udid'] as String, name: device['name'] as String),
];

/// The UDID of the simulator called [name], created on the newest iOS runtime
/// with devices.ios_simulator_type when it doesn't exist yet.
Future<String> _simulator(String name) async {
  final list =
      jsonDecode(
            await _out('xcrun', [
              'simctl',
              'list',
              '-j',
              'devices',
              'available',
            ]),
          )
          as Map<String, dynamic>;
  for (final devices in (list['devices'] as Map<String, dynamic>).values) {
    for (final device
        in (devices as List<dynamic>).cast<Map<String, dynamic>>()) {
      if (device['name'] == name) return device['udid'] as String;
    }
  }
  final runtimes =
      (jsonDecode(
                await _out('xcrun', [
                  'simctl',
                  'list',
                  '-j',
                  'runtimes',
                  'available',
                ]),
              )
              as Map<String, dynamic>)['runtimes']
          as List<dynamic>;
  final ios = runtimes
      .cast<Map<String, dynamic>>()
      .where((r) => r['platform'] == 'iOS')
      .toList();
  if (ios.isEmpty) _fail('No iOS simulator runtime is installed');
  final runtime = ios.last;
  final supported = (runtime['supportedDeviceTypes'] as List<dynamic>)
      .cast<Map<String, dynamic>>();
  final type = pickSimulatorType([
    for (final t in supported) t['name'] as String,
  ], _config.simulatorType);
  if (type == null) {
    _fail(
      'No "${_config.simulatorType}" simulator type for '
      '${runtime['name']}',
    );
  }
  final identifier =
      supported.firstWhere((t) => t['name'] == type)['identifier'] as String;
  _info('Creating simulator "$name" ($type, ${runtime['name']})');
  return (await _out('xcrun', [
    'simctl', 'create', name, identifier, runtime['identifier'] as String, //
  ])).trim();
}

/// The device type to create a simulator with: [wanted] by its exact name,
/// or for `newest iPhone Pro` the highest numbered `iPhone <n> Pro` (simctl's
/// list isn't sorted by age).
String? pickSimulatorType(List<String> names, String wanted) {
  if (wanted != newestIphonePro) {
    return names.contains(wanted) ? wanted : null;
  }
  final pro = RegExp(r'^iPhone (\d+) Pro$');
  final types = names.where(pro.hasMatch).toList()
    ..sort(
      (a, b) => int.parse(
        pro.firstMatch(a)!.group(1)!,
      ).compareTo(int.parse(pro.firstMatch(b)!.group(1)!)),
    );
  return types.lastOrNull;
}

Future<String> _simulatorState(String id) async {
  final list =
      jsonDecode(await _out('xcrun', ['simctl', 'list', '-j', 'devices']))
          as Map<String, dynamic>;
  for (final devices in (list['devices'] as Map<String, dynamic>).values) {
    for (final device
        in (devices as List<dynamic>).cast<Map<String, dynamic>>()) {
      if (device['udid'] == id) return device['state'] as String;
    }
  }
  return 'Unknown';
}

/// Opens Xcode's Device Hub (or the older Simulator app) so the tester can
/// watch the simulators. Not needed for anything else: simctl works without it.
void _openDeviceViewer(List<_Target> targets) {
  if (!_config.openSimulatorApp ||
      !targets.any((t) => t.device.kind == TestDeviceKind.iosSimulator)) {
    return;
  }
  for (final app in [
    '/Applications/Xcode.app/Contents/Applications/DeviceHub.app',
    '/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app',
  ]) {
    if (Directory(app).existsSync()) {
      Process.runSync('open', ['-a', app]);
      return;
    }
  }
}

// ---------------------------------------------------------------------------
// Builds
// ---------------------------------------------------------------------------

/// Whether the simulators share one build: the account goes in a file at
/// launch instead of being compiled in, which needs the bundle id.
bool _sharesOneBuild(BackendConfig backend) =>
    _config.loginFile != null && _config.bundleIdFor(backend.flavor) != null;

/// `--flavor`, `-t` and the dart defines; [physicalIos] makes `{host}` the
/// machine's LAN address, since an iPhone can't reach its 127.0.0.1.
List<String> _buildArgs(BackendConfig backend, {bool physicalIos = false}) {
  final host =
      physicalIos &&
          backend.dartDefines.values.any((value) => value.contains('{host}'))
      ? _lanAddress()
      : '127.0.0.1';
  return [
    if (backend.flavor != null) ...['--flavor', backend.flavor!],
    '-t', _config.entryPointFor(backend.flavor), //
    for (final MapEntry(:key, :value) in backend.dartDefines.entries)
      '--dart-define=$key=${value.replaceAll('{host}', host).replaceAll('{api_url}', backend.apiUrl ?? '')}',
  ];
}

List<String> _flutterRunArgs(_Target target, BackendConfig backend) {
  final login = backend.login ? target.device.login : null;
  return [
    'run', '-d', target.id, //
    ..._buildArgs(
      backend,
      physicalIos: target.device.kind == TestDeviceKind.iosDevice,
    ),
    if (login != null) '--dart-define=${_config.loginDefine}=$login',
  ];
}

String _lanAddress() {
  for (final interface in ['en0', 'en1']) {
    final result = Process.runSync('ipconfig', ['getifaddr', interface]);
    final address = '${result.stdout}'.trim();
    if (result.exitCode == 0 && address.isNotEmpty) return address;
  }
  _fail('No local network address found for the iPhone to reach the backend');
}

/// The PR's simulator app: one debug build without the login define that
/// every simulator installs (the account is passed at launch in a file).
/// Reuses the last build when it is of the same commit and flavor.
Future<String> _simulatorApp(String worktree, BackendConfig backend) async {
  final flavor = backend.flavor ?? '-';
  final head = (await _out('git', [
    '-C',
    worktree,
    'rev-parse',
    '--short',
    'HEAD',
  ])).trim();
  final products = Directory(
    p.join(worktree, 'build', 'ios', 'iphonesimulator'),
  );
  // Next to the app, so flutter clean removes both.
  final stamp = File(p.join(worktree, 'build', 'test_env_build'));
  final previous = _newestApp(products);
  if (previous != null &&
      stamp.existsSync() &&
      stamp.readAsStringSync().trim() == '$head $flavor') {
    _info('Using the simulator app already built ($flavor, $head)');
    return previous;
  }
  _step(
    'Building the simulator app of ${p.basename(worktree)} '
    '($flavor, $head)',
  );
  if (stamp.existsSync()) stamp.deleteSync();
  await _run('flutter', [
    'build',
    'ios',
    '--simulator',
    '--debug',
    ..._buildArgs(backend),
  ], workingDirectory: worktree);
  final app = _newestApp(products);
  if (app == null) _fail('flutter build ios made no .app in ${products.path}');
  stamp.writeAsStringSync('$head $flavor\n');
  return app;
}

/// The most recently built .app in [products] (its name depends on the
/// flavor's product name).
String? _newestApp(Directory products) {
  if (!products.existsSync()) return null;
  final apps =
      products
          .listSync()
          .whereType<Directory>()
          .where((d) => d.path.endsWith('.app'))
          .toList()
        ..sort(
          (a, b) => a.statSync().modified.compareTo(b.statSync().modified),
        );
  return apps.lastOrNull?.path;
}

/// Installs the shared simulator [app] on [target], launches it as the
/// device's account and starts `flutter attach` in the background so hot
/// reload keeps working. Takes seconds where a flutter run build per account
/// takes minutes.
Future<void> _runPrebuilt(
  String worktree,
  String app,
  _Target target,
  BackendConfig backend,
) async {
  final login = backend.login ? target.device.login : null;
  _step(
    'Starting the app on ${target.label}'
    '${login == null ? '' : ' as $login'}',
  );
  await _out('xcrun', ['simctl', 'install', target.id, app]);
  final bundleId = _config.bundleIdFor(backend.flavor)!;
  // The account goes in the app's tmp folder: Dart sees no environment
  // variables on iOS, and the app reads this file (Directory.systemTemp) once
  // at launch.
  final container = (await _out('xcrun', [
    'simctl',
    'get_app_container',
    target.id,
    bundleId,
    'data',
  ])).trim();
  final loginFile = File(p.join(container, 'tmp', _config.loginFile!));
  if (login == null) {
    if (loginFile.existsSync()) loginFile.deleteSync();
  } else {
    loginFile
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(login);
  }
  final port = await _freePort();
  final launch = await Process.run('xcrun', [
    'simctl', 'launch', '--terminate-running-process', target.id, bundleId,
    // The engine flags flutter run passes, plus a known VM service port
    // without an auth code, so flutter attach can connect by URL.
    '--enable-dart-profiling', '--enable-checked-mode',
    '--verify-entry-points', '--vm-service-port=$port',
    '--disable-service-auth-codes',
  ]);
  if (launch.exitCode != 0) {
    _fail(
      'Could not launch the app on ${target.label}: '
      '${'${launch.stderr}'.trim()}',
    );
  }
  await _waitForVmService(port, target.label);
  final log = p.join(_stateDir, 'device_${target.device.name}.log');
  // No DDS: starting it can take minutes, and hot reload doesn't need it.
  // No widget tracking: flutter build ios compiles without it, and a hot reload
  // compiled with it breaks every widget constructor in the app.
  await _startInBackground(
    worktree,
    [
      'attach', '--no-dds', '--no-track-widget-creation', //
      '-d', target.id, //
      '--debug-url', 'http://127.0.0.1:$port/',
      '-t', _config.entryPointFor(backend.flavor),
    ],
    log,
    pidFile: p.join(_stateDir, 'device_${target.device.name}.pid'),
  );
  await _waitForReady(log, target.label);
  await Future<void>.delayed(const Duration(seconds: 5));
  target.screenshot = await _screenshot(target);
}

Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

Future<void> _waitForVmService(int port, String label) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 1);
  for (var attempt = 0; attempt < 60; attempt++) {
    try {
      final request = await client.getUrl(
        Uri.parse('http://127.0.0.1:$port/getVM'),
      );
      await (await request.close()).drain<void>();
      client.close();
      return;
    } on Exception {
      // The app is still starting.
    }
    await Future<void>.delayed(const Duration(seconds: 1));
  }
  client.close();
  _fail('The app on $label did not start (no VM service on port $port)');
}

/// Starts `flutter run` for [target] in the background (hot reload keeps
/// working through its VM service), waits until the app runs, and takes a
/// screenshot.
Future<void> _runBuild(
  String worktree,
  _Target target,
  BackendConfig backend,
) async {
  final login = backend.login ? target.device.login : null;
  _step(
    'Building ${p.basename(worktree)} for ${target.label}'
    '${login == null ? '' : ' as $login'}',
  );
  final log = p.join(_stateDir, 'device_${target.device.name}.log');
  await _startInBackground(
    worktree,
    _flutterRunArgs(target, backend),
    log,
    pidFile: p.join(_stateDir, 'device_${target.device.name}.pid'),
  );
  await _waitForReady(log, target.label);
  await Future<void>.delayed(const Duration(seconds: 5));
  target.screenshot = await _screenshot(target);
}

/// `install: {upgrade_from: <branch>}`: that branch's build runs first (and
/// signs in, so it writes its local data), then the PR's build is installed
/// over it without erasing anything.
Future<void> _installUpgradeBase(
  String branch,
  _Target target,
  BackendConfig backend,
) async {
  final worktree = await _prepareWorktree(branch);
  _step('Installing $branch first on ${target.label} (upgrade test)');
  final log = p.join(_stateDir, 'upgrade_${target.device.name}.log');
  final pid = await _startInBackground(
    worktree,
    _flutterRunArgs(target, backend),
    log,
  );
  await _waitForReady(log, '$branch on ${target.label}');
  _info('Letting it run for 20 s so it writes its local data');
  await Future<void>.delayed(const Duration(seconds: 20));
  Process.killPid(pid);
}

Future<int> _startInBackground(
  String worktree,
  List<String> args,
  String log, {
  String? pidFile,
}) async {
  final command = ['flutter', ...args].map(shellQuote).join(' ');
  final result = await Process.run('/bin/sh', [
    '-c',
    'nohup $command > ${shellQuote(log)} 2>&1 < /dev/null & echo \$!',
  ], workingDirectory: worktree);
  final pid = int.parse('${result.stdout}'.trim());
  if (pidFile != null) File(pidFile).writeAsStringSync('$pid');
  return pid;
}

Future<void> _waitForReady(String log, String label) async {
  final failure = RegExp(
    r'Error launching|FAILURE:|Error \(Xcode\)|'
    r'Could not build|Lost connection to device|Exception:',
  );
  final deadline = DateTime.now().add(const Duration(minutes: 15));
  while (DateTime.now().isBefore(deadline)) {
    final text = File(log).existsSync() ? File(log).readAsStringSync() : '';
    if (text.contains(_readyLine)) {
      final build = RegExp(
        r'(Xcode build done|Built build\S*)[^\n]*',
      ).firstMatch(text)?.group(0);
      _info('Running on $label${build == null ? '' : ' ($build)'}');
      return;
    }
    final error = failure.firstMatch(text);
    if (error != null) {
      _fail(
        'The build for $label failed: '
        '${text.substring(error.start).split('\n').take(6).join('\n')}\n'
        'Full log: $log',
      );
    }
    await Future<void>.delayed(const Duration(seconds: 3));
  }
  _fail('The build for $label did not start within 15 minutes. Log: $log');
}

Future<String?> _screenshot(_Target target) async {
  final file = p.join(_stateDir, 'device_${target.device.name}.png');
  final result = switch (target.device.kind) {
    TestDeviceKind.iosSimulator => await Process.run('xcrun', [
      'simctl',
      'io',
      target.id,
      'screenshot',
      file,
    ]),
    TestDeviceKind.androidDevice ||
    TestDeviceKind.androidEmulator => await Process.run('/bin/sh', [
      '-c',
      'adb -s ${shellQuote(target.id)} exec-out screencap -p > '
          '${shellQuote(file)}',
    ]),
    _ => null,
  };
  return result?.exitCode == 0 ? file : null;
}

/// Stops every `flutter run` and `flutter attach` this tool started (the apps
/// stay installed). With [shutDownSimulators] (`--stop`) it also shuts down
/// the simulators the last setup used and the Android emulator: a debug app
/// keeps using a lot of CPU after its flutter run has stopped. A new setup
/// reuses them, so it doesn't.
Future<void> _stopBuilds({
  bool quiet = false,
  bool shutDownSimulators = false,
}) async {
  var stopped = 0;
  for (final file in Directory(_stateDir).listSync().whereType<File>()) {
    if (!file.path.endsWith('.pid')) continue;
    final pid = int.tryParse(file.readAsStringSync().trim());
    if (pid != null && Process.killPid(pid)) stopped++;
    file.deleteSync();
  }
  if (!quiet) _info('Stopped $stopped running build(s)');
  if (!shutDownSimulators) return;
  await _shutDownEmulator(quiet: quiet);
  final simulators = File(p.join(_stateDir, 'simulators'));
  if (!simulators.existsSync()) return;
  for (final id in LineSplitter.split(simulators.readAsStringSync())) {
    if (id.isEmpty) continue;
    await Process.run('xcrun', ['simctl', 'shutdown', id]);
  }
  simulators.deleteSync();
  if (!quiet) _info('Shut down the simulators');
}

// ---------------------------------------------------------------------------
// Output
// ---------------------------------------------------------------------------

void _summary(
  int pr,
  TestSetup setup,
  BackendConfig backend,
  List<_Target> targets,
  String body,
) {
  _step('Ready to test PR #$pr');
  for (final target in targets) {
    final login = backend.login ? target.device.login : null;
    final account = login == null
        ? 'signed out'
        : _config.accounts[login] ?? login;
    stdout.writeln(
      '  ${target.device.name}: ${target.label}, $account'
      '${target.device.start == null ? '' : ', start at ${target.device.start}'}'
      '${target.screenshot == null ? '' : '\n     screenshot: ${target.screenshot}'}',
    );
  }
  if (!backend.login) {
    stdout.writeln('  Backend ${backend.name}: sign in by hand.');
  }
  if (setup.notes != null) stdout.writeln('  Notes: ${setup.notes}');
  stdout.writeln(
    '  Android: ${setup.android.yamlName}'
    '${setup.androidReason == null ? '' : ' (${setup.androidReason})'}',
  );
  stdout.writeln('  Stop the builds: test_env --stop. Logs: $_stateDir');
  final testPlan = body
      .replaceAll(RegExp(r'```ya?ml[^\n]*\n.*?```', dotAll: true), '')
      .trim();
  if (testPlan.isNotEmpty) stdout.writeln('\n$testPlan');
}

void _step(String message) => stdout.writeln('\n▸ $message');
void _info(String message) => stdout.writeln('  $message');

class _Failure implements Exception {
  _Failure(this.message);
  final String message;
}

Never _fail(String message) => throw _Failure(message);

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/// The checkout holding test_env.yaml: this folder or the nearest parent.
String _findProject() {
  var directory = Directory.current.absolute;
  while (true) {
    if (File(p.join(directory.path, configFileName)).existsSync()) {
      return directory.path;
    }
    final parent = directory.parent;
    if (parent.path == directory.path) {
      _fail(
        'No $configFileName here or in a parent folder. Run this from '
        'your app\'s checkout (create the file with /pr-test-kit:init).',
      );
    }
    directory = parent;
  }
}

TestEnvConfig _loadConfig() {
  try {
    return parseConfig(
      File(p.join(_project, configFileName)).readAsStringSync(),
    );
  } on FormatException catch (error) {
    _fail(error.message);
  }
}

/// state_dir from the config (relative to the checkout, `~` allowed), else
/// `<git common dir>/test_env`: one folder every worktree of the repo shares,
/// so the locks work across them.
Future<String> _resolveStateDir() async {
  final configured = _config.stateDir;
  if (configured != null) {
    return p.normalize(p.join(_project, _expandHome(configured)));
  }
  final common = (await _out('git', [
    '-C', _project, 'rev-parse', '--path-format=absolute', //
    '--git-common-dir',
  ])).trim();
  return p.join(common, 'test_env');
}

/// locks.heavy_path (absolute, `~/…`, or relative to the checkout), so
/// projects on one machine can share one heavy-job lock; else
/// `<state dir>/heavy.lock`.
Directory _heavyLock() {
  final configured = _config.heavyLockPath;
  return Directory(
    configured == null
        ? p.join(_stateDir, 'heavy.lock')
        : p.normalize(p.join(_project, _expandHome(configured))),
  );
}

String _expandHome(String path) => path.startsWith('~/')
    ? p.join(Platform.environment['HOME']!, path.substring(2))
    : path;

bool _existsOnBranch(String branch, String path) =>
    Process.runSync('git', [
      '-C', _project, 'cat-file', '-e', 'origin/$branch:$path', //
    ]).exitCode ==
    0;

Future<String> _git(List<String> args) =>
    _out('git', ['-C', _project, ...args]);

/// Fills `{name}` placeholders in a shell command with shell-quoted values.
String _fill(String command, Map<String, String> values) {
  var result = command;
  for (final MapEntry(:key, :value) in values.entries) {
    result = result.replaceAll('{$key}', shellQuote(value));
  }
  return result;
}

/// Runs a command and returns its stdout; fails with its stderr.
Future<String> _out(
  String executable,
  List<String> args, {
  String? workingDirectory,
}) async {
  final ProcessResult result;
  try {
    result = await Process.run(
      executable,
      args,
      workingDirectory: workingDirectory,
    );
  } on ProcessException {
    _fail('$executable not found: install it or put it on your PATH');
  }
  if (result.exitCode != 0) {
    _fail(
      '$executable ${args.take(3).join(' ')} failed: '
      '${'${result.stderr}'.trim()}',
    );
  }
  return '${result.stdout}';
}

/// Runs a command with its output passed through.
Future<void> _run(
  String executable,
  List<String> args, {
  String? workingDirectory,
}) async {
  final Process process;
  try {
    process = await Process.start(
      executable,
      args,
      workingDirectory: workingDirectory,
      mode: ProcessStartMode.inheritStdio,
    );
  } on ProcessException {
    _fail('$executable not found: install it or put it on your PATH');
  }
  if (await process.exitCode != 0) {
    _fail('$executable ${args.join(' ')} failed');
  }
}

/// Runs a shell command from test_env.yaml with its output passed through.
Future<void> _sh(String command, {required String workingDirectory}) async {
  _info('\$ $command');
  final process = await Process.start(
    '/bin/sh',
    ['-c', command],
    workingDirectory: workingDirectory,
    mode: ProcessStartMode.inheritStdio,
  );
  if (await process.exitCode != 0) _fail('Failed: $command');
}

String shellQuote(String value) => RegExp(r'^[\w@%+=:,./-]+$').hasMatch(value)
    ? value
    : "'${value.replaceAll("'", r"'\''")}'";
