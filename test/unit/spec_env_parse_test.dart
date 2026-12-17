import 'dart:io';

import 'package:cube_sandbox/src/exceptions.dart';
import 'package:cube_sandbox/src/harness_manifest.dart';
import 'package:cube_sandbox/src/resolver.dart';
import 'package:test/test.dart';

/// UT-1 (issue #214) — `spec.env.{pass,inject}` manifest parsing: the
/// SANDBOX_NAME: HOST_NAME order, the shorthand list form, list-or-map
/// (never mixed), duplicates, name charset, unknown keys, scalar inject
/// values, and the base-key rules of invariant 3 (pass never names a
/// base key on EITHER side; inject may set TZ/TERM/COLORTERM/LANG/LC_*
/// and never PATH/HOME/TMPDIR/PWD/USER/LOGNAME/SHELL/TERMINFO/
/// TERMINFO_DIRS). A duplicate YAML key — in a manifest OR anywhere in
/// it — must fail as ConfigException in the source's file:line +
/// `invalid yaml:` form (exit 2), never the bare YamlException crash (exit 255
/// today). The rekey path (E8) and `toYamlText()` must CARRY `spec.env`
/// or it is silently dropped.
void main() {
  late Directory tmp;
  late String home;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cube-sandbox-spec-env-');
    home = tmp.path;
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  /// A minimal valid manifest with [envBlock] spliced under `spec:`.
  String manifest(String envBlock) => '''
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: demo
spec:
  command: pi
  agentRoot: ~/.demo
$envBlock''';

  HarnessSpec parse(String envBlock, {String sourcePath = 'demo.yaml'}) =>
      HarnessSpec.fromYamlText(manifest(envBlock), sourcePath: sourcePath);

  group('UT-1: spec.env parses (SANDBOX: HOST, shorthand, round-trip)', () {
    test(
      'A2: pass map (rename + identity) + inject map parse and round-trip',
      () {
        final spec = parse(
          '  env:\n'
          '    pass:\n'
          '      API_KEY: ANTHROPIC_API_KEY\n'
          '      GITHUB_TOKEN: GITHUB_TOKEN\n'
          '    inject:\n'
          '      SCRATCH_HOST: localhost\n',
        );
        // The rendered text must CARRY spec.env (rekey/toYamlText seam) —
        // names on both sides of every mapping survive the round trip.
        final text = spec.toYamlText();
        expect(text, contains('pass:'), reason: 'env dropped by toYamlText');
        expect(text, contains('API_KEY'));
        expect(text, contains('ANTHROPIC_API_KEY'));
        expect(text, contains('GITHUB_TOKEN'));
        expect(text, contains('inject:'));
        expect(text, contains('SCRATCH_HOST'));
        expect(text, contains('localhost'));
        // Strict round trip: the rendered text reparses to the same text.
        final reparsed = HarnessSpec.fromYamlText(text, sourcePath: 'rt');
        expect(reparsed.toYamlText(), text);
      },
    );

    test('A3: shorthand pass list is identity mapping', () {
      final spec = parse('  env:\n    pass: [GITHUB_TOKEN, MY_KEY]\n');
      final text = spec.toYamlText();
      expect(text, contains('GITHUB_TOKEN'));
      expect(text, contains('MY_KEY'));
      final reparsed = HarnessSpec.fromYamlText(text, sourcePath: 'rt');
      expect(reparsed.toYamlText(), text, reason: 'round trip is stable');
    });

    test('A7: inject of an injectable base key (TZ) parses', () {
      final spec = parse('  env:\n    inject:\n      TZ: UTC\n');
      expect(spec.toYamlText(), contains('TZ'));
      expect(spec.toYamlText(), contains('UTC'));
    });

    test('inject of every injectable base key family parses', () {
      for (final key in [
        'TZ',
        'TERM',
        'COLORTERM',
        'LANG',
        'LC_ALL',
        'LC_MESSAGES',
      ]) {
        final spec = parse('  env:\n    inject:\n      $key: x\n');
        expect(
          spec.toYamlText(),
          contains(key),
          reason: '$key must be injectable',
        );
      }
    });
  });

  group('UT-1: parse-time refusals (exit 2, naming the source)', () {
    void expectRefused(String envBlock, {required String needle}) {
      expect(
        () => parse(envBlock),
        throwsA(
          isA<ConfigException>().having(
            (e) => e.message,
            'message',
            allOf(contains('demo.yaml'), contains(needle)),
          ),
        ),
        reason: 'env block refused:\n$envBlock',
      );
    }

    test('mixed list/map pass is refused', () {
      expectRefused(
        '  env:\n    pass:\n      - API_KEY: ANTHROPIC_API_KEY\n',
        needle: 'API_KEY',
      );
    });

    test('shorthand duplicates are refused', () {
      expectRefused('  env:\n    pass: [FOO, FOO]\n', needle: 'FOO');
    });

    test(
      'duplicate sandbox name (duplicate YAML key) in pass names file AND line',
      () {
        // Line 11 is the SECOND API_KEY — the duplicate (the yaml span
        // names the duplicate key's own line, verified against
        // package:yaml 3.1.4).
        final text = '''
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: demo
spec:
  command: pi
  agentRoot: ~/.demo
  env:
    pass:
      API_KEY: ANTHROPIC_API_KEY
      API_KEY: WORK_KEY
''';
        expect(
          () => HarnessSpec.fromYamlText(text, sourcePath: 'dup.yaml'),
          throwsA(
            isA<ConfigException>().having(
              (e) => e.message,
              'message',
              allOf([contains('dup.yaml:11:'), contains('invalid yaml')]),
            ),
          ),
          reason: 'duplicate mapping key must be ConfigException, not a crash',
        );
      },
    );

    test('duplicate YAML key ANYWHERE in a manifest is ConfigException '
        '(no exit-255 crash)', () {
      // The card's reproduction: `show x --yaml $'a: 1\na: 2'` is an
      // unhandled YamlException today (exit 255 + stack trace).
      expect(
        () => HarnessSpec.fromYamlText('a: 1\na: 2\n', sourcePath: 'x.yaml'),
        throwsA(
          isA<ConfigException>().having(
            (e) => e.message,
            'message',
            allOf([contains('x.yaml:'), contains('invalid yaml')]),
          ),
        ),
      );
    });

    test('invalid env name charset is refused on the sandbox side', () {
      expectRefused(
        '  env:\n    pass:\n      API-KEY: FOO\n',
        needle: 'API-KEY',
      );
    });

    test('invalid env name charset is refused on the host side', () {
      expectRefused(
        '  env:\n    pass:\n      API_KEY: anthropic-key\n',
        needle: 'API_KEY',
      );
    });

    test('invalid inject key charset is refused', () {
      expectRefused(
        '  env:\n    inject:\n      BAD-NAME: x\n',
        needle: 'BAD-NAME',
      );
    });

    test(
      'pass target ⊗ inject key on one sandbox name is refused (one file)',
      () {
        // EC3/invariant 5: forwarding a host value and injecting a literal
        // are different semantics — a SINGLE file fails at PARSE time,
        // naming the source (cross-source pairs fail at resolve time).
        expectRefused(
          '  env:\n'
          '    pass:\n'
          '      API_KEY: ANTHROPIC_API_KEY\n'
          '    inject:\n'
          '      API_KEY: x\n',
          needle: 'API_KEY',
        );
      },
    );

    test('unknown key under spec.env is refused', () {
      expectRefused('  env:\n    foo: 1\n', needle: 'foo');
    });

    test('non-scalar inject value is refused', () {
      expectRefused(
        '  env:\n    inject:\n      A:\n        b: c\n',
        needle: 'A',
      );
    });

    test('pass may not name a base key on the SANDBOX side', () {
      for (final k in ['PATH', 'HOME', 'TMPDIR', 'PWD', 'TERM']) {
        expectRefused('  env:\n    pass:\n      $k: SOMETHING\n', needle: k);
      }
    });

    test('pass may not name a base key on the HOST side', () {
      for (final k in ['PATH', 'HOME', 'TMPDIR', 'SHELL', 'LANG']) {
        expectRefused('  env:\n    pass:\n      FOO: $k\n', needle: k);
      }
    });

    test('A7: inject of a forbidden base key is refused (HOME)', () {
      expectRefused(
        '  env:\n    inject:\n      HOME: /tmp/x\n',
        needle: 'HOME',
      );
    });

    test('inject of every forbidden base key is refused', () {
      for (final k in [
        'PATH',
        'HOME',
        'TMPDIR',
        'PWD',
        'USER',
        'LOGNAME',
        'SHELL',
        'TERMINFO',
        'TERMINFO_DIRS',
      ]) {
        expectRefused('  env:\n    inject:\n      $k: x\n', needle: k);
      }
    });
  });

  group('UT-1: the rekey path (E8) carries spec.env', () {
    test('a file whose stem differs from metadata.name keeps its env '
        'through the rekey', () {
      final proj = '${tmp.path}/proj';
      Directory('$proj/.cube-sandbox').createSync(recursive: true);
      File('$proj/.cube-sandbox/other.yaml').writeAsStringSync(
        manifest(
          '  env:\n'
          '    pass:\n'
          '      API_KEY: ANTHROPIC_API_KEY\n'
          '    inject:\n'
          '      SCRATCH_HOST: localhost\n',
        ),
      );
      final resolved = HarnessResolver(cwd: proj, home: home).resolve('other');
      expect(resolved.spec.name, 'other', reason: 'rekeyed on the stem');
      final text = resolved.spec.toYamlText();
      expect(text, contains('API_KEY'), reason: 'pass dropped by the rekey');
      expect(text, contains('ANTHROPIC_API_KEY'));
      expect(
        text,
        contains('SCRATCH_HOST'),
        reason: 'inject dropped by the rekey',
      );
    });
  });
}
