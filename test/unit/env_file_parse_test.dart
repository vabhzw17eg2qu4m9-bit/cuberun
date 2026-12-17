import 'package:cube_sandbox/src/exceptions.dart';
import 'package:cube_sandbox/src/service_profiles.dart';
import 'package:test/test.dart';

/// UT-1 (issue #214, env-file position) — the env-file parser: ONE file
/// = one set (`--use-env <name>` reads `~/.cube-sandbox/env/<name>.yaml`),
/// top-level keys `apiVersion` (required), `description`, `pass`,
/// `inject`; anything else is exit 2 with file AND line. The SAME
/// pass/inject grammar and invariant-3 checks as the manifest apply (one
/// shared parser — the card: "Parser conventions … live in
/// service_profiles.dart — follow that module"): SANDBOX: HOST order,
/// shorthand list-or-map never mixed, duplicates, charset, scalar inject
/// values, base-key split, pass⊗inject on one name (one file fails at
/// PARSE time), duplicate YAML key => `<path>:<line>: invalid yaml:`.
///
/// API contract pinned here: `parseEnvFile(text, {path})` + `EnvFileDoc`
/// (service_profiles.dart, mirroring `parseServiceProfiles` minus the
/// grant paths — env files carry no paths, so no `home`). The stamp/
/// listing need no more than the two maps.
void main() {
  const path = '/Users/me/.cube-sandbox/env/set.yaml';

  EnvFileDoc parse(String text, {String sourcePath = path}) =>
      parseEnvFile(text, path: sourcePath);

  void expectRefused(String text, {required String needle}) {
    expect(
      () => parse(text),
      throwsA(
        isA<ConfigException>().having(
          (e) => e.message,
          'message',
          allOf(contains('set.yaml'), contains(needle)),
        ),
      ),
      reason: 'env file refused:\n$text',
    );
  }

  group('UT-1: env-file grammar (A4 shape)', () {
    test('description + pass map + inject map parse (SANDBOX: HOST)', () {
      final doc = parse('''
apiVersion: cube-sandbox/v1
description: Anthropic key
pass:
  API_KEY: ANTHROPIC_API_KEY
  GITHUB_TOKEN: GITHUB_TOKEN
inject:
  SCRATCH_HOST: localhost
''');
      expect(doc.pass, {
        'API_KEY': 'ANTHROPIC_API_KEY',
        'GITHUB_TOKEN': 'GITHUB_TOKEN',
      });
      expect(doc.inject, {'SCRATCH_HOST': 'localhost'});
    });

    test('pass shorthand list is identity mapping', () {
      final doc = parse(
        'apiVersion: cube-sandbox/v1\npass: [GITHUB_TOKEN, MY_KEY]\n',
      );
      expect(doc.pass, {'GITHUB_TOKEN': 'GITHUB_TOKEN', 'MY_KEY': 'MY_KEY'});
    });

    test('inject-only file is valid (B10: under a write grant)', () {
      final doc = parse(
        'apiVersion: cube-sandbox/v1\ninject:\n  SCRATCH_HOST: localhost\n',
      );
      expect(doc.pass, isEmpty);
      expect(doc.inject, {'SCRATCH_HOST': 'localhost'});
    });

    test('empty file body (apiVersion only) is valid', () {
      final doc = parse('apiVersion: cube-sandbox/v1\n');
      expect(doc.pass, isEmpty);
      expect(doc.inject, isEmpty);
    });
  });

  group('UT-1: env-file parse-time refusals (exit 2, file AND line)', () {
    test('apiVersion missing or wrong names the file', () {
      expect(
        () => parse('pass: [FOO]\n'),
        throwsA(
          isA<ConfigException>().having(
            (e) => e.message,
            'message',
            allOf([contains('set.yaml'), contains('apiVersion')]),
          ),
        ),
      );
      expectRefused(
        'apiVersion: cube-sandbox/v2\npass: [FOO]\n',
        needle: 'apiVersion',
      );
    });

    test('an unknown top-level key is refused with file AND line', () {
      expect(
        () => parse('apiVersion: cube-sandbox/v1\nfoo: 2\n'),
        throwsA(
          isA<ConfigException>().having(
            (e) => e.message,
            'message',
            allOf([contains('set.yaml:2:'), contains('foo')]),
          ),
        ),
      );
    });

    test(
      'B16: a duplicate pass key names file AND line, invalid yaml form',
      () {
        // Line 4 is the SECOND API_KEY — the duplicate (the yaml span names
        // the duplicate key's own line, verified against package:yaml 3.1.4
        // in the manifest position; same loader).
        expect(
          () => parse('''
apiVersion: cube-sandbox/v1
pass:
  API_KEY: ANTHROPIC_API_KEY
  API_KEY: WORK_KEY
'''),
          throwsA(
            isA<ConfigException>().having(
              (e) => e.message,
              'message',
              allOf([contains('set.yaml:4:'), contains('invalid yaml')]),
            ),
          ),
        );
      },
    );

    test('shorthand duplicates are refused', () {
      expectRefused(
        'apiVersion: cube-sandbox/v1\npass: [FOO, FOO]\n',
        needle: 'FOO',
      );
    });

    test('mixed list/map pass is refused', () {
      expectRefused(
        'apiVersion: cube-sandbox/v1\npass:\n  - API_KEY: ANTHROPIC_API_KEY\n',
        needle: 'API_KEY',
      );
    });

    test('pass target ⊗ inject key on one name is refused (one file)', () {
      expectRefused(
        'apiVersion: cube-sandbox/v1\n'
        'pass:\n  API_KEY: ANTHROPIC_API_KEY\n'
        'inject:\n  API_KEY: x\n',
        needle: 'API_KEY',
      );
    });

    test('invalid env name charset is refused on BOTH sides', () {
      expectRefused(
        'apiVersion: cube-sandbox/v1\npass:\n  API-KEY: FOO\n',
        needle: 'API-KEY',
      );
      expectRefused(
        'apiVersion: cube-sandbox/v1\npass:\n  API_KEY: anthropic-key\n',
        needle: 'API_KEY',
      );
      expectRefused(
        'apiVersion: cube-sandbox/v1\ninject:\n  BAD-NAME: x\n',
        needle: 'BAD-NAME',
      );
    });

    test(
      'pass may not name a base key on either side; inject the same split',
      () {
        for (final k in ['PATH', 'HOME', 'TMPDIR', 'PWD', 'TERM']) {
          expectRefused(
            'apiVersion: cube-sandbox/v1\npass:\n  $k: SOMETHING\n',
            needle: k,
          );
          expectRefused(
            'apiVersion: cube-sandbox/v1\npass:\n  FOO: $k\n',
            needle: k,
          );
        }
        for (final k in ['PATH', 'HOME', 'TMPDIR', 'SHELL', 'TERMINFO_DIRS']) {
          expectRefused(
            'apiVersion: cube-sandbox/v1\ninject:\n  $k: x\n',
            needle: k,
          );
        }
        // Injectables stay allowed (D6).
        final doc = parse(
          'apiVersion: cube-sandbox/v1\ninject:\n  TZ: UTC\n  LANG: C\n',
        );
        expect(doc.inject, {'TZ': 'UTC', 'LANG': 'C'});
      },
    );

    test('non-scalar inject value is refused', () {
      expectRefused(
        'apiVersion: cube-sandbox/v1\ninject:\n  A:\n    b: c\n',
        needle: 'A',
      );
    });
  });
}
