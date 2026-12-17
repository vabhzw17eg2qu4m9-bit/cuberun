import 'package:cube_sandbox/src/launch_argv.dart';
import 'package:test/test.dart';

/// UT-12 (issue #214, parser seam) — `--use-env` joins the value-
/// consuming flags of `splitLaunchArgv` (like `--file`/`--yaml`/
/// `--folders`): each occurrence takes exactly ONE token (a
/// comma-separated list of set names and/or paths), occurrences
/// accumulate, and everything after the first positional stays the
/// harness tail. The B7 disambiguation is the positional rule: a path
/// token after the flag's value is the PROFILE name — no greedy parsing.
void main() {
  group('splitLaunchArgv: --use-env (issue #214)', () {
    test(
      '--use-env consumes exactly one token; the profile stays the profile',
      () {
        final s = splitLaunchArgv(['--use-env', 'anthropic', 'pi']);
        expect(s.args, ['--use-env', 'anthropic', 'pi']);
        expect(s.tail, isEmpty);
      },
    );

    test('a comma list is ONE token', () {
      final s = splitLaunchArgv(['--use-env', 'anthropic,github', 'pi']);
      expect(s.args, ['--use-env', 'anthropic,github', 'pi']);
      expect(s.tail, isEmpty);
    });

    test('occurrences accumulate (repeatable, like --folders)', () {
      final s = splitLaunchArgv(['--use-env', 'a', '--use-env', 'b,c', 'pi']);
      expect(s.args, ['--use-env', 'a', '--use-env', 'b,c', 'pi']);
      expect(s.tail, isEmpty);
    });

    test('--use-env composes with --file and --folders before the profile', () {
      final s = splitLaunchArgv([
        '--use-env',
        'anthropic',
        '--folders',
        'a,b',
        '--file',
        'f.yaml',
        'pi',
      ]);
      expect(s.args, [
        '--use-env',
        'anthropic',
        '--folders',
        'a,b',
        '--file',
        'f.yaml',
        'pi',
      ]);
      expect(s.tail, isEmpty);
    });

    test('flags after the profile are the harness tail', () {
      final s = splitLaunchArgv([
        '--use-env',
        'anthropic',
        'pi',
        '--resume',
        'u',
      ]);
      expect(s.args, ['--use-env', 'anthropic', 'pi']);
      expect(s.tail, ['--resume', 'u']);
    });

    test('post-profile --use-env belongs to the harness tail', () {
      final s = splitLaunchArgv(['pi', '--use-env', 'anthropic']);
      expect(s.args, ['pi']);
      expect(s.tail, ['--use-env', 'anthropic']);
    });

    test('B7: a path token after the flag value is the positional profile — '
        'no greedy parsing', () {
      // launch --use-env anthropic ../secrets/slack.yaml demo -- env
      // => profile is '../secrets/slack.yaml' (not found, exit 2);
      // 'demo' is the harness tail; the '-- env' override region stays in
      // args (the splitLaunchArgv contract pinned by launch_argv_test.dart).
      final s = splitLaunchArgv([
        '--use-env',
        'anthropic',
        '../secrets/slack.yaml',
        'demo',
        '--',
        'env',
      ]);
      expect(s.args, [
        '--use-env',
        'anthropic',
        '../secrets/slack.yaml',
        '--',
        'env',
      ], reason: 'the path token is the positional profile name');
      expect(s.tail, ['demo']);
    });

    test('bare -- before any profile keeps the command override region', () {
      final s = splitLaunchArgv(['--use-env', 'a', '--', 'echo', 'hi']);
      expect(s.args, ['--use-env', 'a', '--', 'echo', 'hi']);
      expect(s.tail, isEmpty);
    });

    test('a path item with ~/ is still one token', () {
      final s = splitLaunchArgv(['--use-env', '~/secrets/slack.yaml', 'demo']);
      expect(s.args, ['--use-env', '~/secrets/slack.yaml', 'demo']);
      expect(s.tail, isEmpty);
    });
  });
}
