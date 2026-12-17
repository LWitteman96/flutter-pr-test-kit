// The project's test_env.yaml: everything the CLI needs to know about one
// app. See README.md for the full schema with comments.

import 'package:yaml/yaml.dart';

/// One backend a setup block can name (`backend: local`).
class BackendConfig {
  const BackendConfig({
    required this.name,
    this.flavor,
    this.apiUrl,
    this.healthUrl,
    this.status,
    this.start,
    this.stop,
    this.restartIfStatusMatches,
    this.reset,
    this.afterReset = const [],
    this.applyScenario,
    this.scenariosDir,
    this.setFlag,
    this.requiredFiles = const [],
    this.adbReverse = const [],
    this.login = true,
    this.dartDefines = const {},
  });

  final String name;

  /// `--flavor` for flutter, and `{flavor}` in the app paths. Null: no flavor.
  final String? flavor;
  final String? apiUrl;

  /// Waited on after start and reset; any status below 500 counts as up.
  final String? healthUrl;

  /// Shell commands, run in the PR's worktree.
  final String? status;
  final String? start;
  final String? stop;
  final RegExp? restartIfStatusMatches;
  final String? reset;
  final List<String> afterReset;

  /// Applies one scenario; `{file}` is its path in the worktree.
  final String? applyScenario;
  final String? scenariosDir;

  /// Sets one feature flag; `{key}` and `{value}` (true/false).
  final String? setFlag;

  /// Files the PR's branch must have, checked by `--check`.
  final List<String> requiredFiles;

  /// Ports an Android device or emulator reaches on the Mac via adb reverse.
  final List<int> adbReverse;

  /// Whether devices may sign in as a seeded account on this backend.
  final bool login;

  /// Passed to every build; `{host}` is 127.0.0.1, or the Mac's LAN address
  /// on a physical iPhone, `{api_url}` the backend's address.
  final Map<String, String> dartDefines;

  /// Whether this backend is managed by the CLI (started, waited on).
  bool get isManaged => start != null || reset != null;
}

class AndroidEmulatorConfig {
  const AndroidEmulatorConfig({
    required this.avd,
    this.port = 5570,
    this.device = 'pixel_9a',
  });
  final String avd;
  final int port;

  /// `avdmanager -d`, used only when the AVD is created.
  final String device;
}

class TestEnvConfig {
  const TestEnvConfig({
    this.repo,
    required this.worktreePath,
    required this.worktreeCreate,
    this.stateDir,
    required this.defaultBackend,
    required this.backends,
    required this.entryPoint,
    this.iosBundleId,
    this.androidPackage,
    required this.loginDefine,
    this.loginFile,
    required this.accounts,
    required this.simulators,
    required this.simulatorType,
    this.emulator,
    this.openSimulatorApp = true,
    this.shutDownOtherSimulators = false,
    this.heavyLockPath,
    required this.maxSimulators,
    required this.maxEmulators,
    required this.maxVirtualDevices,
    this.playbook = 'docs/testing/tests-playbook.md',
  });

  /// The Tests playbook the test-run skill reads and keeps up. The CLI only
  /// passes it through.
  final String playbook;

  /// GitHub `owner/name`; null lets `gh` take it from the checkout.
  final String? repo;

  /// Where a PR's worktree goes, relative to the checkout holding
  /// test_env.yaml. `{branch}` is the branch with `/` replaced by `_`.
  final String worktreePath;

  /// Creates it; `{branch}` and `{path}`.
  final String worktreeCreate;

  /// Logs, screenshots and locks. Null: `<git common dir>/test_env`, shared
  /// by every worktree.
  final String? stateDir;
  final String defaultBackend;
  final Map<String, BackendConfig> backends;

  /// `{flavor}` is replaced.
  final String entryPoint;
  final String? iosBundleId;
  final String? androidPackage;

  /// The dart define a phone build gets the account in.
  final String loginDefine;

  /// The file in the simulator app's tmp folder the account goes in, so every
  /// simulator shares one build (default `dev_login`). Null (`file: none`):
  /// one flutter run build per simulator, with the define.
  final String? loginFile;

  /// Seeded account name → what the summary shows (e.g. its email).
  final Map<String, String> accounts;

  /// The fixed simulators setups reuse, in the order of the block's simulators.
  final List<String> simulators;

  /// `newest iPhone Pro`, or an exact simctl device type name.
  final String simulatorType;
  final AndroidEmulatorConfig? emulator;
  final bool openSimulatorApp;

  /// Whether a setup also shuts down booted simulators that aren't in
  /// [simulators] (by hand, or another project's). Off by default: they may
  /// be another project's test.
  final bool shutDownOtherSimulators;

  /// The heavy-job lock folder, to share one lock between projects on one
  /// machine. Null: `<state dir>/heavy.lock`.
  final String? heavyLockPath;
  final int maxSimulators;
  final int maxEmulators;
  final int maxVirtualDevices;

