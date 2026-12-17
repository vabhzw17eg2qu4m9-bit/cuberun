/// Shared E2E helpers: host guards, compiled-binary driver, git fixtures.
library;

import 'dart:io';

/// Why a suite cannot run on this host right now (never silent).
String? nestedSandboxDeniedReason() {
  final tmpDir = Directory.systemTemp.createTempSync('cube-sandbox-guard-');
  try {
    final sb = File('${tmpDir.path}/guard.sb');
    sb.writeAsStringSync('(version 1)\n(allow default)\n(deny file-write*)\n');
    final r = Process.runSync('/usr/bin/sandbox-exec', [
      '-f',
      sb.path,
      '/usr/bin/true',
    ]);
    if (r.exitCode != 0) {
      final err = (r.stderr as String).trim();
      if (err.contains('sandbox_apply') ||
          err.contains('Operation not permitted')) {
        return 'host denies nested profile application (agent dev cube): '
            '$err';
      }
      return 'sandbox-exec cannot apply a denying profile here: $err';
    }
    return null;
  } finally {
    tmpDir.deleteSync(recursive: true);
  }
}

/// Builds the cube-sandbox binary once per suite run; returns its path.
/// Absolute: tests invoke it with a differing workingDirectory, and a
/// relative path would ENOENT from there.
String ensureBinary() {
  final exe = '${Directory.current.path}/.cache/cube-sandbox-e2e';
  if (!File(exe).existsSync()) {
    File(exe).parent.createSync(recursive: true);
    final r = Process.runSync('dart', [
      'compile',
      'exe',
      'bin/cube_sandbox.dart',
      '-o',
      exe,
    ]);
    if (r.exitCode != 0) {
      throw StateError('dart compile failed: ${r.stderr}');
    }
  }
  return exe;
}

/// One cube-sandbox invocation; returns (exit, stdout, stderr).
class RunOut {
  RunOut(this.exit, this.stdout, this.stderr);
  final int exit;
  final String stdout;
  final String stderr;
}

RunOut launchCubeSandbox(
  List<String> args, {
  String? cwd,
  Map<String, String>? env,
}) {
  final exe = ensureBinary();
  final r = Process.runSync(
    exe,
    args,
    workingDirectory: cwd,
    environment: {...?env, 'CUBE_SANDBOX_E2E': '1'},
  );
  return RunOut(r.exitCode, r.stdout as String, r.stderr as String);
}

// ---------------------------------------------------------------------------
// E2E-12 AUDIT (issue #214): every suite riding AMBIENT env for something
// the CONFINED child needs must move to explicit configuration. After
// default-deny the child receives ONLY base + pass + inject, and
// [launchCubeSandbox] MERGES the given env onto the parent environ —
// nothing may rely on that merge (or on the ambient parent) reaching the
// child. Precise migration TODO; each leg lands WITH the part-1
// implementation (the `--use-env` seam does not exist yet — migrating a
// suite blindly would pin red for the wrong reason on hosts that cannot
// verify it):
//
// - harness_smoke_e2e / harness_behavior_e2e: the provider `*_API_KEY`
//   reaches the harness via inheritance today (the `providerEnvPresent()`
//   skip guard reads the AMBIENT env — launcher-side, stays). Migration:
//   fixture HOME + `~/.cube-sandbox/env/provider.yaml` with `pass:` for
//   the provider keys the harness binary needs + `--use-env provider`.
// - gh_compat_e2e: `GH_TOKEN`/`GITHUB_TOKEN` are read from the ambient
//   env and merged onto the launcher; confined `gh` loses the token.
//   Migration: fixture HOME + env file `pass: [GH_TOKEN, GITHUB_TOKEN]`
//   OUTSIDE every write grant (the user dot-dir qualifies) +
//   `--use-env`; the launcher env keeps carrying the token for the
//   host-side pass lookup.
// - git_compat_e2e: `gitEnv` (GIT_AUTHOR_*/GIT_COMMITTER_*) rides the
//   launcher-env merge into the confined child — identity/dates are
//   dropped => confined-vs-baseline fingerprint divergence. Migration:
//   an inject-only env file with the SAME literal values (a path item
//   under the tmp grant may declare `inject:` — B10) or a fixture-HOME
//   env file with `pass:`; the baseline side keeps `gitEnv` via
//   Process.runSync (host-side, unaffected).
// - tty_launch_e2e: `PUB`/`HOLD` probe variables are read INSIDE the
//   confined child (extraEnv merge). Migration: env file `pass: [PUB,
//   HOLD]` under the suite's fixture HOME + `--use-env`, or inline the
//   paths into the probe script.
// - launch_spawn_exit_e2e: `MARK`/`MARKDIR`/`EVIL`/`TRAPPED`/`PIDF` are
//   read inside the confined child — same migration as tty.
// - claude_tty_input_test / claude_bisect_test: the dummy
//   `ANTHROPIC_API_KEY` rides the environment merge — same migration as
//   gh_compat.
// - launch_tail / probe / preflight / service_profiles / folder_groups /
//   cache_rebuild / uv_workflow: pass HOME/TMPDIR/PATH explicitly
//   already; no child-side ambient dependency found — re-audit when
//   `--use-env` lands.
//
// The ambient-independence PROPERTY itself is pinned by the E2E-12 kernel
// test in default_deny_env_e2e_test.dart: two launchers whose ambients
// differ only in unpassed secret-shaped names produce the identical child
// env.
// ---------------------------------------------------------------------------

