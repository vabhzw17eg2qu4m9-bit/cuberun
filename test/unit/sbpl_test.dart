import 'package:cube_sandbox/src/exceptions.dart' show ConfigException;
import 'package:cube_sandbox/src/harness_manifest.dart';
import 'package:cube_sandbox/src/runtime.dart';
import 'package:cube_sandbox/src/sbpl.dart';
import 'package:test/test.dart';

/// AC4 — determinism: identical runtime facts => byte-identical SBPL and
/// key10; ANY grant change => different key10; rules emitted in
/// comparator order (two sorted sections: writes then reads).
/// E1 — deny roots are CURATED (no blanket read deny), network open.
/// E2 — both spellings present, metadata re-allows under deny roots.
void main() {
  HarnessRuntime rt({
    String projDir = '/Users/dev/proj',
    String agentRoot = '/Users/dev/.pi',
    String tmp = '/private/var/folders/ab/T123',
    List<String> extraRead = const [],
    List<String> extraWrite = const [],
    List<String> extraWritePrefix = const [],
    List<String> runtimeDirs = const [],
  }) => HarnessRuntime(
    projDir: projDir,
    agentRoot: agentRoot,
    tmp: tmp,
    extraRead: extraRead,
    extraWrite: extraWrite,
    extraWritePrefix: extraWritePrefix,
    runtimeDirs: runtimeDirs,
  );

  test('byte-identical for identical facts', () {
    final a = emitProfile(rt());
    final b = emitProfile(rt());
    expect(a.text, b.text);
    expect(a.key10, b.key10);
    expect(a.key10, hasLength(10));
    expect(a.key10, matches(RegExp(r'^[0-9a-f]{10}$')));
  });

  test('ANY grant change changes key10', () {
    final base = emitProfile(rt()).key10;
    expect(
      emitProfile(rt(extraRead: ['/Users/dev/.config'])).key10,
      isNot(base),
    );
    expect(emitProfile(rt(extraWrite: ['/Users/dev/rw'])).key10, isNot(base));
    expect(
      emitProfile(rt(extraWritePrefix: ['/Users/dev/rw'])).key10,
      isNot(base),
    );
    expect(emitProfile(rt(runtimeDirs: ['/opt/homebrew'])).key10, isNot(base));
    expect(emitProfile(rt(agentRoot: '/Users/dev/.other')).key10, isNot(base));
    expect(emitProfile(rt(projDir: '/Users/dev/other')).key10, isNot(base));
    expect(
      emitProfile(rt(tmp: '/private/var/folders/zz/T9')).key10,
      isNot(base),
    );
  });

  // Issue #69 UT-1 — the EMIT-INPUT chain is key-sensitive at the SPEC
  // level too: every enumerated manifest field (command, agentRootEnv,
  // widenToDotParent, env knobs) one-field-diffed => different key10.
  // `network` is v1-pinned to `open` (parser pin, no semantic variation).
  group('spec-level key sensitivity (issue #69 UT-1)', () {
    const baseSpec = HarnessSpec(
      name: 'sens',
      command: ['/usr/bin/true'],
      agentRoot: '~/.agent69',
    );

    HarnessRuntime resolve(
      HarnessSpec spec, {
      Map<String, String> env2 = const {},
    }) => resolveRuntime(
      spec,
      services: const {},
      cwd: '/Users/dev/proj',
      home: '/Users/dev',
      env: env2,
    );

    test('command change => different key10', () {
      final other = resolve(
        const HarnessSpec(
          name: 'sens',
          command: ['/bin/echo'],
          agentRoot: '~/.agent69',
        ),
      );
      expect(
        emitProfile(other).key10,
        isNot(emitProfile(resolve(baseSpec)).key10),
      );
    });

    test('agentRootEnv override engaging => different key10', () {
      final withEnv = resolve(
        const HarnessSpec(
          name: 'sens',
          command: ['/usr/bin/true'],
          agentRoot: '~/.agent69',
          agentRootEnv: 'CUBE_UT_69_ROOT',
        ),
        env2: {'CUBE_UT_69_ROOT': '~/.other69'},
      );
      final varUnset = resolve(
        const HarnessSpec(
          name: 'sens',
          command: ['/usr/bin/true'],
          agentRoot: '~/.agent69',
          agentRootEnv: 'CUBE_UT_69_ROOT',
        ),
      );
      final base = resolve(baseSpec);
      // Override engaged: different root, different key. Unset: same facts,
      // same key (the override is only an input when it fires).
      expect(emitProfile(withEnv).key10, isNot(emitProfile(base).key10));
      expect(emitProfile(varUnset).key10, emitProfile(base).key10);
    });

    test('widenToDotParent => different key10', () {
      final widened = resolve(
        const HarnessSpec(
          name: 'sens',
          command: ['/usr/bin/true'],
          agentRoot: '~/.dot69/agent',
          widenToDotParent: true,
        ),
      );
      final narrow = resolve(
        const HarnessSpec(
          name: 'sens',
          command: ['/usr/bin/true'],
          agentRoot: '~/.dot69/agent',
        ),
      );
      expect(emitProfile(widened).key10, isNot(emitProfile(narrow).key10));
    });

    test('env-knob grant added between runs => different key10 (E6)', () {
      final knob = resolve(
        baseSpec,
        env2: {'CUBE_SANDBOX_EXTRA_WRITE': '~/.knob69'},
      );
      expect(
        emitProfile(knob).key10,
        isNot(emitProfile(resolve(baseSpec)).key10),
      );
    });
  });

  test('header: version, allow default, open network (E1)', () {
    final lines = emitProfile(rt()).text.split('\n');
    expect(lines.take(3), [
      '(version 1)',
      '(allow default)',
      '(allow network*)',
    ]);
    expect(emitProfile(rt()).text, isNot(contains('(deny network')));
  });

  test('writes deny-by-default with explicit allows only', () {
    final text = emitProfile(rt(extraWrite: ['/Users/dev/rw'])).text;
    final writeLines = text
        .split('\n')
        .where((l) => l.contains('file-write'))
        .toList();
    expect(writeLines.first, '(deny file-write*)');
    expect(
      writeLines,
      containsAll([
        '(allow file-write* (literal "/dev/null"))',
        '(allow file-write* (subpath "/dev/fd"))',
        '(allow file-write* (subpath "/Users/dev/proj"))',
        '(allow file-write* (subpath "/Users/dev/.pi"))',
        '(allow file-write* (subpath "/private/var/folders/ab/T123"))',
        '(allow file-write* (subpath "/Users/dev/rw"))',
      ]),
    );
    expect(
      writeLines
          .where((l) => l.startsWith('(allow') && l.contains('/Users'))
          .where(
            (l) =>
                !l.contains('/Users/dev/proj') &&
                !l.contains('/Users/dev/.pi') &&
                !l.contains('/Users/dev/rw'),
          ),
      isEmpty,
    );
  });

  test('curated deny roots, both spellings, metadata re-allows (E1+E2)', () {
    final text = emitProfile(rt()).text;
    for (final root in [
      '/Users',
      '/private/Users',
      '/private/var',
      '/var',
      '/Volumes',
      '/Network',
      '/home',
      '/net',
    ]) {
      expect(text, contains('(deny file-read* (subpath "$root"))'));
      expect(text, contains('(allow file-read-metadata (subpath "$root"))'));
    }
    // NO blanket read deny — unbuildable on this backend (E1).
    expect(text, isNot(contains('(deny file-read*)')));
    // system re-allows under /private/var
    expect(
      text,
      contains('(allow file-read* (subpath "/private/var/db/dyld"))'),
    );
    expect(text, contains('(allow file-read* (subpath "/private/var/run"))'));
    expect(
      text,
      contains('(allow file-read* (subpath "/private/var/db/timezone"))'),
    );
  });

  test('read grants re-allowed with both spellings; rw grants read too', () {
    final text = emitProfile(
      rt(extraRead: ['/Users/dev/.config'], extraWrite: ['/Users/dev/rw']),
    ).text;
    expect(text, contains('(allow file-read* (subpath "/Users/dev/.config"))'));
    expect(text, contains('(allow file-read* (subpath "/Users/dev/rw"))'));
  });

  test('prefix grants emit (prefix ...) for write AND same-scope read '
      '(issue #139)', () {
    final text = emitProfile(
      rt(extraWritePrefix: ['/Users/dev/.claude.json']),
    ).text;
    expect(
      text,
      contains('(allow file-write* (prefix "/Users/dev/.claude.json"))'),
    );
    // rw grants read too — the prefix scope, both macOS spellings.
    expect(
      text,
      contains('(allow file-read* (prefix "/Users/dev/.claude.json"))'),
    );
    expect(
      text,
      contains('(allow file-read* (prefix "/private/Users/dev/.claude.json"))'),
    );
    // No subpath rule duplicates the prefix grant.
    expect(
      text,
      isNot(
        contains('(allow file-write* (subpath "/Users/dev/.claude.json"))'),
      ),
    );
  });

  test('specificity ordering: literal < prefix < subpath at equal length', () {
    // Equal-length paths make KIND the only differentiator (comparator:
    // path length, verb, kind rank, path text). /dev/null is the only
    // literal the emitter makes; the 9-char prefix is its equal-length
    // counterpart, and the two 17-char grants pin prefix < subpath.
    final writes =
        emitProfile(
              rt(
                extraWrite: ['/Users/dev/subAAA'],
                extraWritePrefix: ['/Users/dev/preBBB', '/dev/nupp'],
              ),
            ).text
            .split('\n')
            .where((l) => l.contains('file-write*') && l.contains('allow'))
            .toList();
    final nullLit = writes.indexWhere(
      (l) => l.contains('(literal "/dev/null")'),
    );
    final prefix9 = writes.indexWhere(
      (l) => l.contains('(prefix "/dev/nupp")'),
    );
    final prefix17 = writes.indexWhere(
      (l) => l.contains('(prefix "/Users/dev/preBBB")'),
    );
    final subpath17 = writes.indexWhere(
      (l) => l.contains('(subpath "/Users/dev/subAAA")'),
    );
    expect(nullLit, lessThan(prefix9), reason: 'literal < prefix');
    expect(prefix9, lessThan(prefix17), reason: 'path length dominates kind');
    expect(prefix17, lessThan(subpath17), reason: 'prefix < subpath');
  });

  test('runtime dirs get read allows (E5)', () {
    final text = emitProfile(rt(runtimeDirs: ['/opt/homebrew'])).text;
    expect(text, contains('(allow file-read* (subpath "/opt/homebrew"))'));
  });

  test('tmp realpath grant in its /private spelling (E2)', () {
    final text = emitProfile(rt(tmp: '/private/var/folders/ab/T123')).text;
    expect(
      text,
      contains('(allow file-read* (subpath "/private/var/folders/ab/T123"))'),
    );
    expect(
      text,
      contains('(allow file-write* (subpath "/private/var/folders/ab/T123"))'),
    );
  });

  test('ordering: writes section first, sorted by comparator', () {
    final lines = emitProfile(
      rt(extraWrite: ['/Users/dev/a'], extraRead: ['/Users/dev/z']),
    ).text.split('\n').where((l) => l.isNotEmpty).toList();
    final firstRead = lines.indexWhere((l) => l.contains('file-read'));
    final lastWrite = lines.lastIndexWhere((l) => l.contains('file-write'));
    expect(lastWrite, lessThan(firstRead));

    final writes = lines.where((l) => l.contains('file-write')).toList();
    expect(writes.first, '(deny file-write*)'); // bare sorts first (-1)

    // length ordering within allows: /dev/fd before /dev/null before paths
    final fd = writes.indexWhere((l) => l.contains('"/dev/fd"'));
    final nullIdx = writes.indexWhere((l) => l.contains('"/dev/null"'));
    expect(fd, lessThan(nullIdx));
  });

  test('full tie on (length, verb, kind) falls back to path text', () {
    final text = emitProfile(
      rt(extraWrite: ['/Users/dev/b', '/Users/dev/a']),
    ).text;
    final tie = text
        .split('\n')
        .where((l) => l.contains('file-write'))
        .where(
          (l) => l.contains('"/Users/dev/a"') || l.contains('"/Users/dev/b"'),
        )
        .toList();
    expect(tie, hasLength(2));
    expect(tie.first, '(allow file-write* (subpath "/Users/dev/a"))');
    expect(tie.last, '(allow file-write* (subpath "/Users/dev/b"))');
  });

  test('trailing newline, deterministic text', () {
    final text = emitProfile(rt()).text;
    expect(text.endsWith('\n'), isTrue);
    expect(text, emitProfile(rt()).text);
  });

  // PR #229 defect 4 — SBPL text injection: a folder name carrying a quote
  // or newline (e.g. a symlinked `.cube-sandbox` whose realpath is
  // `x"))(allow file-write*)(deny file-write* (subpath "/q`) would close the
  // quoted literal early and inject a bare rule. Emit must refuse to emit
  // such a path (fail closed), never produce injectable text.
  group('PR #229 defect 4: emit refuses quote/newline paths (no injection)', () {
    HarnessRuntime rtWithDotDirReal(String real) => HarnessRuntime(
      projDir: '/Users/dev/proj',
      agentRoot: '/Users/dev/.pi',
      tmp: '/private/var/folders/ab/T123',
      projDotDirReal: real,
    );

    test('a quoted dot-dir realpath is refused, not emitted', () {
      const hostile =
          '/Users/dev/proj/x"))(allow file-write*)(deny file-write* (subpath "/q';
      expect(
        () => emitProfile(rtWithDotDirReal(hostile)),
        throwsA(isA<ConfigException>()),
      );
    });

    test('a newline in a write grant path is refused', () {
      expect(
        () => emitProfile(rt(extraWrite: ['/Users/dev/a\nb'])),
        throwsA(isA<ConfigException>()),
      );
    });

    test('a quote in the agent root is refused', () {
      expect(
        () => emitProfile(rt(agentRoot: '/Users/dev/a"b')),
        throwsA(isA<ConfigException>()),
      );
    });

    test('a clean dot-dir realpath emits normally (no false positive)', () {
      final text = emitProfile(
        rtWithDotDirReal('/Users/dev/proj/.cube-sandbox'),
      ).text;
      expect(
        text,
        contains('(deny file-read* (subpath "/Users/dev/proj/.cube-sandbox"))'),
      );
      expect(
        text,
        contains(
          '(deny file-write* (subpath "/Users/dev/proj/.cube-sandbox"))',
        ),
      );
    });
  });

  group('N3: emit refuses backslash/control paths (SBPL quoting)', () {
    // A backslash escapes the SBPL closing quote — `(subpath "/a\")` is
    // "Error reading string" (sandbox-exec exit 65), a crafted continuation is
    // "unbound variable" — so a backslash emits an unparseable/mis-parsed
    // profile. Emit refuses it (fail closed), the SAME policy as the
    // parse-time sanitation (containsForbiddenPathChar).
    test('a backslash in a write grant path is refused', () {
      expect(
        () => emitProfile(rt(extraWrite: ['/Users/dev/a\\b'])),
        throwsA(isA<ConfigException>()),
      );
    });

    test('a trailing backslash in a read grant path is refused', () {
      expect(
        () => emitProfile(rt(extraRead: ['/Users/dev/a\\'])),
        throwsA(isA<ConfigException>()),
      );
    });

    test('a backslash in the dot-dir realpath is refused', () {
      expect(
        () => emitProfile(
          HarnessRuntime(
            projDir: '/Users/dev/proj',
            agentRoot: '/Users/dev/.pi',
            tmp: '/private/var/folders/ab/T123',
            projDotDirReal: '/Users/dev/proj/x\\y',
          ),
        ),
        throwsA(isA<ConfigException>()),
      );
    });

    test('a control char (tab) in the agent root is refused', () {
      expect(
        () => emitProfile(rt(agentRoot: '/Users/dev/a\tb')),
        throwsA(isA<ConfigException>()),
      );
    });

    // MUTATION PINS: if the CR/NUL control-char guard is removed from
    // containsForbiddenPathChar, these two fail (the path would emit and the
    // kernel would mis-read the literal). Built via fromCharCode so the source
    // carries no raw control byte.
    test('a carriage return in a write grant path is refused (CR pin)', () {
      final cr = String.fromCharCode(0x0d);
      expect(
        () => emitProfile(rt(extraWrite: ['/Users/dev/a${cr}b'])),
        throwsA(isA<ConfigException>()),
      );
    });

    test('a NUL in a write grant path is refused (NUL pin)', () {
      final nul = String.fromCharCode(0x00);
      expect(
        () => emitProfile(rt(extraWrite: ['/Users/dev/a${nul}b'])),
        throwsA(isA<ConfigException>()),
      );
    });

    test('a clean path with no forbidden char emits (no false positive)', () {
      final text = emitProfile(rt(extraWrite: ['/Users/dev/work'])).text;
      expect(text, contains('(allow file-write* (subpath "/Users/dev/work"))'));
    });
  });
}
