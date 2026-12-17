import 'dart:io';

import 'package:test/test.dart';
import 'package:test_env/src/cli.dart' show pickSimulatorType;
import 'package:test_env/src/config.dart';

void main() {
  group('parseConfig', () {
    test('reads the shipped template', () {
      final template = File('../../plugin/skills/init/templates/test_env.yaml');
      final config = parseConfig(template.readAsStringSync());

      expect(config.backends.keys, ['local', 'staging']);
      expect(config.defaultBackend, 'local');
      final local = config.backend('local');
      expect(local.isManaged, isTrue);
      expect(local.apiUrl, 'http://127.0.0.1:54321');
      expect(local.adbReverse, [54321]);
      expect(local.applyScenario, contains('{file}'));
      expect(config.backend('staging').login, isFalse);
      expect(config.loginDefine, 'DEV_LOGIN');
      expect(config.loginFile, 'dev_login');
      expect(config.accounts.keys, containsAll(['alice', 'moderator']));
      expect(config.simulators, hasLength(3));
      expect(config.emulator!.avd, 'my_app_android');
    });

    test('uses defaults for a minimal config', () {
      final config = parseConfig('backends:\n  local:\n    start: up\n');

      expect(config.repo, isNull);
      expect(config.worktreePath, '../worktrees/{branch}');
      expect(config.worktreeCreate, 'git worktree add {path} {branch}');
      expect(config.stateDir, isNull);
      expect(config.defaultBackend, 'local');
      expect(config.entryPoint, 'lib/main.dart');
      expect(config.loginDefine, 'DEV_LOGIN');
      expect(config.loginFile, 'dev_login');
      expect(config.playbook, 'docs/testing/tests-playbook.md');
      expect(config.accounts, isEmpty);
      expect(config.simulators, ['Test A']);
      expect(config.simulatorType, newestIphonePro);
      expect(config.emulator, isNull);
      expect(config.maxSimulators, 1);
      expect(config.maxEmulators, 0);
      expect(config.maxVirtualDevices, 3);
      expect(config.backend('local').login, isTrue);
      expect(config.backend('local').adbReverse, isEmpty);
    });

    test('fills the flavor into the app paths', () {
      final config = parseConfig('''
backends:
  dev: {flavor: dev}
  plain: {}
app:
  entry_point: lib/main_{flavor}.dart
  ios_bundle_id: com.example.my_app.{flavor}
  android_package: com.example.my_app.{flavor}
''');

      expect(config.entryPointFor('dev'), 'lib/main_dev.dart');
      expect(config.bundleIdFor('dev'), 'com.example.my_app.dev');
      expect(config.packageFor('dev'), 'com.example.my_app.dev');
      expect(config.backend('plain').flavor, isNull);
    });

    test('reads accounts as a list or as name → label', () {
      expect(
        parseConfig('backends: {a: {}}\naccounts: [alice, bob]\n').accounts,
        {'alice': 'alice', 'bob': 'bob'},
      );
      expect(
        parseConfig(
          'backends: {a: {}}\n'
          'accounts: {alice: alice@example.com, bob: }\n',
        ).accounts,
        {'alice': 'alice@example.com', 'bob': 'bob'},
      );
    });

    test('turns the shared simulator build off with file: none', () {
      expect(
        parseConfig('backends: {a: {}}\nlogin: {file: none}\n').loginFile,
        isNull,
      );
      expect(
        parseConfig('backends: {a: {}}\nlogin: {file: false}\n').loginFile,
        isNull,
      );
      expect(
        parseConfig('backends: {a: {}}\nlogin: {file: who}\n').loginFile,
        'who',
      );
    });

    test('reverses only the port of a backend on this machine', () {
      final config = parseConfig('''
backends:
  local: {api_url: 'http://localhost:8080'}
  remote: {api_url: 'https://api.example.com'}
  custom: {api_url: 'http://127.0.0.1:1', adb_reverse: [1, 2]}
''');

      expect(config.backend('local').adbReverse, [8080]);
      expect(config.backend('remote').adbReverse, isEmpty);
      expect(config.backend('custom').adbReverse, [1, 2]);
    });

    test('rejects what it cannot use, naming the key', () {
      for (final (yaml, message) in [
        ('not: [valid', 'not valid YAML'),
        ('- a list', 'must be a YAML mapping'),
        ('repo: x\n', 'backends is missing'),
        ('backends: {}\n', 'at least one backend'),
        ('backends: {a: {}}\ntypo: 1\n', 'unknown key "typo"'),
        ('backends: {a: {stat: x}}\n', 'backends.a: unknown key "stat"'),
        ('backends: {a: {}}\ndefault_backend: b\n', '"b" is not one'),
        ('backends: {a: {apply_scenario: psql}}\n', 'must use {file}'),
        ('backends: {a: {set_flag: "x {key}"}}\n', '{key} and {value}'),
        ('backends: {a: {reset: r}}\n', 'reset but no start'),
        ('backends: {a: {login: maybe}}\n', 'must be true/false'),
        ('backends: {a: {adb_reverse: [x]}}\n', 'list of numbers'),
        ('backends: {a: {}}\naccounts: 3\n', 'accounts must be'),
        ('backends: {a: {}}\ndevices: {ios_simulators: [A, A]}\n', 'twice'),
        (
          'backends: {a: {}}\ndevices: {android_emulator: {port: 1}}\n',
          'avd is missing',
        ),
        ('backends: {a: {}}\nlimits: {simulators: 2}\n', 'names only 1'),
      ]) {
        expect(
          () => parseConfig(yaml),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains(message),
            ),
          ),
          reason: yaml,
        );
      }
    });
  });

  group('pickSimulatorType', () {
    const names = [
      'iPhone 16 Pro', 'iPhone 9 Pro', 'iPhone 17 Pro', 'iPhone 17 Pro Max', //
      'iPad Air',
    ];

    test('picks the highest numbered iPhone Pro', () {
      expect(pickSimulatorType(names, newestIphonePro), 'iPhone 17 Pro');
    });

    test('picks an exact type, or nothing when it is missing', () {
      expect(pickSimulatorType(names, 'iPad Air'), 'iPad Air');
      expect(pickSimulatorType(names, 'iPhone 3G'), isNull);
      expect(pickSimulatorType(const ['iPad Air'], newestIphonePro), isNull);
    });
  });
}
