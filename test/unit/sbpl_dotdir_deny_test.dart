import 'package:cube_sandbox/src/runtime.dart';
import 'package:cube_sandbox/src/sbpl.dart';
import 'package:test/test.dart';

/// UT-10 (issue #214, AC14) — the SBPL emitter's dot-dir denies, pure
/// text. The profile denies in-sandbox writes AND reads to
/// `~/.cube-sandbox` and `<proj>/.cube-sandbox` on BOTH the as-typed path
/// AND its realpath, each in `/` and `/private` spellings
/// (bothSpellingsOf), deduped — for any dot-dir path NOT covered by a
/// declared grant. Owner ruling: a declared grant (extraRead/extraWrite/
/// extraWritePrefix — manifest, `--use-*`, folders, env knobs) that
/// covers a dot-dir path (equals it or is its ancestor) SUPPRESSES that
/// path's denies; a deeper-only grant (`~/.cube-sandbox/env`) does not
/// cover the parent.
/// The read-denies close the secret-dot-dir READ leak for uncovered
/// dot-dirs: `extraRead`, `extraWrite: ~` (rw grants read too) or any
/// HOME read grant must NOT expose an UNCOVERED env dot-dir to the
/// confined child.
///
/// Emitter ordering is load-bearing: Seatbelt is last-match-wins and
/// `_sortKey` sorts by ascending path length — a same-length or longer
/// allow emitted AFTER a sorted-in deny would WIN. The denies are
/// therefore appended OUTSIDE the general sort as the LAST write rules
/// AND the LAST read rules (each sorted among themselves for
/// determinism). A MISSING directory still gets the as-typed rule, so the
/// child cannot create it (the emitter is pure: the runtime carries the
/// fact whether the dir exists or not).
///
/// API contract pinned here: `HarnessRuntime` gains the dot-dir facts
/// `userDotDir`/`userDotDirReal`/`projDotDir`/`projDotDirReal` (as-typed
/// path + realpath of each dot-dir — the card: "the two as-typed paths
/// and their realpaths become new runtime facts"). They default to empty
/// (bare test fixtures keep emitting); `resolveRuntime` always fills
/// them, so production emission is unconditional.
void main() {
  HarnessRuntime rt({
    String userDotDir = '',
    String userDotDirReal = '',
    String projDotDir = '',
    String projDotDirReal = '',
    List<String> extraRead = const [],
    List<String> extraWrite = const [],
  }) => HarnessRuntime(
    projDir: '/Users/dev/proj',
    agentRoot: '/Users/dev/.pi',
    tmp: '/private/var/folders/ab/T123',
    extraRead: extraRead,
    extraWrite: extraWrite,
    userDotDir: userDotDir,
    userDotDirReal: userDotDirReal,
    projDotDir: projDotDir,
    projDotDirReal: projDotDirReal,
  );

  const userDot = '/Users/dev/.cube-sandbox';
  const projDot = '/Users/dev/proj/.cube-sandbox';

  /// All deny lines for one path, both spellings (bothSpellingsOf).
  List<String> denyLines(String path, String op) => [
    '(deny $op (subpath "$path"))',
    '(deny $op (subpath "/private$path"))',
  ];

  group('UT-10: as-typed AND realpath, both spellings, deduped', () {
    test('every dot-dir fact emits its deny rules (both spellings)', () {
      final text = emitProfile(
        rt(
          userDotDir: userDot,
          userDotDirReal: userDot,
          projDotDir: projDot,
          projDotDirReal: projDot,
        ),
      ).text;
      for (final line in [
        ...denyLines(userDot, 'file-write*'),
        ...denyLines(projDot, 'file-write*'),
      ]) {
        expect(text, contains(line), reason: 'missing deny: $line');
      }
    });

    test('as-typed == realpath DEDUPES (no repeated rules)', () {
      // The macOS /private spelling pair is a SET: identical facts yield
      // exactly one line per spelling, never duplicates.
      final text = emitProfile(
        rt(
          userDotDir: userDot,
          userDotDirReal: userDot,
          projDotDir: projDot,
          projDotDirReal: projDot,
        ),
      ).text;
      final lines = text.split('\n');
      for (final line in [
        ...denyLines(userDot, 'file-write*'),
        ...denyLines(projDot, 'file-write*'),
      ]) {
        expect(
          lines.where((l) => l == line),
          hasLength(1),
          reason: 'duplicate deny rule: $line',
        );
      }
    });

    test('realpath in the /private spelling dedupes with as-typed', () {
      // A dot-dir whose realpath IS the /private spelling of the same
      // directory: the union of both spellings of both paths is still
      // exactly the two rules — never four.
      final text = emitProfile(
        rt(
          userDotDir: userDot,
          userDotDirReal: '/private/Users/dev/.cube-sandbox',
          projDotDir: projDot,
          projDotDirReal: projDot,
        ),
      ).text;
      final lines = text.split('\n');
      expect(
        lines.where((l) => l == '(deny file-write* (subpath "$userDot"))'),
        hasLength(1),
      );
      expect(
        lines.where(
          (l) => l == '(deny file-write* (subpath "/private$userDot"))',
        ),
        hasLength(1),
      );
    });

    test('a symlinked dot-dir emits BOTH paths (as-typed AND realpath)', () {
      // ~/.cube-sandbox is a symlink to /Users/dev/dotbackup/.cube-sandbox:
      // the as-typed rule stops remove-symlink-and-recreate; the realpath
      // rule guards the content under a parent grant.
      final real = '/Users/dev/dotbackup/.cube-sandbox';
      final text = emitProfile(
        rt(userDotDir: userDot, userDotDirReal: real),
      ).text;
      expect(text, contains('(deny file-write* (subpath "$userDot"))'));
      expect(text, contains('(deny file-write* (subpath "/private$userDot"))'));
      expect(text, contains('(deny file-write* (subpath "$real"))'));
      expect(text, contains('(deny file-write* (subpath "/private$real"))'));
    });

    test('a MISSING directory still gets the as-typed rule (pure emit)', () {
      // The emitter never touches the filesystem: a fact pointing at a
      // not-yet-existing directory emits the same rules — the child
      // cannot mkdir it (E2E pins the kernel arm).
      final text = emitProfile(
        rt(userDotDir: '/Users/dev/.cube-sandbox-gone', userDotDirReal: ''),
      ).text;
      expect(
        text,
        contains(
          '(deny file-write* (subpath "/Users/dev/.cube-sandbox-gone"))',
        ),
      );
      expect(
        text,
        contains(
          '(deny file-write* (subpath "/private/Users/dev/.cube-sandbox-gone"))',
        ),
      );
    });

    test('empty facts emit no dot-dir rules and no empty subpath rule', () {
      final text = emitProfile(rt()).text;
      expect(text, isNot(contains('(deny file-write* (subpath ""))')));
      expect(text, isNot(contains('(deny file-read* (subpath ""))')));
      expect(
        text.split('\n').where((l) => l.startsWith('(deny file-write*')).length,
        1,
        reason: 'only the bare deny remains without dot-dir facts',
      );
    });
  });

  group(
    'UT-10: owner ruling — a COVERING declared grant suppresses the deny',
    () {
      test('parent and same-length write grants suppress the dot-dir deny', () {
        // Owner ruling: what the permissions say is what holds — a
        // declared grant covering a dot-dir path (ancestor /Users/dev,
        // same-length ~/.cube-sandbox) SUPPRESSES that path's carve-out
        // denies; the uncovered proj dot-dir keeps its denies. A
        // DEEPER-only grant (~/.cube-sandbox/env) does NOT cover the
        // parent — the parent deny stays.
        final text = emitProfile(
          rt(
            userDotDir: userDot,
            userDotDirReal: userDot,
            projDotDir: projDot,
            projDotDirReal: projDot,
            extraWrite: [userDot, '$userDot/env'],
          ),
        ).text;
        // userDot covered (same-length): no deny for it.
        expect(
          text,
          isNot(contains('(deny file-write* (subpath "$userDot"))')),
        );
        expect(
          text,
          isNot(contains('(deny file-write* (subpath "/private$userDot"))')),
        );
        // projDot NOT covered: its denies stay, and ride LAST.
        final lines = text.split('\n');
        final lastAllowWrite = lines.lastIndexWhere(
          (l) => l.startsWith('(allow file-write*'),
        );
        final projDenies = lines
            .where(
              (l) => l.startsWith('(deny file-write*') && l.contains(projDot),
            )
            .toList();
        expect(projDenies, isNotEmpty);
        for (final deny in projDenies) {
          expect(
            lines.indexOf(deny),
            greaterThan(lastAllowWrite),
            reason: '$deny must come after EVERY write allow',
          );
        }
        // The allows themselves are present.
        expect(text, contains('(allow file-write* (subpath "$userDot"))'));
        expect(text, contains('(allow file-write* (subpath "$userDot/env"))'));
      });

      test('deterministic text: identical facts => identical bytes', () {
        HarnessRuntime facts() => rt(
          userDotDir: userDot,
          userDotDirReal: '/Users/dev/dotbackup/.cube-sandbox',
          projDotDir: projDot,
          projDotDirReal: projDot,
          extraWrite: ['/Users/dev', '$userDot/env'],
        );
        final a = emitProfile(facts());
        final b = emitProfile(facts());
        expect(b.text, a.text);
        expect(b.key10, a.key10);
      });
    },
  );

  group('UT-10: dot-dir READ-denies close the secret-dot-dir leak', () {
    test('every dot-dir fact emits its read-deny rules (both spellings)', () {
      final text = emitProfile(
        rt(
          userDotDir: userDot,
          userDotDirReal: userDot,
          projDotDir: projDot,
          projDotDirReal: projDot,
        ),
      ).text;
      for (final line in [
        ...denyLines(userDot, 'file-read*'),
        ...denyLines(projDot, 'file-read*'),
      ]) {
        expect(text, contains(line), reason: 'missing read-deny: $line');
      }
    });

    test('as-typed == realpath DEDUPES (no repeated read rules)', () {
      final text = emitProfile(
        rt(
          userDotDir: userDot,
          userDotDirReal: userDot,
          projDotDir: projDot,
          projDotDirReal: projDot,
        ),
      ).text;
      final lines = text.split('\n');
      for (final line in [
        ...denyLines(userDot, 'file-read*'),
        ...denyLines(projDot, 'file-read*'),
      ]) {
        expect(
          lines.where((l) => l == line),
          hasLength(1),
          reason: 'duplicate read-deny rule: $line',
        );
      }
    });

    test('realpath in the /private spelling dedupes with as-typed', () {
      final text = emitProfile(
        rt(
          userDotDir: userDot,
          userDotDirReal: '/private$userDot',
          projDotDir: projDot,
          projDotDirReal: projDot,
        ),
      ).text;
      final lines = text.split('\n');
      expect(
        lines.where((l) => l == '(deny file-read* (subpath "$userDot"))'),
        hasLength(1),
      );
      expect(
        lines.where(
          (l) => l == '(deny file-read* (subpath "/private$userDot"))',
        ),
        hasLength(1),
      );
    });

    test('a symlinked dot-dir emits BOTH paths for reads too', () {
      final real = '/Users/dev/dotbackup/.cube-sandbox';
      final text = emitProfile(
        rt(userDotDir: userDot, userDotDirReal: real),
      ).text;
      expect(text, contains('(deny file-read* (subpath "$userDot"))'));
      expect(text, contains('(deny file-read* (subpath "/private$userDot"))'));
      expect(text, contains('(deny file-read* (subpath "$real"))'));
      expect(text, contains('(deny file-read* (subpath "/private$real"))'));
    });

    test('a MISSING directory still gets the as-typed read-deny', () {
      final text = emitProfile(
        rt(userDotDir: '/Users/dev/.cube-sandbox-gone', userDotDirReal: ''),
      ).text;
      expect(
        text,
        contains('(deny file-read* (subpath "/Users/dev/.cube-sandbox-gone"))'),
      );
      expect(
        text,
        contains(
          '(deny file-read* (subpath "/private/Users/dev/.cube-sandbox-gone"))',
        ),
      );
    });

    test(
      'parent and same-length read grants suppress the dot-dir read-deny',
      () {
        // Owner ruling (reads too): a declared read grant covering a
        // dot-dir path suppresses its read-deny; the uncovered proj
        // dot-dir keeps its read-denies riding LAST.
        final text = emitProfile(
          rt(
            userDotDir: userDot,
            userDotDirReal: userDot,
            projDotDir: projDot,
            projDotDirReal: projDot,
            extraRead: [userDot, '$userDot/env'],
          ),
        ).text;
        expect(text, isNot(contains('(deny file-read* (subpath "$userDot"))')));
        final lines = text.split('\n');
        final lastAllowRead = lines.lastIndexWhere(
          (l) => l.startsWith('(allow file-read*'),
        );
        final projReadDenies = lines
            .where(
              (l) => l.startsWith('(deny file-read*') && l.contains(projDot),
            )
            .toList();
        expect(projReadDenies, isNotEmpty);
        for (final deny in projReadDenies) {
          expect(
            lines.indexOf(deny),
            greaterThan(lastAllowRead),
            reason: '$deny must come after EVERY read allow',
          );
        }
        expect(text, contains('(allow file-read* (subpath "$userDot"))'));
        expect(text, contains('(allow file-read* (subpath "$userDot/env"))'));
      },
    );

    test(
      'a broad rw grant exposes the dot-dir (owner ruling, no carve-out)',
      () {
        // Owner ruling: extraWrite: /Users/dev COVERS both dot-dirs
        // (ancestors) — the carve-out denies are suppressed, the child
        // reads/writes through the broad grant. No exceptions.
        final text = emitProfile(
          rt(
            userDotDir: userDot,
            userDotDirReal: userDot,
            projDotDir: projDot,
            projDotDirReal: projDot,
            extraWrite: ['/Users/dev'],
          ),
        ).text;
        expect(text, contains('(allow file-read* (subpath "/Users/dev"))'));
        expect(text, isNot(contains('(deny file-read* (subpath "$userDot"))')));
        expect(text, isNot(contains('(deny file-read* (subpath "$projDot"))')));
      },
    );

    test(
      'read-denies are deterministic: identical facts => identical bytes',
      () {
        HarnessRuntime facts() => rt(
          userDotDir: userDot,
          userDotDirReal: '/Users/dev/dotbackup/.cube-sandbox',
          projDotDir: projDot,
          projDotDirReal: projDot,
          extraRead: ['/Users/dev'],
        );
        final a = emitProfile(facts());
        final b = emitProfile(facts());
        expect(b.text, a.text);
        expect(b.key10, a.key10);
      },
    );
  });
}
