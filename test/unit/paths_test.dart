import 'package:cube_sandbox/src/exceptions.dart';
import 'package:cube_sandbox/src/paths.dart';
import 'package:cube_sandbox/src/service_grants.dart';
import 'package:test/test.dart';

/// E4 — path sanitation (SBPL literal injection impossible-by-construction)
/// and env-knob parsing.
void main() {
  group('E4 sanitizeManifestPath', () {
    void rejects(Object? value, String why) {
      test('rejects $why', () {
        expect(
          () => sanitizeManifestPath(value, 'test.where'),
          throwsA(isA<ConfigException>()),
        );
      });
    }

    rejects(42, 'non-string');
    rejects('', 'empty');
    rejects('   ', 'whitespace-only');
    rejects('relative/path', 'relative path');
    rejects('~/../etc', 'tilde + climb');
    rejects('/tmp/../etc', 'dotdot climb');
    rejects('/tmp/a"b', 'embedded quote');
    rejects('/tmp/a\nb', 'embedded newline');
    rejects('/tmp/a\rb', 'embedded carriage return');
    rejects('/tmp/a\x00b', 'embedded NUL');
    rejects('/trailing/', 'trailing slash');
    rejects('~otheruser/x', 'foreign-home tilde');

    test('accepts absolute, ~ and ~/-prefixed', () {
      expect(sanitizeManifestPath('/opt/x', 'w'), '/opt/x');
      expect(sanitizeManifestPath('~', 'w'), '~');
      expect(sanitizeManifestPath('~/.config', 'w'), '~/.config');
    });
  });

  group('expandTilde', () {
    test('expands ~ and ~/ against home', () {
      expect(expandTilde('~', '/Users/a'), '/Users/a');
      expect(expandTilde('~/.pi', '/Users/a'), '/Users/a/.pi');
      expect(expandTilde('/abs', '/Users/a'), '/abs');
    });
  });

  group('lexicalAbsolutize (E2E-14; PR #229 defects 1-2)', () {
    test('a relative path joins onto the cwd', () {
      expect(lexicalAbsolutize('set.yaml', '/a/b'), '/a/b/set.yaml');
      expect(lexicalAbsolutize('./set.yaml', '/a/b'), '/a/b/set.yaml');
    });

    test('an absolute path keeps its segments', () {
      expect(lexicalAbsolutize('/x/y.yaml', '/a/b'), '/x/y.yaml');
    });

    test('.. climbs pop cwd segments', () {
      expect(
        lexicalAbsolutize('../outside/set.yaml', '/a/b/proj'),
        '/a/b/outside/set.yaml',
      );
    });

    test('a .. climb at the root is a NO-OP: /.. IS / (PR #229 defect 2)', () {
      // The old normalizer DOUBLED the root climb (missing continue) and
      // then kept a surviving literal `..` — both corruptions let the
      // grant check miss the as-typed spelling while the kernel still
      // resolved `/..` to `/` (the trust-check bypass).
      expect(lexicalAbsolutize('../x.yaml', '/a'), '/x.yaml');
      expect(lexicalAbsolutize('../../../x.yaml', '/a/b/c'), '/x.yaml');
      expect(lexicalAbsolutize('../../../../x.yaml', '/a/b/c'), '/x.yaml');
    });

    test('the climb count NEVER changes the normalized spelling', () {
      // Once the climbs reach the root, extra `..`s are no-ops: every
      // spelling resolves to the SAME absolute path the kernel sees.
      const base = '/a/b/c/d.yaml';
      for (var dots = 3; dots <= 12; dots++) {
        final item = '${List.filled(dots, '../').join()}a/b/c/d.yaml';
        expect(
          lexicalAbsolutize(item, '/x/y/z'),
          base,
          reason: '$dots climbs must normalize identically',
        );
      }
    });
  });

  group('parseEnvPathList (env knobs)', () {
    test('null/empty yields empty', () {
      expect(parseEnvPathList(null, '/h'), isEmpty);
      expect(parseEnvPathList('', '/h'), isEmpty);
      expect(parseEnvPathList('  ', '/h'), isEmpty);
    });

    test('colon-separated, trimmed, tilde-expanded, empties dropped', () {
      expect(parseEnvPathList(' /tmp/x :~/.config::/var/y ', '/Users/a'), [
        '/tmp/x',
        '/Users/a/.config',
        '/var/y',
      ]);
    });
  });

  group('bothSpellingsOf (E2)', () {
    test('/var gets /private/var and back', () {
      expect(bothSpellingsOf('/var'), containsAll(['/var', '/private/var']));
      expect(
        bothSpellingsOf('/private/var'),
        containsAll(['/var', '/private/var']),
      );
    });

    test('/Users gets /private/Users and back', () {
      expect(
        bothSpellingsOf('/Users'),
        containsAll(['/Users', '/private/Users']),
      );
      expect(
        bothSpellingsOf('/Users/a/.ssh'),
        containsAll(['/Users/a/.ssh', '/private/Users/a/.ssh']),
      );
    });

    test('/etc and /tmp both spellings', () {
      expect(bothSpellingsOf('/etc/ssl'), contains('/private/etc/ssl'));
      expect(bothSpellingsOf('/tmp'), contains('/private/tmp'));
    });

    test('unrelated paths unchanged', () {
      expect(bothSpellingsOf('/opt/homebrew'), ['/opt/homebrew']);
    });
  });
}
