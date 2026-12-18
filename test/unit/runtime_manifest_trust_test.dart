import 'dart:io';

import 'package:cube_sandbox/src/exceptions.dart';
import 'package:cube_sandbox/src/harness_manifest.dart';
import 'package:cube_sandbox/src/paths.dart' show lexicalAbsolutize;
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
/// tampering denied. And B10: a `--use-env` PATH set under a write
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

  HarnessSpec specWith(String specLines) => HarnessSpec.fromYamlText('''
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: demo
spec:
  command: /usr/bin/true
  agentRoot: ~/.demo
$specLines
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

    test('a RELATIVE --file spelling absolutized against the cwd is refused '
        '(cli.dart --file seam, PR #229 defect 1 / E2E-14)', () {
      // The CLI absolutizes --file against the cwd (lexicalAbsolutize)
      // BEFORE the resolve, so a relative spelling like `./manifest.yaml`
      // — under the cwd write grant — is seen next to the ABSOLUTE grants
      // and refused exactly like the absolute spelling. This pins the
      // absolutize-then-trust contract without the binary.
      final abs = lexicalAbsolutize('./manifest.yaml', proj);
      expect(abs, '$proj/manifest.yaml');
      expect(
        () => resolve(
          manifestSource: ManifestSourceInfo(
            kind: ManifestSourceKind.file,
            path: abs,
            realPath: abs,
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

    test('N2: a --file whose OPENED realpath is under a write grant is refused '
        'even when the as-typed spelling escapes it (realpath trust)', () {
      // N2 verification pin: the as-typed spelling sits OUTSIDE every
      // grant, but the opened realpath (open_once) lands under the cwd
      // write grant — a symlinked folder / re-pointed link. The
      // dual-spelling check refuses it on the realpath ALONE. Verified
      // refused end-to-end (show/launch), so NO fix was needed — this pin
      // keeps the realpath trust from regressing.
      expect(
        () => resolve(
          manifestSource: ManifestSourceInfo(
            kind: ManifestSourceKind.file,
            path: '${tmp.path}/outside-spelling.yaml',
            realPath: '$proj/real-target.yaml',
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
    // Env-set pass refusals ride the SAME trustWrite source set as manifest
    // refusals — each source is pinned here too (the reviewer's env-set
    // mutation finding): removing any one source must turn a pin red.
    test('a service write grant alone refuses an env-set pass:', () {
      expect(
        () => resolveRuntime(
          specWithPass(),
          services: const {'uv'},
          cwd: proj,
          home: home,
          env: hostEnv,
          envSets: [
            EnvSetSelection(
              setName: 'leak',
              path: '$home/.cache/uv/leak.yaml',
              realPath: '$home/.cache/uv/leak.yaml',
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

    test('a folder-group write grant alone refuses an env-set pass:', () {
      expect(
        () => resolveRuntime(
          specWithPass(),
          services: const {},
          cwd: proj,
          home: home,
          env: hostEnv,
          folderWrite: ['${tmp.path}/fg'],
          envSets: [
            EnvSetSelection(
              setName: 'leak',
              path: '${tmp.path}/fg/leak.yaml',
              realPath: '${tmp.path}/fg/leak.yaml',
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

    test('the agent-root grant alone refuses an env-set pass:', () {
      expect(
        () => resolveRuntime(
          specWithPass(),
          services: const {},
          cwd: proj,
          home: home,
          env: hostEnv,
          envSets: [
            EnvSetSelection(
              setName: 'leak',
              path: '$home/.demo/leak.yaml',
              realPath: '$home/.demo/leak.yaml',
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

    test('manifest extraWrite alone refuses an env-set pass:', () {
      expect(
        () => resolveRuntime(
          specWith('  extraWrite:\n    - ${tmp.path}/wg\n'),
          services: const {},
          cwd: proj,
          home: home,
          env: hostEnv,
          envSets: [
            EnvSetSelection(
              setName: 'leak',
              path: '${tmp.path}/wg/leak.yaml',
              realPath: '${tmp.path}/wg/leak.yaml',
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

    test('the EXTRA_WRITE knob alone refuses an env-set pass:', () {
      expect(
        () => resolveRuntime(
          specWithPass(),
          services: const {},
          cwd: proj,
          home: home,
          env: {
            ...hostEnv,
            'TMPDIR': '${tmp.path}/tmpdir',
            'CUBE_SANDBOX_EXTRA_WRITE': '${tmp.path}/kw',
          },
          envSets: [
            EnvSetSelection(
              setName: 'leak',
              path: '${tmp.path}/kw/leak.yaml',
              realPath: '${tmp.path}/kw/leak.yaml',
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

    test('extraWritePrefix alone refuses an env-set pass:', () {
      expect(
        () => resolveRuntime(
          specWith('  extraWritePrefix:\n    - ${tmp.path}/pf\n'),
          services: const {},
          cwd: proj,
          home: home,
          env: hostEnv,
          envSets: [
            EnvSetSelection(
              setName: 'leak',
              path: '${tmp.path}/pf/leak.yaml',
              realPath: '${tmp.path}/pf/leak.yaml',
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
        // tampering denied). This is the gh_compat e2e fixture shape.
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

  group(
    'PR #229 defect 3 + N1: the trust check uses the FINAL agent folder',
    () {
      // The widening (`widenToDotParent`) is what the kernel actually grants
      // rw, so the trust verdict runs against the WIDENED manifest agent
      // root — a profile inside its own widened grant is under a write grant
      // and may not carry `pass:`. N1 extends this to the agentRootEnv
      // override: the override root is a write grant of this run whenever it
      // would be honored, so it rides the trust check — the override can only
      // TIGHTEN trust (a `--file` under it is untrusted), never DECIDE or
      // RESCUE it, and never place the manifest under the run's rw grant while
      // it keeps `pass:`.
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

      test('N1: a --file under the OVERRIDE target is refused (the override '
          'cannot grant the file)', () {
        // N1 regression: the manifest sits under the agentRootEnv override
        // target — honoring the override would place it inside the run's OWN
        // rw grant. The override root rides the trust check, so the pass: is
        // refused (the override can only tighten trust, never grant the file
        // while it keeps pass:).
        expect(
          () => resolveRuntime(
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

      test('N1: the override is still HONORED when the file is outside its '
          'target', () {
        // The legitimate agentRootEnv use survives: the manifest is outside
        // the override target, so it is trusted and the override rides the
        // agent root (N1 tightens only the under-target case).
        final rt = resolveRuntime(
          widenedSpec(agentRootEnv: '  agentRootEnv: MYAGENT_DIR\n'),
          services: const {},
          cwd: proj,
          home: home,
          env: {...hostEnv, 'MYAGENT_DIR': '$home/alt-agent'},
          manifestSource: ManifestSourceInfo(
            kind: ManifestSourceKind.file,
            path: '${tmp.path}/outside-manifest.yaml',
            realPath: '${tmp.path}/outside-manifest.yaml',
          ),
        );
        expect(rt.envPolicy.pass, {'API_KEY': 'ANTHROPIC_API_KEY'});
        expect(rt.agentRoot, '$home/alt-agent');
        expect(rt.agentRootEnvIgnored, isNull);
      });
    },
  );

  group('N4: write grants are normalized before the trust compare', () {
    // A `--file` manifest under a write grant may not carry `pass:`. The grant
    // root is lexically NORMALIZED and the compare is CASE-INSENSITIVE (APFS),
    // so a grant typed `kw/`, `//kw`, `KW` or `x/../kw` still takes in a file
    // under `kw` — the pass: is refused for every spelling (N4).
    late String kw;
    setUp(() {
      kw = '${tmp.path}/kw';
      Directory(kw).createSync(recursive: true);
    });

    /// env with TMPDIR pinned to a fixture subdir that does NOT cover kw, plus
    /// CUBE_SANDBOX_EXTRA_WRITE = [grant] — the only grant that could cover kw.
    Map<String, String> envWithWriteGrant(String grant) => {
      ...hostEnv,
      'TMPDIR': '${tmp.path}/tmpdir',
      'CUBE_SANDBOX_EXTRA_WRITE': grant,
    };

    ManifestSourceInfo kwManifest() => ManifestSourceInfo(
      kind: ManifestSourceKind.file,
      path: '$kw/m.yaml',
      realPath: '$kw/m.yaml',
    );

    test('a correct grant covering the file refuses the pass: (control)', () {
      expect(
        () => resolveRuntime(
          specWithPass(),
          services: const {},
          cwd: proj,
          home: home,
          env: envWithWriteGrant(kw),
          manifestSource: kwManifest(),
        ),
        throwsA(isA<ConfigException>()),
      );
    });

    test('each malformed grant spelling refuses the pass: (N4)', () {
      for (final spelling in [
        '$kw/', // trailing slash
        '${tmp.path}//kw', // doubled slash
        '${tmp.path}/KW', // case variant (APFS-insensitive)
        '${tmp.path}/x/../kw', // .. climb
        '$kw/.', // trailing dot segment
      ]) {
        expect(
          () => resolveRuntime(
            specWithPass(),
            services: const {},
            cwd: proj,
            home: home,
            env: envWithWriteGrant(spelling),
            manifestSource: kwManifest(),
          ),
          throwsA(isA<ConfigException>()),
          reason: 'grant $spelling must take in $kw',
        );
      }
    });

    test('a grant NOT covering the file keeps the pass: honored (control)', () {
      final rt = resolveRuntime(
        specWithPass(),
        services: const {},
        cwd: proj,
        home: home,
        env: envWithWriteGrant('${tmp.path}/other'),
        manifestSource: kwManifest(),
      );
      expect(rt.envPolicy.pass, {'API_KEY': 'ANTHROPIC_API_KEY'});
    });
  });

  group('PR #229 review: every trustWrite source is mutation-pinned', () {
    // Each source merged into the trust grant set must SINGLE-HANDEDLY
    // refuse a `--file` `pass:` under it — removing any one source from the
    // set turns its pin red (the reviewer's uncaught-mutation finding).
    ManifestSourceInfo fileAt(String path) => ManifestSourceInfo(
      kind: ManifestSourceKind.file,
      path: path,
      realPath: path,
    );

    test('TMPDIR (tmp) source alone refuses a --file pass: under it', () {
      // The manifest sits OUTSIDE the cwd grant (proj) but INSIDE the tmp
      // grant — only the tmp source can refuse it.
      expect(
        () => resolveRuntime(
          specWithPass(),
          services: const {},
          cwd: proj,
          home: home,
          env: {...hostEnv, 'TMPDIR': tmp.path},
          manifestSource: fileAt('${tmp.path}/m.yaml'),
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

    test(
      'manifest extraWrite source alone refuses a --file pass: under it',
      () {
        expect(
          () => resolveRuntime(
            specWith('  extraWrite:\n    - ${tmp.path}/wg\n'),
            services: const {},
            cwd: proj,
            home: home,
            env: hostEnv,
            manifestSource: fileAt('${tmp.path}/wg/m.yaml'),
          ),
          throwsA(
            isA<ConfigException>().having(
              (e) => e.message,
              'message',
              allOf(contains('--file'), contains('under a write grant')),
            ),
          ),
        );
      },
    );

    test(
      'service write grants (uv) alone refuse a --file pass: under them',
      () {
        expect(
          () => resolveRuntime(
            specWithPass(),
            services: const {'uv'},
            cwd: proj,
            home: home,
            env: hostEnv,
            manifestSource: fileAt('$home/.cache/uv/m.yaml'),
          ),
          throwsA(
            isA<ConfigException>().having(
              (e) => e.message,
              'message',
              allOf(contains('--file'), contains('under a write grant')),
            ),
          ),
        );
      },
    );

    test(
      'folder-group write grants alone refuse a --file pass: under them',
      () {
        expect(
          () => resolveRuntime(
            specWithPass(),
            services: const {},
            cwd: proj,
            home: home,
            env: hostEnv,
            folderWrite: ['${tmp.path}/fg'],
            manifestSource: fileAt('${tmp.path}/fg/m.yaml'),
          ),
          throwsA(
            isA<ConfigException>().having(
              (e) => e.message,
              'message',
              allOf(contains('--file'), contains('under a write grant')),
            ),
          ),
        );
      },
    );

    test('extraWritePrefix source alone refuses a --file pass: under it', () {
      // NO trailing slash in the fixture: the parser refuses `pf/`, and a
      // parse error would pass this pin without the trust check ever
      // running (the reviewer's false-test finding). The message assert
      // below pins the TRUST refusal text, not a parse error.
      expect(
        () => resolveRuntime(
          specWith('  extraWritePrefix:\n    - ${tmp.path}/pf\n'),
          services: const {},
          cwd: proj,
          home: home,
          env: hostEnv,
          manifestSource: fileAt('${tmp.path}/pf/x/m.yaml'),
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

    test('a grant on / covers EVERY path (root grant is real)', () {
      expect(
        () => resolveRuntime(
          specWithPass(),
          services: const {},
          cwd: proj,
          home: home,
          env: {...hostEnv, 'CUBE_SANDBOX_EXTRA_WRITE': '/'},
          manifestSource: fileAt('${tmp.path}/anywhere/m.yaml'),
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

    test('the /System/Volumes/Data alias is stripped file-side', () {
      // The manifest path is spelled through the firmlink alias; the grant
      // is typed normally — the alias must not flip the verdict.
      expect(
        () => resolveRuntime(
          specWithPass(),
          services: const {},
          cwd: proj,
          home: home,
          env: {
            ...hostEnv,
            'TMPDIR': '${tmp.path}/tmpdir',
            'CUBE_SANDBOX_EXTRA_WRITE': '${tmp.path}/kw',
          },
          manifestSource: fileAt('/System/Volumes/Data${tmp.path}/kw/m.yaml'),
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

    test('the /System/Volumes/Data alias is stripped grant-side', () {
      // The mirror: the GRANT is spelled through the alias, the file path
      // is normal — the strip must widen the grant either way.
      expect(
        () => resolveRuntime(
          specWithPass(),
          services: const {},
          cwd: proj,
          home: home,
          env: {
            ...hostEnv,
            'TMPDIR': '${tmp.path}/tmpdir',
            'CUBE_SANDBOX_EXTRA_WRITE': '/System/Volumes/Data${tmp.path}/kw',
          },
          manifestSource: fileAt('${tmp.path}/kw/m.yaml'),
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

    test('the prefix branch strips the alias too', () {
      // Prefix grants ride the `startsWith` branch — the alias strip must
      // apply there as well (the reviewer's half-covered finding).
      expect(
        () => resolveRuntime(
          specWith('  extraWritePrefix:\n    - ${tmp.path}/pf\n'),
          services: const {},
          cwd: proj,
          home: home,
          env: hostEnv,
          manifestSource: fileAt('/System/Volumes/Data${tmp.path}/pf/x/m.yaml'),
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

    test('a LOWERCASE alias grant is stripped too (review blocker)', () {
      // APFS is case-insensitive: a project profile typing the alias grant
      // in lowercase must not slip past the strip (PR #229 review).
      expect(
        () => resolveRuntime(
          specWithPass(),
          services: const {},
          cwd: proj,
          home: home,
          env: {
            ...hostEnv,
            'TMPDIR': '${tmp.path}/tmpdir',
            'CUBE_SANDBOX_EXTRA_WRITE': '/system/volumes/data${tmp.path}/kw',
          },
          manifestSource: fileAt('${tmp.path}/kw/m.yaml'),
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

    test('a LOWERCASE alias on the prefix branch is stripped too', () {
      expect(
        () => resolveRuntime(
          specWith(
            '  extraWritePrefix:\n    - /system/volumes/data${tmp.path}/pf\n',
          ),
          services: const {},
          cwd: proj,
          home: home,
          env: hostEnv,
          manifestSource: fileAt('${tmp.path}/pf/x/m.yaml'),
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

    test('the EXACT alias grant covers everything (maps to /)', () {
      expect(
        () => resolveRuntime(
          specWithPass(),
          services: const {},
          cwd: proj,
          home: home,
          env: {...hostEnv, 'CUBE_SANDBOX_EXTRA_WRITE': '/System/Volumes/Data'},
          manifestSource: fileAt('${tmp.path}/anywhere/m.yaml'),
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

    test(
      'an agentRootEnv override into ~/.ssh is refused (E10, final root)',
      () {
        // The manifest-stage E10 check sees only the manifest agentRoot; the
        // OVERRIDE root must be checked too once it is honored.
        expect(
          () => resolveRuntime(
            specWith('  agentRootEnv: AR_DIR\n'),
            services: const {},
            cwd: proj,
            home: home,
            env: {...hostEnv, 'AR_DIR': '~/.ssh'},
            manifestSource: ManifestSourceInfo(
              kind: ManifestSourceKind.inlineYaml,
            ),
          ),
          throwsA(
            isA<ConfigException>().having(
              (e) => e.message,
              'message',
              contains('ungrantable'),
            ),
          ),
        );
      },
    );
  });
}
