import 'dart:io';

import 'package:cube_sandbox/src/exceptions.dart';
import 'package:cube_sandbox/src/harness_manifest.dart';
import 'package:cube_sandbox/src/runtime.dart';
import 'package:test/test.dart';

/// Issue #214 invariant 7 — the resolve-time trust boundary: a `pass:`
/// from an untrusted manifest source (project profile D5/B9, piped-stdin
/// manifest D8/B11, `--file` under a write grant, or a `user`/env-dir
/// source whose OPENED realpath escapes the trusted dot-dir — or, with
/// empty dot-dir facts, sits under a write grant; issue #214 P1) is refused
/// naming the source; a trusted kind (preset/inline/TTY) or a `--file`
/// outside every write grant is honored. P1 alignment with invariant 7:
/// a `user` manifest or an envDir-origin env set whose OPENED realpath
/// lies inside the user dot-dir is trusted for `pass:` EVEN under a broad
/// write grant — the AC14 SBPL dot-dir write-denies make in-sandbox
/// tampering impossible. And B10: a `--use-env` PATH set under a write
/// grant may not declare `pass:` (the PATH grant refusal is unchanged).
/// Everything is driven through the public `resolveRuntime` signature with
/// an explicit [ManifestSourceInfo] / [EnvSetSelection] — no CLI, no
/// subprocess.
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

  /// hostEnv + TMPDIR = systemTemp: the tmp write grant (realpath($TMPDIR))
  /// then COVERS the fixture home (created under systemTemp) — the broad-
  /// grant shape the e2e fixture HOME rides (issue #214 P1 regression).
  Map<String, String> broadGrantEnv() => {
    ...hostEnv,
    'TMPDIR': Directory.systemTemp.path,
  };

  HarnessRuntime resolve({
    required ManifestSourceInfo? manifestSource,
    List<EnvSetSelection> envSets = const [],
    Map<String?, String?>? env,
  }) => resolveRuntime(
    specWithPass(),
    services: const {},
    cwd: proj,
    home: home,
    env: env ?? hostEnv,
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

    test('a user manifest under a write grant is refused when the dot-dir '
        'facts are empty (grant fallback)', () {
      // The dot-dir does NOT exist (facts empty — its realpath is
      // unknown), so the verdict falls back to the grant check: the
      // opened realpath lands under the cwd write grant and is refused —
      // the lookup label never decides trust (issue #214 P1).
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
    });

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

    test(
      'the user env/ dir set stays trusted under a broad tmp write grant',
      () {
        // Issue #214 P1 alignment (invariant 7): the fixture HOME sits under
        // systemTemp, so the tmp write grant (realpath($TMPDIR)) COVERS the
        // set — the OPENED realpath inside the user dot-dir is still trusted
        // for `pass:` (AC14 SBPL dot-dir write-denies make in-sandbox
        // tampering impossible). This is the gh_compat e2e fixture shape.
        Directory('$home/.cube-sandbox/env').createSync(recursive: true);
        final rt = resolve(
          manifestSource: null,
          env: broadGrantEnv(),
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
      },
    );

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

  group('issue #214 P1 alignment: the trusted dot-dir beats a broad grant', () {
    // The fixture home sits under systemTemp, so with TMPDIR in the env the
    // tmp write grant (realpath($TMPDIR)) covers home AND proj — the broad
    // shape the e2e fixture HOME rides. The dot-dir trust verdict is the
    // OPENED realpath alone; the grant check no longer decides for it.

    test('an envDir set symlinked out of the dot-dir is refused even under '
        'the broad tmp grant', () {
      Directory('$home/.cube-sandbox/env').createSync(recursive: true);
      expect(
        () => resolve(
          manifestSource: null,
          env: broadGrantEnv(),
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
            contains('outside the trusted ~/.cube-sandbox/env dot-dir'),
          ),
        ),
      );
    });

    test('a PATH set under the broad tmp grant is STILL refused (B10 '
        'unchanged)', () {
      // PATH items keep the write-grant refusal: the dot-dir trust is the
      // envDir origin's, never a path item's (issue #214 B10/P1).
      expect(
        () => resolve(
          manifestSource: null,
          env: broadGrantEnv(),
          envSets: [
            EnvSetSelection(
              setName: 'leak',
              path: '${tmp.path}/leak.yaml',
              realPath: '${tmp.path}/leak.yaml',
              origin: EnvSetOrigin.path,
              pass: const {'API_KEY': 'ANTHROPIC_API_KEY'},
            ),
          ],
        ),
        throwsA(
          isA<ConfigException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('--use-env'),
              contains('pass: refused'),
              contains('under a write grant'),
            ),
          ),
        ),
      );
    });

    test('a user manifest under the broad tmp grant is honored when its '
        'realpath is inside the dot-dir', () {
      Directory('$home/.cube-sandbox').createSync();
      final rt = resolve(
        manifestSource: ManifestSourceInfo(
          kind: ManifestSourceKind.user,
          path: '$home/.cube-sandbox/demo.yaml',
          realPath: '$home/.cube-sandbox/demo.yaml',
        ),
        env: broadGrantEnv(),
      );
      expect(rt.envPolicy.pass, {'API_KEY': 'ANTHROPIC_API_KEY'});
    });

    test('a user manifest symlinked out of the dot-dir is refused even under '
        'the broad tmp grant', () {
      Directory('$home/.cube-sandbox').createSync();
      expect(
        () => resolve(
          manifestSource: ManifestSourceInfo(
            kind: ManifestSourceKind.user,
            path: '$home/.cube-sandbox/demo.yaml',
            realPath: '${tmp.path}/outside/demo.yaml',
          ),
          env: broadGrantEnv(),
        ),
        throwsA(
          isA<ConfigException>().having(
            (e) => e.message,
            'message',
            contains('outside the trusted ~/.cube-sandbox dot-dir'),
          ),
        ),
      );
    });
  });

  group('PR #229 defect 3: the trust check uses the FINAL agent folder', () {
    // The widening (`widenToDotParent`) is what the kernel actually grants
    // rw, so the trust verdict runs against the WIDENED manifest agent
    // root — a profile inside its own widened grant is under a write grant
    // and may not carry `pass:`. The agentRootEnv override NEVER decides
    // trust: it only rides a trusted source's root.
    HarnessSpec widenedSpec({String agentRootEnv = ''}) =>
        HarnessSpec.fromYamlText('''
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: demo
spec:
  command: /usr/bin/true
  agentRoot: ~/.foo/agent
  widenToDotParent: true
$agentRootEnv  env:
    pass:
      API_KEY: ANTHROPIC_API_KEY
''', sourcePath: 'demo.yaml');

    test('a --file inside the WIDENED agent root is under a write grant', () {
      // agentRoot ~/.foo/agent + widening => the granted root is ~/.foo;
      // the manifest lives at ~/.foo/m.yaml — inside its own grant.
      expect(
        () => resolveRuntime(
          widenedSpec(),
          services: const {},
          cwd: proj,
          home: home,
          env: hostEnv,
          manifestSource: ManifestSourceInfo(
            kind: ManifestSourceKind.file,
            path: '$home/.foo/m.yaml',
            realPath: '$home/.foo/m.yaml',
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

    test('a --file OUTSIDE the widened agent root is still honored', () {
      final rt = resolveRuntime(
        widenedSpec(),
        services: const {},
        cwd: proj,
        home: home,
        env: hostEnv,
        manifestSource: ManifestSourceInfo(
          kind: ManifestSourceKind.file,
          path: '${tmp.path}/outside-manifest.yaml',
          realPath: '${tmp.path}/outside-manifest.yaml',
        ),
      );
      expect(rt.envPolicy.pass, {'API_KEY': 'ANTHROPIC_API_KEY'});
      // ~/.foo/agent widened one dot-parent level => ~/.foo.
      expect(rt.agentRoot, '$home/.foo');
    });

    test('the agentRootEnv override never RESCUES an untrusted source', () {
      // The override points elsewhere; the manifest still sits inside the
      // widened manifest agent root — trust is decided from the manifest
      // alone, so the pass: stays refused.
      expect(
        () => resolveRuntime(
          widenedSpec(agentRootEnv: '  agentRootEnv: MYAGENT_DIR\n'),
          services: const {},
          cwd: proj,
          home: home,
          env: {...hostEnv, 'MYAGENT_DIR': '$home/alt-agent'},
          manifestSource: ManifestSourceInfo(
            kind: ManifestSourceKind.file,
            path: '$home/.foo/m.yaml',
            realPath: '$home/.foo/m.yaml',
          ),
        ),
        throwsA(isA<ConfigException>()),
      );
    });

    test('the agentRootEnv override never DECIDES trust either', () {
      // A file under the OVERRIDE target (but outside the widened manifest
      // root) stays trusted: the override cannot extend the trust check —
      // and being trusted, its override is honored for the agent root.
      final rt = resolveRuntime(
        widenedSpec(agentRootEnv: '  agentRootEnv: MYAGENT_DIR\n'),
        services: const {},
        cwd: proj,
        home: home,
        env: {...hostEnv, 'MYAGENT_DIR': '$home/alt-agent'},
        manifestSource: ManifestSourceInfo(
          kind: ManifestSourceKind.file,
          path: '$home/alt-agent/m.yaml',
          realPath: '$home/alt-agent/m.yaml',
        ),
      );
      expect(rt.envPolicy.pass, {'API_KEY': 'ANTHROPIC_API_KEY'});
      expect(rt.agentRoot, '$home/alt-agent');
      expect(rt.agentRootEnvIgnored, isNull);
    });
  });
}
