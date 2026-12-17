import 'dart:io' as io;

import 'package:cube_sandbox/src/preflight.dart';
import 'package:test/test.dart';

/// AC5 — fail-closed preflight: every exit-126 branch driven through the
/// injected seams (runner / platform / which), plus the pure PATH lookup
/// `whichPathIn` against real temp-dir fixtures.
///
/// IT-ENV-2 (issue #214 AC12): the preflight child receives ONLY the base
/// set (the caller passes it), runs on the ABSOLUTE backend path preflight
/// resolved, and `BackendCheck` carries that path for the launch shapes;
/// `processRunner` forwards the filtered env with
/// includeParentEnvironment: false.
void main() {
  group('preflightBackend (injected)', () {
    test('non-macOS fails closed before any lookup', () async {
      final check = await preflightBackend(
        platform: () => 'linux',
        runner: _okRunner,
        which: (_) => '/usr/bin/sandbox-exec',
      );
      expect(check.ok, isFalse);
      expect(check.detail, contains('not macOS'));
    });

    test('missing sandbox-exec fails closed', () async {
      final check = await preflightBackend(
        platform: () => 'macos',
        runner: _okRunner,
        which: (_) => null,
      );
      expect(check.ok, isFalse);
      expect(check.detail, contains('sandbox-exec not found on PATH'));
    });

    test('backend that cannot launch fails closed', () async {
      final check = await preflightBackend(
        platform: () => 'macos',
        runner: (exe, args, {environment}) async =>
            const CommandOutcome(exitCode: null, stdout: '', stderr: 'boom'),
        which: (_) => '/usr/bin/sandbox-exec',
      );
      expect(check.ok, isFalse);
      expect(check.detail, contains('could not run'));
    });

    test('rejecting backend fails closed with stderr detail', () async {
      final check = await preflightBackend(
        platform: () => 'macos',
        runner: (exe, args, {environment}) async => const CommandOutcome(
          exitCode: 65,
          stdout: '',
          stderr: 'no version specified\nline 2\nline 3\nline 4',
        ),
        which: (_) => '/usr/bin/sandbox-exec',
      );
      expect(check.ok, isFalse);
      expect(check.detail, contains('exited 65'));
      expect(check.detail, contains('no version specified'));
    });

    test('accepting backend passes the trivial version-1 profile', () async {
      String? profile;
      final check = await preflightBackend(
        platform: () => 'macos',
        runner: (exe, args, {environment}) async {
          profile = args[1];
          return const CommandOutcome(exitCode: 0, stdout: '', stderr: '');
        },
        which: (_) => '/usr/bin/sandbox-exec',
      );
      expect(check.ok, isTrue);
      expect(profile, contains('(version 1)(allow default)'));
    });
  });

  group('IT-ENV-2 (#214 AC12): absolute backend path + filtered child', () {
    test('BackendCheck carries the resolved ABSOLUTE backend path', () async {
      String? seenExe;
      final check = await preflightBackend(
        platform: () => 'macos',
        runner: (exe, args, {environment}) async {
          seenExe = exe;
          return const CommandOutcome(exitCode: 0, stdout: '', stderr: '');
        },
        which: (_) => '/opt/homebrew/bin/sandbox-exec',
      );
      expect(check.ok, isTrue);
      expect(
        check.backendPath,
        '/opt/homebrew/bin/sandbox-exec',
        reason:
            'the launch shapes consume this exact path (execve does no '
            'PATH search)',
      );
      expect(seenExe, '/opt/homebrew/bin/sandbox-exec');
    });

    test('a missing backend leaves backendPath null (fail-closed)', () async {
      final check = await preflightBackend(
        platform: () => 'macos',
        runner: _okRunner,
        which: (_) => null,
      );
      expect(check.ok, isFalse);
      expect(check.backendPath, isNull);
    });

    test('the preflight child receives ONLY the given (base) env', () async {
      Map<String, String>? seenEnv;
      final check = await preflightBackend(
        platform: () => 'macos',
        runner: (exe, args, {environment}) async {
          seenEnv = environment;
          return const CommandOutcome(exitCode: 0, stdout: '', stderr: '');
        },
        which: (_) => '/usr/bin/sandbox-exec',
        environment: const {'PATH': '/usr/bin:/bin', 'HOME': '/Users/me'},
      );
      expect(check.ok, isTrue);
      expect(
        seenEnv,
        {'PATH': '/usr/bin:/bin', 'HOME': '/Users/me'},
        reason:
            'preflight rides the base set only — no secret-shaped key '
            'reaches even the trivial probe child',
      );
    });
  });

  group('processRunner filtered env (IT-ENV-2)', () {
    late io.Directory tmp;
    setUp(
      () => tmp = io.Directory.systemTemp.createTempSync('cube-sandbox-pr-'),
    );
    tearDown(() => tmp.deleteSync(recursive: true));

    String dumpScript() {
      final p = '${tmp.path}/dump-env.sh';
      io.File(p).writeAsStringSync('#!/bin/sh\nenv\n');
      io.Process.runSync('chmod', ['+x', p]);
      return p;
    }

    test('the child sees EXACTLY the given env — no parent residue', () async {
      final outcome = await processRunner(
        dumpScript(),
        const [],
        environment: const {'CUBE214_PR': '1', 'CUBE214_PR_EMPTY': ''},
      );
      expect(outcome.exitCode, 0, reason: outcome.stderr);
      final lines = outcome.stdout.trim().split('\n');
      expect(lines, contains('CUBE214_PR=1'));
      expect(
        lines,
        contains('CUBE214_PR_EMPTY='),
        reason: 'set-but-empty is forwarded as empty (D4/EC1)',
      );
      expect(
        lines.where((l) => l.startsWith('HOME=')),
        isEmpty,
        reason: 'includeParentEnvironment: false — no inherited key survives',
      );
      expect(
        lines.where((l) => l.startsWith('PATH=')),
        isEmpty,
        reason: 'the parent environ is invisible to the child',
      );
    });

    test('no environment given => the child inherits (legacy seam)', () async {
      final outcome = await processRunner(dumpScript(), const []);
      expect(outcome.exitCode, 0, reason: outcome.stderr);
      expect(
        outcome.stdout,
        contains('HOME='),
        reason: 'null environment keeps the inherit-only behavior',
      );
    });
  });

  group('whichPathIn', () {
    late io.Directory tmp;
    setUp(() => tmp = io.Directory.systemTemp.createTempSync('which_ut'));
    tearDown(() => tmp.deleteSync(recursive: true));

    String bin(String name) => '${tmp.path}/$name';

    String put(String dir, String name, {bool exec = true}) {
      final p = '$dir/$name';
      io.File(p)
        ..createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\n');
      if (exec) io.Process.runSync('chmod', ['+x', p]);
      return p;
    }

    test('absolute executable name is returned as-is', () {
      final p = put(bin('abs'), 'tool');
      expect(whichPathIn(p, bin('unused')), p);
    });

    test('absolute non-executable name is rejected', () {
      final p = put(bin('abs'), 'tool', exec: false);
      expect(whichPathIn(p, bin('unused')), isNull);
    });

    test('absolute missing name is null', () {
      expect(whichPathIn('${bin('abs')}/nope', bin('unused')), isNull);
    });

    test('first PATH entry holding the name wins', () {
      put(bin('a'), 'tool');
      put(bin('b'), 'tool');
      expect(
        whichPathIn('tool', '${bin('a')}:${bin('b')}'),
        '${bin('a')}/tool',
      );
    });

    test('non-executable hit keeps searching later entries', () {
      put(bin('a'), 'tool', exec: false);
      put(bin('b'), 'tool');
      expect(
        whichPathIn('tool', '${bin('a')}:${bin('b')}'),
        '${bin('b')}/tool',
      );
    });

    test('name only in a later entry is found', () {
      put(bin('b'), 'tool');
      expect(
        whichPathIn('tool', '${bin('a')}:${bin('b')}'),
        '${bin('b')}/tool',
      );
    });

    test('empty and whitespace-only entries are skipped, not rooted', () {
      put(bin('b'), 'tool');
      expect(whichPathIn('tool', ' : :${bin('b')}:'), '${bin('b')}/tool');
    });

    test('not found anywhere is null', () {
      expect(whichPathIn('tool', '${bin('a')}:${bin('b')}'), isNull);
      expect(whichPathIn('tool', ''), isNull);
    });
  });
}

Future<CommandOutcome> _okRunner(
  String exe,
  List<String> args, {
  Map<String, String>? environment,
}) async => const CommandOutcome(exitCode: 0, stdout: '', stderr: '');
