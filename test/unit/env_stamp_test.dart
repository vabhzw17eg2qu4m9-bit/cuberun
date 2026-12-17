import 'dart:io';

import 'package:cube_sandbox/src/cache_policy.dart';
import 'package:cube_sandbox/src/harness_manifest.dart';
import 'package:cube_sandbox/src/resolver.dart';
import 'package:cube_sandbox/src/runtime.dart';
import 'package:cube_sandbox/src/sbpl.dart';
import 'package:test/test.dart';

/// UT-4 (issue #214, part 2 — AC8) — the dedicated ENV-STAMP component
/// folded into the `.src` provenance stamp: it records pass/inject KEY
/// names, the winning mapping per name, and the selected env set NAMES +
/// FILE paths. VALUES never appear in the stamp or the SBPL text, and
/// `key10` never depends on env (invariant 4).
///
/// Invariant 4's honest nuance is pinned here too: the `.src` fingerprint
/// hashes the manifest's RAW TEXT, so a manifest `inject` VALUE edit
/// changes the fingerprint (provenance-refresh warning) WITHOUT touching
/// key10 — the env stamp itself is keys-only and stays byte-stable
/// across that edit. Accepted churn (part 2): alternating `--use-env a` /
/// `--use-env b` flips the stamp every launch, like alternating
/// `--folders`/`--use-*`.
///
/// API contract pinned here: `envStamp` + `EnvSetSelection`
/// (cache_policy.dart, mirroring `serviceProfilesStamp`), the
/// `envStamp` fold parameter of `sourceStamp`/`stageWithProvenance`, and
/// `HarnessRuntime.envPolicy` (runtime.dart) for the key10-independence
/// pin. The stamp text FORM is implementation-free: assertions are
/// contains/isNot + fingerprint behaviour.
void main() {
  late Directory tmp;
  late String proj;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cube-sandbox-env-stamp-');
    proj = '${tmp.path}/proj';
    Directory(proj).createSync(recursive: true);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  const sentinelValue = 'sk-ant-api03-ENVSTAMPSECRET';
  const sentinelInject = 'hunter2-envvalue';

  ResolvedHarness rh({String? text}) => ResolvedHarness(
    spec: HarnessSpec(
      name: 'demo',
      command: ['/usr/bin/true'],
      agentRoot: '~/.demo',
    ),
    source: HarnessSource.user,
    path: '$proj/.cube-sandbox/demo.yaml',
    sourceText: text ?? 'apiVersion: cube-sandbox/v1\n',
  );

  EnvSetSelection set(String name, String path) =>
      EnvSetSelection(setName: name, path: path);

  group(
    'AC8: the env stamp records KEYS + winners + selections, never values',
    () {
      test(
        'names, winner mappings and set files are recorded; values are not',
        () {
          final stamp = envStamp(
            pass: {
              'API_KEY': 'WORK_KEY', // winner mapping (ghost lost to work)
              'GITHUB_TOKEN': 'GITHUB_TOKEN', // identity
            },
            inject: {'SCRATCH_HOST': sentinelInject, 'TZ': sentinelValue},
            sets: [
              set('work', '/Users/me/.cube-sandbox/env/work.yaml'),
              set('github', '/Users/me/.cube-sandbox/env/github.yaml'),
            ],
          );
          // KEYS + winners + selected set names/files.
          expect(stamp, contains('API_KEY'));
          expect(stamp, contains('WORK_KEY'), reason: 'the winner host NAME');
          expect(stamp, contains('GITHUB_TOKEN'));
          expect(stamp, contains('SCRATCH_HOST'));
          expect(stamp, contains('TZ'));
          expect(stamp, contains('work'));
          expect(stamp, contains('github'));
          expect(stamp, contains('/Users/me/.cube-sandbox/env/work.yaml'));
          expect(stamp, contains('/Users/me/.cube-sandbox/env/github.yaml'));
          // VALUES never appear (AC8).
          expect(stamp, isNot(contains(sentinelInject)));
          expect(stamp, isNot(contains(sentinelValue)));
          // Deterministic text.
          expect(
            envStamp(
              pass: {'API_KEY': 'WORK_KEY', 'GITHUB_TOKEN': 'GITHUB_TOKEN'},
              inject: {'SCRATCH_HOST': sentinelInject, 'TZ': sentinelValue},
              sets: [
                set('work', '/Users/me/.cube-sandbox/env/work.yaml'),
                set('github', '/Users/me/.cube-sandbox/env/github.yaml'),
              ],
            ),
            stamp,
          );
        },
      );

      test('an empty selection stamps empty (no env => no stamp text)', () {
        expect(
          envStamp(pass: const {}, inject: const {}, sets: const []),
          isEmpty,
        );
      });
    },
  );

  group('AC8/invariant 4: fingerprint behaviour', () {
    test('selection change flips the fingerprint (accepted churn)', () {
      final a = sourceStamp(
        rh(),
        envStamp: envStamp(sets: [set('anthropic', '/x/env/anthropic.yaml')]),
      );
      final b = sourceStamp(
        rh(),
        envStamp: envStamp(sets: [set('github', '/x/env/github.yaml')]),
      );
      expect(
        a.fp,
        isNot(b.fp),
        reason: 'alternating --use-env flips the stamp every launch',
      );
      // Byte-stability: the same selection never churns.
      expect(
        sourceStamp(
          rh(),
          envStamp: envStamp(sets: [set('anthropic', '/x/env/anthropic.yaml')]),
        ).fp,
        a.fp,
      );
    });

    test('a key change flips the fingerprint (pass and inject)', () {
      final base = sourceStamp(
        rh(),
        envStamp: envStamp(pass: {'API_KEY': 'WORK_KEY'}, sets: const []),
      );
      expect(
        sourceStamp(rh(), envStamp: envStamp(sets: const [])).fp,
        isNot(base.fp),
        reason: 'dropping a pass KEY changes the stamp',
      );
      expect(
        sourceStamp(
          rh(),
          envStamp: envStamp(
            pass: {'API_KEY': 'WORK_KEY'},
            inject: {'SCRATCH_HOST': 'localhost'},
            sets: const [],
          ),
        ).fp,
        isNot(base.fp),
        reason: 'adding an inject KEY changes the stamp',
      );
    });

    test('manifest inject VALUE edit: env stamp keys-only, fp still changes '
        '(raw text is hashed)', () {
      // The env stamp is keys-only: the VALUE edit is invisible to it…
      final stampUtc = envStamp(
        pass: const {},
        inject: {'TZ': 'UTC'},
        sets: const [],
      );
      final stampEdited = envStamp(
        pass: const {},
        inject: {'TZ': 'America/New_York'},
        sets: const [],
      );
      expect(stampEdited, stampUtc);
      // …but the source fingerprint hashes the manifest RAW TEXT, so the
      // edit still refreshes provenance without touching key10 (invariant 4).
      final fpUtc = sourceStamp(
        rh(text: '  env:\n    inject:\n      TZ: UTC\n'),
        envStamp: stampUtc,
      ).fp;
      final fpEdited = sourceStamp(
        rh(text: '  env:\n    inject:\n      TZ: America/New_York\n'),
        envStamp: stampEdited,
      ).fp;
      expect(fpEdited, isNot(fpUtc));
    });

    test('key10 NEVER depends on env (AC8): envPolicy is not emit input', () {
      HarnessRuntime rt({EnvPolicy envPolicy = const EnvPolicy()}) =>
          HarnessRuntime(
            projDir: '/Users/dev/proj',
            agentRoot: '/Users/dev/.pi',
            tmp: '/private/var/folders/ab/T123',
            envPolicy: envPolicy,
          );
      final plain = emitProfile(rt());
      final loaded = emitProfile(
        rt(
          envPolicy: const EnvPolicy(
            base: {'PATH': '/usr/bin:/bin', 'HOME': '/Users/me'},
            agentRootEnv: 'MYAGENT_DIR',
            pass: {'API_KEY': 'ANTHROPIC_API_KEY'},
            inject: {'SCRATCH_HOST': 'localhost'},
          ),
        ),
      );
      expect(
        loaded.text,
        plain.text,
        reason: 'env keys/values never enter the SBPL text',
      );
      expect(loaded.key10, plain.key10, reason: 'key10 never depends on env');
    });
  });

  group('AC8: stageWithProvenance carries the env stamp (loud once)', () {
    test(
      'same key10 + changed selection: previous stamp returned, then quiet',
      () {
        const profileText = '(version 1)\n(allow default)\n';
        const key10 = 'k214env';
        final resolved = rh();
        final stampA = envStamp(
          sets: [set('anthropic', '/x/env/anthropic.yaml')],
        );
        final stampB = envStamp(sets: [set('github', '/x/env/github.yaml')]);

        final first = stageWithProvenance(
          cacheDir: tmp.path,
          profile: SbplProfile(text: profileText, key10: key10),
          resolved: resolved,
          envStamp: stampA,
        );
        expect(first, isNull);
        final sidecar = File(sidecarPath(tmp.path, key10)).readAsStringSync();
        expect(sidecar, contains('anthropic'));
        expect(sidecar, isNot(contains(sentinelValue)));

        // Selection flip under the SAME key10 (env never touches text):
        // the cache was re-tied — loud once, carrying the previous stamp.
        final mismatch = stageWithProvenance(
          cacheDir: tmp.path,
          profile: SbplProfile(text: profileText, key10: key10),
          resolved: resolved,
          envStamp: stampB,
        );
        expect(mismatch, isNotNull);
        expect(mismatch!.detail, contains('anthropic'));

        // Loud exactly once: the refreshed stamp matches now.
        expect(
          stageWithProvenance(
            cacheDir: tmp.path,
            profile: SbplProfile(text: profileText, key10: key10),
            resolved: resolved,
            envStamp: stampB,
          ),
          isNull,
        );
      },
    );
  });
}
