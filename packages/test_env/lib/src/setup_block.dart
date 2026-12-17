import 'package:yaml/yaml.dart';

import 'config.dart';

/// Marks the YAML block that describes how to set up a PR's manual test
/// (see README.md). Its first line in the fenced block.
const testSetupMarker = '# 🤖 agent test setup';

/// What kind of device a test needs.
enum TestDeviceKind {
  iosSimulator('ios-simulator'),
  iosDevice('ios-device'),
  androidDevice('android-device'),
  androidEmulator('android-emulator');

  const TestDeviceKind(this.yamlName);
  final String yamlName;

  bool get isPhysical => this == iosDevice || this == androidDevice;
  bool get isAndroid => this == androidDevice || this == androidEmulator;
}

/// Whether a PR needs testing on Android, judged from what it changes.
enum AndroidNeed {
  required('required'),
  recommended('recommended'),
  notNeeded('not_needed');

  const AndroidNeed(this.yamlName);
  final String yamlName;
}

/// One device of a test setup.
class TestDevice {
  const TestDevice({
    required this.name,
    required this.kind,
    this.login,
    this.start,
  });

  /// Short label for the device in the summary and the log file names.
  final String name;
  final TestDeviceKind kind;

  /// Seeded account (`DEV_LOGIN`); null starts signed out (or for guest mode).
  final String? login;

  /// Route to open first, e.g. `/feed`. Only shown in the summary: the tester
  /// (or agent) navigates there.
  final String? start;
}

/// A PR's test setup block, parsed.
class TestSetup {
  const TestSetup({
    required this.branch,
    required this.backend,
    required this.resetDatabase,
    required this.scenarios,
    required this.flags,
    required this.freshInstall,
    required this.upgradeFrom,
    required this.android,
    required this.androidReason,
    required this.devices,
    required this.notes,
  });

  final String branch;

  /// A backend from test_env.yaml; null means its default_backend.
  final String? backend;

  /// `database: reset` (true) or `keep` (false); null means reset when the
  /// backend has a reset command.
  final bool? resetDatabase;

  /// Files `<scenarios_dir>/<name>.sql`, applied after the seed.
  final List<String> scenarios;

  /// Feature flags to switch on or off (the backend's set_flag command).
  final Map<String, bool> flags;

  /// `install: fresh`: uninstall the app first, which clears its data.
  final bool freshInstall;

  /// `install: {upgrade_from: develop}`: install that branch's build first,
  /// then the PR's build over it, like a user's update.
  final String? upgradeFrom;

  final AndroidNeed android;
  final String? androidReason;
  final List<TestDevice> devices;
  final String? notes;

  /// The backend this setup uses.
  BackendConfig backendIn(TestEnvConfig config) =>
      config.backend(backend ?? config.defaultBackend);

  /// Whether the setup resets the backend's database.
  bool resetsDatabase(TestEnvConfig config) =>
      resetDatabase ?? backendIn(config).reset != null;
}

/// Finds the setup block in [markdown] (a PR body or comment): the first
/// ```yaml fence whose first line is [testSetupMarker]. Returns its YAML, or
/// null when there is none.
String? extractTestSetupYaml(String markdown) {
  final fence = RegExp(r'```ya?ml[^\n]*\n(.*?)```', dotAll: true);
  for (final match in fence.allMatches(markdown)) {
    final body = match.group(1)!;
    if (body.trimLeft().startsWith(testSetupMarker)) return body;
  }
  return null;
}

/// Parses a setup block. Throws [FormatException] with a readable message for
/// anything it can't use, so a broken block is reported instead of guessed at.
TestSetup parseTestSetup(String yaml) {
  final Object? document;
  try {
    document = loadYaml(yaml);
  } on YamlException catch (error) {
    throw FormatException('The test setup is not valid YAML: ${error.message}');
  }
  if (document is! YamlMap) {
    throw const FormatException('The test setup must be a YAML mapping');
  }

  final branch = _string(document, 'branch', required: true)!;
  final backend = _string(document, 'backend');
  final resetDatabase = switch (_string(document, 'database')) {
    null => null,
    'reset' => true,
    'keep' => false,
    final other => throw FormatException(
      'database must be reset or keep, not "$other"',
    ),
  };

  final (freshInstall, upgradeFrom) = switch (document['install']) {
    null || 'fresh' => (true, null),
    'keep' => (false, null),
    final YamlMap map when map['upgrade_from'] is String => (
      false,
      map['upgrade_from'] as String,
    ),
    final other => throw FormatException(
      'install must be fresh, keep or {upgrade_from: <branch>}, not "$other"',
    ),
  };

  final (android, androidReason) = switch (document['android']) {
    null => (AndroidNeed.notNeeded, null),
    final String value => (_androidNeed(value), null),
    final YamlMap map => (
      _androidNeed('${map['need']}'),
      map['reason'] as String?,
    ),
    final other => throw FormatException(
      'android must be a string or a mapping: $other',
    ),
  };

  final devicesNode = document['devices'];
  if (devicesNode is! YamlList || devicesNode.isEmpty) {
    throw const FormatException('devices must list at least one device');
  }
  final devices = [
    for (final (index, node) in devicesNode.indexed) _device(node, index),
  ];

  return TestSetup(
    branch: branch,
    backend: backend,
    resetDatabase: resetDatabase,
    scenarios: [
      for (final scenario in document['scenarios'] as YamlList? ?? YamlList())
        '$scenario',
    ],
    flags: {
      for (final MapEntry(:key, :value)
          in (document['flags'] as YamlMap? ?? YamlMap()).entries)
        '$key': value == true,
    },
    freshInstall: freshInstall,
    upgradeFrom: upgradeFrom,
    android: android,
    androidReason: androidReason,
    devices: devices,
    notes: _string(document, 'notes'),
  );
}

