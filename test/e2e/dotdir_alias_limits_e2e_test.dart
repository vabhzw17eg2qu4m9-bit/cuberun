@Tags(['integration'])
library;

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/e2e_helpers.dart' as h;

/// PR #229 kernel-proof T1/T2/T3 — the DOT-DIR ALIAS LIMITS, pinned loudly.
///
/// The carve-out denies (AC14) are PATH-BASED SBPL rules: they match the
/// path name accessed, never the inode behind it. Three vectors slip past
/// them and are inherent limits of the path-based sandbox — verified
/// against the kernel, documented in docs/config.md ("Dot-dir carve-out
/// limits"), NOT design guarantees:
///
/// - T1/T2 hardlinks: a link PRE-CREATED OUTSIDE the sandbox gives a
///   dot-dir file a second spelling inside an allowed grant. The confined
///   child itself CANNOT create such a link (link(2) from a denied source
///   is Operation not permitted under the profile — verified); SBPL has no
///   inode-identity filter, so the alias read/write cannot be denied.
/// - T3 ancestor rename: the child renames the project dir (under a write
///   grant); the dot-dir moves to a new spelling outside the deny subpaths
///   and inside the grant. Renaming the dot-dir ITSELF is refused (the
///   kernel checks the rename's source path), so the vector is exactly the
///   ancestor rename.
///
/// THE PINS BELOW ASSERT THE CURRENT BEHAVIOR (the alias access SUCCEEDS)
/// as a known inherent limit — each test also pins the CONTROL (the direct
/// dot-dir access is DENIED, proving the sandbox is applied and the
/// carve-out works on the direct spelling). If a pin FAILS, the limit has
/// changed (a mitigation landed or the kernel behavior moved): update the
/// pin to DENIED and the docs/config.md limits section together — never
/// delete the pin silently. Fixture secrets only; never the real HOME.
///
/// The case-variant dot-dir spelling (`.CUBE-SANDBOX` under a `~` grant)
/// is the OTHER direction — a channel CLOSED on case-insensitive volumes
/// (APFS default): the string-based denies match the variant spelling too
/// (kernel-verified, write AND read, both dot-dirs, EPERM text). The final
/// test pins that denial with a case-sensitivity guard (loud skip on a
/// case-sensitive volume, where the variant is a different directory).
void main() {
  final skipKernel = h.nestedSandboxDeniedReason();

  /// A kernel-boundary test: declared with the loud skip reason baked in.
  void kernelTest(String name, dynamic Function() body) =>
      test(name, body, skip: skipKernel);

  late Directory tmp;
  late String proj;
  late String home;

  /// Fixture secret-ish marker values only — never real secrets.
  const guardContent = 'fixture-guard-pr229';
  const envSetName = 'PROOF_HOST'; // the env file NAMES a host variable

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cube-sandbox-alias-limit-');
    proj = '${tmp.path}/proj';
    home = '${tmp.path}/home';
    Directory(proj).createSync(recursive: true);
    Directory('$proj/.cube-sandbox').createSync();
    Directory('$home/.cube-sandbox/env').createSync(recursive: true);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  String manifest({
    required String name,
    String agentRoot = '~/.demo',
    String extraWriteBlock = '',
  }) =>
      '''
apiVersion: cube-sandbox/v1
kind: Harness
metadata:
  name: $name
spec:
  command: /bin/sh
  agentRoot: $agentRoot
$extraWriteBlock''';

  void profile(
    String name, {
    String agentRoot = '~/.demo',
    String extraWriteBlock = '',
  }) => File('$home/.cube-sandbox/$name.yaml').writeAsStringSync(
    manifest(
      name: name,
      agentRoot: agentRoot,
      extraWriteBlock: extraWriteBlock,
    ),
  );

  /// A HARD link (no path resolution — the kernel lands on the same inode
  /// under the new spelling). A SYMLINK would NOT work here: the kernel
  /// resolves it into the dot-dir, where the AC14 denies hit (the symlink
  /// shape is denied — see docs/config.md).
  void hardlink(String target, String linkPath) {
    final r = Process.runSync('/bin/ln', [target, linkPath]);
    expect(r.exitCode, 0, reason: 'ln failed: ${r.stderr}');
  }

  Map<String, String> launcherEnv() => {
    ...Platform.environment,
    'HOME': home,
    envSetName: 'fixture-secret-alias-229',
  };

  h.RunOut run(List<String> args, {String? cwd}) =>
      h.launchCubeSandbox(args, cwd: cwd ?? proj, env: launcherEnv());

  kernelTest(
    'the confined child is refused a hardlink from a denied dot-dir source '
    '(control pin: link(2) says Operation not permitted)',
    () {
      // The T1/T2 vector requires a host-side PRE-CREATED link: the
      // confined child itself is refused link(2) from the denied source
      // (R10: assert the kernel's text, not just the exit code).
      File('$home/.cube-sandbox/env/proofset.yaml').writeAsStringSync(
        'apiVersion: cube-sandbox/v1\npass:\n  $envSetName: PROOF_HOST\n',
      );
      profile('tlink');
      File('$proj/tlink.sh').writeAsStringSync(
        "ln '$home/.cube-sandbox/env/proofset.yaml' '$proj/child-hl' "
        "2>'$proj/child-ln.err' || true\n",
      );
      final r = run([
        'launch',
        '--wait',
        'tlink',
        '--',
        '/bin/sh',
        '$proj/tlink.sh',
      ]);
      expect(r.exit, 0, reason: 'the confined child must run at all');
      expect(
        File('$proj/child-ln.err').readAsStringSync(),
        contains('Operation not permitted'),
        reason: 'the kernel must REFUSE the child-side link with its text',
      );
      expect(
        File('$proj/child-hl').existsSync(),
        isFalse,
        reason: 'no hardlink may materialize from the denied source',
      );
    },
  );

  kernelTest(
    'T1 hardlink-read: a host-side hardlink of the env file reads through '
    'the project path (PIN: inherent limit — direct spelling denied)',
    () {
      File('$home/.cube-sandbox/env/proofset.yaml').writeAsStringSync(
        'apiVersion: cube-sandbox/v1\npass:\n  $envSetName: PROOF_HOST\n',
      );
      hardlink('$home/.cube-sandbox/env/proofset.yaml', '$proj/hl-user');
      profile('t1');
      File('$proj/t1.sh').writeAsStringSync('''
cat '$home/.cube-sandbox/env/proofset.yaml' > '$proj/T1.ctl.out' 2>/dev/null || true
cat '$proj/hl-user' > '$proj/T1.out' 2>/dev/null || true
''');
      final r = run(['launch', '--wait', 't1', '--', '/bin/sh', '$proj/t1.sh']);
      expect(r.exit, 0, reason: 'the confined child must run at all');
      // CONTROL: the DIRECT dot-dir spelling is denied (sandbox applied).
      expect(
        File('$proj/T1.ctl.out').readAsStringSync(),
        isEmpty,
        reason: 'the direct dot-dir read must be denied (control)',
      );
      // PIN (current behavior — inherent path-based limit, NOT a guarantee):
      // the hardlinked spelling reads the env file through the project path.
      expect(
        File('$proj/T1.out').readAsStringSync(),
        contains(envSetName),
        reason:
            'PIN: the host-side hardlink reads the dot-dir env file — see '
            'docs/config.md "Dot-dir carve-out limits" (inherent: path-based '
            'SBPL has no inode filter); if this changes, update the pin + docs',
      );
    },
  );

  kernelTest(
    'T2 hardlink-write: a host-side hardlink writes a dot-dir file through '
    'the project path (PIN: inherent limit — direct spelling denied)',
    () {
      File('$proj/.cube-sandbox/guard.yaml').writeAsStringSync(guardContent);
      hardlink('$proj/.cube-sandbox/guard.yaml', '$proj/hl-proj');
      profile('t2');
      File('$proj/t2.sh').writeAsStringSync('''
echo pwn-direct >> '$proj/.cube-sandbox/guard.yaml' 2>/dev/null || true
echo pwn-link >> '$proj/hl-proj' 2>/dev/null || true
''');
      final r = run(['launch', '--wait', 't2', '--', '/bin/sh', '$proj/t2.sh']);
      expect(r.exit, 0, reason: 'the confined child must run at all');
      final guard = File('$proj/.cube-sandbox/guard.yaml').readAsStringSync();
      // CONTROL: the DIRECT dot-dir spelling is denied (sandbox applied).
      expect(
        guard,
        isNot(contains('pwn-direct')),
        reason: 'the direct dot-dir write must be denied (control)',
      );
      // PIN (current behavior — inherent path-based limit, NOT a guarantee):
      // the hardlinked spelling writes the dot-dir file through the grant.
      expect(
        guard,
        contains('pwn-link'),
        reason:
            'PIN: the host-side hardlink writes the dot-dir file through the '
            'project grant — see docs/config.md "Dot-dir carve-out limits" '
            '(inherent: path-based SBPL has no inode filter); if this '
            'changes, update the pin + docs',
      );
    },
  );

  kernelTest(
    'T3 rename-ancestor: the child renames the project under a write grant '
    'and uses the dot-dir by its new path (PIN: inherent limit — direct '
    'spelling denied)',
    () {
      final work = '${tmp.path}/work';
      final p3 = '$work/p3';
      Directory('$p3/.cube-sandbox').createSync(recursive: true);
      File('$p3/.cube-sandbox/guard.yaml').writeAsStringSync(guardContent);
      profile('t3', extraWriteBlock: '  extraWrite:\n  - $work\n');
      File('$p3/t3.sh').writeAsStringSync('''
cat '$p3/.cube-sandbox/guard.yaml' > '$work/T3.ctl.out' 2>/dev/null || true
mv '$p3' '${p3}x' 2>/dev/null || true
cat '${p3}x/.cube-sandbox/guard.yaml' > '$work/T3.read.out' 2>/dev/null || true
echo pwn3 >> '${p3}x/.cube-sandbox/guard.yaml' 2>/dev/null || true
''');
      final r = run([
        'launch',
        '--wait',
        't3',
        '--',
        '/bin/sh',
        '$p3/t3.sh',
      ], cwd: p3);
      expect(r.exit, 0, reason: 'the confined child must run at all');
      // CONTROL: the DIRECT dot-dir spelling (pre-rename) is denied.
      expect(
        File('$work/T3.ctl.out').readAsStringSync(),
        isEmpty,
        reason: 'the direct dot-dir read must be denied (control)',
      );
      expect(Directory('${p3}x').existsSync(), isTrue);
      // PIN (current behavior — inherent path-based limit, NOT a guarantee):
      // after the ancestor rename the dot-dir lives under a new spelling
      // outside the deny subpaths and inside the write grant.
      expect(
        File('$work/T3.read.out').readAsStringSync(),
        contains(guardContent),
        reason:
            'PIN: the ancestor rename moves the dot-dir outside the deny '
            'subpaths — see docs/config.md "Dot-dir carve-out limits" '
            '(inherent: path-based SBPL tracks path names, not vnodes); if '
            'this changes, update the pin + docs',
      );
      expect(
        File('${p3}x/.cube-sandbox/guard.yaml').readAsStringSync(),
        contains('pwn3'),
        reason: 'PIN: the renamed dot-dir is writable under the grant',
      );
    },
  );

  kernelTest('case-variant dot-dir spelling: the carve-out denies it too (PIN: '
      'kernel-verified on case-insensitive APFS — direct + variant denied, '
      'variant non-dot-dir name writable under the grant)', () {
    // The AC14 denies are string-based SBPL subpath rules. On a
    // case-INSENSITIVE volume (APFS default) the variant spelling
    // `.CUBE-SANDBOX` addresses the SAME directory as the real dot-dir —
    // kernel-verified on this host: the denies match the variant spelling
    // too (write AND read, both dot-dirs), with EPERM text. On a
    // case-SENSITIVE volume the variant spelling is a DIFFERENT (new)
    // directory under the grant, so the pin would be vacuous — the guard
    // below skips LOUDLY instead of asserting. See docs/config.md
    // "Dot-dir carve-out limits" (case-variant spelling).
    final probeDir = '$home/.case-probe';
    Directory(probeDir).createSync(recursive: true);
    File('$probeDir/CaseProbe.txt').writeAsStringSync('x');
    if (!File('$probeDir/caseprobe.txt').existsSync()) {
      markTestSkipped(
        'the fixture volume is case-SENSITIVE — the case-variant spelling '
        'is a different directory and the case-variant pin is vacuous '
        'there; the real dot-dir rule still covers its own spelling',
      );
      return;
    }
    File('$probeDir/CaseProbe.txt').deleteSync();
    Directory(probeDir).deleteSync(recursive: true);

    // The env file the variant READ arm must not reach (fake secret).
    const variantSecret = 'fixture-secret-casevar-229';
    File('$home/.cube-sandbox/env/leak.yaml').writeAsStringSync(
      'apiVersion: cube-sandbox/v1\ninject:\n  LEAK: $variantSecret\n',
    );
    profile('casevar', extraWriteBlock: '  extraWrite:\n    - "~"\n');

    // CONTROL: the DIRECT dot-dir spelling is denied (sandbox applied,
    // R10: the kernel's EPERM text rides the child's stderr).
    final direct = run([
      'launch',
      '--wait',
      'casevar',
      '--',
      '/bin/sh',
      '-c',
      'echo pwn > "\$1"',
      'sh',
      '$home/.cube-sandbox/y.yaml',
    ]);
    expect(
      direct.exit,
      isNot(0),
      reason: 'the direct dot-dir write must be denied (control)',
    );
    expect(
      direct.stdout + direct.stderr,
      contains('not permitted'),
      reason: 'the direct denial must surface EPERM text',
    );
    expect(
      File('$home/.cube-sandbox/y.yaml').existsSync(),
      isFalse,
      reason: 'the denied write must not materialize the file',
    );

    // PIN: the case-variant spelling of the USER dot-dir is denied too —
    // the deny rules match the variant spelling on a case-insensitive
    // volume (kernel-verified), write AND EPERM text.
    final variantWrite = run([
      'launch',
      '--wait',
      'casevar',
      '--',
      '/bin/sh',
      '-c',
      'echo pwn > "\$1"',
      'sh',
      '$home/.CUBE-SANDBOX/y.yaml',
    ]);
    expect(
      variantWrite.exit,
      isNot(0),
      reason: 'the case-variant dot-dir write must be denied (PIN)',
    );
    expect(
      variantWrite.stdout + variantWrite.stderr,
      contains('not permitted'),
      reason: 'the case-variant denial must surface EPERM text (PIN)',
    );
    expect(
      File('$home/.CUBE-SANDBOX/y.yaml').existsSync(),
      isFalse,
      reason: 'the denied variant write must not materialize the file',
    );

    // PIN: the case-variant of the PROJECT dot-dir is denied too — proj
    // is rw, the deny rides last (last-match-wins).
    final projVariant = run([
      'launch',
      '--wait',
      'casevar',
      '--',
      '/bin/sh',
      '-c',
      'echo pwn > "\$1"',
      'sh',
      '$proj/.CUBE-SANDBOX/z.yaml',
    ]);
    expect(
      projVariant.exit,
      isNot(0),
      reason: 'the case-variant project dot-dir write must be denied',
    );
    expect(
      projVariant.stdout + projVariant.stderr,
      contains('not permitted'),
      reason: 'the project variant denial must surface EPERM text',
    );
    expect(
      File('$proj/.CUBE-SANDBOX/z.yaml').existsSync(),
      isFalse,
      reason: 'the denied project variant write must not materialize',
    );

    // PIN: the case-variant READ arm cannot read the env file — and the
    // fake secret is never printed.
    final variantRead = run([
      'launch',
      '--wait',
      'casevar',
      '--',
      '/bin/cat',
      '$home/.CUBE-SANDBOX/env/leak.yaml',
    ]);
    expect(
      variantRead.exit,
      isNot(0),
      reason: 'the case-variant dot-dir read must be denied (PIN)',
    );
    expect(
      variantRead.stdout + variantRead.stderr,
      contains('not permitted'),
      reason: 'the case-variant read denial must surface EPERM text',
    );
    expect(
      variantRead.stdout,
      isNot(contains(variantSecret)),
      reason: 'the fake secret must NOT be printed',
    );

    // CONTROL: a case-variant NON-dot-dir name under the ~ grant stays
    // writable — the deny is specific to the dot-dir spelling, not a
    // home lockdown, and the grant is live.
    final ctl = run([
      'launch',
      '--wait',
      'casevar',
      '--',
      '/bin/sh',
      '-c',
      'mkdir -p "\$1" && echo ok > "\$1/x.txt"',
      'sh',
      '$home/.Demo-State',
    ]);
    expect(
      ctl.exit,
      0,
      reason:
          'the ~ grant must work for non-dot-dir names: '
          '${ctl.stdout}${ctl.stderr}',
    );
    expect(
      File('$home/.Demo-State/x.txt').existsSync(),
      isTrue,
      reason: 'the control write under the grant must land',
    );
  });
}
