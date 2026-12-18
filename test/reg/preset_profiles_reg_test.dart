import 'package:cube_sandbox/src/presets.dart';
import 'package:cube_sandbox/src/runtime.dart';
import 'package:cube_sandbox/src/sbpl.dart';
import 'package:test/test.dart';

/// REG — the SBPL text of all five presets is asserted against pinned
/// expectations (deny roots, metadata re-allows, grant lines, key10):
/// a diff in preset confinement is a RED build even when all behavior
/// tests stay green.
void main() {
  // FIXED machine facts => deterministic profiles => pinnable keys.
  // The four dot-dir facts (issue #214 AC14) are pinned like every other
  // machine fact: as-typed path == realpath (the dirs are real here), so
  // bothSpellingsOf alone supplies the /private spellings — deduped to
  // exactly one rule pair per dot-dir (UT-10).
  HarnessRuntime fixed(
    String agentRoot, {
    List<String> extraRead = const [],
    List<String> extraWrite = const [],
    List<String> extraWritePrefix = const [],
  }) => HarnessRuntime(
    projDir: '/Users/dev/proj',
    agentRoot: agentRoot,
    tmp: '/private/var/folders/ab/T123',
    extraRead: extraRead,
    extraWrite: extraWrite,
    extraWritePrefix: extraWritePrefix,
    runtimeDirs: const [],
    userDotDir: '/Users/dev/.cube-sandbox',
    userDotDirReal: '/Users/dev/.cube-sandbox',
    projDotDir: '/Users/dev/proj/.cube-sandbox',
    projDotDirReal: '/Users/dev/proj/.cube-sandbox',
  );

  final runtimes = <String, HarnessRuntime>{
    'claude': fixed(
      '/Users/dev/.claude',
      extraWritePrefix: const [
        '/Users/dev/.claude.json',
        '/tmp/claude',
        '/tmp/cc-socks',
      ],
    ),
    'claude-desktop': fixed(
      '/Users/dev/Library/Application Support/Claude',
      extraWrite: const [
        '/Users/dev/Library/Logs/Claude',
        '/Users/dev/Library/Caches/com.anthropic.claude',
      ],
    ),
    'fa': fixed('/Users/dev/.fah'),
    'omp': fixed('/Users/dev/.omp'),
    'pi': fixed('/Users/dev/.pi'),
  };
  final profiles = <String, SbplProfile>{
    for (final e in runtimes.entries) e.key: emitProfile(e.value),
  };

  final claude = profiles['claude']!;
  final claudeDesktop = profiles['claude-desktop']!;
  final fa = profiles['fa']!;
  final omp = profiles['omp']!;
  final pi = profiles['pi']!;

  test('all five presets parse and emit', () {
    expect(HarnessPresets.ids, ['claude', 'claude-desktop', 'fa', 'omp', 'pi']);
    expect(claude.text.isNotEmpty, isTrue);
    expect(claudeDesktop.text.isNotEmpty, isTrue);
    expect(fa.text.isNotEmpty, isTrue);
    expect(omp.text.isNotEmpty, isTrue);
    expect(pi.text.isNotEmpty, isTrue);
  });

  test('AC-C5: preset catalog + per-preset grant lists pinned', () {
    // Format: id|command|agentRoot|agentRootEnv|extraWrite|extraWritePrefix,
    // in id order. #140: claude-desktop command is a fixed argv list
    // (command.first pins argv0; the --no-sandbox tail is a UT pin).
    final pins = [
      'claude|claude|~/.claude|CLAUDE_CONFIG_DIR||'
          '~/.claude.json,/tmp/claude,/tmp/cc-socks',
      'claude-desktop|/Applications/Claude.app/Contents/MacOS/Claude|'
          '~/Library/Application Support/Claude||'
          '~/Library/Logs/Claude,~/Library/Caches/com.anthropic.claude|',
      'fa|fa|~/.fah|||',
      'omp|omp|~/.omp|OMP_AGENT_DIR||',
      'pi|pi|~/.pi/agent|PI_CODING_AGENT_DIR||',
    ];
    final actual = [
      for (final e in HarnessPresets.loadAll().entries)
        '${e.key}|${e.value.command.first}|${e.value.agentRoot}'
            '|${e.value.agentRootEnv ?? ''}|${e.value.extraWrite.join(',')}'
            '|${e.value.extraWritePrefix.join(',')}',
    ];
    expect(actual, pins);
  });

  test('key10 pins (confinement drift detector)', () {
    // These literals ARE the regression pins: any change to profile
    // semantics for the same facts turns this red. #140 note: the
    // claude-desktop --no-sandbox argv is NOT a profile input — its
    // key10 is unchanged by the fix. #214 note: the unconditional
    // dot-dir write-denies (AC14) change every key10 ONCE — the pins
    // are re-pinned to the new text in the same change (EC15: old
    // harness-*.sb files stay until `cube-sandbox clean`). The dot-dir
    // READ-denies (AC14 read-leak fix) change every key10 once again —
    // re-pinned here in the same change.
    expect(claude.key10, '8977e91229');
    expect(claudeDesktop.key10, '30f7de3f3a');
    expect(fa.key10, '706de1c5b3');
    expect(omp.key10, 'dfffbb295b');
    expect(pi.key10, '065d121980');
  });

  test('identical facts => identical text, always', () {
    expect(
      emitProfile(
        fixed(
          '/Users/dev/.claude',
          extraWritePrefix: const [
            '/Users/dev/.claude.json',
            '/tmp/claude',
            '/tmp/cc-socks',
          ],
        ),
      ).text,
      claude.text,
    );
    expect(
      emitProfile(
        fixed(
          '/Users/dev/Library/Application Support/Claude',
          extraWrite: const [
            '/Users/dev/Library/Logs/Claude',
            '/Users/dev/Library/Caches/com.anthropic.claude',
          ],
        ),
      ).text,
      claudeDesktop.text,
    );
    expect(emitProfile(fixed('/Users/dev/.fah')).text, fa.text);
    expect(emitProfile(fixed('/Users/dev/.omp')).text, omp.text);
    expect(emitProfile(fixed('/Users/dev/.pi')).text, pi.text);
  });

  for (final entry in profiles.entries) {
    group('REG structural pins: ${entry.key}', () {
      final rt = runtimes[entry.key]!;
      final text = entry.value.text;

      test('header pinned (version/default/open network)', () {
        expect(text.split('\n').take(3), [
          '(version 1)',
          '(allow default)',
          '(allow network*)',
        ]);
        expect(text, isNot(contains('(deny network')));
      });

      test('deny roots pinned, both spellings, metadata re-allows', () {
        for (final root in kReadDenyRoots) {
          expect(text, contains('(deny file-read* (subpath "$root"))'));
          expect(
            text,
            contains('(allow file-read-metadata (subpath "$root"))'),
          );
        }
        expect(text, contains('(deny file-read* (subpath "/Users"))'));
        expect(text, contains('(deny file-read* (subpath "/private/Users"))'));
        expect(text, contains('(deny file-read* (subpath "/var"))'));
        expect(text, contains('(deny file-read* (subpath "/private/var"))'));
      });

      test('NO blanket read deny (E1: unbuildable — compiler aborts)', () {
        expect(text, isNot(contains('(deny file-read*)')));
      });

      test('system re-allows under /private/var pinned', () {
        expect(
          text,
          contains('(allow file-read* (subpath "/private/var/db/dyld"))'),
        );
        expect(
          text,
          contains('(allow file-read* (subpath "/private/var/run"))'),
        );
        expect(
          text,
          contains('(allow file-read* (subpath "/private/var/db/timezone"))'),
        );
      });

      test('writes: bare deny + /dev/null + /dev/fd + rw roots only', () {
        expect(text, contains('(deny file-write*)'));
        expect(text, contains('(allow file-write* (literal "/dev/null"))'));
        expect(text, contains('(allow file-write* (subpath "/dev/fd"))'));
        expect(
          text,
          contains('(allow file-write* (subpath "/Users/dev/proj"))'),
        );
        expect(
          text,
          contains(
            '(allow file-write* (subpath "/private/var/folders/ab/T123"))',
          ),
        );
        final ownWrites = [
          '/dev/',
          '/Users/dev/proj',
          '/private/var/folders/ab/T123',
          ...rt.extraWrite,
          ...rt.extraWritePrefix,
        ];
        final foreignWriteAllows = text
            .split('\n')
            .where((l) => l.startsWith('(allow file-write*'))
            .where((l) => !ownWrites.any(l.contains));
        expect(
          foreignWriteAllows,
          isEmpty,
          reason: 'no write allows outside the rw roots',
        );
      });

      test('AC14 (#214): dot-dir write-denies are the LAST write rules', () {
        // Both dot-dirs, as-typed AND realpath, both spellings — emitted
        // OUTSIDE the general rule sort so no same-length-or-longer allow
        // can win (Seatbelt is last-match-wins). The key10 pins above
        // change ONCE for the whole catalog (the card's AC14 churn).
        final dotDirs = [
          '/Users/dev/.cube-sandbox',
          '/private/Users/dev/.cube-sandbox',
          '/Users/dev/proj/.cube-sandbox',
          '/private/Users/dev/proj/.cube-sandbox',
        ];
        final lines = text.split('\n');
        for (final p in dotDirs) {
          expect(
            text,
            contains('(deny file-write* (subpath "$p"))'),
            reason: 'dot-dir write-deny missing for $p',
          );
        }
        final lastAllowWrite = lines.lastIndexWhere(
          (l) => l.startsWith('(allow file-write*'),
        );
        final firstDotDirDeny = lines.indexWhere(
          (l) =>
              l.startsWith('(deny file-write*') &&
              dotDirs.any((d) => l.contains('"$d"')),
        );
        expect(
          firstDotDirDeny,
          greaterThan(lastAllowWrite),
          reason:
              'the dot-dir denies must come AFTER every write allow '
              '(emitted outside the sort, as the last write rules)',
        );
      });

      test('AC14 (#214): dot-dir READ-denies are the LAST read rules', () {
        // The secret-dot-dir read leak (issue #214): extraRead,
        // extraWrite (rw grants read too) and HOME read grants must NOT
        // expose ~/.cube-sandbox / <proj>/.cube-sandbox to the confined
        // child. Same emission shape as the write-denies: OUTSIDE the
        // general read sort, as the LAST read rules (sorted among
        // themselves), both spellings, deduped.
        final dotDirs = [
          '/Users/dev/.cube-sandbox',
          '/private/Users/dev/.cube-sandbox',
          '/Users/dev/proj/.cube-sandbox',
          '/private/Users/dev/proj/.cube-sandbox',
        ];
        final lines = text.split('\n');
        for (final p in dotDirs) {
          expect(
            text,
            contains('(deny file-read* (subpath "$p"))'),
            reason: 'dot-dir read-deny missing for $p',
          );
        }
        final lastAllowRead = lines.lastIndexWhere(
          (l) => l.startsWith('(allow file-read*'),
        );
        final firstDotDirReadDeny = lines.indexWhere(
          (l) =>
              l.startsWith('(deny file-read*') &&
              dotDirs.any((d) => l.contains('"$d"')),
        );
        expect(
          firstDotDirReadDeny,
          greaterThan(lastAllowRead),
          reason:
              'the dot-dir read-denies must come AFTER every read allow '
              '(emitted outside the sort, as the last read rules)',
        );
        // No read allow may ride AFTER the first dot-dir read-deny.
        expect(
          lines
              .sublist(firstDotDirReadDeny)
              .where((l) => l.startsWith('(allow file-read*')),
          isEmpty,
          reason: 'the dot-dir read-denies are the FINAL read rules',
        );
      });

      test('no secret-ish tokens in text', () {
        expect(text, isNot(contains('ghp_')));
        expect(text, isNot(contains('sk-ant-')));
        expect(text, isNot(contains('BEGIN OPENSSH PRIVATE KEY')));
      });
    });
  }

  test('REG: claude grants the ~/.claude.json sibling family by prefix '
      '(issue #139)', () {
    // The exact file AND its atomic-write siblings ride ONE prefix rule;
    // both spellings re-allowed for reads with the same scope.
    expect(
      claude.text,
      contains('(allow file-write* (prefix "/Users/dev/.claude.json"))'),
    );
    expect(
      claude.text,
      contains('(allow file-read* (prefix "/Users/dev/.claude.json"))'),
    );
    expect(
      claude.text,
      contains('(allow file-read* (prefix "/private/Users/dev/.claude.json"))'),
    );
    // The old literal for the .backup sibling is gone — covered by the
    // prefix (its string-prefix sibling family), never a separate rule.
    expect(claude.text, isNot(contains('.claude.json.backup')));
  });

  test('REG: claude grants the /tmp/claude-<uid> staging family '
      '(fresh-box startup, CI-proven)', () {
    // Claude Code mkdirs the literal /tmp/claude-<uid> at startup and
    // wedges with an uncaught EPERM when it does not exist — the prefix
    // grant covers any uid, both kernel spellings.
    expect(claude.text, contains('(allow file-write* (prefix "/tmp/claude"))'));
    expect(claude.text, contains('(allow file-read* (prefix "/tmp/claude"))'));
    expect(
      claude.text,
      contains('(allow file-read* (prefix "/private/tmp/claude"))'),
    );
  });
}
