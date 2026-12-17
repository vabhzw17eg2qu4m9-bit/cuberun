import 'dart:io';

import 'package:cube_sandbox/src/env_sets.dart' show loadEnvSets;
import 'package:cube_sandbox/src/exceptions.dart';
import 'package:cube_sandbox/src/runtime.dart' show EnvSetOrigin;
import 'package:test/test.dart';

/// Issue #214 E2E-14 — `--use-env` PATH items resolve against the launcher
/// cwd: the as-typed spelling becomes ABSOLUTE (lexically normalized, no
/// symlink resolution) so the write-grant trust check sees it next to the
/// absolute grants. A relative item like `./set.yaml` under the cwd grant is
/// therefore grant-visible; a symlink under the cwd grant pointing OUT of it
/// carries the as-typed path (under the grant) AND the open-once realpath
/// (the out-of-grant target). Bare set names keep reading the user env/ dir.
void main() {
  late Directory tmp;
  late String proj;
  late String home;
  late String outside;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cube-sandbox-env-sets-');
    proj = '${tmp.path}/proj';
    home = '${tmp.path}/home';
    outside = '${tmp.path}/outside';
    Directory(proj).createSync(recursive: true);
    Directory('$home/.cube-sandbox/env').createSync(recursive: true);
    Directory(outside).createSync(recursive: true);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  String envFile(String body) => 'apiVersion: cube-sandbox/v1\n$body';

  group('PATH items resolve against the cwd (E2E-14)', () {
    test('a relative ./ item becomes the absolute path under the cwd', () {
      File('$proj/set.yaml').writeAsStringSync(envFile('inject:\n  A: b\n'));
      final sets = loadEnvSets(['./set.yaml'], home: home, cwd: proj);
      expect(sets, hasLength(1));
      expect(sets.single.path, '$proj/set.yaml');
      expect(sets.single.setName, 'set');
      expect(sets.single.origin, EnvSetOrigin.path);
      expect(sets.single.inject, {'A': 'b'});
    });

    test('a .. climb is collapsed lexically against the cwd', () {
      File('$outside/set.yaml').writeAsStringSync(envFile('inject:\n  A: b\n'));
      final sets = loadEnvSets(['../outside/set.yaml'], home: home, cwd: proj);
      expect(sets.single.path, '$outside/set.yaml');
      expect(sets.single.setName, 'set');
    });

    test('a ..-heavy item normalizes identically at EVERY climb count '
        '(PR #229 defect 2)', () {
      // The item climbs past the root and back down to the SAME file:
      // every climb count past the cwd depth must normalize to the same
      // as-typed absolute path — the grant check compares that spelling
      // next to the absolute grants, and the old normalizer corrupted it
      // (doubled, then surviving literal `..`) so the check missed it
      // while the kernel still resolved the climb.
      File('$outside/set.yaml').writeAsStringSync(envFile('inject:\n  A: b\n'));
      final depth = proj.split('/').where((s) => s.isNotEmpty).length;
      for (var dots = depth; dots <= depth + 5; dots++) {
        final item = '${List.filled(dots, '../').join()}$outside/set.yaml';
        final sets = loadEnvSets([item], home: home, cwd: proj);
        expect(
          sets.single.path,
          '$outside/set.yaml',
          reason: '$dots climbs must normalize to the same absolute path',
        );
        expect(sets.single.setName, 'set');
      }
    });

    test('an absolute item is kept (normalized), still names its stem', () {
      File('$outside/abs.yaml').writeAsStringSync(envFile('inject:\n  A: b\n'));
      final sets = loadEnvSets(['$outside/abs.yaml'], home: home, cwd: proj);
      expect(sets.single.path, '$outside/abs.yaml');
      expect(sets.single.setName, 'abs');
    });

    test('a missing relative item errors naming the ORIGINAL item', () {
      expect(
        () => loadEnvSets(['./gone.yaml'], home: home, cwd: proj),
        throwsA(
          isA<ConfigException>().having(
            (e) => e.message,
            'message',
            allOf(contains('./gone.yaml'), contains('not found')),
          ),
        ),
      );
    });
  });

  group('symlink-out keeps the as-typed path AND the realpath', () {
    test('a symlink under the cwd carries the link path + target realpath', () {
      final target = '$outside/target.yaml';
      File(target).writeAsStringSync(envFile('pass:\n  API_KEY: K\n'));
      Link('$proj/link.yaml').createSync(target);
      final sets = loadEnvSets(['./link.yaml'], home: home, cwd: proj);
      final s = sets.single;
      // The as-typed spelling is the ABSOLUTE link path (under the cwd grant)
      // — this is what the write-grant trust check compares.
      expect(s.path, '$proj/link.yaml');
      expect(s.setName, 'link');
      // The open-once realpath is the OUT-of-grant target (no lexical guess).
      expect(s.realPath, File(target).resolveSymbolicLinksSync());
      expect(s.realPath, isNot(s.path));
      expect(s.pass, {'API_KEY': 'K'});
    });
  });

  group('bare set names keep the user env/ dir', () {
    test('a bare name reads ~/.cube-sandbox/env/<name>.yaml', () {
      File(
        '$home/.cube-sandbox/env/work.yaml',
      ).writeAsStringSync(envFile('pass:\n  API_KEY: K\n'));
      final sets = loadEnvSets(['work'], home: home, cwd: proj);
      expect(sets.single.path, '$home/.cube-sandbox/env/work.yaml');
      expect(sets.single.setName, 'work');
      expect(sets.single.origin, EnvSetOrigin.envDir);
    });
  });

  group('token-shape errors fire before any file is read', () {
    test('an empty item is a usage error (exit 64)', () {
      expect(
        () => loadEnvSets([''], home: home, cwd: proj),
        throwsA(
          isA<UsageException>().having(
            (e) => e.message,
            'message',
            contains('malformed item'),
          ),
        ),
      );
    });

    test('a path item that is not a .yaml is a usage error', () {
      expect(
        () => loadEnvSets(['sub/dir'], home: home, cwd: proj),
        throwsA(
          isA<UsageException>().having(
            (e) => e.message,
            'message',
            allOf(contains('malformed'), contains('sub/dir')),
          ),
        ),
      );
    });

    test('a path item whose stem fails the charset is a config error', () {
      expect(
        () => loadEnvSets(['sub/BAD.yaml'], home: home, cwd: proj),
        throwsA(
          isA<ConfigException>().having(
            (e) => e.message,
            'message',
            allOf(contains('file name stem'), contains('BAD')),
          ),
        ),
      );
    });

    test('a bare name failing the charset is a usage error', () {
      expect(
        () => loadEnvSets(['BAD_NAME'], home: home, cwd: proj),
        throwsA(
          isA<UsageException>().having(
            (e) => e.message,
            'message',
            contains('malformed'),
          ),
        ),
      );
    });
  });
}
