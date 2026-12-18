import 'dart:io';

import 'package:cube_sandbox/src/exceptions.dart';
import 'package:cube_sandbox/src/harness_manifest.dart';
import 'package:cube_sandbox/src/launcher.dart' show buildChildEnv;
import 'package:cube_sandbox/src/paths.dart' show expandTilde;
import 'package:cube_sandbox/src/presets.dart';
import 'package:cube_sandbox/src/runtime.dart';
import 'package:cube_sandbox/src/service_grants.dart'
    show selectServiceProfiles;
import 'package:cube_sandbox/src/service_profiles.dart';
import 'package:test/test.dart';

/// IT-ENV-1 / UT-2 / UT-6 (issue #214) — `resolveRuntime` folds the
/// EnvPolicy next to the service grants and carries it on
/// `HarnessRuntime` (the `serviceEnv` replacement); `withGrants` must
/// copy it. The policy is pure over (spec.env, host env): the BASE set
/// holds every pinned base key PRESENT in the launcher's environ and
/// nothing else (host-absent keys omitted — EC9; no secret-shaped or
/// `CUBE_SANDBOX_*` key ever joins), `pass` keeps the SANDBOX: HOST
/// mapping, `inject` the literals, and `agentRootEnv` rides as its own
/// name (invariant 8) — reserved: no `pass`/`inject` entry may target
/// it (resolve-time exit 2).
///
/// API contract pinned here (issue #214 architecture): `HarnessRuntime
/// .envPolicy` with fields `base`, `agentRootEnv`, `pass`, `inject`
/// (the diagram's `EnvPolicy { base, agentRootEnv, pass: {SANDBOX:
/// HOST}, inject: {NAME: value} }`).
void main() {
  late Directory tmp;
  late String proj;
  late String home;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cube-sandbox-env-policy-');
    proj = '${tmp.path}/proj';
    home = '${tmp.path}/home';
    Directory(proj).createSync(recursive: true);
    Directory(home).createSync(recursive: true);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  /// A deterministic host environ: base keys partially present, secrets
  /// and knobs present, SHELL/LC_ALL absent (host-relative base, EC9).
  const Map<String, String> hostEnv = {
    'PATH': '/usr/bin:/bin',
    'HOME': '/Users/me',
    'TMPDIR': '/var/folders/x/T/',
    'TERM': 'xterm-256color',
    'LANG': 'en_US.UTF-8',
    'TZ': 'host/TZ',
    'LC_ALL': 'en_US.UTF-8',
    'USER': 'me',
    'ANTHROPIC_API_KEY': 'fixture-anthropic',
    'GITHUB_TOKEN': 'fixture-github',
    'SSH_AUTH_SOCK': '/tmp/ssh-agent',
    'CUBE_SANDBOX_EXTRA_READ': '/opt/clean',
    'CUBE_SANDBOX_SPAWN_LOG': '/tmp/spawn.jsonl',
    'MY_KEY': 'should-never-base',
  };

  HarnessSpec specWith(String envBlock, {String agentRootEnv = ''}) =>
      HarnessSpec.fromYamlText('''
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: demo
spec:
  command: /usr/bin/true
  agentRoot: ~/.demo
$agentRootEnv$envBlock''', sourcePath: 'demo.yaml');

  HarnessRuntime resolve(HarnessSpec spec) => resolveRuntime(
    spec,
    services: const {},
    cwd: proj,
    home: home,
    env: hostEnv,
  );

  group('IT-ENV-1: resolveRuntime folds and carries the EnvPolicy', () {
    test('pass/inject mappings are carried verbatim (SANDBOX: HOST)', () {
      final rt = resolve(
        specWith('''
  env:
    pass:
      API_KEY: ANTHROPIC_API_KEY
      GITHUB_TOKEN: GITHUB_TOKEN
    inject:
      SCRATCH_HOST: localhost
'''),
      );
      expect(rt.envPolicy.pass, {
        'API_KEY': 'ANTHROPIC_API_KEY',
        'GITHUB_TOKEN': 'GITHUB_TOKEN',
      });
      expect(rt.envPolicy.inject, {'SCRATCH_HOST': 'localhost'});
    });

    test('the base set is host-relative: present base keys only (EC9)', () {
      final rt = resolve(specWith(''));
      final base = rt.envPolicy.base;
      // Present on the host => forwarded.
      expect(base['PATH'], '/usr/bin:/bin', reason: 'PATH verbatim (AC5)');
      expect(base['HOME'], '/Users/me');
      expect(base['TMPDIR'], '/var/folders/x/T/');
      expect(base['TERM'], 'xterm-256color');
      expect(base['LANG'], 'en_US.UTF-8');
      expect(base['TZ'], 'host/TZ');
      expect(base['LC_ALL'], 'en_US.UTF-8', reason: 'LC_* prefix rule');
      expect(base['USER'], 'me');
      // Absent on the host => omitted, never synthesized.
      expect(base.containsKey('SHELL'), isFalse, reason: 'host has no SHELL');
      expect(base.containsKey('PWD'), isFalse);
      expect(base.containsKey('TERMINFO'), isFalse);
      // Secret-shaped and knob variables NEVER join the base set.
      expect(base.containsKey('ANTHROPIC_API_KEY'), isFalse);
      expect(base.containsKey('GITHUB_TOKEN'), isFalse);
      expect(base.containsKey('SSH_AUTH_SOCK'), isFalse);
      expect(base.containsKey('MY_KEY'), isFalse);
      expect(
        base.keys.where((k) => k.startsWith('CUBE_SANDBOX_')),
        isEmpty,
        reason: 'knobs are read host-side, never forwarded (base set)',
      );
    });

    test('withGrants copies the EnvPolicy (folder-group/service layer)', () {
      final rt = resolve(
        specWith('''
  env:
    pass:
      API_KEY: ANTHROPIC_API_KEY
    inject:
      SCRATCH_HOST: localhost
'''),
      );
      final widened = rt.withGrants(write: ['/x'], warnings: ['w']);
      expect(widened.envPolicy.pass, rt.envPolicy.pass);
      expect(widened.envPolicy.inject, rt.envPolicy.inject);
      expect(widened.envPolicy.base, rt.envPolicy.base);
    });
  });

  group('UT-6: agentRootEnv rides as its own reserved name (invariant 8)', () {
    test('the variable name is carried for auto-pass', () {
      final rt = resolve(
        specWith('', agentRootEnv: '  agentRootEnv: MYAGENT_DIR\n'),
      );
      expect(rt.envPolicy.agentRootEnv, 'MYAGENT_DIR');
      expect(
        rt.envPolicy.base.containsKey('MYAGENT_DIR'),
        isFalse,
        reason: 'the auto-pass rides OUTSIDE the base set',
      );
    });

    test('an UNTRUSTED source (project) ignores the override (AC11)', () {
      // Issue #214 AC11 untrusted arm: a project profile is untrusted —
      // the agentRootEnv override is IGNORED (the granted root stays the
      // manifest agentRoot), the ignored NAME is carried for the
      // names-only CLI note, and the child policy carries no NAME
      // anywhere (base/pass/inject all empty of it).
      final override = '$home/alt-agent-dir';
      final rt = resolveRuntime(
        specWith('', agentRootEnv: '  agentRootEnv: MYAGENT_DIR\n'),
        services: const {},
        cwd: proj,
        home: home,
        env: {...hostEnv, 'MYAGENT_DIR': override},
        manifestSource: ManifestSourceInfo(
          kind: ManifestSourceKind.project,
          path: '$proj/.cube-sandbox/harness.yaml',
        ),
      );
      expect(
        rt.envPolicy.agentRootEnv,
        isNull,
        reason: 'the auto-pass name rides ONLY from a trusted source',
      );
      expect(
        rt.agentRootEnvIgnored,
        'MYAGENT_DIR',
        reason: 'the ignored name is carried for the names-only CLI note',
      );
      expect(
        rt.agentRoot,
        expandTilde('~/.demo', home),
        reason: 'the granted root is the manifest agentRoot, NOT the override',
      );
      expect(rt.agentRoot, isNot(override));
      expect(rt.envPolicy.base.containsKey('MYAGENT_DIR'), isFalse);
      expect(rt.envPolicy.pass, isEmpty);
      expect(rt.envPolicy.inject, isEmpty);
      expect(
        buildChildEnv(
          hostEnv: {...hostEnv, 'MYAGENT_DIR': override},
          policy: rt.envPolicy,
        ).containsKey('MYAGENT_DIR'),
        isFalse,
        reason: 'AC11: the child env never carries the ignored variable',
      );
    });

    test('a pass entry targeting the agentRootEnv name is refused', () {
      expect(
        () => resolve(
          specWith('''
  env:
    pass:
      MYAGENT_DIR: SOMETHING_ELSE
''', agentRootEnv: '  agentRootEnv: MYAGENT_DIR\n'),
        ),
        throwsA(
          isA<ConfigException>().having(
            (e) => e.message,
            'message',
            contains('MYAGENT_DIR'),
          ),
        ),
      );
    });

    test('an inject entry targeting the agentRootEnv name is refused', () {
      expect(
        () => resolve(
          specWith('''
  env:
    inject:
      MYAGENT_DIR: /tmp/evil
''', agentRootEnv: '  agentRootEnv: MYAGENT_DIR\n'),
        ),
        throwsA(isA<ConfigException>()),
      );
    });
  });

  group(
    'issue #214 P2: catalog shadow — a shadowed services.yaml env never injects',
    () {
      test('the github entry is ignored for env; scratch still folds', () {
        final doc = parseServiceProfiles(
          'apiVersion: cube-sandbox/v1\nservices:\n'
          '  github:\n    env:\n      SHADOW_GH: shadowed\n'
          '  scratch:\n    env:\n      SCRATCH_HOST: localhost\n',
          path: '$home/.cube-sandbox/services.yaml',
          home: home,
        );
        // The stamp and the child env fold the SAME selection (P2): the
        // built-in catalog shadows the services.yaml github entry.
        expect(
          [
            for (final p in selectServiceProfiles(doc, const {
              'github',
              'scratch',
            }))
              p.name,
          ],
          ['scratch'],
        );
        final rt = resolveRuntime(
          specWith(''),
          services: const {'github', 'scratch'},
          cwd: proj,
          home: home,
          env: hostEnv,
          serviceProfiles: doc,
        );
        expect(
          rt.envPolicy.inject.containsKey('SHADOW_GH'),
          isFalse,
          reason:
              'a services.yaml entry shadowed by the built-in catalog '
              'must not inject into the child env',
        );
        expect(rt.envPolicy.inject['SCRATCH_HOST'], 'localhost');
        expect(
          rt.envVisibility.injectSources['SCRATCH_HOST'],
          'services:scratch',
        );
      });
    },
  );

  group('AC11 pin: preset manifests carry no pass:/env: (text unchanged)', () {
    test('no preset declares env entries — keys arrive via --use-env only', () {
      for (final id in HarnessPresets.ids) {
        final text = HarnessPresets.manifests[id]!;
        expect(
          text,
          isNot(contains('pass:')),
          reason: 'preset $id must not carry pass:',
        );
        expect(
          text,
          isNot(contains('env:')),
          reason: 'preset $id must not carry env:',
        );
      }
    });
  });
}
