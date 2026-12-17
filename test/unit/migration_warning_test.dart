import 'package:cube_sandbox/src/runtime.dart';
import 'package:test/test.dart';

/// UT-9 (issue #214, AC15/D9) — the migration warning heuristic, pure.
///
/// BEST-EFFORT by design: the warning fires ONLY when the launch has NO
/// `pass:` entry from any source (none in the profile, none in any
/// selected env file) AND the filter drops parent variables with
/// secret-shaped NAMES. Heuristic (case-insensitive): contains
/// KEY/TOKEN/SECRET/PASSWORD/CREDENTIAL, or ends in `_PAT`, or is
/// `SSH_AUTH_SOCK`. Names only (sorted), never values. When any `pass:`
/// entry is configured the warning is NOT printed (B2–B14). Known false
/// positives (`KEYCHAIN_*`, `MONKEY_*`) and misses (`*_AUTH`,
/// `DATABASE_URL`) are pinned as documented behavior; the ABSENCE of the
/// warning guarantees nothing.
///
/// API contract pinned here (runtime.dart, next to the EnvPolicy fold):
/// `secretShapedEnvNames` (the name heuristic) and `migrationWarningNames`
/// (the D9 gate + dropped-name list).
void main() {
  /// The B1 host: four secret-shaped fixture names plus the documented
  /// false positives and misses, plus plain non-secret variables.
  const Map<String, String> hostEnv = {
    'PATH': '/usr/bin:/bin',
    'HOME': '/Users/me',
    'ANTHROPIC_API_KEY': 'fixture-anthropic',
    'GITHUB_TOKEN': 'fixture-github',
    'SLACK_BOT_TOKEN': 'fixture-slack',
    'WORK_KEY': 'fixture-work',
    'DB_PASSWORD': 'hunter2',
    'DEPLOY_CREDENTIAL': 'fixture-cred',
    'GITLAB_PAT': 'glpat-fixture',
    'SSH_AUTH_SOCK': '/tmp/ssh-agent',
    'KEYCHAIN_ACCESS': 'false-positive', // documented FP: contains KEY
    'MONKEY_WRENCH': 'false-positive', // documented FP: contains KEY
    'USER_AUTH': 'documented miss', // *_AUTH is not secret-shaped
    'DATABASE_URL': 'documented miss', // not secret-shaped per the heuristic
    'MY_DIR': '/Users/me',
  };

  group('UT-9: the name heuristic (AC15)', () {
    test('secret-shaped names, SORTED, names only — never values', () {
      final names = secretShapedEnvNames(hostEnv);
      expect(names, [
        'ANTHROPIC_API_KEY',
        'DB_PASSWORD',
        'DEPLOY_CREDENTIAL',
        'GITHUB_TOKEN',
        'GITLAB_PAT',
        'KEYCHAIN_ACCESS', // documented false positive
        'MONKEY_WRENCH', // documented false positive
        'SLACK_BOT_TOKEN',
        'SSH_AUTH_SOCK',
        'WORK_KEY',
      ]);
      // Names only: no value of any variable appears in the output.
      for (final value in hostEnv.values) {
        expect(names, isNot(contains(value)));
      }
    });

    test('case-insensitive matching; plain names never match', () {
      expect(
        secretShapedEnvNames({'my_secret': 'x', 'My_Token': 'y', 'pw': 'z'}),
        ['My_Token', 'my_secret'],
        reason: 'KEY/TOKEN/SECRET/PASSWORD/CREDENTIAL are case-insensitive',
      );
      expect(
        secretShapedEnvNames({'PATH': 'x', 'HOME': 'y', 'MY_DIR': 'z'}),
        isEmpty,
      );
      // The documented misses stay misses — the heuristic is best-effort.
      expect(
        secretShapedEnvNames({'USER_AUTH': 'x', 'DATABASE_URL': 'y'}),
        isEmpty,
      );
    });

    test('the _PAT suffix and SSH_AUTH_SOCK are the special shapes', () {
      expect(secretShapedEnvNames({'AWS_PAT': 'x'}), ['AWS_PAT']);
      expect(secretShapedEnvNames({'SSH_AUTH_SOCK': 'x'}), ['SSH_AUTH_SOCK']);
      expect(
        secretShapedEnvNames({'PATTERN': 'x', 'SSH_AUTH_TOKENS': 'y'}),
        ['SSH_AUTH_TOKENS'],
        reason:
            'PATTERN contains neither shape nor _PAT suffix; '
            'SSH_AUTH_TOKENS matches via TOKEN',
      );
    });
  });

  group('UT-9/D9: the warning gate', () {
    test('NOT printed when any pass: entry exists (B2–B14)', () {
      // Inject-only would print; ONE pass entry anywhere silences it —
      // even when secret-shaped names are dropped.
      expect(
        migrationWarningNames(
          hostEnv: hostEnv,
          anyPassEntry: true,
          forwardedNames: const {'PATH', 'HOME', 'GITHUB_TOKEN'},
        ),
        isEmpty,
      );
    });

    test('printed for an inject-only configuration (B1 shape)', () {
      final names = migrationWarningNames(
        hostEnv: hostEnv,
        anyPassEntry: false,
        forwardedNames: const {'PATH', 'HOME'},
      );
      expect(names, [
        'ANTHROPIC_API_KEY',
        'DB_PASSWORD',
        'DEPLOY_CREDENTIAL',
        'GITHUB_TOKEN',
        'GITLAB_PAT',
        'KEYCHAIN_ACCESS',
        'MONKEY_WRENCH',
        'SLACK_BOT_TOKEN',
        'SSH_AUTH_SOCK',
        'WORK_KEY',
      ]);
    });

    test(
      'a forwarded secret-shaped name is NOT "dropped" (agentRootEnv edge)',
      () {
        // invariant 8: the agentRootEnv variable is auto-passed for trusted
        // profiles — it is not dropped by the filter, so it is not named.
        expect(
          migrationWarningNames(
            hostEnv: hostEnv,
            anyPassEntry: false,
            forwardedNames: const {'PATH', 'HOME', 'WORK_KEY'},
          ),
          isNot(contains('WORK_KEY')),
          reason: 'WORK_KEY is forwarded (auto-pass) — never named as dropped',
        );
        // The rest still print, sorted.
        expect(
          migrationWarningNames(
            hostEnv: hostEnv,
            anyPassEntry: false,
            forwardedNames: const {'PATH', 'HOME', 'WORK_KEY'},
          ),
          [
            'ANTHROPIC_API_KEY',
            'DB_PASSWORD',
            'DEPLOY_CREDENTIAL',
            'GITHUB_TOKEN',
            'GITLAB_PAT',
            'KEYCHAIN_ACCESS',
            'MONKEY_WRENCH',
            'SLACK_BOT_TOKEN',
            'SSH_AUTH_SOCK',
          ],
        );
      },
    );

    test(
      'nothing secret-shaped dropped => no warning (E2E-15 negative arm)',
      () {
        expect(
          migrationWarningNames(
            hostEnv: {'PATH': '/usr/bin:/bin', 'HOME': '/Users/me'},
            anyPassEntry: false,
            forwardedNames: const {'PATH', 'HOME'},
          ),
          isEmpty,
        );
      },
    );
  });
}
