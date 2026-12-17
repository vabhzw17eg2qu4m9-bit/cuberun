import 'dart:io';

import 'package:cube_sandbox/src/exceptions.dart';
import 'package:cube_sandbox/src/harness_manifest.dart';
import 'package:cube_sandbox/src/runtime.dart';
import 'package:test/test.dart';

/// Issue #214 invariant 7 — the resolve-time trust boundary: a `pass:`
/// from an untrusted manifest source (project profile D5/B9, piped-stdin
/// manifest D8/B11, `--file` under a write grant) is refused naming the
/// source; a trusted kind (preset/user/inline/TTY) or a `--file` outside
/// every write grant is honored. And B10: a `--use-env` PATH set under a
/// write grant may not declare `pass:`, while the user env/ dir set stays
/// trusted. Everything is driven through the public `resolveRuntime`
/// signature with an explicit [ManifestSourceInfo] / [EnvSetSelection] —
/// no CLI, no subprocess.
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

    test('a trusted kind is honored even with the manifest under cwd', () {
      final rt = resolve(
        manifestSource: ManifestSourceInfo(
          kind: ManifestSourceKind.user,
          path: '$proj/manifest.yaml',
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
  });
}