  BackendConfig backend(String name) => backends[name]!;

  String entryPointFor(String? flavor) => _fill(entryPoint, flavor);
  String? bundleIdFor(String? flavor) =>
      iosBundleId == null ? null : _fill(iosBundleId!, flavor);
  String? packageFor(String? flavor) =>
      androidPackage == null ? null : _fill(androidPackage!, flavor);

  static String _fill(String template, String? flavor) =>
      template.replaceAll('{flavor}', flavor ?? '');
}

const newestIphonePro = 'newest iPhone Pro';

/// Parses test_env.yaml. Throws [FormatException] naming the bad key.
TestEnvConfig parseConfig(String text) {
  final Object? document;
  try {
    document = loadYaml(text);
  } on YamlException catch (error) {
    throw FormatException('test_env.yaml is not valid YAML: ${error.message}');
  }
  if (document is! YamlMap) {
    throw const FormatException('test_env.yaml must be a YAML mapping');
  }
  final root = _Map(document, 'test_env.yaml');
  root.only(const [
    'repo', 'worktree', 'state_dir', 'default_backend', 'backends', 'app', //
    'login', 'accounts', 'devices', 'limits', 'playbook', 'locks',
  ]);

  final worktree = root.map('worktree');
  worktree?.only(const ['path', 'create']);

  final backendsNode = root.map('backends', required: true)!;
  final backends = {
    for (final name in backendsNode.keys)
      name: _backend(name, backendsNode.map(name, required: true)!),
  };
  if (backends.isEmpty) {
    throw const FormatException('backends must list at least one backend');
  }
  final defaultBackend = root.string('default_backend') ?? backends.keys.first;
  if (!backends.containsKey(defaultBackend)) {
    throw FormatException(
      'default_backend "$defaultBackend" is not one of '
      'the backends (${backends.keys.join(', ')})',
    );
  }

  final app = root.map('app');
  app?.only(const ['entry_point', 'ios_bundle_id', 'android_package']);
  final login = root.map('login');
  login?.only(const ['define', 'file']);

  final accounts = switch (document['accounts']) {
    null => <String, String>{},
    final YamlList list => {for (final name in list) '$name': '$name'},
    final YamlMap map => {
      for (final MapEntry(:key, :value) in map.entries)
        '$key': '${value ?? key}',
    },
    _ => throw const FormatException(
      'accounts must be a list of names or a mapping name → label',
    ),
  };

  final devices = root.map('devices');
  devices?.only(const [
    'ios_simulators', 'ios_simulator_type', 'android_emulator',
    'open_simulator_app', 'shut_down_other_simulators', //
  ]);
  final simulators = devices?.strings('ios_simulators') ?? const ['Test A'];
  if (simulators.toSet().length != simulators.length) {
    throw const FormatException('devices.ios_simulators has a name twice');
  }
  final emulatorNode = devices?.map('android_emulator');
  emulatorNode?.only(const ['avd', 'port', 'device']);
  final emulator = emulatorNode == null
      ? null
      : AndroidEmulatorConfig(
          avd: emulatorNode.string('avd', required: true)!,
          port: emulatorNode.integer('port') ?? 5570,
          device: emulatorNode.string('device') ?? 'pixel_9a',
        );

  final locks = root.map('locks');
  locks?.only(const ['heavy_path']);
  final limits = root.map('limits');
  limits?.only(const ['simulators', 'emulators', 'virtual_devices']);
  final maxSimulators = limits?.integer('simulators') ?? simulators.length;
  if (maxSimulators > simulators.length) {
    throw FormatException(
      'limits.simulators is $maxSimulators, but '
      'devices.ios_simulators names only ${simulators.length}',
    );
  }

  return TestEnvConfig(
    repo: root.string('repo'),
    worktreePath: worktree?.string('path') ?? '../worktrees/{branch}',
    worktreeCreate:
        worktree?.string('create') ?? 'git worktree add {path} {branch}',
    stateDir: root.string('state_dir'),
    defaultBackend: defaultBackend,
    backends: backends,
    entryPoint: app?.string('entry_point') ?? 'lib/main.dart',
    iosBundleId: app?.string('ios_bundle_id'),
    androidPackage: app?.string('android_package'),
    loginDefine: login?.string('define') ?? 'DEV_LOGIN',
    // `file: none` (or false): no shared build, one flutter run per simulator.
    loginFile: switch (login?.node['file']) {
      null => 'dev_login',
      false || 'none' => null,
      _ => login!.string('file'),
    },
    playbook: root.string('playbook') ?? 'docs/testing/tests-playbook.md',
    accounts: accounts,
    simulators: simulators,
    simulatorType: devices?.string('ios_simulator_type') ?? newestIphonePro,
    emulator: emulator,
    openSimulatorApp: devices?.boolean('open_simulator_app') ?? true,
    shutDownOtherSimulators:
        devices?.boolean('shut_down_other_simulators') ?? false,
    heavyLockPath: locks?.string('heavy_path'),
    maxSimulators: maxSimulators,
    maxEmulators: emulator == null ? 0 : limits?.integer('emulators') ?? 1,
    maxVirtualDevices: limits?.integer('virtual_devices') ?? 3,
  );
}