AndroidNeed _androidNeed(String value) => AndroidNeed.values.firstWhere(
  (need) => need.yamlName == value,
  orElse: () => throw FormatException(
    'android must be required, recommended or not_needed, not "$value"',
  ),
);

TestDevice _device(Object? node, int index) {
  if (node is! YamlMap) {
    throw FormatException('device ${index + 1} must be a mapping');
  }
  final kindName = _string(node, 'kind') ?? 'ios-simulator';
  final kind = TestDeviceKind.values.firstWhere(
    (kind) => kind.yamlName == kindName,
    orElse: () => throw FormatException(
      'device ${index + 1}: unknown kind "$kindName" '
      '(${TestDeviceKind.values.map((k) => k.yamlName).join(', ')})',
    ),
  );
  final login = _string(node, 'login');
  return TestDevice(
    name: _string(node, 'name') ?? String.fromCharCode(65 + index),
    kind: kind,
    login: login == null || login == 'none' || login == 'guest' ? null : login,
    start: _string(node, 'start'),
  );
}

String? _string(YamlMap map, String key, {bool required = false}) {
  final value = map[key];
  if (value == null) {
    if (required) throw FormatException('$key is missing');
    return null;
  }
  return '$value'.trim().isEmpty ? null : '$value'.trim();
}

/// Problems a parsed setup has that parsing can't see, against the
/// project's [config]. [scenarioExists] tells whether
/// `<scenarios_dir>/<name>.sql` exists on the PR's branch. An empty list means
/// the setup can be built.
List<String> validateTestSetup(
  TestSetup setup,
  TestEnvConfig config, {
  required bool Function(String scenario) scenarioExists,
}) {
  final problems = <String>[];
  final backendName = setup.backend ?? config.defaultBackend;
  final backend = config.backends[backendName];
  if (backend == null) {
    return [
      'backend "$backendName" is not in test_env.yaml '
          '(${config.backends.keys.join(', ')})',
    ];
  }
  final names = <String>{};
  for (final device in setup.devices) {
    if (!names.add(device.name)) {
      problems.add('two devices are called "${device.name}"');
    }
    final login = device.login;
    if (login != null &&
        config.accounts.isNotEmpty &&
        !config.accounts.containsKey(login)) {
      problems.add(
        'device ${device.name}: "$login" is not a seeded account '
        '(${config.accounts.keys.join(', ')}, or none)',
      );
    }
    if (login != null && !backend.login) {
      problems.add(
        'device ${device.name}: login does not work on the '
        '$backendName backend; sign in by hand there',
      );
    }
  }
  if (setup.resetsDatabase(config) && backend.reset == null) {
    problems.add(
      'database: reset, but the $backendName backend has no '
      'reset command',
    );
  }
  if (setup.scenarios.isNotEmpty && backend.applyScenario == null) {
    problems.add(
      'scenarios, but the $backendName backend has no '
      'apply_scenario command',
    );
  }
  if (setup.flags.isNotEmpty && backend.setFlag == null) {
    problems.add('flags, but the $backendName backend has no set_flag command');
  }
  for (final scenario in setup.scenarios) {
    if (!RegExp(r'^[a-z0-9_]+$').hasMatch(scenario)) {
      problems.add('scenario "$scenario": use lowercase letters, digits and _');
    } else if (backend.applyScenario != null && !scenarioExists(scenario)) {
      problems.add(
        'scenario "$scenario": ${backend.scenariosDir ?? '.'}/'
        '$scenario.sql does not exist on ${setup.branch}',
      );
    }
  }
  final simulators = setup.devices
      .where((device) => device.kind == TestDeviceKind.iosSimulator)
      .length;
  if (simulators > config.maxSimulators) {
    problems.add(
      '$simulators simulators: at most ${config.maxSimulators} '
      '(${config.simulators.take(config.maxSimulators).join(', ')})',
    );
  }
  final emulators = setup.devices
      .where((device) => device.kind == TestDeviceKind.androidEmulator)
      .length;
  if (emulators > config.maxEmulators) {
    problems.add(
      config.emulator == null
          ? 'an Android emulator, but test_env.yaml has no '
                'devices.android_emulator'
          : '$emulators Android emulators: at most ${config.maxEmulators} '
                '(${config.emulator!.avd})',
    );
  }
  if (simulators + emulators > config.maxVirtualDevices) {
    problems.add(
      '${simulators + emulators} simulators and emulators: at most '
      '${config.maxVirtualDevices} (more overload the machine)',
    );
  }
  if (setup.android == AndroidNeed.required &&
      !setup.devices.any((device) => device.kind.isAndroid)) {
    problems.add('android is required, but no Android device is listed');
  }
  return problems;
}
