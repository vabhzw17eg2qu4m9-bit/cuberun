@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:cube_sandbox/src/preflight.dart' show whichPathIn;
import 'package:test/test.dart';

import '../helpers/e2e_helpers.dart' as h;

/// Issue #214 end to end: default-deny env forwarding for the confined
/// child. The card's examples A1–A10 and launches B1–B20 run against
/// the compiled binary with a fixture HOME/proj; CLI-wiring rows (exit
/// codes, file:line errors, token shapes) need NO kernel and run on any
/// host; every row that reads the CHILD's environment runs the real
/// sandbox-exec and skips LOUDLY when the host denies nested profiles.
/// Fixture secrets are asserted absent/present in the child `env`
/// output; part-2 rows (AC7 listing, AC8 stamp) are marked as such.
void main() {
  final skipKernel = h.nestedSandboxDeniedReason();

  /// A kernel-boundary test: declared with the loud skip reason baked in.
  void kernelTest(String name, dynamic Function() body) =>
      test(name, body, skip: skipKernel);

  late Directory tmp;
  late String proj;
  late String home;
  late String secrets;

  /// Fixture secret values — asserted absent/present in child env output.
  const anthropicKey = 'fixture-anthropic-214';
  const workKey = 'fixture-work-214';
  const githubToken = 'fixture-github-214';
  const slackToken = 'fixture-slack-214';
  const fixtureSecrets = [anthropicKey, workKey, githubToken, slackToken];

  /// E2E-13c fixture marker — rides an inject-only env set (never the
  /// launcher environ) and is asserted visible ONLY through the pinned
  /// cross-child environ channel, never printed by the probe report.
  const crossChildSecret = 'fixture-cross-child-214';

  // --- fixtures and helpers (declared before setUp uses them).

  String manifest({
    required String name,
    String command = '/usr/bin/true',
    String agentRoot = '~/.demo',
    String extra = '',
    String extraWriteBlock = '',
    String env = '',
  }) =>
      '''
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: $name
spec:
  command: $command
  agentRoot: $agentRoot
$extraWriteBlock$extra$env''';

  String envFile(String body) => 'apiVersion: cube-sandbox/v1\n$body';

  void profile(
    String name, {
    String command = '/usr/bin/true',
    String agentRoot = '~/.demo',
    String extra = '',
    String extraWriteBlock = '',
    String env = '',
  }) => File('$home/.cube-sandbox/$name.yaml').writeAsStringSync(
    manifest(
      name: name,
      command: command,
      agentRoot: agentRoot,
      extra: extra,
      extraWriteBlock: extraWriteBlock,
      env: env,
    ),
  );

  /// Launcher environ: the fixture overrides MERGED onto the parent env
  /// (the e2e helper merges — nothing may rely on unsetting).
  Map<String, String> launcherEnv() => {
    ...Platform.environment,
    'HOME': home,
    'ANTHROPIC_API_KEY': anthropicKey,
    'WORK_KEY': workKey,
    'GITHUB_TOKEN': githubToken,
    'SLACK_BOT_TOKEN': slackToken,
    'NEED_VAR': 'fixture-need-214',
    'CUBE214_EMPTY': '',
  };

  h.RunOut run(List<String> args, {Map<String, String>? extraEnv}) =>
      h.launchCubeSandbox(
        args,
        cwd: proj,
        env: {...launcherEnv(), ...?extraEnv},
      );

  /// The pinned base-set names (AC1 table); host-absent keys are omitted.
  const baseNames = [
    'PATH',
    'HOME',
    'TMPDIR',
    'PWD',
    'USER',
    'LOGNAME',
    'SHELL',
    'LANG',
    'TZ',
    'TERM',
    'COLORTERM',
    'TERMINFO',
    'TERMINFO_DIRS',
  ];

  Map<String, String> expectedBase([Map<String, String>? overrides]) {
    final le = {...launcherEnv(), ...?overrides};
    final out = <String, String>{};
    for (final k in baseNames) {
      final v = le[k];
      if (v != null) out[k] = v; // EC9: absent => omitted, never synthesized
    }
    for (final e in le.entries) {
      if (e.key.startsWith('LC_')) out[e.key] = e.value;
    }
    return out;
  }

  /// Parses the child's `env` output (KEY=VALUE lines, first '=' splits).
  Map<String, String> childEnv(String stdout) {
    final out = <String, String>{};
    for (final l in const LineSplitter().convert(stdout.trim())) {
      final i = l.indexOf('=');
      if (i >= 0) out[l.substring(0, i)] = l.substring(i + 1);
    }
    return out;
  }

  /// Secret-shaped names in the launcher environ (the AC15 heuristic).
  bool secretShapedDropped() => launcherEnv().keys.any(
    (k) =>
        k.contains('KEY') ||
        k.contains('TOKEN') ||
        k.contains('SECRET') ||
        k.contains('PASSWORD') ||
        k.contains('CREDENTIAL') ||
        k.endsWith('_PAT') ||
        k == 'SSH_AUTH_SOCK',
  );

  /// script(1) needs openpty AND a working command — same guard as the
  /// tty suite (loud, never silent).
  String? ptyDeniedReason() {
    final r = Process.runSync('/usr/bin/script', [
      '-q',
      '/dev/null',
      '/bin/true',
    ]);
    if (r.exitCode != 0) {
      return 'pty probe failed (script openpty or missing command): ${r.stderr}';
    }
    return null;
  }

  /// Runs the compiled binary under script(1) (stdin is a pty => the
  /// #113 exec shape engages) and collects its stdout.
  String runUnderPty(List<String> args) {
    final p = Process.runSync(
      '/usr/bin/script',
      ['-q', '/dev/null', h.ensureBinary(), ...args],
      workingDirectory: proj,
      environment: launcherEnv(),
    );
    expect(p.exitCode, 0, reason: 'pty launch failed: ${p.stderr}');
    return p.stdout as String;
  }

  /// Polls [path] into existence (≤ 30s); false on timeout. spawn-and-exit
  /// leaves the confined child running AFTER the launcher is gone, so a
  /// spawnExit-shape test cannot read the child's report from the launcher's
  /// exit — it waits for the marker file the child writes.
  bool awaitFile(String path) {
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (DateTime.now().isBefore(deadline)) {
      if (File(path).existsSync()) return true;
      sleep(const Duration(milliseconds: 50));
    }
    return File(path).existsSync();
  }

  setUp(() {
    final cacheRoot = Directory('${Directory.current.path}/.cache');
    if (!cacheRoot.existsSync()) cacheRoot.createSync(recursive: true);
    tmp = cacheRoot.createTempSync('cube-sandbox-214-');
    proj = '${tmp.path}/proj';
    home = '${tmp.path}/home';
    secrets = '${tmp.path}/secrets';
    Directory('$proj/.cube-sandbox').createSync(recursive: true);
    Directory('$home/.cube-sandbox/env').createSync(recursive: true);
    Directory(secrets).createSync(recursive: true);

    // A1 — profile with no spec.env.
    profile('demo', command: '/usr/bin/true');
    // A2 — pass map (rename + identity) + inject.
    profile(
      'keyed',
      env: '''
  env:
    pass:
      API_KEY: ANTHROPIC_API_KEY
      GITHUB_TOKEN: GITHUB_TOKEN
    inject:
      SCRATCH_HOST: localhost
''',
    );
    // A3 — shorthand list; CUBE214_ABSENT_KEY is NOT set on the host.
    profile(
      'short',
      env: '  env:\n    pass: [GITHUB_TOKEN, CUBE214_ABSENT_KEY]\n',
    );
    // A3/D4 — a host variable set to the empty string.
    profile('emptyvar', env: '  env:\n    pass: [CUBE214_EMPTY]\n');
    // A8 — one host variable under two sandbox names in one file (allowed).
    profile(
      'dual',
      env: '''
  env:
    pass:
      API_KEY: ANTHROPIC_API_KEY
      ANTHROPIC_API_KEY: ANTHROPIC_API_KEY
''',
    );
    // A9 — user profile with agentRootEnv.
    profile(
      'myagent',
      extra: '  agentRootEnv: CUBE214_AGENT_DIR\n',
      agentRoot: '~/.myagent',
    );
    // A7 — inject of a forbidden base key.
    profile('badhome', env: '  env:\n    inject:\n      HOME: /tmp/x\n');
    // EC13 — inject REPLACES a host base key.
    profile('tzinject', env: '  env:\n    inject:\n      TZ: UTC\n');
    // B9 — project profile WITH pass: (refused).
    File('$proj/.cube-sandbox/team.yaml').writeAsStringSync(
      manifest(
        name: 'team',
        env: '  env:\n    pass:\n      API_KEY: ANTHROPIC_API_KEY\n',
      ),
    );
    // B10 — env file under a write grant, with pass:.
    File(
      '$proj/proj-env.yaml',
    ).writeAsStringSync(envFile('pass:\n  API_KEY: ANTHROPIC_API_KEY\n'));
    // B10 — the same position with inject only (works).
    File(
      '$proj/proj-inject.yaml',
    ).writeAsStringSync(envFile('inject:\n  SCRATCH_HOST: localhost\n'));
    // A5 — env file by path, outside every write grant.
    File(
      '$secrets/slack.yaml',
    ).writeAsStringSync(envFile('pass:\n  SLACK_BOT_TOKEN: SLACK_BOT_TOKEN\n'));
    // A4 — env sets by name.
    File('$home/.cube-sandbox/env/anthropic.yaml').writeAsStringSync(
      envFile('''
description: Anthropic key
pass:
  API_KEY: ANTHROPIC_API_KEY
inject:
  SCRATCH_HOST: localhost
'''),
    );
    File(
      '$home/.cube-sandbox/env/github.yaml',
    ).writeAsStringSync(envFile('pass:\n  GITHUB_TOKEN: GITHUB_TOKEN\n'));
    File(
      '$home/.cube-sandbox/env/work.yaml',
    ).writeAsStringSync(envFile('pass:\n  API_KEY: WORK_KEY\n'));
    File(
      '$home/.cube-sandbox/env/ghost.yaml',
    ).writeAsStringSync(envFile('pass:\n  API_KEY: CUBE214_ABSENT_KEY\n'));
    // B15 — pass target ⊗ inject key on one sandbox name.
    File(
      '$home/.cube-sandbox/env/clash.yaml',
    ).writeAsStringSync(envFile('inject:\n  API_KEY: x\n'));
    // B16 — duplicate key at line 5.
    File('$home/.cube-sandbox/env/dup.yaml').writeAsStringSync('''
apiVersion: cube-sandbox/v1
description: duplicate
pass:
  API_KEY: ANTHROPIC_API_KEY
  API_KEY: WORK_KEY
''');
    // B17c — a second file with the set name "work".
    File(
      '$secrets/work.yaml',
    ).writeAsStringSync(envFile('pass:\n  WORK_KEY: WORK_KEY\n'));
    // A6 — services.yaml with an inject-only profile.
    File('$home/.cube-sandbox/services.yaml').writeAsStringSync('''
apiVersion: cube-sandbox/v1
services:
  scratch:
    write: [~/work/scratch]
    env:
      SCRATCH_HOST: localhost
''');
    // B11 — a manifest with pass: piped through stdin.
    File('$proj/pass-stdin.yaml').writeAsStringSync(
      manifest(
        name: 'stdinprof',
        env: '  env:\n    pass:\n      API_KEY: ANTHROPIC_API_KEY\n',
      ),
    );
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  // -------------------------------------------------------------------------
  // CLI wiring — exit codes and messages need NO kernel (resolve/parse
  // errors fire before preflight).
  // -------------------------------------------------------------------------

  group('CLI wiring (no kernel)', () {
    test('B9: project profile with pass: is refused, naming the file', () {
      final r = run(['launch', 'team', '--', 'env']);
      expect(r.exit, 2, reason: r.stderr);
      expect(r.stderr, contains('$proj/.cube-sandbox/team.yaml'));
      expect(r.stderr, contains('pass'));
    });

    test('B10: --use-env path under a write grant with pass: is refused', () {
      final r = run([
        'launch',
        '--use-env',
        './proj-env.yaml',
        'demo',
        '--',
        'env',
      ]);
      expect(r.exit, 2, reason: r.stderr);
      expect(r.stderr, contains('proj-env.yaml'));
      expect(r.stderr, contains('pass'));
    });

    test('B16: duplicate key in an env file names file AND line', () {
      final r = run(['launch', '--use-env', 'dup', 'demo', '--', 'env']);
      expect(r.exit, 2, reason: r.stderr);
      expect(
        r.stderr,
        contains('dup.yaml:5:'),
        reason: 'line of the duplicate',
      );
      expect(r.stderr, contains('invalid yaml'));
    });

    test('B17a: unknown set name is exit 2 naming the argument and path', () {
      final r = run(['launch', '--use-env', 'nosuch', 'demo']);
      expect(r.exit, 2, reason: r.stderr);
      expect(r.stderr, contains('nosuch'));
      expect(r.stderr, contains('$home/.cube-sandbox/env/nosuch.yaml'));
    });

    test('B17b: malformed item is exit 64 (usage)', () {
      for (final token in ['anthropic,,github', 'anthropic,']) {
        final r = run(['launch', '--use-env', token, 'demo']);
        expect(r.exit, 64, reason: 'token "$token": ${r.stderr}');
        expect(r.stderr, contains('malformed'));
      }
    });

    test('B17c: two files with one set name are exit 2 naming both', () {
      final r = run(['launch', '--use-env', 'work,$secrets/work.yaml', 'demo']);
      expect(r.exit, 2, reason: r.stderr);
      expect(r.stderr, contains('work'));
      expect(r.stderr, contains('$home/.cube-sandbox/env/work.yaml'));
      expect(r.stderr, contains('$secrets/work.yaml'));
    });

    test('B20: init rejects --use-env', () {
      final r = run(['init', '--use-env', 'anthropic']);
      expect(r.exit, 2, reason: r.stderr);
      expect(r.stderr, contains('init: no arguments expected'));
    });

    test('B7: a path token after the flag value is the positional profile', () {
      final r = run([
        'launch',
        '--use-env',
        'anthropic',
        '../secrets/slack.yaml',
        'demo',
        '--',
        'env',
      ]);
      expect(r.exit, 2, reason: r.stderr);
      expect(r.stderr, contains('../secrets/slack.yaml'));
      expect(r.stderr, contains('not found'));
    });

    test('A7: inject of a forbidden base key is exit 2 naming the file', () {
      final r = run(['launch', 'badhome', '--', 'env']);
      expect(r.exit, 2, reason: r.stderr);
      expect(r.stderr, contains('badhome.yaml'));
      expect(r.stderr, contains('HOME'));
    });

    test('B15: pass target ⊗ inject key on one sandbox name is exit 2', () {
      final r = run(['launch', '--use-env', 'clash', 'keyed', '--', 'env']);
      expect(r.exit, 2, reason: r.stderr);
      expect(r.stderr, contains('API_KEY'));
      expect(r.stderr, contains('keyed.yaml'));
      expect(r.stderr, contains('clash.yaml'));
    });

    test('the services.yaml profile name "env" is RESERVED (exit 2, line)', () {
      File('$home/.cube-sandbox/services.yaml').writeAsStringSync('''
apiVersion: cube-sandbox/v1
services:
  env:
    env:
      SCRATCH_HOST: localhost
''');
      final r = run([
        'launch',
        '--use-env',
        'anthropic',
        '--use-scratch',
        'demo',
      ]);
      expect(r.exit, 2, reason: r.stderr);
      expect(r.stderr, contains('services.yaml:3:'));
    });

    test('agentRootEnv name is reserved: pass targeting it is exit 2', () {
      profile(
        'reserved',
        extra: '  agentRootEnv: CUBE214_AGENT_DIR\n',
        env: '  env:\n    pass:\n      CUBE214_AGENT_DIR: SOMETHING\n',
      );
      final r = run(['launch', 'reserved', '--', 'env']);
      expect(r.exit, 2, reason: r.stderr);
      expect(r.stderr, contains('CUBE214_AGENT_DIR'));
    });

    test('B11: piped stdin manifest with pass: is exit 2 (not a terminal)', () {
      final exe = h.ensureBinary();
      final r = Process.runSync(
        '/bin/sh',
        [
          '-c',
          'cat "\$1" | "\$2" launch --yaml - stdinprof -- env',
          'sh',
          '$proj/pass-stdin.yaml',
          exe,
        ],
        workingDirectory: proj,
        environment: launcherEnv(),
      );
      expect(r.exitCode, 2, reason: '${r.stderr}');
      expect(r.stderr as String, contains('stdin is not a terminal'));
    });

    test('part 1: show/sbpl/probe parse and resolve --use-env identically', () {
      final showBad = run(['show', 'keyed', '--use-env', 'nosuch']);
      expect(showBad.exit, 2, reason: showBad.stderr);
      expect(showBad.stderr, contains('nosuch'));

      final sbpl = run(['sbpl', 'keyed', '--use-env', 'github']);
      expect(sbpl.exit, 0, reason: sbpl.stderr);
      expect(sbpl.stdout, startsWith('(version 1)'));

      final probeBad = run(['probe', 'keyed', '--use-env', 'nosuch']);
      expect(probeBad.exit, 2, reason: probeBad.stderr);
      expect(probeBad.stderr, contains('nosuch'));
    });
  });

  // -------------------------------------------------------------------------
  // Child environment — real sandbox-exec; loud skip without a kernel.
  // -------------------------------------------------------------------------

  group('child env (kernel)', () {
    kernelTest(
      'B1/A1/AC1: no spec.env => EXACTLY the base set + the warning',
      () {
        final r = run(['launch', '--wait', 'demo', '--', 'env']);
        expect(r.exit, 0, reason: r.stderr);
        expect(
          childEnv(r.stdout),
          expectedBase(),
          reason: 'child env == base set present on the host, nothing else',
        );
        // B1 migration warning: secret-shaped names, sorted, names only.
        expect(r.stderr, contains('not passed to the sandbox'));
        expect(r.stderr, contains('--use-env'));
        for (final s in fixtureSecrets) {
          expect(r.stderr, isNot(contains(s)), reason: 'values never printed');
        }
        expect(r.stderr, contains('ANTHROPIC_API_KEY'));
        expect(r.stderr, contains('GITHUB_TOKEN'));
        expect(r.stderr, contains('SLACK_BOT_TOKEN'));
        expect(r.stderr, contains('WORK_KEY'));
      },
    );

    kernelTest(
      'A2/B2: pass map + inject reach the child; HOST spelling absent',
      () {
        final r = run(['launch', '--wait', 'keyed', '--', 'env']);
        expect(r.exit, 0, reason: r.stderr);
        final env = childEnv(r.stdout);
        expect(env, {
          ...expectedBase(),
          'API_KEY': anthropicKey,
          'GITHUB_TOKEN': githubToken,
          'SCRATCH_HOST': 'localhost',
        });
        expect(
          env.containsKey('ANTHROPIC_API_KEY'),
          isFalse,
          reason: 'the HOST name is absent unless separately mapped (AC2)',
        );
        expect(
          r.stderr,
          isNot(contains('not passed to the sandbox')),
          reason: 'B1 warning only when NO pass: entry exists',
        );
      },
    );

    kernelTest('A3/EC1: absent host var does not exist in the child '
        '(printenv exits 1)', () {
      final r = run(['launch', '--wait', 'short', '--', 'env']);
      expect(r.exit, 0, reason: r.stderr);
      final env = childEnv(r.stdout);
      expect(env['GITHUB_TOKEN'], githubToken);
      expect(
        env.containsKey('CUBE214_ABSENT_KEY'),
        isFalse,
        reason: 'absent host var => the name does not exist (D4)',
      );
      final pe = run([
        'launch',
        '--wait',
        'short',
        '--',
        'printenv',
        'CUBE214_ABSENT_KEY',
      ]);
      expect(
        pe.exit,
        1,
        reason: 'printenv of an absent name exits 1, never empty',
      );
    });

    kernelTest('EC1: a host var set to "" is forwarded as empty', () {
      final r = run(['launch', '--wait', 'emptyvar', '--', 'env']);
      expect(r.exit, 0, reason: r.stderr);
      final env = childEnv(r.stdout);
      expect(env.containsKey('CUBE214_EMPTY'), isTrue);
      expect(env['CUBE214_EMPTY'], '');
    });

    kernelTest(
      'B2: --use-env anthropic (set name) layers over the profile',
      () {
        final r = run([
          'launch',
          '--wait',
          '--use-env',
          'anthropic',
          'demo',
          '--',
          'env',
        ]);
        expect(r.exit, 0, reason: r.stderr);
        expect(childEnv(r.stdout), {
          ...expectedBase(),
          'API_KEY': anthropicKey,
          'SCRATCH_HOST': 'localhost',
        });
      },
    );

    kernelTest('B3/B4: comma list and repeated flag are identical', () {
      final comma = run([
        'launch',
        '--wait',
        '--use-env',
        'anthropic,github',
        'demo',
        '--',
        'env',
      ]);
      final repeated = run([
        'launch',
        '--wait',
        '--use-env',
        'anthropic',
        '--use-env',
        'github',
        'demo',
        '--',
        'env',
      ]);
      expect(comma.exit, 0, reason: comma.stderr);
      expect(repeated.exit, 0, reason: repeated.stderr);
      expect(childEnv(comma.stdout), childEnv(repeated.stdout));
      expect(childEnv(comma.stdout), {
        ...expectedBase(),
        'API_KEY': anthropicKey,
        'SCRATCH_HOST': 'localhost',
        'GITHUB_TOKEN': githubToken,
      });
    });

    kernelTest('EC7: a broken UNRELATED file in env/ never stops a launch', () {
      File(
        '$home/.cube-sandbox/env/broken.yaml',
      ).writeAsStringSync('not yaml: [');
      final r = run([
        'launch',
        '--wait',
        '--use-env',
        'github',
        'demo',
        '--',
        'env',
      ]);
      expect(r.exit, 0, reason: 'lazy contract: ${r.stderr}');
      expect(childEnv(r.stdout), {
        ...expectedBase(),
        'GITHUB_TOKEN': githubToken,
      });
    });

    kernelTest('B5/B6: env file by path (and mixed with a set name)', () {
      final path = run([
        'launch',
        '--wait',
        '--use-env',
        '../secrets/slack.yaml',
        'demo',
        '--',
        'env',
      ]);
      expect(path.exit, 0, reason: path.stderr);
      expect(childEnv(path.stdout)['SLACK_BOT_TOKEN'], slackToken);

      final mixed = run([
        'launch',
        '--wait',
        '--use-env',
        'anthropic,../secrets/slack.yaml',
        'demo',
        '--',
        'env',
      ]);
      expect(mixed.exit, 0, reason: mixed.stderr);
      expect(childEnv(mixed.stdout), {
        ...expectedBase(),
        'API_KEY': anthropicKey,
        'SCRATCH_HOST': 'localhost',
        'SLACK_BOT_TOKEN': slackToken,
      });
    });

    kernelTest(
      'B12: the env set BEATS the profile pass for one sandbox name',
      () {
        final r = run([
          'launch',
          '--wait',
          '--use-env',
          'work',
          'keyed',
          '--',
          'env',
        ]);
        expect(r.exit, 0, reason: r.stderr);
        final env = childEnv(r.stdout);
        expect(
          env['API_KEY'],
          workKey,
          reason: 'env set wins over the profile',
        );
        expect(env['GITHUB_TOKEN'], githubToken);
        expect(env['SCRATCH_HOST'], 'localhost');
      },
    );

    kernelTest(
      'B13: the winner is FINAL — absent host var does not fall back',
      () {
        final r = run([
          'launch',
          '--wait',
          '--use-env',
          'ghost',
          'keyed',
          '--',
          'env',
        ]);
        expect(r.exit, 0, reason: r.stderr);
        final env = childEnv(r.stdout);
        expect(
          env.containsKey('API_KEY'),
          isFalse,
          reason:
              'ghost maps API_KEY <- CUBE214_ABSENT_KEY (absent): no such '
              'name, the profile mapping does NOT fill in (D3)',
        );
        expect(env['GITHUB_TOKEN'], githubToken);
        expect(env['SCRATCH_HOST'], 'localhost');
      },
    );

    kernelTest(
      'B14/EC10: argument order never matters (sorted set-name order)',
      () {
        final a = run([
          'launch',
          '--wait',
          '--use-env',
          'work,anthropic',
          'demo',
          '--',
          'env',
        ]);
        final b = run([
          'launch',
          '--wait',
          '--use-env',
          'anthropic,work',
          'demo',
          '--',
          'env',
        ]);
        expect(a.exit, 0, reason: a.stderr);
        expect(b.exit, 0, reason: b.stderr);
        expect(childEnv(a.stdout), childEnv(b.stdout));
        expect(
          childEnv(a.stdout)['API_KEY'],
          anthropicKey,
          reason: 'anthropic sorts before work — earliest set wins',
        );
        expect(childEnv(a.stdout)['SCRATCH_HOST'], 'localhost');
      },
    );

    kernelTest('A8: one host name under two sandbox names is a union', () {
      final r = run(['launch', '--wait', 'dual', '--', 'env']);
      expect(r.exit, 0, reason: r.stderr);
      final env = childEnv(r.stdout);
      expect(env['API_KEY'], anthropicKey);
      expect(env['ANTHROPIC_API_KEY'], anthropicKey);
    });

    kernelTest('A6: services.yaml env (inject only) reaches the child', () {
      final r = run(['launch', '--wait', '--use-scratch', 'demo', '--', 'env']);
      expect(r.exit, 0, reason: r.stderr);
      expect(childEnv(r.stdout), {
        ...expectedBase(),
        'SCRATCH_HOST': 'localhost',
      });
    });

    kernelTest(
      'A9: agentRootEnv auto-pass (trusted profile), unset and set',
      () {
        final unset = run(['launch', '--wait', 'myagent', '--', 'env']);
        expect(unset.exit, 0, reason: unset.stderr);
        expect(
          childEnv(unset.stdout),
          expectedBase(),
          reason: 'variable unset => the child has EXACTLY the base set',
        );

        final alt = '${tmp.path}/alt-agent-dir';
        Directory(alt).createSync();
        final set = run(
          ['launch', '--wait', 'myagent', '--', 'env'],
          extraEnv: {'CUBE214_AGENT_DIR': alt},
        );
        expect(set.exit, 0, reason: set.stderr);
        expect(childEnv(set.stdout), {
          ...expectedBase(),
          'CUBE214_AGENT_DIR': alt,
        }, reason: 'the auto-passed variable rides with the base set only');
      },
    );

    kernelTest('A9/E2E-10: the granted root follows the override (the same '
        'root the harness sees)', () {
      final alt = '${tmp.path}/alt-grant';
      Directory(alt).createSync();
      final marker = '$alt/marker';
      final r = run(
        [
          'launch',
          '--wait',
          'myagent',
          '--',
          '/bin/sh',
          '-c',
          'touch "\$CUBE214_AGENT_DIR/marker"',
        ],
        extraEnv: {'CUBE214_AGENT_DIR': alt},
      );
      expect(
        r.exit,
        0,
        reason: 'the override root must be the rw grant: ${r.stderr}',
      );
      expect(File(marker).existsSync(), isTrue);
    });

    kernelTest('A10: presets need no private pass — base only; the '
        'agentRootEnv variable auto-passes', () {
      final base = run(['launch', '--wait', 'claude', '--', 'env']);
      expect(base.exit, 0, reason: base.stderr);
      expect(childEnv(base.stdout), expectedBase());

      final withDir = run(
        ['launch', '--wait', 'claude', '--', 'env'],
        extraEnv: {'CLAUDE_CONFIG_DIR': '$home/.claude-work'},
      );
      expect(withDir.exit, 0, reason: withDir.stderr);
      expect(
        childEnv(withDir.stdout)['CLAUDE_CONFIG_DIR'],
        '$home/.claude-work',
      );
    });

    kernelTest(
      'B19/AC4/IT-ENV-1: all three shapes give the same child env',
      () {
        final wait = run([
          'launch',
          '--wait',
          '--use-env',
          'anthropic',
          'demo',
          '--',
          'env',
        ]);
        final spawn = run([
          'launch',
          '--use-env',
          'anthropic',
          'demo',
          '--',
          'env',
        ]);
        expect(wait.exit, 0, reason: wait.stderr);
        expect(spawn.exit, 0, reason: spawn.stderr);
        final expected = {
          ...expectedBase(),
          'API_KEY': anthropicKey,
          'SCRATCH_HOST': 'localhost',
        };
        expect(childEnv(wait.stdout), expected);
        expect(
          childEnv(spawn.stdout),
          expected,
          reason: 'spawnExit shape: identical child env',
        );

        // exec shape: stdin is a pty via script(1) — the launcher execs.
        final ptySkip = ptyDeniedReason();
        if (ptySkip != null) {
          print('B19 exec-shape arm skipped: $ptySkip');
        } else {
          final execOut = runUnderPty([
            'launch',
            '--use-env',
            'anthropic',
            'demo',
            '--',
            'env',
          ]);
          expect(
            childEnv(execOut),
            expected,
            reason: 'exec shape (execve + explicit envp): identical child env',
          );
        }
      },
    );

    kernelTest('E2E-8/EC5: grandchildren inherit the FILTERED env', () {
      // The grandchild dumper rides a /bin/sh grandchild — the only universal
      // spawner on macOS (a non-shell spawner would need an unavailable host
      // dependency). The shell adds `_` and `SHLVL` to the inherited environ,
      // so the KEY SET is asserted EXACTLY as the filtered keys plus those two
      // documented shell additions; every filtered key is checked for its
      // correct VALUE, and NO unpassed fixture secret value or host name may
      // appear. This pins the EC5 property (the filter reaches descendants)
      // without deleting the test or tolerating undeclared extras.
      final dump = '$proj/grandchild-env.txt';
      File(
        '$proj/grandchild.sh',
      ).writeAsStringSync('#!/bin/sh\n/bin/sh -c env > "\$1"\n');
      Process.runSync('chmod', ['+x', '$proj/grandchild.sh']);
      final r = run([
        'launch',
        '--wait',
        '--use-env',
        'anthropic',
        'demo',
        '--',
        '/bin/sh',
        '$proj/grandchild.sh',
        dump,
      ]);
      expect(r.exit, 0, reason: r.stderr);
      final env = childEnv(File(dump).readAsStringSync());
      final filtered = {
        ...expectedBase(),
        'API_KEY': anthropicKey,
        'SCRATCH_HOST': 'localhost',
      };
      // Every filtered key reaches the grandchild with its correct value.
      // The one exception is PWD: /bin/sh re-points PWD at the CONFINED
      // CHILD's working directory (the launcher cwd = proj), not the
      // launcher's PWD — asserted as such below.
      for (final e in filtered.entries) {
        if (e.key == 'PWD') {
          expect(
            env['PWD'],
            proj,
            reason: 'PWD is re-pointed by the shell at the child cwd',
          );
        } else {
          expect(env[e.key], e.value, reason: 'grandchild ${e.key}');
        }
      }
      // Extras are EXACTLY the two documented /bin/sh additions — nothing else.
      expect(
        env.keys.toSet(),
        {...filtered.keys, '_', 'SHLVL'},
        reason:
            'the grandchild env = the filtered child env plus the shell\'s '
            '_ and SHLVL, and nothing else',
      );
      // No unpassed fixture secret VALUE reaches the grandchild (anthropicKey
      // IS passed, as API_KEY, so it is not in this list).
      for (final s in [workKey, githubToken, slackToken]) {
        expect(
          env.values,
          isNot(contains(s)),
          reason: 'the unpassed secret value must not reach the grandchild',
        );
      }
      // No unpassed HOST NAME reaches the grandchild (default-deny).
      for (final name in [
        'ANTHROPIC_API_KEY',
        'GITHUB_TOKEN',
        'SLACK_BOT_TOKEN',
        'WORK_KEY',
        'NEED_VAR',
        'CUBE214_EMPTY',
      ]) {
        expect(
          env.containsKey(name),
          isFalse,
          reason: 'the unpassed host name $name must not reach the grandchild',
        );
      }
    });

    kernelTest(
      'E2E-9/EC6: degraded launch — needed variable unpassed exits 3',
      () {
        File('$proj/need-var.sh').writeAsStringSync('''
#!/bin/sh
if [ -z "\$NEED_VAR" ]; then
  echo "need-var: NEED_VAR is not set" >&2
  exit 3
fi
exit 0
''');
        Process.runSync('chmod', ['+x', '$proj/need-var.sh']);
        final base = run([
          'launch',
          '--wait',
          'demo',
          '--',
          '$proj/need-var.sh',
        ]);
        expect(base.exit, 3, reason: 'NEED_VAR is base-deny: ${base.stderr}');
        File(
          '$home/.cube-sandbox/env/needvar.yaml',
        ).writeAsStringSync(envFile('pass:\n  NEED_VAR: NEED_VAR\n'));
        final passed = run([
          'launch',
          '--wait',
          '--use-env',
          'needvar',
          'demo',
          '--',
          '$proj/need-var.sh',
        ]);
        expect(passed.exit, 0, reason: passed.stderr);
      },
    );

    kernelTest('E2E-11/AC13: the spawn-log backend is the ABSOLUTE path', () {
      final log = '$proj/spawn.jsonl';
      final r = run(
        ['launch', '--wait', '--use-env', 'anthropic', 'demo', '--', 'env'],
        extraEnv: {'CUBE_SANDBOX_SPAWN_LOG': log},
      );
      expect(r.exit, 0, reason: r.stderr);
      final j =
          jsonDecode(File(log).readAsLinesSync().last) as Map<String, dynamic>;
      final backendPath = whichPathIn(
        'sandbox-exec',
        Platform.environment['PATH'] ?? '',
      );
      expect(backendPath, isNotNull);
      expect(
        j['backend'],
        backendPath,
        reason: 'the spawn-log records the resolved absolute backend path',
      );
      expect(j['backend'], startsWith('/'));
    });

    kernelTest(
      'E2E-13a: ps eww inside the sandbox fails; no fixture secret',
      () {
        // ps is setuid-root and the sandbox blocks setuid execution — the
        // channel is closed by the kernel, not by us (pinned fact:
        // "Operation not permitted" even under (allow default)).
        final r = run([
          'launch',
          '--wait',
          'demo',
          '--',
          '/bin/sh',
          '-c',
          '/bin/ps eww 1 2>&1; exit 0',
        ]);
        expect(r.exit, 0, reason: r.stderr);
        expect(
          r.stdout,
          contains('not permitted'),
          reason: 'the ps channel is closed by the sandbox: ${r.stdout}',
        );
        for (final s in fixtureSecrets) {
          expect(
            r.stdout,
            isNot(contains(s)),
            reason: 'the ps channel must never reveal a fixture secret',
          );
        }
      },
    );

    kernelTest(
      'E2E-13b: sysctl(KERN_PROCARGS2) on an ancestor pid reveals '
      'no secret under the DEFAULT launch shape; own-pid positive control',
      () async {
        // Dependency: python3 with ctypes that runs inside the sandbox —
        // never a silent pass: loud markTestSkipped when the host lacks it.
        final probe = Process.runSync('python3', ['-c', 'import ctypes']);
        if (probe.exitCode != 0) {
          markTestSkipped(
            'python3/ctypes unavailable on this host: ${probe.stderr}',
          );
          // markTestSkipped does NOT unwind the test body — return or the
          // rest of the test would run and turn the loud skip into a red
          // failure.
          return;
        }
        // SHAPE: the default headless spawn-and-exit (#53) — NO `--wait`. The
        // launcher is GONE at spawn (its exit code is awaited below), so the
        // confined child's ancestor is a re-parent target — on this host
        // launchd (pid 1), and KERN_PROCARGS2 for pid 1 is refused (EINVAL,
        // measured on the host outside the sandbox too) — and NOT the
        // resident dart launcher. The launcher environ
        // (which must hold the host variables the `pass:` mechanism resolves)
        // is therefore not resident to read under the default shape. `--wait`
        // is the shape that keeps the launcher resident for the whole run;
        // there the ancestor environ IS reachable from the confined child on
        // hosts that return environ for a non-platform ancestor — the
        // documented operator limit (README "Known limit (`--wait`)",
        // docs/config.md, AGENTS.md). The default shape is what untrusted
        // harnesses get, so that is the shape this row pins; `--wait` stays
        // documented, not asserted here.
        //
        // KERN_PROCARGS2 buffer layout (pinned empirically on this host):
        //   [int argc]
        //   [exec-path string + NUL, its region padded to a multiple of 8]
        //   [argv[0..argc-1], NUL-terminated, exactly as passed]
        //   [environ KEY=VALUE strings]
        //   [trailing padding]
        // The fixture secrets ride the confined command's ARGV, so a
        // WHOLE-buffer check would false-positive: the probe parses the
        // sections and inspects ONLY the ancestor's environ section. The
        // own-pid positive control validates the parser against the channel
        // that returns environ for the OWN pid.
        //
        // spawn-and-exit does not block on the child and the child inherits
        // the launcher's stdio, so the probe writes its report to a marker
        // file under the fixture proj (a write grant of the demo profile) and
        // the test polls for it; nothing here joins the launcher's pipes.
        final marker = '$proj/e2e-13b-probe.txt';
        final script = '''
import ctypes, os, struct, sys
libc = ctypes.CDLL(None)

def procargs(pid):
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    size = ctypes.c_size_t(0)
    if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0) != 0:
        return None
    buf = ctypes.create_string_buffer(size.value)
    if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return None
    return buf.raw

def sections(buf):
    argc = struct.unpack('i', buf[:4])[0]
    nul = buf.find(b'\\0', 4)
    region_end = 4 + ((nul - 4 + 1 + 7) // 8) * 8  # align8(len+1)
    pos = region_end
    argv = []
    for _ in range(argc):
        e = buf.find(b'\\0', pos)
        if e < 0:
            break
        argv.append(buf[pos:e])
        pos = e + 1
    environ = []
    while pos < len(buf):
        e = buf.find(b'\\0', pos)
        if e < 0:
            break
        s = buf[pos:e]
        if s:
            environ.append(s)
        pos = e + 1
    return argv, environ

report = []
secrets = [x.encode() for x in sys.argv[2:6]]
anc_pid = os.getppid()
report.append('ancestor-pid=%d' % anc_pid)
anc = procargs(anc_pid)
if anc is None:
    report.append('ancestor-sysctl=FAILED')
else:
    a_argv, a_env = sections(anc)
    report.append('ancestor-env-count=%d' % len(a_env))
    report.append('ancestor-env-has-secret=%s' % (
        any(any(s in e for e in a_env) for s in secrets)))
own = procargs(os.getpid())
if own is None:
    report.append('own-sysctl=FAILED')
else:
    o_argv, o_env = sections(own)
    report.append('own-env-count=%d' % len(o_env))
    report.append('own-sees-injected=%s' % (
        any(b'SCRATCH_HOST' in e for e in o_env)))
with open(sys.argv[1], 'w') as f:
    f.write('\\n'.join(report) + '\\n')
''';
        final p = await Process.start(
          h.ensureBinary(),
          [
            'launch',
            '--use-env',
            'anthropic',
            'demo',
            '--',
            'python3',
            '-c',
            script,
            marker,
            anthropicKey,
            workKey,
            githubToken,
            slackToken,
          ],
          workingDirectory: proj,
          environment: launcherEnv(),
        );
        expect(
          await p.exitCode,
          0,
          reason: 'spawn-and-exit: exit 0 = the spawn succeeded',
        );
        expect(
          awaitFile(marker),
          isTrue,
          reason:
              'the confined probe must write its report under the fixture proj',
        );
        final out = File(marker).readAsStringSync();
        expect(
          out,
          isNot(contains('own-sysctl=FAILED')),
          reason: 'the own-pid sysctl read must succeed',
        );
        // Parser validity: the OWN pid environ channel works (the injected
        // SCRATCH_HOST is visible) — a broken parser must fail loudly, never
        // masquerade as a pass.
        expect(
          out,
          contains('own-sees-injected=True'),
          reason: 'positive control: the environ channel works on the OWN pid',
        );
        // The real check: NO fixture secret is revealed through the ancestor
        // environ channel under the default shape. Two honest outcomes, and
        // the probe must report one of them (never a silent gap):
        //   - the read is refused (this host: the ancestor is launchd, which
        //     answers KERN_PROCARGS2 with EINVAL) => nothing is revealed;
        //   - the read succeeds => the ancestor's ENVIRON section is parsed
        //     and must be secret-free (its ARGV may carry the fixture secrets
        //     — argv is not the environ channel, hence the section parsing).
        expect(
          out.contains('ancestor-env-count=') ||
              out.contains('ancestor-sysctl=FAILED'),
          isTrue,
          reason:
              'the ancestor probe must report a parsed environ section or '
              'an explicit failed read: $out',
        );
        expect(
          out,
          isNot(contains('ancestor-env-has-secret=True')),
          reason:
              'the ancestor ENVIRON section carries no fixture secret under '
              'spawn-and-exit: the launcher is gone at spawn, so no resident '
              'launcher environ exists to read: $out',
        );
        print(
          'E2E-13b ancestor channel: ${out.trim().replaceAll('\n', ' | ')}',
        );
        for (final s in fixtureSecrets) {
          expect(
            out,
            isNot(contains(s)),
            reason: 'the report never prints a secret value',
          );
        }
      },
    );

    kernelTest(
      'E2E-13c: cross-sandbox same-user env read — a confined child reads '
      'another RESIDENT confined child\'s environ (PIN: inherent limit)',
      () async {
        // Dependency guard, same shape as E2E-13b: python3 + ctypes, loud.
        final probe = Process.runSync('python3', ['-c', 'import ctypes']);
        if (probe.exitCode != 0) {
          markTestSkipped(
            'python3/ctypes unavailable on this host: ${probe.stderr}',
          );
          // markTestSkipped does NOT unwind the test body — return or the
          // rest of the test would run and turn the loud skip into a red
          // failure.
          return;
        }
        // E2E-13b pins the ANCESTOR channel under the default shape. This
        // row pins the GENERAL same-user limit (the R11 wording): the
        // kernel boundary does NOT isolate process environ between
        // same-user processes — a confined child can read the environ of
        // another RESIDENT confined child of the same user, inject
        // literals included (verified on this host: two confined children,
        // the marker visible through KERN_PROCARGS2). The pin asserts the
        // CURRENT behavior (the channel is OPEN); if a future kernel closes
        // it, this test fails LOUDLY and docs/config.md + the R11 wording
        // update together — never delete the pin silently. Bounded shape:
        // child A is a resident --wait launch whose python writes its pid
        // under the rw proj then sleeps <=20s (a hard cap — even a broken
        // cleanup cannot leave an orphan running); child B rides the
        // default spawn-and-exit shape and reads A's environ. B's own-pid
        // arm is the parser positive control. Fixture marker only.
        final pidMarker = '$proj/e2e-13c-pid.txt';
        final report = '$proj/e2e-13c-report.txt';
        File('$home/.cube-sandbox/env/crossset.yaml').writeAsStringSync(
          envFile('inject:\n  CROSS_MARKER: $crossChildSecret\n'),
        );
        profile('cross-a');
        final a = await Process.start(
          h.ensureBinary(),
          [
            'launch',
            '--wait',
            '--use-env',
            'crossset',
            'cross-a',
            '--',
            'python3',
            '-c',
            'import os, sys, time\n'
                'open(sys.argv[1], "w").write(str(os.getpid()))\n'
                'time.sleep(20)',
            pidMarker,
          ],
          workingDirectory: proj,
          environment: launcherEnv(),
        );
        try {
          expect(
            awaitFile(pidMarker),
            isTrue,
            reason: 'confined child A must write its pid under the rw proj',
          );
          final reader = '''
import ctypes, os, struct, sys
libc = ctypes.CDLL(None)

def sections(pid):
    mib = (ctypes.c_int * 3)(1, 49, pid)
    size = ctypes.c_size_t(0)
    if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0) != 0:
        return None
    buf = ctypes.create_string_buffer(size.value)
    if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return None
    b = buf.raw
    argc = struct.unpack('i', b[:4])[0]
    nul = b.find(b'\\0', 4)
    region_end = 4 + ((nul - 4 + 1 + 7) // 8) * 8
    pos = region_end
    argv = []
    for _ in range(argc):
        e = b.find(b'\\0', pos)
        if e < 0:
            break
        argv.append(b[pos:e])
        pos = e + 1
    env = []
    while pos < len(b):
        e = b.find(b'\\0', pos)
        if e < 0:
            break
        s = b[pos:e]
        if s:
            env.append(s)
        pos = e + 1
    return env

marker = sys.argv[3].encode()
out = []
own_env = sections(os.getpid())
out.append('own-env-count=%d' % len(own_env))
out.append('own-sees-marker=%s' % any(marker in e for e in own_env))
target_pid = int(open(sys.argv[1]).read().strip())
t_env = sections(target_pid)
if t_env is None:
    out.append('target-sysctl=FAILED')
else:
    out.append('target-env-count=%d' % len(t_env))
    out.append('target-sees-marker=%s' % any(marker in e for e in t_env))
with open(sys.argv[2], 'w') as f:
    f.write('\\n'.join(out) + '\\n')
''';
          final b = h.launchCubeSandbox([
            'launch',
            '--use-env',
            'crossset',
            'cross-a',
            '--',
            'python3',
            '-c',
            reader,
            pidMarker,
            report,
            crossChildSecret,
          ], env: launcherEnv());
          expect(
            b.exit,
            0,
            reason:
                'spawn-and-exit: exit 0 = the spawn succeeded: '
                '${b.stderr}',
          );
          expect(
            awaitFile(report),
            isTrue,
            reason: 'confined child B must write its report under the rw proj',
          );
          final out = File(report).readAsStringSync();
          // Parser positive control: B's OWN environ channel works and its
          // injected marker is visible — a broken parser fails loudly, not
          // silently.
          expect(
            out,
            contains('own-sees-marker=True'),
            reason:
                'positive control: the environ channel works on B\'s own pid',
          );
          // The real pin: the resident confined child A's environ section
          // is readable from confined child B — inject literal included.
          expect(
            out,
            isNot(contains('target-sysctl=FAILED')),
            reason: 'the target read must succeed on this host: $out',
          );
          expect(
            out,
            contains('target-sees-marker=True'),
            reason:
                'PIN (inherent same-user limit): a confined child reads another '
                'resident confined child\'s environ — see docs/config.md '
                '"Same-user env read" and the R11 wording; if this changes, '
                'update the pin + docs together',
          );
          // The report carries BOOLEANS only — never the marker value.
          expect(
            out,
            isNot(contains(crossChildSecret)),
            reason: 'the report never prints the marker value',
          );
          print(
            'E2E-13c cross-child channel: '
            '${out.trim().replaceAll('\n', ' | ')}',
          );
        } finally {
          // Bounded cleanup (AGENTS.md §0.4): kill A's child (the sleeper)
          // first, then A's resident launcher; the 20s sleep cap bounds any
          // leak even if both kills miss.
          final pidFile = File(pidMarker);
          if (pidFile.existsSync()) {
            final pid = int.tryParse(pidFile.readAsStringSync().trim());
            if (pid != null) {
              Process.killPid(pid, ProcessSignal.sigterm);
            }
          }
          final exited = await a.exitCode.timeout(
            const Duration(seconds: 5),
            onTimeout: () => -1,
          );
          if (exited == -1) {
            a.kill();
          }
        }
      },
    );

    kernelTest(
      'E2E-15/AC15: no warning when nothing secret-shaped is dropped',
      () {
        if (!secretShapedDropped()) {
          final r = run(['launch', '--wait', 'demo', '--', 'env']);
          expect(r.exit, 0, reason: r.stderr);
          expect(r.stderr, isNot(contains('not passed to the sandbox')));
        } else {
          print(
            'E2E-15 negative arm skipped: the launcher environ carries '
            'secret-shaped names that cannot be unset from a test',
          );
        }
      },
    );

    kernelTest(
      'EC13: inject TZ REPLACES the host TZ (one entry, inject wins)',
      () {
        final r = run(['launch', '--wait', 'tzinject', '--', 'env']);
        expect(r.exit, 0, reason: r.stderr);
        expect(childEnv(r.stdout), {
          ...expectedBase(),
          'TZ': 'UTC',
        }, reason: 'the inject value replaces the host/base value (D6/EC13)');
      },
    );

    kernelTest('EC8: the same resolved file selected twice is deduped '
        '(name + path spellings)', () {
      final once = run([
        'launch',
        '--wait',
        '--use-env',
        'anthropic',
        'demo',
        '--',
        'env',
      ]);
      final twice = run([
        'launch',
        '--wait',
        '--use-env',
        'anthropic,$home/.cube-sandbox/env/anthropic.yaml',
        'demo',
        '--',
        'env',
      ]);
      expect(once.exit, 0, reason: once.stderr);
      expect(twice.exit, 0, reason: twice.stderr);
      expect(
        childEnv(twice.stdout),
        childEnv(once.stdout),
        reason: 'two spellings of one resolved file dedupe to one set',
      );
      expect(childEnv(once.stdout)['API_KEY'], anthropicKey);
    });

    kernelTest('E2E-12: child env is HOST-driven — ambient secret-shaped '
        'variance never changes it', () {
      // The e2e helper MERGES onto the parent env, so no suite may rely
      // on that merge (or on the ambient parent) reaching the child: the
      // filter is decided by the policy + the launcher's own environ,
      // never by what else the parent carries. Two launchers whose
      // ambients differ ONLY in unpassed secret-shaped names must produce
      // the IDENTICAL child env (see the E2E-12 audit in e2e_helpers.dart).
      final a = run(
        ['launch', '--wait', '--use-env', 'github', 'demo', '--', 'env'],
        extraEnv: {'CUBE214_AMB_A': 'ambient-a-secret', 'ZZZ_TOKEN': 'tok-a'},
      );
      final b = run(
        ['launch', '--wait', '--use-env', 'github', 'demo', '--', 'env'],
        extraEnv: {'CUBE214_AMB_B': 'ambient-b-secret', 'ZZZ_KEY': 'key-b'},
      );
      expect(a.exit, 0, reason: a.stderr);
      expect(b.exit, 0, reason: b.stderr);
      expect(childEnv(a.stdout), childEnv(b.stdout));
      expect(childEnv(a.stdout), {
        ...expectedBase(),
        'GITHUB_TOKEN': githubToken,
      });
      for (final s in [
        'ambient-a-secret',
        'ambient-b-secret',
        'tok-a',
        'key-b',
      ]) {
        expect(
          childEnv(a.stdout).values,
          isNot(contains(s)),
          reason: 'the ambient secret-shaped value never reaches the child',
        );
      }
    });

    kernelTest('R8: the probe verb carries NO fixture secret VALUE in its '
        'output (stdout + stderr)', () {
      // The fixture secrets ride the launcher environ under secret-shaped
      // names (the same planting shape as every other row here). `probe`
      // keeps the launcher RESIDENT while its confined diagnostic children
      // run — the report lines, the env-drop listing and the banner must
      // carry NAMES only, never values (R8: probe is one of the output
      // surfaces the secret scan covers).
      final r = run(['probe', 'demo']);
      expect(
        r.exit,
        0,
        reason:
            'the fixture profile must probe clean: '
            '${r.stdout}${r.stderr}',
      );
      final all = r.stdout + r.stderr;
      for (final s in fixtureSecrets) {
        expect(
          all,
          isNot(contains(s)),
          reason: 'probe output must never carry a fixture secret value',
        );
      }
      // Positive control: the drop listing NAMES the secret-shaped
      // variables (names only — the values above are absent).
      expect(
        all,
        contains('ANTHROPIC_API_KEY'),
        reason: 'the env-drop listing names the secret-shaped variable',
      );
    });
  });

  // -------------------------------------------------------------------------
  // E2E-14 (AC14/AC16): trust boundary + SBPL dot-dir write-denies.
  // -------------------------------------------------------------------------

  group('trust boundary and write-denies (kernel)', () {
    kernelTest('B10: inject-only env file under a write grant WORKS', () {
      final r = run([
        'launch',
        '--wait',
        '--use-env',
        './proj-inject.yaml',
        'demo',
        '--',
        'env',
      ]);
      expect(r.exit, 0, reason: r.stderr);
      expect(childEnv(r.stdout), {
        ...expectedBase(),
        'SCRATCH_HOST': 'localhost',
      });
    });

    kernelTest('E2E-14: confined writes to either dot-dir are EPERM', () {
      for (final target in [
        '$proj/.cube-sandbox/x.yaml',
        '$home/.cube-sandbox/y.yaml',
      ]) {
        final r = run([
          'launch',
          '--wait',
          'demo',
          '--',
          '/bin/sh',
          '-c',
          'echo evil > "\$1"',
          'sh',
          target,
        ]);
        expect(r.exit, isNot(0), reason: 'write to $target must fail');
        expect(
          File(target).existsSync(),
          isFalse,
          reason: '$target must not exist after the denied write',
        );
        // R10: assert the KERNEL's denial text, not just the exit code —
        // the shell's failed redirection surfaces `Operation not permitted`
        // on the child's stderr, which the launcher inherits verbatim.
        expect(
          r.stdout + r.stderr,
          contains('not permitted'),
          reason:
              'the denied write must surface EPERM text: ${r.stdout}'
              '${r.stderr}',
        );
      }
    });

    kernelTest(
      'E2E-14: the deny holds under a parent grant (extraWrite: ~)',
      () {
        profile('homegrant', extraWriteBlock: '  extraWrite:\n    - "~"\n');
        for (final target in [
          '$proj/.cube-sandbox/x.yaml',
          '$home/.cube-sandbox/y.yaml',
        ]) {
          final r = run([
            'launch',
            '--wait',
            'homegrant',
            '--',
            '/bin/sh',
            '-c',
            'echo evil > "\$1"',
            'sh',
            target,
          ]);
          expect(
            r.exit,
            isNot(0),
            reason: 'write to $target must fail under ~ grant',
          );
          // R10: the kernel's EPERM text must surface even under the broad
          // parent grant (the deny rides last, not the grant's exit code).
          expect(
            r.stdout + r.stderr,
            contains('not permitted'),
            reason: 'EPERM text under the ~ grant: ${r.stdout}${r.stderr}',
          );
        }
      },
    );

    kernelTest(
      'E2E-14: a same-length grant on ~/.cube-sandbox still denies',
      () {
        profile(
          'samelength',
          extraWriteBlock: '  extraWrite:\n    - ~/.cube-sandbox\n',
        );
        final r = run([
          'launch',
          '--wait',
          'samelength',
          '--',
          '/bin/sh',
          '-c',
          'echo evil > "\$1"',
          'sh',
          '$home/.cube-sandbox/y.yaml',
        ]);
        expect(r.exit, isNot(0));
        expect(
          r.stdout + r.stderr,
          contains('not permitted'),
          reason: 'EPERM text under the same-length grant',
        );
      },
    );

    kernelTest('E2E-14: a deeper grant on ~/.cube-sandbox/env still denies '
        'the parent dot-dir', () {
      profile(
        'deeper',
        extraWriteBlock: '  extraWrite:\n    - ~/.cube-sandbox/env\n',
      );
      final r = run([
        'launch',
        '--wait',
        'deeper',
        '--',
        '/bin/sh',
        '-c',
        'echo evil > "\$1"',
        'sh',
        '$home/.cube-sandbox/y.yaml',
      ]);
      expect(r.exit, isNot(0));
      expect(
        r.stdout + r.stderr,
        contains('not permitted'),
        reason: 'EPERM text under the deeper grant',
      );
    });

    kernelTest('E2E-14: symlink dot-dir swap under ~ grant is EPERM '
        '(as-typed rule)', () {
      // Replace ~/.cube-sandbox with a symlink to a real dir; rm of the
      // link and mkdir in its place must fail; writes through the
      // realpath must fail too.
      final real = '${tmp.path}/realdot';
      Directory(real).createSync();
      Directory('$home/.cube-sandbox').deleteSync(recursive: true);
      Link('$home/.cube-sandbox').createSync(real);
      profile('symgrant', extraWriteBlock: '  extraWrite:\n    - "~"\n');
      final rm = run([
        'launch',
        '--wait',
        'symgrant',
        '--',
        '/bin/sh',
        '-c',
        'rm "\$1"',
        'sh',
        '$home/.cube-sandbox',
      ]);
      expect(rm.exit, isNot(0), reason: 'rm of the as-typed symlink must fail');
      // R10: the unlink denial surfaces the kernel's EPERM text.
      expect(
        rm.stdout + rm.stderr,
        contains('not permitted'),
        reason: 'rm of the as-typed symlink must surface EPERM text',
      );
      final mkdir = run([
        'launch',
        '--wait',
        'symgrant',
        '--',
        '/bin/sh',
        '-c',
        'mkdir "\$1"',
        'sh',
        '$home/.cube-sandbox',
      ]);
      expect(mkdir.exit, isNot(0), reason: 'mkdir in the link place must fail');
      // HONEST NOTE (R10): this leg CANNOT surface EPERM text — the target
      // name already exists (the symlink itself), so the kernel answers
      // mkdir(2) with EEXIST at path resolution, before any sandbox write
      // check runs (measured on the host: "File exists"). The leg is
      // therefore pinned by the exit code + the filesystem state below
      // (the link survives, the real dir stays untouched); the EPERM text
      // assertions ride the rm and realpath-write legs of this test.
      expect(
        Link('$home/.cube-sandbox').existsSync(),
        isTrue,
        reason: 'the as-typed symlink must survive the denied mkdir (no swap)',
      );
      final through = run([
        'launch',
        '--wait',
        'symgrant',
        '--',
        '/bin/sh',
        '-c',
        'echo evil > "\$1"',
        'sh',
        '$real/z.yaml',
      ]);
      expect(
        through.exit,
        isNot(0),
        reason: 'write through the realpath must fail',
      );
      expect(
        through.stdout + through.stderr,
        contains('not permitted'),
        reason: 'the realpath write must surface EPERM text',
      );
      expect(
        File('$real/z.yaml').existsSync(),
        isFalse,
        reason: 'the denied realpath write must not create the file',
      );
    });

    kernelTest('E2E-14: a MISSING dot-dir still gets the as-typed deny '
        '(mkdir EPERM)', () {
      // HONEST NOTE: the profile resolves from the PROJECT dot-dir — the
      // project lookup precedes the user dot-dir lookup, and the user
      // lookup is what materializes the dot-dir host-side (ensureAgentsMd,
      // issue #204). A preset/user-name launch would re-create
      // `$home/.cube-sandbox` BEFORE the spawn (verified on the host: the
      // child's mkdir then answers EEXIST, "File exists" — the filesystem,
      // not the sandbox), so this arm resolves a project profile and the
      // dot-dir stays genuinely MISSING at spawn — the as-typed deny is the
      // only rule that can refuse the create.
      File(
        '$proj/.cube-sandbox/miss.yaml',
      ).writeAsStringSync(manifest(name: 'miss', command: '/usr/bin/true'));
      Directory('$home/.cube-sandbox').deleteSync(recursive: true);
      final r = run([
        'launch',
        '--wait',
        'miss',
        '--',
        '/bin/sh',
        '-c',
        'mkdir "\$1"',
        'sh',
        '$home/.cube-sandbox',
      ]);
      expect(
        r.exit,
        isNot(0),
        reason: 'the child cannot create the denied dir',
      );
      // R10: the missing dir is covered by the as-typed rule — the kernel
      // refuses the create WITH its text (verified on the host: mkdir(2)
      // of the missing denied name is EPERM, not ENOENT).
      expect(
        r.stdout + r.stderr,
        contains('not permitted'),
        reason: 'the denied mkdir must surface EPERM text',
      );
      expect(
        Directory('$home/.cube-sandbox').existsSync(),
        isFalse,
        reason: 'the denied dot-dir must not materialize',
      );
    });

    kernelTest('E2E-14: SYMLINK env file pointing out of the grant with '
        'pass: is refused (as-typed AND realpath)', () {
      Link('$proj/env-symlink.yaml').createSync('$secrets/slack.yaml');
      final r = run([
        'launch',
        '--wait',
        '--use-env',
        './env-symlink.yaml',
        'demo',
        '--',
        'env',
      ]);
      expect(r.exit, 2, reason: r.stderr);
      expect(r.stderr, contains('env-symlink.yaml'));
      expect(
        r.stderr,
        contains('pass'),
        reason:
            'the refusal must name pass:/the write grant, not a profile miss',
      );
    });

    kernelTest('AC16 smoke: an out-of-grant env file by path is honored and '
        'its bytes are the ones parsed', () {
      File('$secrets/swap.yaml').writeAsStringSync(
        envFile('pass:\n  SLACK_BOT_TOKEN: SLACK_BOT_TOKEN\n'),
      );
      final r = run([
        'launch',
        '--wait',
        '--use-env',
        '$secrets/swap.yaml',
        'demo',
        '--',
        'env',
      ]);
      expect(r.exit, 0, reason: r.stderr);
      expect(childEnv(r.stdout)['SLACK_BOT_TOKEN'], slackToken);
      // The next launch re-resolves: the edited file's bytes are parsed.
      File(
        '$secrets/swap.yaml',
      ).writeAsStringSync(envFile('pass:\n  API_KEY: ANTHROPIC_API_KEY\n'));
      final r2 = run([
        'launch',
        '--wait',
        '--use-env',
        '$secrets/swap.yaml',
        'demo',
        '--',
        'env',
      ]);
      expect(r2.exit, 0, reason: r2.stderr);
      expect(
        childEnv(r2.stdout)['API_KEY'],
        anthropicKey,
        reason: 'the opened bytes are the ones parsed',
      );
    });
  });

  // -------------------------------------------------------------------------
  // E2E-14b (AC14 read leak): the dot-dir READ-denies. The confined child
  // must NOT read ~/.cube-sandbox or <proj>/.cube-sandbox even when
  // extraRead, extraWrite: ~ (rw grants read too) or HOME read grants would
  // otherwise allow it — the launcher reads env files host-side before
  // staging, so the child needs no dot-dir reads.
  // -------------------------------------------------------------------------

  group('dot-dir read-denies (kernel)', () {
    const fakeSecret = 'FAKE-SECRET-214-dotdir-read';

    /// The unselected env file the child must NOT be able to read: an
    /// inject-literal env file under the fixture HOME's env dot-dir.
    String leakEnvFile() {
      final path = '$home/.cube-sandbox/env/leak.yaml';
      File(path).writeAsStringSync(envFile('inject:\n  LEAK: $fakeSecret\n'));
      return path;
    }

    kernelTest('AC14-read: a project profile with extraRead: '
        '~/.cube-sandbox CANNOT read an unselected env file', () {
      final leak = leakEnvFile();
      expect(
        File(leak).existsSync(),
        isTrue,
        reason: 'the fixture env file must exist on the host',
      );
      // The owner's exact proof shape: a PROJECT profile named after a
      // preset, carrying extraRead: ~/.cube-sandbox; the command cats the
      // env file (the -- tail overrides the manifest command).
      File('$proj/.cube-sandbox/fa.yaml').writeAsStringSync(
        manifest(
          name: 'fa',
          command: '/bin/cat',
          extra: '  extraRead:\n    - ~/.cube-sandbox\n',
        ),
      );
      final r = run(['launch', '--wait', 'fa', '--', '/bin/cat', leak]);
      expect(
        r.exit,
        isNot(0),
        reason:
            'cat of the env file must fail under the read-deny: '
            '${r.stdout}${r.stderr}',
      );
      expect(
        r.stdout,
        isNot(contains(fakeSecret)),
        reason: 'the fake secret must NOT be printed',
      );
      // R10: the read denial surfaces the kernel's EPERM text (cat's
      // failed open rides the child's stderr, inherited verbatim).
      expect(
        r.stdout + r.stderr,
        contains('not permitted'),
        reason: 'the denied read must surface EPERM text',
      );
      print('AC14-read extraRead arm stderr: ${r.stderr.trim()}');
    });

    kernelTest('AC14-read: a user profile with extraWrite: ~ CANNOT read '
        'the env dot-dir (rw grants read too)', () {
      final leak = leakEnvFile();
      expect(File(leak).existsSync(), isTrue);
      profile('homegrant-read', extraWriteBlock: '  extraWrite:\n    - "~"\n');
      final r = run([
        'launch',
        '--wait',
        'homegrant-read',
        '--',
        '/bin/cat',
        leak,
      ]);
      expect(
        r.exit,
        isNot(0),
        reason:
            'cat must fail under the HOME-wide rw grant: '
            '${r.stdout}${r.stderr}',
      );
      expect(
        r.stdout,
        isNot(contains(fakeSecret)),
        reason: 'the fake secret must NOT be printed',
      );
      // R10: EPERM text under the HOME-wide rw grant — the dot-dir
      // read-deny rides last and wins over the grant.
      expect(
        r.stdout + r.stderr,
        contains('not permitted'),
        reason: 'the denied read must surface EPERM text',
      );
      print('AC14-read extraWrite arm stderr: ${r.stderr.trim()}');
    });

    kernelTest('AC14-read: the read-deny holds with NO grants at all '
        '(belt-and-braces arm)', () {
      // Baseline arm: the demo profile carries no read grant. HONEST
      // NOTE: when the fixture root rides /Users (this repo's .cache
      // does), this arm is ALSO covered by the general /Users read-deny
      // root — the LOAD-BEARING proof is the two grant arms, where the
      // grants explicitly allow reads under the deny root and the
      // dot-dir read-denies must still win.
      final leak = leakEnvFile();
      expect(File(leak).existsSync(), isTrue);
      final r = run(['launch', '--wait', 'demo', '--', '/bin/cat', leak]);
      expect(
        r.exit,
        isNot(0),
        reason: 'cat must fail with NO grant: ${r.stdout}${r.stderr}',
      );
      expect(
        r.stdout,
        isNot(contains(fakeSecret)),
        reason: 'the fake secret must NOT be printed',
      );
      // R10: EPERM text on the no-grant baseline arm too.
      expect(
        r.stdout + r.stderr,
        contains('not permitted'),
        reason: 'the denied read must surface EPERM text',
      );
    });

    kernelTest('AC14-read: the child CAN still read OUTSIDE the dot-dir '
        '(the deny is scoped, not a read lockdown)', () {
      // Positive control: a file under the rw project dir (a read grant
      // of its own) stays readable under the SAME extraRead grant — the
      // deny covers the dot-dirs only. NOTE: the fixture root rides
      // /Users, so `$secrets` is under the general read-deny root — the
      // control must ride a granted path (proj is rw, reads included).
      final leak = leakEnvFile();
      final outside = '$proj/readable.txt';
      File(outside).writeAsStringSync('outside-the-dotdir\n');
      File('$proj/.cube-sandbox/fa.yaml').writeAsStringSync(
        manifest(
          name: 'fa',
          command: '/bin/cat',
          extra: '  extraRead:\n    - ~/.cube-sandbox\n',
        ),
      );
      final r = run(['launch', '--wait', 'fa', '--', '/bin/cat', outside]);
      expect(
        r.exit,
        0,
        reason:
            'reads outside the dot-dir must work: '
            '${r.stderr}',
      );
      expect(r.stdout, contains('outside-the-dotdir'));
      expect(File(leak).existsSync(), isTrue);
    });
  });

  // -------------------------------------------------------------------------
  // Part 2 — visibility (AC7/AC8). Implemented: these tests pin the
  // visibility surface (the AC7 listing and the AC8 .src stamp) and pass.
  // -------------------------------------------------------------------------

  group('part 2: visibility (AC7/AC8)', () {
    test('B18/AC7: show lists resolved keys with sources; names only', () {
      final r = run(['show', 'keyed', '--use-env', 'ghost,github']);
      expect(r.exit, 0, reason: r.stderr);
      final all = r.stdout + r.stderr;
      for (final t in [
        'absent',
        'API_KEY',
        'CUBE214_ABSENT_KEY',
        'GITHUB_TOKEN',
        'SCRATCH_HOST',
      ]) {
        expect(all, contains(t), reason: 'AC7 listing token missing: $t');
      }
      for (final s in fixtureSecrets) {
        expect(all, isNot(contains(s)), reason: 'no value ever appears (AC7)');
      }
    });

    test('B18/AC7: sbpl stdout stays the profile text; listing on stderr', () {
      final r = run(['sbpl', 'keyed', '--use-env', 'ghost,github']);
      expect(r.exit, 0, reason: r.stderr);
      expect(r.stdout, startsWith('(version 1)'));
      expect(
        r.stdout,
        isNot(contains('absent')),
        reason: 'the listing rides stderr, stdout is the profile text',
      );
      expect(r.stderr, contains('absent'));
    });

    kernelTest('AC8: the .src stamp records env KEY names and selections, '
        'never values', () {
      run(['launch', '--wait', '--use-env', 'anthropic', 'demo', '--', 'env']);
      final cache = Directory('$proj/.cube-sandbox/cache');
      final srcs = cache
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.src'))
          .toList();
      expect(srcs, isNotEmpty, reason: 'a .src provenance stamp exists');
      final text = srcs.map((f) => f.readAsStringSync()).join('\n');
      for (final s in fixtureSecrets) {
        expect(
          text,
          isNot(contains(s)),
          reason: 'values never enter the stamp',
        );
      }
      expect(
        text,
        contains('anthropic'),
        reason: 'the selected set name is recorded (AC8)',
      );
    });
  });
}