BackendConfig _backend(String name, _Map node) {
  node.only(const [
    'flavor', 'api_url', 'health_url', 'status', 'start', 'stop', //
    'restart_if_status_matches', 'reset', 'after_reset', 'apply_scenario',
    'scenarios_dir', 'set_flag', 'required_files', 'adb_reverse', 'login',
    'dart_defines',
  ]);
  final apiUrl = node.string('api_url');
  final restart = node.string('restart_if_status_matches');
  final applyScenario = node.string('apply_scenario');
  if (applyScenario != null && !applyScenario.contains('{file}')) {
    throw FormatException('backends.$name.apply_scenario must use {file}');
  }
  final setFlag = node.string('set_flag');
  if (setFlag != null &&
      !(setFlag.contains('{key}') && setFlag.contains('{value}'))) {
    throw FormatException('backends.$name.set_flag must use {key} and {value}');
  }
  if (node.string('reset') != null && node.string('start') == null) {
    throw FormatException('backends.$name has reset but no start command');
  }
  final defines = node.map('dart_defines');
  return BackendConfig(
    name: name,
    flavor: node.string('flavor'),
    apiUrl: apiUrl,
    healthUrl: node.string('health_url'),
    status: node.string('status'),
    start: node.string('start'),
    stop: node.string('stop'),
    restartIfStatusMatches: restart == null ? null : RegExp(restart),
    reset: node.string('reset'),
    afterReset: node.strings('after_reset') ?? const [],
    applyScenario: applyScenario,
    scenariosDir: node.string('scenarios_dir'),
    setFlag: setFlag,
    requiredFiles: node.strings('required_files') ?? const [],
    adbReverse: node.integers('adb_reverse') ?? _localPort(apiUrl),
    login: node.boolean('login') ?? true,
    dartDefines: {
      for (final key in defines?.keys ?? const <String>[])
        key: defines!.string(key) ?? '',
    },
  );
}

/// The port of [apiUrl] when it is on this machine: what an Android device
/// needs reversed to reach it.
List<int> _localPort(String? apiUrl) {
  final uri = apiUrl == null ? null : Uri.tryParse(apiUrl);
  if (uri == null || !{'127.0.0.1', 'localhost'}.contains(uri.host)) {
    return const [];
  }
  return [uri.port];
}

/// A YAML mapping with typed, path-named reads.
class _Map {
  _Map(this.node, this.path);
  final YamlMap node;
  final String path;

  Iterable<String> get keys => node.keys.map((key) => '$key');

  void only(List<String> allowed) {
    for (final key in keys) {
      if (!allowed.contains(key)) {
        throw FormatException(
          '$path: unknown key "$key" '
          '(expected ${allowed.join(', ')})',
        );
      }
    }
  }

  Object? _value(String key, bool required) {
    final value = node[key];
    if (value == null && required) {
      throw FormatException('$path: $key is missing');
    }
    return value;
  }

  String? string(String key, {bool required = false}) {
    final value = _value(key, required);
    if (value == null) return null;
    if (value is YamlMap || value is YamlList) {
      throw FormatException('$path.$key must be a single value');
    }
    final text = '$value'.trim();
    if (text.isEmpty && required) {
      throw FormatException('$path: $key is empty');
    }
    return text.isEmpty ? null : text;
  }

  int? integer(String key) {
    final value = node[key];
    if (value == null) return null;
    if (value is! int) throw FormatException('$path.$key must be a number');
    return value;
  }

  bool? boolean(String key) {
    final value = node[key];
    if (value == null) return null;
    if (value is! bool) throw FormatException('$path.$key must be true/false');
    return value;
  }

  _Map? map(String key, {bool required = false}) {
    final value = _value(key, required);
    if (value == null) return null;
    if (value is! YamlMap) {
      throw FormatException('$path.$key must be a mapping');
    }
    return _Map(value, path == 'test_env.yaml' ? key : '$path.$key');
  }

  List<String>? strings(String key) {
    final value = node[key];
    if (value == null) return null;
    if (value is! YamlList) throw FormatException('$path.$key must be a list');
    return [for (final item in value) '$item'];
  }

  List<int>? integers(String key) {
    final value = node[key];
    if (value == null) return null;
    if (value is! YamlList || value.any((item) => item is! int)) {
      throw FormatException('$path.$key must be a list of numbers');
    }
    return value.cast<int>().toList();
  }
}
