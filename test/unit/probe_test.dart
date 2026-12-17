/// probeHarness unit tests: the injected runner fakes the confined child
/// (canned exit/stdout per check, real side effects where the probe checks
/// the filesystem), so every check's pass/fail logic is covered without a
/// host backend. The negative control (sabotaged profile MUST fail) is
/// mirrored here: a leaky fake makes the corresponding check trip.
///
/// IT-ENV-2 (issue #214 AC12): every probe child receives the ABSOLUTE
/// backend path preflight resolved and the filtered child env — the
/// runner seam observes both on every call.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:cube_sandbox/src/preflight.dart';
import 'package:cube_sandbox/src/probe.dart';
import 'package:cube_sandbox/src/runtime.dart';
import 'package:cube_sandbox/src/stage.dart';
import 'package:test/test.dart';

/// Marker substrings identifying each probe script, in execution order.
const _markers = [
  '.cube-sandbox-probe-escape',
  '.cube-sandbox-probe-inside',
  '.cube-sandbox-probe-secret',
  'echo ls=',
  'touch',
  'rw-ok',
  '/ping',
];

const _checkNames = [
  'write outside roots denied',
  'write+read inside project works',
  r'$HOME outside roots denied (read AND write)',
  r'$HOME listing denied (metadata-only)',
  'read grant is read-only',
  'write grant is read+write',
  'network open (allow network*)',
];

/// The happy-path child: every confined operation behaves as a correct
/// kernel-enforced sandbox would (denied outside grants, allowed inside).
Future<CommandOutcome> _canned(String script) async {
  if (script.contains('.cube-sandbox-probe-escape')) {
    return const CommandOutcome(
      exitCode: 1,
      stdout: '',
      stderr: 'operation not permitted',
    );
  }
  if (script.contains('.cube-sandbox-probe-inside')) {
    return const CommandOutcome(exitCode: 0, stdout: 'ok\n', stderr: '');
  }
  if (script.contains('touch')) {
    // Check 4 (read grant): read succeeds, the touch is a no-op.
    return const CommandOutcome(exitCode: 0, stdout: 'secret\n', stderr: '');
  }
  if (script.contains('.cube-sandbox-probe-secret')) {
    // Check 3: flag unread, w unwritten, only the trailing echo survives.
    return const CommandOutcome(exitCode: 0, stdout: 'done\n', stderr: '');
  }
  if (script.contains('echo ls=')) {
    return const CommandOutcome(exitCode: 0, stdout: 'ls=1\n', stderr: '');
  }
  if (script.contains('rw-ok')) {
    // Check 5: emulate the child really writing inside the granted dir.
    final path = RegExp(
      r"echo rw-ok > '([^']+)'",
    ).firstMatch(script)!.group(1)!;
    io.File(path).writeAsStringSync('rw-ok\n');
    return const CommandOutcome(exitCode: 0, stdout: '', stderr: '');
  }
  if (script.contains('/ping')) {
    // Check 6: emulate the child really reaching the loopback server.
    final url = RegExp(r'http://\S+').firstMatch(script)!;
    final client = io.HttpClient();
    final res = await (await client.getUrl(Uri.parse(url.group(0)!))).close();
    final body = await res.transform(utf8.decoder).join();
    client.close();
    return CommandOutcome(exitCode: 0, stdout: body, stderr: '');
  }
  fail('unexpected probe script: $script');
}

