import 'package:cube_sandbox/src/runtime.dart';
import 'package:cube_sandbox/src/sbpl.dart';
import 'package:test/test.dart';

/// UT-10 (issue #214, AC14) — the SBPL emitter's dot-dir write-denies,
/// pure text. The profile denies in-sandbox writes to `~/.cube-sandbox`
/// and `<proj>/.cube-sandbox` on BOTH the as-typed path AND its realpath,
/// each in `/` and `/private` spellings (bothSpellingsOf), deduped —
/// protecting the trusted user dot-dir under a BROAD parent grant
/// (`extraWrite: ~`), a SAME-LENGTH grant (`~/.cube-sandbox`) and DEEPER
/// grants (`~/.cube-sandbox/env`).
///
/// Emitter ordering is load-bearing: Seatbelt is last-match-wins and
/// `_sortKey` sorts by ascending path length — a same-length or longer
/// allow emitted AFTER a sorted-in deny would WIN. The deny rules are
/// therefore appended OUTSIDE the general sort as the LAST write rules
/// (sorted among themselves for determinism). A MISSING directory still
/// gets the as-typed rule, so the child cannot create it (the emitter is
/// pure: the runtime carries the fact whether the dir exists or not).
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
    List<String> extraWrite = const [],
  }) => HarnessRuntime(
    projDir: '/Users/dev/proj',
    agentRoot: '/Users/dev/.pi',
    tmp: '/private/var/folders/ab/T123',
    extraWrite: extraWrite,
    userDotDir: userDotDir,
    userDotDirReal: userDotDirReal,
    projDotDir: projDotDir,
    projDotDirReal: projDotDirReal,
  );

  const userDot = '/Users/dev/.cube-sandbox';
  const projDot = '/Users/dev/proj/.cube-sandbox';

  /// All deny lines for one path, both spellings (bothSpellingsOf).
  List<String> denyLines(String path) => [
    '(deny file-write* (subpath "$path"))',
    '(deny file-write* (subpath "/private$path"))',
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
      for (final line in [...denyLines(userDot), ...denyLines(projDot)]) {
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
      for (final line in [...denyLines(userDot), ...denyLines(projDot)]) {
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
      expect(
        text.split('\n').where((l) => l.startsWith('(deny file-write*')).length,
        1,
        reason: 'only the bare deny remains without dot-dir facts',
      );
    });
  });

  group('UT-10: the denies are the FINAL write rules (outside _sortKey)', () {
    test(
      'parent, same-length AND deeper grants all lose (last-match-wins)',
      () {
        // /Users/dev (parent, shorter), /Users/dev/.cube-sandbox
        // (same length), /Users/dev/.cube-sandbox/env (deeper, longer):
        // _sortKey would emit the same-length/deeper allows AFTER a
        // sorted-in deny — the denies ride OUTSIDE the sort instead.
        final text = emitProfile(
          rt(
            userDotDir: userDot,
            userDotDirReal: userDot,
            projDotDir: projDot,
            projDotDirReal: projDot,
            extraWrite: ['/Users/dev', userDot, '$userDot/env'],
          ),
        ).text;
        final lines = text.split('\n');
        final lastAllowWrite = lines.lastIndexWhere(
          (l) => l.startsWith('(allow file-write*'),
        );
        final dotDirDenies = lines
            .where(
              (l) =>
                  l.startsWith('(deny file-write*') &&
                  (l.contains(userDot) || l.contains(projDot)),
            )
            .toList();
        expect(dotDirDenies, isNotEmpty);
        for (final deny in dotDirDenies) {
          expect(
            lines.indexOf(deny),
            greaterThan(lastAllowWrite),
            reason: '$deny must come after EVERY write allow',
          );
        }
        // The allows themselves are present (the grants are honored for
        // everything OUTSIDE the dot-dirs).
        expect(text, contains('(allow file-write* (subpath "/Users/dev"))'));
        expect(text, contains('(allow file-write* (subpath "$userDot"))'));
        expect(text, contains('(allow file-write* (subpath "$userDot/env"))'));
      },
    );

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
  });
}
