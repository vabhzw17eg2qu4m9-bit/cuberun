import 'dart:io';

import 'package:cube_sandbox/src/exceptions.dart';
import 'package:cube_sandbox/src/harness_manifest.dart';
import 'package:cube_sandbox/src/runtime.dart';
import 'package:test/test.dart';

/// Issue #214 invariant 7 — the resolve-time trust boundary: a `pass:`
/// from an untrusted manifest source (project profile D5/B9, piped-stdin
/// manifest D8/B11, `--file` under a write grant, or a `user`/env-dir
/// source whose OPENED realpath escapes the trusted dot-dir or sits under
/// a write grant — issue #214 P1) is refused naming the source; a trusted
/// kind (preset/inline/TTY) or a `--file` outside every write grant is
/// honored. And B10: a `--use-env` PATH set under a write grant may not
/// declare `pass:`. Everything is driven through the public
/// `resolveRuntime` signature with an explicit [ManifestSourceInfo] /
/// [EnvSetSelection] — no CLI, no subprocess.
void main() {
  late Directory tmp;
  late String proj;
  late String home;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cube-sandbox-trust-');
    proj = '${tmp.path}/proj';
    home = '${tmp.path}/home';
    Directory(proj).createSync(recursive: true);
    Directory(home).createSync(recursive: true);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  HarnessSpec specWithPass() => HarnessSpec.fromYamlText('''
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: demo
spec:
  command: /usr/bin/true
  agentRoot: ~/.demo
  env:
    pass:
      API_KEY: ANTHROPIC_API_KEY
''', sourcePath: 'demo.yaml');

  const Map<String, String> hostEnv = {
    'PATH': '/usr/bin:/bin',
    'ANTHROPIC_API_KEY': 'fixture-anthropic',
  };

  HarnessRuntime resolve({
    required ManifestSourceInfo? manifestSource,
    List<EnvSetSelection> envSets = const [],
  }) => resolveRuntime(
    specWithPass(),
    services: const {},
    cwd: proj,
    home: home,
    env: hostEnv,
    manifestSource: manifestSource,
    envSets: envSets,
  );

  group('trustedByKind pins the kind verdict before any grant check', () {
    test('preset/user/inline/TTY are trusted; project/piped/file are not', () {
      expect(
        const ManifestSourceInfo(kind: ManifestSourceKind.preset).trustedByKind,
        isTrue,
      );
      expect(
        const ManifestSourceInfo(kind: ManifestSourceKind.user).trustedByKind,
        isTrue,
      );
      expect(
        const ManifestSourceInfo(
          kind: ManifestSourceKind.inlineYaml,
        ).trustedByKind,
        isTrue,
      );
      expect(
        const ManifestSourceInfo(
          kind: ManifestSourceKind.ttyStdin,
        ).trustedByKind,
        isTrue,
      );
      expect(
        const ManifestSourceInfo(
          kind: ManifestSourceKind.project,
        ).trustedByKind,
        isFalse,
      );
      expect(
        const ManifestSourceInfo(
          kind: ManifestSourceKind.pipedStdin,
        ).trustedByKind,
        isFalse,
      );
      expect(
        const ManifestSourceInfo(kind: ManifestSourceKind.file).trustedByKind,
        isFalse,
      );
    });
  });

  group('issue #214 invariant 7: untrusted manifest sources refuse pass:', () {
    test('a project profile pass is refused (D5/B9)', () {
      expect(
        () => resolve(
          manifestSource: ManifestSourceInfo(
            kind: ManifestSourceKind.project,
            path: '$proj/.cube-sandbox/harness.yaml',
          ),
        ),
        throwsA(
          isA<ConfigException>().having(
            (e) => e.message,
            'message',
            contains('not allowed in a project profile'),
          ),
        ),
      );
    });

    test('a piped-stdin manifest pass is refused (D8/B11)', () {
      expect(
        () => resolve(
          manifestSource: const ManifestSourceInfo(
            kind: ManifestSourceKind.pipedStdin,
          ),
        ),
        throwsA(
          isA<ConfigException>().having(
            (e) => e.message,
            'message',
            contains('stdin is not a terminal'),
          ),
        ),
      );
    });

    test('a --file manifest under a write grant is refused (invariant 7)', () {
      // The run cwd is always a write grant — the manifest lives under it.
      expect(
        () => resolve(
          manifestSource: ManifestSourceInfo(
            kind: ManifestSourceKind.file,
            path: '$proj/manifest.yaml',
            realPath: '$proj/manifest.yaml',
          ),
        ),
        throwsA(
          isA<ConfigException>().having(
            (e) => e.message,
            'message',
            allOf(contains('--file'), contains('under a write grant')),
          ),
        ),
      );
    });

    test('a --file manifest outside every write grant is honored', () {
      final rt = resolve(
        manifestSource: ManifestSourceInfo(
          kind: ManifestSourceKind.file,
          path: '${tmp.path}/outside-manifest.yaml',
          realPath: '${tmp.path}/outside-manifest.yaml',
        ),
      );
      expect(rt.envPolicy.pass, {'API_KEY': 'ANTHROPIC_API_KEY'});
    });

    test(
      'a user manifest under a write grant is refused (P1: label earns no trust)',
      () {
        // cwd is always a write grant: a `user`-LABELLED manifest whose
        // opened realpath lands under it is refused — the lookup label
        // never decides trust (issue #214 P1).
        expect(
          () => resolve(
            manifestSource: ManifestSourceInfo(
              kind: ManifestSourceKind.user,
              path: '$home/.cube-sandbox/demo.yaml',
              realPath: '$proj/demo.yaml',
            ),
          ),
          throwsA(
            isA<ConfigException>().having(
              (e) => e.message,
              'message',
              allOf(contains('spec.env.pass refused'), contains('demo.yaml')),
            ),
          ),
        );
      },
    );

    test(
      'a user manifest whose realpath escapes the dot-dir is refused (P1)',
      () {
        // Dot-dir facts present (the dir exists): the as-typed path is the
        // dot-dir spelling but the opened realpath is OUTSIDE it and
        // outside every write grant — still refused.
        Directory('$home/.cube-sandbox').createSync();
        expect(
          () => resolve(
            manifestSource: ManifestSourceInfo(
              kind: ManifestSourceKind.user,
              path: '$home/.cube-sandbox/demo.yaml',
              realPath: '${tmp.path}/outside/demo.yaml',
            ),
          ),
          throwsA(
            isA<ConfigException>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('outside the trusted ~/.cube-sandbox dot-dir'),
                contains('demo.yaml'),
              ),
            ),
          ),
        );
      },
    );

    test('a user manifest with its realpath inside the dot-dir is honored', () {
      Directory('$home/.cube-sandbox').createSync();
      final rt = resolve(
        manifestSource: ManifestSourceInfo(
          kind: ManifestSourceKind.user,
          path: '$home/.cube-sandbox/demo.yaml',
          realPath: '$home/.cube-sandbox/demo.yaml',
        ),
      );
      expect(rt.envPolicy.pass, {'API_KEY': 'ANTHROPIC_API_KEY'});
    });
  });

  group('B10: --use-env PATH sets under a write grant', () {
    test('a PATH set declaring pass: under a write grant is refused', () {
      expect(
        () => resolve(
          manifestSource: null,
          envSets: [
            EnvSetSelection(
              setName: 'leak',
              path: '$proj/leak.yaml',
              realPath: '$proj/leak.yaml',
              origin: EnvSetOrigin.path,
              pass: const {'API_KEY': 'ANTHROPIC_API_KEY'},
            ),
          ],
        ),
        throwsA(
          isA<ConfigException>().having(
            (e) => e.message,
            'message',
            allOf(contains('--use-env'), contains('pass: refused')),
          ),
        ),
      );
    });

    test('the user env/ dir set stays trusted under the same grant', () {
      Directory('$home/.cube-sandbox/env').createSync(recursive: true);
      final rt = resolve(
        manifestSource: null,
        envSets: [
          EnvSetSelection(
            setName: 'work',
            path: '$home/.cube-sandbox/env/work.yaml',
            realPath: '$home/.cube-sandbox/env/work.yaml',
            origin: EnvSetOrigin.envDir,
            pass: const {'API_KEY': 'ANTHROPIC_API_KEY'},
          ),
        ],
      );
      expect(rt.envPolicy.pass, {'API_KEY': 'ANTHROPIC_API_KEY'});
    });

    test(
      'a user env file symlinked into the project is refused (P1 mirror)',
      () {
        // envDir origin, but the OPENED realpath is under the project (a
        // write grant) — the label earns no trust (issue #214 P1).
        expect(
          () => resolve(
            manifestSource: null,
            envSets: [
              EnvSetSelection(
                setName: 'work',
                path: '$home/.cube-sandbox/env/work.yaml',
                realPath: '$proj/work.yaml',
                origin: EnvSetOrigin.envDir,
                pass: const {'API_KEY': 'ANTHROPIC_API_KEY'},
              ),
            ],
          ),
          throwsA(
            isA<ConfigException>().having(
              (e) => e.message,
              'message',
              allOf(contains('--use-env'), contains('pass: refused')),
            ),
          ),
        );
      },
    );

    test(
      'an envDir set whose realpath escapes the dot-dir is refused (P1 mirror)',
      () {
        Directory('$home/.cube-sandbox/env').createSync(recursive: true);
        expect(
          () => resolve(
            manifestSource: null,
            envSets: [
              EnvSetSelection(
                setName: 'work',
                path: '$home/.cube-sandbox/env/work.yaml',
                realPath: '${tmp.path}/outside/work.yaml',
                origin: EnvSetOrigin.envDir,
                pass: const {'API_KEY': 'ANTHROPIC_API_KEY'},
              ),
            ],
          ),
          throwsA(
            isA<ConfigException>().having(
              (e) => e.message,
              'message',
              contains('outside the trusted ~/.cube-sandbox/env dot-dir'),
            ),
          ),
        );
      },
    );

    test('a PATH set symlinked out of the grant is refused by its as-typed '
        'path (E2E-14)', () {
      // loadEnvSets resolves PATH items against the cwd, so the as-typed
      // spelling is the ABSOLUTE link path (under the cwd write grant) even
      // though the OPENED realpath escapes the grant — the as-typed spelling
      // alone refuses the pass: (the E2E-14 symlink-out shape).
      expect(
        () => resolve(
          manifestSource: null,
          envSets: [
            EnvSetSelection(
              setName: 'link',
              path: '$proj/link.yaml',
              realPath: '${tmp.path}/outside/target.yaml',
              origin: EnvSetOrigin.path,
              pass: const {'API_KEY': 'ANTHROPIC_API_KEY'},
            ),
          ],
        ),
        throwsA(
          isA<ConfigException>().having(
            (e) => e.message,
            'message',
            allOf(contains('--use-env'), contains('pass: refused')),
          ),
        ),
      );
    });
  });
}
