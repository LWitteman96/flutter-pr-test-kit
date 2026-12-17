import 'package:test/test.dart';
import 'package:test_env/src/config.dart';
import 'package:test_env/src/setup_block.dart';

/// A project with a resettable local backend and a staging one.
final _config = parseConfig('''
backends:
  local:
    start: backend start
    reset: backend reset
    apply_scenario: apply {file}
    scenarios_dir: seeds/scenarios
    set_flag: flag {key} {value}
  staging:
    login: false
accounts: [alice, mod, bob]
devices:
  ios_simulators: [My App A, My App B, My App C]
  android_emulator: {avd: My_App_Android}
''');

const _fullBlock = '''
# 🤖 agent test setup
branch: fix/missing-post
backend: local
database: reset
scenarios: [old_replaced_post]
flags: {challenges: true}
install: fresh
android:
  need: recommended
  reason: back button behaviour
devices:
  - name: A
    kind: ios-simulator
    login: alice
    start: /feed
  - name: B
    kind: android-device
    login: mod
notes: offline steps on the phone
''';

TestSetup _parse(String yaml) => parseTestSetup(yaml);

void main() {
  group('extractTestSetupYaml', () {
    test('finds the marked block in a PR body or comment', () {
      const markdown =
          '''
Some text.

```yaml
other: block
```

## Test setup
```yaml
$_fullBlock```

1. Step one''';

      expect(extractTestSetupYaml(markdown), _fullBlock);
    });

    test('accepts a yml fence and returns null without a marked block', () {
      expect(extractTestSetupYaml('```yml\n$_fullBlock```'), _fullBlock);
      expect(extractTestSetupYaml('```yaml\nbranch: x\n```'), isNull);
      expect(extractTestSetupYaml('no fences at all'), isNull);
    });
  });

  group('parseTestSetup', () {
    test('reads every field', () {
      final setup = _parse(_fullBlock);

      expect(setup.branch, 'fix/missing-post');
      expect(setup.backend, 'local');
      expect(setup.resetDatabase, isTrue);
      expect(setup.scenarios, ['old_replaced_post']);
      expect(setup.flags, {'challenges': true});
      expect(setup.freshInstall, isTrue);
      expect(setup.upgradeFrom, isNull);
      expect(setup.android, AndroidNeed.recommended);
      expect(setup.androidReason, 'back button behaviour');
      expect(setup.devices.map((d) => d.name), ['A', 'B']);
      expect(setup.devices.first.kind, TestDeviceKind.iosSimulator);
      expect(setup.devices.first.start, '/feed');
      expect(setup.devices.last.kind, TestDeviceKind.androidDevice);
      expect(setup.devices.last.login, 'mod');
      expect(setup.notes, 'offline steps on the phone');
    });

    test('uses defaults for a minimal block', () {
      final setup = _parse('branch: x\ndevices:\n  - login: bob\n');

      expect(setup.backend, isNull);
      expect(setup.backendIn(_config).name, 'local');
      expect(setup.resetDatabase, isNull);
      expect(setup.resetsDatabase(_config), isTrue);
      expect(setup.freshInstall, isTrue);
      expect(setup.android, AndroidNeed.notNeeded);
      expect(setup.scenarios, isEmpty);
      expect(setup.devices.single.name, 'A');
      expect(setup.devices.single.kind, TestDeviceKind.iosSimulator);
    });

    test('keeps the database by default on staging', () {
      final setup = _parse(
        'branch: x\nbackend: staging\ndevices:\n  - name: A\n',
      );

      expect(setup.resetsDatabase(_config), isFalse);
    });

    test('reads an upgrade install and "none" as signed out', () {
      final setup = _parse(
        'branch: x\ninstall: {upgrade_from: develop}\n'
        'devices:\n  - login: none\n  - login: guest\n',
      );

      expect(setup.freshInstall, isFalse);
      expect(setup.upgradeFrom, 'develop');
      expect(setup.devices.map((d) => d.login), [null, null]);
    });

    test('accepts android as a plain string', () {
      expect(
        _parse('branch: x\nandroid: required\ndevices:\n  - name: A\n').android,
        AndroidNeed.required,
      );
    });

    test('rejects what it cannot use, with a message', () {
      for (final yaml in [
        'not: [valid',
        '- a list',
        'devices:\n  - name: A\n',
        'branch: x\n',
        'branch: x\ndevices: []\n',
        'branch: x\ndatabase: wipe\ndevices:\n  - name: A\n',
        'branch: x\ninstall: twice\ndevices:\n  - name: A\n',
        'branch: x\nandroid: maybe\ndevices:\n  - name: A\n',
        'branch: x\ndevices:\n  - kind: windows-phone\n',
        'branch: x\ndevices:\n  - just a string\n',
      ]) {
        expect(() => _parse(yaml), throwsFormatException, reason: yaml);
      }
    });
  });

  group('validateTestSetup', () {
    List<String> validate(String yaml, {Set<String> scenarios = const {}}) =>
        validateTestSetup(
          _parse(yaml),
          _config,
          scenarioExists: scenarios.contains,
        );

    test('accepts a valid setup', () {
      expect(validate(_fullBlock, scenarios: {'old_replaced_post'}), isEmpty);
    });

    test('allows at most three simulators', () {
      String block(int count) =>
          'branch: x\ndevices:\n'
          '${List.generate(count, (i) => '  - {name: D$i}\n').join()}';

      expect(validate(block(3)), isEmpty);
      expect(validate(block(4)).join(), contains('4 simulators: at most 3'));
    });

    test('allows one Android emulator, within three virtual devices', () {
      const emulator = '  - {name: E, kind: android-emulator}\n';
      const simulators = '  - name: A\n  - name: B\n';
      expect(validate('branch: x\ndevices:\n$simulators$emulator'), isEmpty);
      expect(
        validate(
          'branch: x\ndevices:\n$emulator'
          '  - {name: F, kind: android-emulator}\n',
        ),
        [contains('2 Android emulators')],
      );
      expect(
        validate('branch: x\ndevices:\n$simulators  - name: C\n$emulator'),
        [contains('4 simulators and emulators')],
      );
    });

    test('reports unknown accounts and duplicate device names', () {
      final problems = validate(
        'branch: x\ndevices:\n  - {name: A, login: mallory}\n  - {name: A}\n',
      );

      expect(problems, hasLength(2));
      expect(problems.join(), contains('mallory'));
      expect(problems.join(), contains('two devices are called "A"'));
    });

    test('reports missing or badly named scenarios', () {
      expect(
        validate('branch: x\nscenarios: [gone]\ndevices:\n  - name: A\n'),
        [contains('gone.sql does not exist on x')],
      );
      expect(
        validate('branch: x\nscenarios: [Bad-Name]\ndevices:\n  - name: A\n'),
        [contains('lowercase')],
      );
    });

    test('reports logins, scenarios and flags on staging', () {
      final problems = validate(
        'branch: x\nbackend: staging\n'
        'flags: {a: true}\ndevices:\n  - login: alice\n',
      );

      expect(problems, hasLength(2));
    });

    test('reports a backend that is not in test_env.yaml', () {
      expect(validate('branch: x\nbackend: prod\ndevices:\n  - name: A\n'), [
        contains('backend "prod" is not in test_env.yaml'),
      ]);
    });

    test('reports what the backend has no command for', () {
      final bare = parseConfig(
        'backends:\n  remote:\n    api_url: https://x\n',
      );
      final problems = validateTestSetup(
        _parse(
          'branch: x\ndatabase: reset\nscenarios: [a]\n'
          'flags: {b: true}\ndevices:\n  - name: A\n',
        ),
        bare,
        scenarioExists: (_) => true,
      );

      expect(
        problems.join('\n'),
        allOf(
          contains('no reset'),
          contains('no apply_scenario'),
          contains('no set_flag'),
        ),
      );
    });

    test('reports an emulator when none is configured', () {
      final noEmulator = parseConfig('backends:\n  local:\n    start: s\n');
      expect(
        validateTestSetup(
          _parse('branch: x\ndevices:\n  - {kind: android-emulator}\n'),
          noEmulator,
          scenarioExists: (_) => true,
        ),
        [contains('no devices.android_emulator')],
      );
    });

    test('accepts any login when no accounts are configured', () {
      final open = parseConfig('backends:\n  local:\n    start: s\n');
      expect(
        validateTestSetup(
          _parse('branch: x\ndevices:\n  - login: anyone\n'),
          open,
          scenarioExists: (_) => true,
        ),
        isEmpty,
      );
    });

    test('accepts an emulator as the Android device of a required test', () {
      expect(
        validate(
          'branch: x\nandroid: required\ndevices:\n'
          '  - {name: E, kind: android-emulator}\n',
        ),
        isEmpty,
      );
    });

    test('reports a required Android test without an Android device', () {
      expect(
        validate('branch: x\nandroid: required\ndevices:\n  - name: A\n'),
        [contains('no Android device')],
      );
    });
  });
}
