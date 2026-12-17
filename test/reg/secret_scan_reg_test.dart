import 'dart:convert';
import 'dart:io';

import 'package:cube_sandbox/src/cache_policy.dart';
import 'package:cube_sandbox/src/folder_groups.dart';
import 'package:cube_sandbox/src/harness_manifest.dart';
import 'package:cube_sandbox/src/resolver.dart';
import 'package:cube_sandbox/src/runtime.dart';
import 'package:cube_sandbox/src/sbpl.dart';
import 'package:test/test.dart';

import '../helpers/e2e_helpers.dart' as h;

/// REG — staged/emitted profiles contain PATHS ONLY: no env values, no
/// tokens, no secrets ever enter the SBPL text (byte-scan).
///
/// Issue #214 REG-3: the CHILD-ENV byte-scan needs the COMPILED binary
/// and a real kernel boundary, so it lives under the `integration` tag
/// (per-test, so the plain reg job keeps every scan above loadable);
/// the profile-text/stamp/spawn-log scans stay in the plain reg job.
void main() {
  test('env sentinel values never appear in the profile text', () {
    const sentinels = [
      '[REDACTED:Sensitive Value]',
      'sk-ant-api03-SECRETSECRETSECRET',
      'ghp_16charSTOKENvalue',
      'hunter2-password',
    ];
    final spec = HarnessSpec(
      name: 't',
      command: ['t'],
      agentRoot: '~/.t',
      extraRead: const ['~/.config/t'],
      extraWrite: const ['/tmp/t-cache'],
    );
    final rt = resolveRuntime(
      spec,
      services: const {},
      cwd: '/w',
      home: '/Users/dev',
      env: {
        'TMPDIR': '/private/var/folders/t/T1',
        'ANTHROPIC_API_KEY': sentinels[1],
        'GITHUB_TOKEN': sentinels[2],
        'PASSWORD': sentinels[3],
        'WEIRD': sentinels[0],
        'CUBE_SANDBOX_EXTRA_READ': '/opt/clean',
      },
      fs: _NoIO(),
    );
    final text = emitProfile(rt).text;
    for (final s in sentinels) {
      expect(text, isNot(contains(s)));
    }
  });

  test('key10 derives from text only — env size does not leak into it', () {
    HarnessSpec mk() =>
        const HarnessSpec(name: 't', command: ['t'], agentRoot: '~/.t');
    final a = emitProfile(
      resolveRuntime(
        mk(),
        services: const {},
        cwd: '/w',
        home: '/Users/dev',
        env: {'TMPDIR': '/private/var/folders/t/T1'},
        fs: _NoIO(),
      ),
    );
    final b = emitProfile(
      resolveRuntime(
        mk(),
        services: const {},
        cwd: '/w',
        home: '/Users/dev',
        env: {'TMPDIR': '/private/var/folders/t/T1', 'HUGE_SECRET': 'x' * 4096},
        fs: _NoIO(),
      ),
    );
    expect(a.key10, b.key10);
    expect(a.text, b.text);
  });

  test(
    'folder-group selections keep the profile byte-scan clean (issue #101)',
    () {
      const sentinels = [
        '[REDACTED:Sensitive Value]',
        'sk-ant-api03-SECRETSECRETSECRET',
        'ghp_16charSTOKENvalue',
        'hunter2-password',
      ];
      final doc = parseFolderGroups(
        'apiVersion: cube-sandbox/v1\ngroups:\n'
        '  g:\n'
        '    write: [/tmp/g-cache]\n'
        '    read: [~/.config/g]\n',
        path: '/Users/dev/.cube-sandbox/folders.yaml',
        home: '/Users/dev',
      );
      final s = resolveFolderGroups(doc, ['g'], home: '/Users/dev');
      final rt = resolveRuntime(
        const HarnessSpec(
          name: 't',
          command: ['t'],
          agentRoot: '~/.t',
          extraRead: ['~/.config/t'],
          extraWrite: ['/tmp/t-cache'],
        ),
        services: const {},
        cwd: '/w',
        home: '/Users/dev',
        env: {
          'TMPDIR': '/private/var/folders/t/T1',
          'ANTHROPIC_API_KEY': sentinels[1],
          'GITHUB_TOKEN': sentinels[2],
          'PASSWORD': sentinels[3],
          'WEIRD': sentinels[0],
        },
        fs: _NoIO(),
        folderRead: s.read,
        folderWrite: s.write,
      );
      final profile = emitProfile(rt);
      for (final secret in sentinels) {
        expect(profile.text, isNot(contains(secret)));
      }
      // The .src stamp names groups + paths only — env values never enter it.
      final stamp = sourceStamp(
        const ResolvedHarness(
          spec: HarnessSpec(name: 't', command: ['t'], agentRoot: '~/.t'),
          source: HarnessSource.yaml,
          sourceText: 'manifest',
        ),
        folderStamp: folderGroupsStamp(s.groups),
      );
      expect(stamp.detail, contains('folders.g'));
      for (final secret in sentinels) {
        expect('${stamp.fp}  ${stamp.detail}', isNot(contains(secret)));
      }
    },
  );

  // --- Issue #214 REG-3 (part 2): the child-env byte-scan. The scan
  // covers EVERY artifact a launch can leave: the child's `env` output,
  // the spawn-log record, and the staged `.sb`/`.src` cache bytes. Only
  // the explicitly PASSED sentinel may appear — and only in the child
  // env; the spawn log is argv-only and the cache text never carries a
  // value. Red until default-deny lands (the child inherits everything
  // today); never silently green — the host guard skips loudly.
  test(
    'REG-3 (#214 part 2): child env, spawn log and cache bytes carry no '
    'unpassed secret',
    () {
      final tmp = Directory.systemTemp.createTempSync('cube-sandbox-reg3-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final proj = '${tmp.path}/proj';
      final home = '${tmp.path}/home';
      Directory('$proj/.cube-sandbox').createSync(recursive: true);
      Directory('$home/.cube-sandbox/env').createSync(recursive: true);
      File('$home/.cube-sandbox/demo.yaml').writeAsStringSync('''
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: demo
spec:
  command: /usr/bin/true
  agentRoot: ~/.demo
''');
      File('$home/.cube-sandbox/env/reg3.yaml').writeAsStringSync('''
apiVersion: cube-sandbox/v1
pass:
  API_KEY: REG3_PASS_KEY
inject:
  SCRATCH_HOST: reg3-inject-literal
''');

      const passedSentinel = 'sk-ant-reg3-passed-secret';
      const unpassedSentinel = 'ghp-reg3-unpassed-secret';
      const injectLiteral = 'reg3-inject-literal';
      final launcherEnv = {
        'HOME': home,
        'REG3_PASS_KEY': passedSentinel,
        'REG3_UNPASSED_KEY': unpassedSentinel,
      };
      final spawnLog = '$proj/spawn.jsonl';
      final r = h.launchCubeSandbox(
        ['launch', '--wait', '--use-env', 'reg3', 'demo', '--', 'env'],
        cwd: proj,
        env: {...launcherEnv, 'CUBE_SANDBOX_SPAWN_LOG': spawnLog},
      );
      expect(r.exit, 0, reason: r.stderr);

      // The child env: the PASSED value is there (it was granted), the
      // unpassed host secret is NOT anywhere in it.
      expect(r.stdout, contains('API_KEY=$passedSentinel'));
      expect(r.stdout, contains('SCRATCH_HOST=$injectLiteral'));
      expect(
        r.stdout,
        isNot(contains(unpassedSentinel)),
        reason: 'the unpassed host secret never reaches the child',
      );

      // The spawn-log record: argv-only, exactly the four pinned fields,
      // no sentinel value in any of them.
      final record =
          jsonDecode(File(spawnLog).readAsLinesSync().last)
              as Map<String, dynamic>;
      expect(record.keys.toSet(), {'backend', 'argv', 'mode', 'wait'});
      final recordText = jsonEncode(record);
      for (final s in [passedSentinel, unpassedSentinel, injectLiteral]) {
        expect(recordText, isNot(contains(s)), reason: 'spawn log: $s');
      }

      // The staged cache bytes (.sb text + .src stamp): no value ever.
      final cache = Directory('$proj/.cube-sandbox/cache');
      expect(cache.existsSync(), isTrue);
      for (final f in cache.listSync().whereType<File>()) {
        final bytes = f.readAsStringSync();
        for (final s in [passedSentinel, unpassedSentinel, injectLiteral]) {
          expect(bytes, isNot(contains(s)), reason: '${f.path}: $s');
        }
      }

      // stderr (banner + any warning) carries names/paths, never values.
      for (final s in [passedSentinel, unpassedSentinel]) {
        expect(r.stderr, isNot(contains(s)), reason: 'stderr: $s');
      }
    },
    tags: ['integration'],
    skip: h.nestedSandboxDeniedReason() ?? false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

final class _NoIO implements RuntimeIO {
  @override
  bool isExecutable(String path) => false;
  @override
  String? shebangInterpreter(String path) => null;
  @override
  String? realpath(String path) => path;
}