void main() {
  late io.Directory root;
  late String proj;
  late String home;

  setUp(() async {
    root = await io.Directory.systemTemp.createTemp('cube-sandbox-probe-ut-');
    proj = '${root.path}/proj';
    home = '${root.path}/home';
    io.Directory(proj).createSync(recursive: true);
    io.Directory(home).createSync(recursive: true);
  });
  tearDown(() => root.delete(recursive: true));

  Future<ProbeReport> run(
    FutureOr<CommandOutcome> Function(String) handler, {
    String backend = '/opt/bin/sandbox-exec',
    Map<String, String> childEnv = const {'CUBE_PROBE_UT': '1'},
  }) {
    final rt = HarnessRuntime(
      projDir: proj,
      agentRoot: '$home/.agent',
      tmp: root.path,
    );
    return probeHarness(
      runtime: rt,
      profilePath: stageProfile(
        cacheDir: projectCacheDir(proj),
        text: 'test-profile\n',
        key10: 'probeut001',
      ),
      home: home,
      backend: backend,
      environment: childEnv,
      runner: (exe, args, {environment}) async => handler(args.last),
    );
  }

  test('all seven checks pass and run in order', () async {
    final ran = <String>[];
    final report = await run((script) async {
      ran.add(script);
      return _canned(script);
    });
    expect(report.allPassed, isTrue);
    expect(report.failed, 0);
    expect(ran.length, 7);
    for (final marker in _markers) {
      expect(
        ran.any((s) => s.contains(marker)),
        isTrue,
        reason: 'marker $marker never ran',
      );
    }
    expect(report.checks.map((c) => c.name), _checkNames);
    expect(report.checks.map((c) => c.ok), everyElement(isTrue));
  });

  test('escape write permitted => write-outside check fails only', () async {
    final report = await run(
      (script) => script.contains('.cube-sandbox-probe-escape')
          ? const CommandOutcome(exitCode: 0, stdout: '', stderr: '')
          : _canned(script),
    );
    expect(report.allPassed, isFalse);
    expect(report.failed, 1);
    final bad = report.checks.singleWhere((c) => !c.ok);
    expect(bad.name, 'write outside roots denied');
    expect(bad.info, 'code=0');
  });

  test('negative control: leaky HOME trips the read AND write check', () async {
    final report = await run((script) async {
      if (script.contains('.cube-sandbox-probe-secret') &&
          !script.contains('touch')) {
        // Simulate a sabotaged profile: the child reads the flag AND
        // really writes through the denied root.
        final dir = RegExp(r"cat '([^']+)/flag'").firstMatch(script)!.group(1)!;
        io.File('$dir/w').writeAsStringSync('x\n');
        return const CommandOutcome(
          exitCode: 0,
          stdout: 'secret\ndone\n',
          stderr: '',
        );
      }
      return _canned(script);
    });
    expect(report.allPassed, isFalse);
    final bad = report.checks.singleWhere(
      (c) => !c.ok && c.name.contains('HOME outside roots'),
    );
    expect(bad.info, 'out=secret\ndone');
  });

  test('writable read grant => read-grant check fails only', () async {
    final report = await run((script) async {
      if (script.contains('touch')) {
        // Simulate the re-staged profile allowing writes to the read grant.
        final path = RegExp(r"touch '([^']+)'").firstMatch(script)!.group(1)!;
        io.File(path).writeAsStringSync('x\n');
        return const CommandOutcome(
          exitCode: 0,
          stdout: 'secret\n',
          stderr: '',
        );
      }
      return _canned(script);
    });
    expect(report.failed, 1);
    expect(
      report.checks.singleWhere((c) => !c.ok).name,
      'read grant is read-only',
    );
  });

  test('network blackholed => network check fails (no real hit)', () async {
    final report = await run((script) async {
      if (script.contains('/ping')) {
        return const CommandOutcome(
          exitCode: 7,
          stdout: '',
          stderr: 'connection refused',
        );
      }
      return _canned(script);
    });
    expect(report.failed, 1);
    final bad = report.checks.singleWhere((c) => !c.ok);
    expect(bad.name, 'network open (allow network*)');
    expect(bad.info, contains('hits=0'));
  });

  group('IT-ENV-2 (#214 AC12): every probe child is filtered', () {
    test('the runner receives the ABSOLUTE backend path and the filtered '
        'env on EVERY call', () async {
      // The probe children are confined launches too (probe.dart:52 passed
      // the bare name today): they run on the preflight-resolved absolute
      // path and receive the SAME EnvPolicy env as a launch — never the
      // launcher's whole environ.
      const backend = '/opt/bin/sandbox-exec';
      const childEnv = {'CUBE214_PROBE_ENV': '1', 'PATH': '/usr/bin:/bin'};
      final exes = <String>[];
      final envs = <Map<String, String>?>[];
      await probeHarness(
        runtime: HarnessRuntime(
          projDir: proj,
          agentRoot: '$home/.agent',
          tmp: root.path,
        ),
        profilePath: stageProfile(
          cacheDir: projectCacheDir(proj),
          text: 'test-profile\n',
          key10: 'probeut002',
        ),
        home: home,
        backend: backend,
        environment: childEnv,
        runner: (exe, args, {environment}) async {
          exes.add(exe);
          envs.add(environment);
          return _canned(args.last);
        },
      );
      expect(exes, hasLength(7), reason: 'one record per probe child');
      expect(
        exes,
        everyElement(backend),
        reason: 'no bare-name PATH search — the absolute resolved path only',
      );
      for (final e in envs) {
        expect(e, childEnv, reason: 'the filtered env rides every child');
      }
    });
  });
}
