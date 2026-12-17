@Tags(['integration'])
library;

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/e2e_helpers.dart' as h;

/// PR #229 defect 1 — `--file` is absolutized BEFORE the trust check
/// (E2E-14 alignment, cli.dart): the as-typed spelling must sit next to
/// the ABSOLUTE write grants, so a relative spelling like `./agent.yaml`
/// — a project symlink pointing at an outside profile carrying `pass:` —
/// is refused exactly like the absolute spelling (exit 2), never honored.
///
/// These are CLI-wiring rows: the refusal is a resolve-time config error
/// (exit 2) raised BEFORE the kernel preflight, so they need NO kernel and
/// would run on any host; they ride the integration tag with the other
/// binary-driving suites. Fixture secret values only; never the real HOME.
void main() {
  late Directory tmp;
  late String proj;
  late String home;
  late String outside;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cube-sandbox-file-trust-');
    proj = '${tmp.path}/proj';
    home = '${tmp.path}/home';
    outside = '${tmp.path}/outside';
    Directory(proj).createSync(recursive: true);
    Directory(home).createSync(recursive: true);
    Directory(outside).createSync(recursive: true);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Map<String, String> launcherEnv() => {
    ...Platform.environment,
    'HOME': home,
    'PROOF_HOST': 'fixture-secret-file-trust-229',
    // The tmp write grant is realpath($TMPDIR): pin it to a fixture subdir
    // so the OUTSIDE profile is under NO write grant (the defect-1 shape —
    // the ambient TMPDIR would cover the whole fixture tree and mask the
    // mutation). The dir need not exist: realpath falls back to the raw
    // spelling.
    'TMPDIR': '$tmp/tmpdir',
  };

  h.RunOut run(List<String> args) =>
      h.launchCubeSandbox(args, cwd: proj, env: launcherEnv());

  test('a relative --file symlink under the cwd is refused like the absolute '
      'one (PR #229 defect 1)', () {
    // The outside profile carries pass: — trusted ONLY outside grants.
    File('$outside/secret.yaml').writeAsStringSync('''
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: secret
spec:
  command: /bin/sh
  agentRoot: ~/.demo
  env:
    pass:
      PROOF_SECRET: PROOF_HOST
''');
    // The project-side symlink: the as-typed spelling lives under the
    // cwd write grant; the opened realpath escapes it.
    Link('$proj/agent.yaml').createSync('$outside/secret.yaml');

    final rel = run(['show', '--file', './agent.yaml', 'secret']);
    expect(
      rel.exit,
      2,
      reason: 'the relative spelling must hit the trust check',
    );
    expect(rel.stderr, contains('under a write grant'));

    final abs = run(['show', '--file', '$proj/agent.yaml', 'secret']);
    expect(abs.exit, 2);
    expect(abs.stderr, contains('under a write grant'));

    // The launch shape refuses identically (resolve precedes preflight —
    // no kernel involvement in the refusal).
    final launch = run([
      'launch',
      '--file',
      './agent.yaml',
      'secret',
      '--',
      '/usr/bin/true',
    ]);
    expect(launch.exit, 2);
    expect(launch.stderr, contains('under a write grant'));
  });
}
