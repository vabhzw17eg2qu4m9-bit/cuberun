@Tags(['integration'])
library;

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/e2e_helpers.dart' as h;

/// EC12 (issue #214, known limit) — a confined `git checkout` that must
/// change a TRACKED file under `<proj>/.cube-sandbox/` fails with EPERM:
/// the SBPL dot-dir write-denies (AC14) protect the trusted dot-dir under
/// every grant, so confined git operations that rewrite tracked files
/// there cannot succeed — the operator does such operations on the host.
///
/// Integration-tagged (real kernel boundary + compiled binary). Skip
/// conditions, printed loudly, never silent: the host guard (nested
/// profile application denied) and a missing `git` binary. The nested
/// cube-sandbox staging limit of EC12 is NOT pinned here (it needs a
/// second compiled binary inside the sandbox — separate coverage).
void main() {
  final hostGuard = h.nestedSandboxDeniedReason();

  test(
    'EC12: confined git checkout of a tracked dot-dir file fails EPERM; '
    'the unconfined baseline succeeds',
    () {
      if (hostGuard != null) {
        markTestSkipped(
          'host denies nested profiles — EC12 skipped: $hostGuard',
        );
        return;
      }
      final gitBin = Process.runSync('/usr/bin/which', ['git']);
      if (gitBin.exitCode != 0) {
        markTestSkipped('git binary not on PATH — EC12 skipped with reason');
        return;
      }

      final tmp = Directory.systemTemp.createTempSync('cube-sandbox-ec12-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final proj = '${tmp.path}/proj';
      final home = '${tmp.path}/home';
      Directory('$proj/.cube-sandbox').createSync(recursive: true);
      Directory(home).createSync(recursive: true);

      void git(List<String> args, {String? cwd}) {
        final r = Process.runSync(
          'git',
          args,
          workingDirectory: cwd ?? proj,
          environment: h.gitEnv,
        );
        expect(r.exitCode, 0, reason: 'git ${args.join(' ')}: ${r.stderr}');
      }

      git(['init', '--initial-branch=main']);
      // A TRACKED file under the project dot-dir: v1 committed, then the
      // working tree dirties it to v2 (index stays v1 — checkout restores).
      File('$proj/.cube-sandbox/tracked.yaml').writeAsStringSync('set: v1\n');
      File('$proj/.cube-sandbox/demo.yaml').writeAsStringSync('''
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: demo
spec:
  command: /usr/bin/true
  agentRoot: ~/.demo
''');
      git([
        '-c',
        'user.name=cube-sandbox test',
        '-c',
        'user.email=t@t.local',
        'add',
        '.cube-sandbox/tracked.yaml',
      ]);
      git([
        '-c',
        'user.name=cube-sandbox test',
        '-c',
        'user.email=t@t.local',
        'commit',
        '-m',
        'tracked v1',
      ]);
      File('$proj/.cube-sandbox/tracked.yaml').writeAsStringSync('set: v2\n');

      // CONFINED: the checkout must restore v1 — the write into the
      // dot-dir is denied (EPERM), the file stays v2, git exits nonzero.
      final confined = h.launchCubeSandbox(
        [
          'launch',
          '--wait',
          'demo',
          '--',
          'git',
          'checkout',
          '--',
          '.cube-sandbox/tracked.yaml',
        ],
        cwd: proj,
        env: {'HOME': home},
      );
      expect(
        confined.exit,
        isNot(0),
        reason: 'the confined checkout must fail EPERM: ${confined.stderr}',
      );
      // R10: assert the KERNEL's denial text, not only the exit code —
      // git's failed write into the denied dot-dir surfaces
      // `Operation not permitted` on the child's stderr (verified on the
      // host: the unlink warning AND the fatal both carry the text).
      expect(
        confined.stdout + confined.stderr,
        contains('not permitted'),
        reason:
            'the denied checkout must surface EPERM text: '
            '${confined.stdout}${confined.stderr}',
      );
      expect(
        File('$proj/.cube-sandbox/tracked.yaml').readAsStringSync(),
        contains('v2'),
        reason: 'the denied checkout must NOT have restored the file',
      );

      // BASELINE: the identical checkout unconfined succeeds — the
      // divergence is the dot-dir deny, not git or the fixture.
      final baseline = Process.runSync(
        'git',
        ['checkout', '--', '.cube-sandbox/tracked.yaml'],
        workingDirectory: proj,
        environment: h.gitEnv,
      );
      expect(
        baseline.exitCode,
        0,
        reason: 'the unconfined checkout must succeed: ${baseline.stderr}',
      );
      expect(
        File('$proj/.cube-sandbox/tracked.yaml').readAsStringSync(),
        contains('v1'),
        reason: 'the baseline checkout restores the tracked content',
      );
    },
    skip: hostGuard ?? false,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
