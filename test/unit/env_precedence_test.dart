import 'dart:io';

import 'package:cube_sandbox/src/harness_manifest.dart';
import 'package:cube_sandbox/src/launcher.dart' show buildChildEnv;
import 'package:cube_sandbox/src/runtime.dart';
import 'package:cube_sandbox/src/service_profiles.dart'
    show ServiceProfilesDoc, parseServiceProfiles;
import 'package:test/test.dart';

/// Issue #214 invariant 5 — the env SOURCE-CHAIN precedence pins (PR #229
/// defect 5): `--use-env` (sorted set name, EARLIEST wins) > services.yaml
/// (sorted profile order, inject only — its `env:` overlay carries literals)
/// > manifest. The winner is FINAL: an absent host variable means the name
/// does not exist — NO fall-back to a lower-priority source that could win.
///
/// These pins are MUTATION-TESTED: flipping the first-wins fold in
/// `resolveRuntime` to last-wins makes the earliest-wins and no-fall-back
/// tests below FAIL (verified), so a precedence regression can never pass
/// the suite silently. Everything is pure over `resolveRuntime` — no CLI,
/// no subprocess, no fixture files on disk (the env sets are constructed
/// directly; their paths sit outside every write grant so a `pass:` is
/// honored without the B10 refusal).
void main() {
  late Directory tmp;
  late String proj;
  late String home;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cube-sandbox-precedence-');
    proj = '${tmp.path}/proj';
    home = '${tmp.path}/home';
    Directory(proj).createSync(recursive: true);
    Directory(home).createSync(recursive: true);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  /// A host environ with NO TMPDIR: the tmp write grant stays /private/tmp
  /// and never covers the fixture home — the env sets' `pass:` entries
  /// below sit outside every write grant (B10) without a refusal.
  const Map<String, String> hostEnv = {
    'PATH': '/usr/bin:/bin',
    'HOME': '/Users/me',
    'TERM': 'xterm-256color',
  };

  HarnessSpec specWith(String envBlock) => HarnessSpec.fromYamlText('''
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: demo
spec:
  command: /usr/bin/true
  agentRoot: ~/.demo
$envBlock''', sourcePath: 'demo.yaml');

  /// An env set whose path is OUTSIDE every write grant (never touched on
  /// disk — resolveRuntime consumes the selection directly).
  EnvSetSelection set(
    String name, {
    Map<String, String> pass = const {},
    Map<String, String> inject = const {},
  }) => EnvSetSelection(
    setName: name,
    path: '/cs-precedence-outside/$name.yaml',
    origin: EnvSetOrigin.path,
    pass: pass,
    inject: inject,
  );

  HarnessRuntime resolve({
    required HarnessSpec spec,
    List<EnvSetSelection> envSets = const [],
    ServiceProfilesDoc? serviceProfiles,
    Set<String> services = const {},
    Map<String?, String?>? env,
  }) => resolveRuntime(
    spec,
    services: services,
    cwd: proj,
    home: home,
    env: env ?? hostEnv,
    envSets: envSets,
    serviceProfiles: serviceProfiles,
    manifestSource: const ManifestSourceInfo(
      kind: ManifestSourceKind.inlineYaml,
    ),
  );

  group('issue #214 invariant 5: --use-env sorted-name EARLIEST wins', () {
    test(
      'the alphabetically-first set wins the pass fold regardless of input order',
      () {
        final alpha = set('alpha', pass: {'SHARED': 'HOST_ALPHA'});
        final beta = set('beta', pass: {'SHARED': 'HOST_BETA'});
        // Input order reversed AND alphabetical: the winner is pinned by
        // the SORTED set name, never by argument order.
        for (final order in [
          [beta, alpha],
          [alpha, beta],
        ]) {
          final rt = resolve(spec: specWith(''), envSets: order);
          expect(rt.envPolicy.pass, {
            'SHARED': 'HOST_ALPHA',
          }, reason: 'sorted set name earliest wins (input $order)');
          expect(
            rt.envVisibility.passSources['SHARED'],
            'alpha.yaml',
            reason: 'attribution names the winning set',
          );
        }
      },
    );

    test(
      'the winner is FINAL: an absent host variable does NOT fall back to a later set',
      () {
        final alpha = set('alpha', pass: {'SHARED': 'HOST_MISSING'});
        final beta = set('beta', pass: {'SHARED': 'HOST_PRESENT'});
        final rt = resolve(
          spec: specWith(''),
          envSets: [alpha, beta],
          env: {...hostEnv, 'HOST_PRESENT': 'fixture-present-value'},
        );
        // The earliest winner stands even though its host variable is
        // absent — the later set that COULD win never falls back in.
        expect(rt.envPolicy.pass, {'SHARED': 'HOST_MISSING'});
        expect(
          rt.envVisibility.absent['SHARED'],
          'HOST_MISSING',
          reason: 'the winner\'s absent host variable is recorded',
        );
        final child = buildChildEnv(
          hostEnv: {...hostEnv, 'HOST_PRESENT': 'fixture-present-value'},
          policy: rt.envPolicy,
        );
        expect(
          child.containsKey('SHARED'),
          isFalse,
          reason: 'FINAL winner: the child never receives the name',
        );
      },
    );
  });

  group('issue #214 invariant 5: env set pass > manifest pass', () {
    test('an env set pass outranks a manifest pass on the same sandbox name '
        '(the env sets fold BEFORE the manifest)', () {
      // MUTATION PIN: the pass fold inputs are [env sets..., manifest]. If a
      // regression put the manifest BEFORE the env sets, the manifest mapping
      // would win and this expectation fails.
      final rt = resolve(
        spec: specWith('''
  env:
    pass:
      SHARED: HOST_MANIFEST
'''),
        envSets: [
          set('aaa', pass: {'SHARED': 'HOST_SET'}),
        ],
        env: {
          ...hostEnv,
          'HOST_MANIFEST': 'fixture-manifest-value',
          'HOST_SET': 'fixture-set-value',
        },
      );
      expect(
        rt.envPolicy.pass['SHARED'],
        'HOST_SET',
        reason: 'the env sets fold BEFORE the manifest — their mapping wins',
      );
      expect(
        rt.envVisibility.passSources['SHARED'],
        'aaa.yaml',
        reason: 'attribution names the winning env set',
      );
    });
  });

  group('issue #214 invariant 5: services.yaml > manifest (inject)', () {
    test('a services.yaml entry beats the manifest inject', () {
      final doc = parseServiceProfiles(
        'apiVersion: cube-sandbox/v1\nservices:\n'
        '  scratch:\n    env:\n      SCRATCH_HOST: from-services\n',
        path: '$home/.cube-sandbox/services.yaml',
        home: home,
      );
      final rt = resolve(
        spec: specWith('''
  env:
    inject:
      SCRATCH_HOST: from-manifest
'''),
        serviceProfiles: doc,
        services: const {'scratch'},
      );
      expect(rt.envPolicy.inject['SCRATCH_HOST'], 'from-services');
      expect(
        rt.envVisibility.injectSources['SCRATCH_HOST'],
        'services:scratch',
      );
    });

    test(
      'an env set beats services.yaml AND the manifest (full inject chain)',
      () {
        final doc = parseServiceProfiles(
          'apiVersion: cube-sandbox/v1\nservices:\n'
          '  scratch:\n    env:\n      SCRATCH_HOST: from-services\n',
          path: '$home/.cube-sandbox/services.yaml',
          home: home,
        );
        final rt = resolve(
          spec: specWith('''
  env:
    inject:
      SCRATCH_HOST: from-manifest
'''),
          envSets: [
            set('aaa', inject: {'SCRATCH_HOST': 'from-set'}),
          ],
          serviceProfiles: doc,
          services: const {'scratch'},
        );
        expect(
          rt.envPolicy.inject['SCRATCH_HOST'],
          'from-set',
          reason: '--use-env is the highest link of the chain',
        );
      },
    );

    test(
      'the manifest is the LAST link: its entries survive when nothing outranks them',
      () {
        final rt = resolve(
          spec: specWith('''
  env:
    inject:
      ONLY_MANIFEST: from-manifest
'''),
        );
        expect(rt.envPolicy.inject['ONLY_MANIFEST'], 'from-manifest');
        expect(
          rt.envVisibility.injectSources['ONLY_MANIFEST'],
          'demo',
          reason: 'the manifest is attributed by the spec name (inline source)',
        );
      },
    );
  });

  group('issue #214 invariant 5: order invariance (EC10)', () {
    test('shuffled --use-env input order resolves to an identical policy', () {
      final sets = [
        set('charlie', pass: {'K3': 'HOST_C'}),
        set('alpha', pass: {'K1': 'HOST_A', 'K2': 'HOST_A2'}),
        set('bravo', pass: {'K2': 'HOST_B'}),
      ];
      final forwards = [
        sets,
        sets.reversed.toList(),
        [sets[1], sets[2], sets[0]],
      ];
      for (final order in forwards) {
        final rt = resolve(spec: specWith(''), envSets: order);
        expect(
          rt.envPolicy.pass,
          {'K1': 'HOST_A', 'K2': 'HOST_A2', 'K3': 'HOST_C'},
          reason:
              'sorted set name decides the winner regardless of argument '
              'order (K2: alpha beats bravo)',
        );
      }
    });
  });
}
