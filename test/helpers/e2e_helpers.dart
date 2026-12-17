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
// child. Migrated onto explicit env sets ([writeEnvSetFile] + `--use-env`,
// or literal values where noted):
//
// - harness_smoke_e2e / harness_behavior_e2e: provider keys reach the
//   harness via fixture HOME + `~/.cube-sandbox/env/provider.yaml`
//   `pass:` + `--use-env provider` (host-absent keys are omitted by the
//   resolve chain, EC9). The `providerEnvPresent()` skip guard stays
//   launcher-side (it reads the AMBIENT env on purpose).
// - gh_compat_e2e: fixture HOME + env file `pass: [GH_TOKEN,
//   GITHUB_TOKEN]` (the user dot-dir is trusted for `pass:` via its
//   opened realpath — even under the tmp write grant the fixture HOME
//   rides) + `--use-env gh`; the launcher env keeps carrying the token
//   for the host-side pass lookup.
// - git_compat_e2e: the fixed identity/dates ride an inject-only env file
//   under the fixture root (a path item under the tmp write grant may
//   declare `inject:` — B10) with the SAME literal values, so the
//   baseline and confined fingerprints match; HOME stays the real host
//   HOME on both sides (the `--use-github` ~/.gitconfig read grant then
//   matches the baseline). E11's GIT_TERMINAL_PROMPT/GIT_ASKPASS/
//   GIT_CONFIG_GLOBAL ride the same inject-only shape. The baseline side
//   keeps `gitEnv`/`e11Env` via Process.runSync (host-side, unaffected).
// - tty_launch_e2e: PUB/HOLD (and the E6 MARK/TRAPPED/PIDF markers) ride
//   inject-only env sets under the suite's fixture HOME + `--use-env`.
// - launch_spawn_exit_e2e: MARK/MARKDIR/EVIL markers ride inject-only env
//   sets under the suite's fixture HOME + `--use-env`; the confined child
//   never reads unset ambient vars. The unconfined negative controls keep
//   their explicit Process env (host-side, direct).
// - claude_tty_input_test: the synthesized dummy `ANTHROPIC_API_KEY`
//   (+ COLUMNS/LINES for child-env fidelity) reaches the confined TUI via
//   an inject-only env set under the fixture HOME + `--use-env claude-tty`;
//   the driver env carries NO secret-shaped name into the launcher. The
//   unconfined attribution control (no launcher, no env policy) keeps the
//   same dummy on its direct host-side env.
//
// REMAINING audited: no suite has a child-side ambient dependency left.
// - launch_tail / probe / preflight / service_profiles / folder_groups /
//   cache_rebuild / uv_workflow: pass HOME/TMPDIR/PATH explicitly
//   already; no child-side ambient dependency found.
// - claude_bisect_test is NOT in this family: it drives
//   `sandbox-exec -f <profile>` DIRECTLY (no launcher, no env policy), so
//   its dummy `ANTHROPIC_API_KEY` rides the driver process env host-side —
//   default-deny never touches that path (CI-proven green).
//
// The ambient-independence PROPERTY itself is pinned by the E2E-12 kernel
// test in default_deny_env_e2e_test.dart: two launchers whose ambients
// differ only in unpassed secret-shaped names produce the identical child
// env.
// ---------------------------------------------------------------------------

/// The provider env names the live harness runs may need (AC13/AC15).
/// Shared by the [providerEnvPresent] skip guard and the explicit
/// `pass:` env sets (issue #214) — ONE spelling.
const List<String> kProviderEnvKeys = [
  'ANTHROPIC_API_KEY',
  'OPENAI_API_KEY',
  'GEMINI_API_KEY',
  'GOOGLE_API_KEY',
  'GROQ_API_KEY',
  'OPENROUTER_API_KEY',
  'CUBE_SANDBOX_FORCE_PROVIDER_ENV',
];

/// Whether a provider env exists for live harness runs (AC13/AC15 skip
/// guard — NEVER silently green). Launcher-side only: the confined child
/// receives the keys EXPLICITLY via a `--use-env` set (issue #214).
bool providerEnvPresent() {
  return Platform.environment.keys
      .toSet()
      .intersection(kProviderEnvKeys.toSet())
      .isNotEmpty;
}

/// E2E-12 (issue #214): writes ONE `--use-env` env-set file at [path]
/// (`apiVersion` + optional `pass:`/`inject:` maps; values are
/// single-quoted YAML scalars) and returns [path]. Selection shapes:
/// - a file under a fixture HOME's `.cube-sandbox/env/` picks up by its
///   bare set name — the trusted user dot-dir (trusted for `pass:` via
///   its opened realpath, EVEN under the tmp write grant the fixture
///   HOME rides — issue #214 invariant 7 / AC14 dot-dir write-denies);
/// - a path item anywhere is grant-checked at resolve time: `pass:` under
///   a write grant is refused (B10), `inject:` stays allowed.
/// The file IS the explicit configuration: nothing here may ride the
/// launcher-env merge into the confined child.
String writeEnvSetFile(
  String path, {
  Map<String, String> pass = const {},
  Map<String, String> inject = const {},
}) {
  final buf = StringBuffer('apiVersion: cube-sandbox/v1\n');
  void section(String key, Map<String, String> map) {
    if (map.isEmpty) return;
    buf.writeln('$key:');
    for (final entry in map.entries) {
      buf.writeln('  ${entry.key}: ${_yamlQuote(entry.value)}');
    }
  }

  section('pass', pass);
  section('inject', inject);
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(buf.toString());
  return path;
}

String _yamlQuote(String v) => "'${v.replaceAll("'", "''")}'";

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