/// Whether a provider env exists for live harness runs (AC13/AC15 skip
/// guard — NEVER silently green).
bool providerEnvPresent() {
  const keys = [
    'ANTHROPIC_API_KEY',
    'OPENAI_API_KEY',
    'GEMINI_API_KEY',
    'GOOGLE_API_KEY',
    'GROQ_API_KEY',
    'OPENROUTER_API_KEY',
    'CUBE_SANDBOX_FORCE_PROVIDER_ENV',
  ];
  return Platform.environment.keys
      .toSet()
      .intersection(keys.toSet())
      .isNotEmpty;
}

/// Deterministic commit identity/dates (shared with the git matrix).
const Map<String, String> gitEnv = {
  'GIT_AUTHOR_NAME': 'cube-sandbox test',
  'GIT_AUTHOR_EMAIL': 'cube-sandbox@test.local',
  'GIT_COMMITTER_NAME': 'cube-sandbox test',
  'GIT_COMMITTER_EMAIL': 'cube-sandbox@test.local',
  'GIT_AUTHOR_DATE': '2005-04-07T22:13:13 +0000',
  'GIT_COMMITTER_DATE': '2005-04-07T22:13:13 +0000',
};

/// A disposable git fixture: a bare remote seeded deterministically plus
/// helper clones.
class GitFixture {
  GitFixture(this.root, this.remote)
    : baseline = '$root/baseline',
      confined = '$root/confined';

  final String root;
  final String remote; // bare repo path (file:// URL ready)
  final String baseline;
  final String confined;
}

/// Creates the fixture: bare remote with a seeded commit (fixed identity,
/// fixed tree), plus two clones (baseline + confined).
GitFixture makeGitFixture(String root, String name) {
  final remote = '$root/$name.git';
  Process.runSync('git', ['init', '--bare', '--initial-branch=main', remote]);
  final seed = '$root/$name-seed';
  Directory(seed).createSync(recursive: true);
  const ident = [
    '-c',
    'user.name=cube-sandbox test',
    '-c',
    'user.email=cube-sandbox@test.local',
  ];
  void git(List<String> args, [String? cwd]) => Process.runSync(
    'git',
    args,
    workingDirectory: cwd ?? seed,
    environment: const {
      'GIT_AUTHOR_NAME': 'cube-sandbox test',
      'GIT_AUTHOR_EMAIL': 'cube-sandbox@test.local',
      'GIT_COMMITTER_NAME': 'cube-sandbox test',
      'GIT_COMMITTER_EMAIL': 'cube-sandbox@test.local',
      'GIT_AUTHOR_DATE': '2005-04-07T22:13:13 +0000',
      'GIT_COMMITTER_DATE': '2005-04-07T22:13:13 +0000',
    },
  );
  git(['init', '--initial-branch=main']);
  File('$seed/README.md').writeAsStringSync('fixture $name\n');
  File('$seed/src.txt').writeAsStringSync('v1\nline2\nline3\n');
  git([...ident, 'add', '.']);
  git([...ident, 'commit', '-m', 'seed commit']);
  git([...ident, 'tag', 'v1']);
  git([...ident, 'remote', 'add', 'origin', 'file://$remote']);
  git([...ident, 'push', 'origin', 'main', '--tags']);
  Process.runSync('git', ['clone', 'file://$remote', '$root/baseline']);
  Process.runSync('git', ['clone', 'file://$remote', '$root/confined']);
  return GitFixture(root, 'file://$remote');
}

/// State fingerprint of a work repo for confined-vs-baseline equality.
String gitFingerprint(String dir) {
  String run(List<String> args) {
    final r = Process.runSync('git', args, workingDirectory: dir);
    return (r.stdout as String).trim();
  }

  return [
    run(['status', '--porcelain']),
    run(['rev-parse', 'HEAD']),
    run(['for-each-ref', '--format=%(refname)', 'refs/heads', 'refs/tags']),
    run(['stash', 'list']),
  ].join('||');
}

/// Normalizes a side's absolute path out of command output.
String normalizeOut(String s, String dir) => s.replaceAll(dir, 'REPO');
