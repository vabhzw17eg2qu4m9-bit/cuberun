import 'package:cube_sandbox/src/launcher.dart';
import 'package:cube_sandbox/src/runtime.dart';
import 'package:test/test.dart';

/// UT-3 (issue #214) — the PURE envp builder: given (hostEnv, EnvPolicy)
/// the exec shape's explicit envp is EXACTLY `base ⊎ agentRootEnv ⊎
/// mapped(pass) ⊎ inject` as `KEY=VALUE` entries — no host key outside
/// the policy survives (default-deny by construction, invariant 2).
///
/// D4/EC1/AC2: a `pass:` host variable ABSENT on the host => the sandbox
/// name does NOT exist in the envp (never an empty string); a host
/// variable set to `""` IS forwarded, as empty. AC3/EC13: an `inject:`
/// entry REPLACES the base/host value (single entry, inject wins). A8:
/// one host name under several sandbox names is a union. EC4/AC13: the
/// envp is built with NO setenv/unsetenv mutation path — this function IS
/// the list handed to execve.
///
/// API contract pinned here: `EnvPolicy` (runtime.dart — the fields the
/// card's architecture diagram names: `base`, `agentRootEnv`, `pass`,
/// `inject`) and `buildEnvp` (launcher.dart) returning `KEY=VALUE`
/// strings. Entry ORDER is not semantically meaningful (POSIX envp;
/// IT-ENV-1/AC4 compare SORTED child env), so the tests compare sorted
/// lists — the implementer is free in ordering, never in membership.
void main() {
  /// A deterministic host environ: base keys present, secret-shaped
  /// variables present, one empty variable, one name that is NOT set.
  const Map<String, String> hostEnv = {
    'PATH': '/usr/bin:/bin',
    'HOME': '/Users/me',
    'TMPDIR': '/var/folders/x/T/',
    'TERM': 'xterm-256color',
    'LANG': 'en_US.UTF-8',
    'TZ': 'host/TZ',
    'MYAGENT_DIR': '/Users/me/alt',
    'ANTHROPIC_API_KEY': 'fixture-anthropic',
    'WORK_KEY': 'fixture-work',
    'GITHUB_TOKEN': 'fixture-github',
    'SSH_AUTH_SOCK': '/tmp/ssh-agent',
    'HTTP_PROXY': 'http://proxy.example:3128',
    'CUBE_SANDBOX_SPAWN_LOG': '/tmp/spawn.jsonl',
    'CUBE214_EMPTY': '',
    // CUBE214_ABSENT_KEY is NOT set on the host (D4 fixture).
  };

  /// buildEnvp is order-free (see the header): every assertion compares
  /// the SORTED entry list.
  List<String> envp({
    required Map<String, String> host,
    required EnvPolicy policy,
  }) => buildEnvp(hostEnv: host, policy: policy)..sort();

  group('UT-3: exact envp list from (hostEnv, policy)', () {
    test(
      'base ⊎ agentRootEnv ⊎ mapped pass ⊎ inject — nothing else (A2 shape)',
      () {
        final list = envp(
          host: hostEnv,
          policy: const EnvPolicy(
            base: {
              'PATH': '/usr/bin:/bin',
              'HOME': '/Users/me',
              'TMPDIR': '/var/folders/x/T/',
              'TERM': 'xterm-256color',
              'LANG': 'en_US.UTF-8',
            },
            agentRootEnv: 'MYAGENT_DIR',
            pass: {
              'API_KEY': 'ANTHROPIC_API_KEY',
              'GITHUB_TOKEN': 'GITHUB_TOKEN',
            },
            inject: {'SCRATCH_HOST': 'localhost'},
          ),
        );
        expect(list, [
          'API_KEY=fixture-anthropic', // rename: sandbox <- host value
          'GITHUB_TOKEN=fixture-github', // identity mapping
          'HOME=/Users/me',
          'LANG=en_US.UTF-8',
          'MYAGENT_DIR=/Users/me/alt', // auto-pass, verbatim (AC11)
          'PATH=/usr/bin:/bin', // verbatim (AC5)
          'SCRATCH_HOST=localhost', // inject literal (AC3)
          'TERM=xterm-256color',
          'TMPDIR=/var/folders/x/T/',
        ]);
      },
    );

    test(
      'default-deny by construction: no host key outside the policy survives',
      () {
        final list = envp(
          host: hostEnv,
          policy: const EnvPolicy(
            base: {'PATH': '/usr/bin:/bin', 'HOME': '/Users/me'},
          ),
        );
        expect(list, ['HOME=/Users/me', 'PATH=/usr/bin:/bin']);
        for (final entry in list) {
          expect(
            entry,
            isNot(
              anyOf(
                contains('fixture-anthropic'),
                contains('fixture-work'),
                contains('fixture-github'),
                contains('/tmp/ssh-agent'),
                contains('proxy.example'),
              ),
            ),
            reason: 'secrets/knobs/sockets never reach the envp unpassed',
          );
        }
        expect(
          list.where((e) => e.startsWith('CUBE_SANDBOX_')),
          isEmpty,
          reason: 'knobs are read host-side, never forwarded',
        );
      },
    );

    test('empty host + empty policy => empty envp, nothing synthesized', () {
      // EC9/EC4: the base set omits host-absent keys and the builder adds
      // nothing — execve with an empty envp is legal and stays legal.
      expect(
        envp(
          host: const {},
          policy: const EnvPolicy(base: {}),
        ),
        isEmpty,
      );
    });
  });

  group('UT-3/D4: absent vs set-but-empty host variables (EC1, AC2)', () {
    test('an absent pass host var => the key is MISSING, never empty', () {
      final list = envp(
        host: hostEnv,
        policy: const EnvPolicy(
          base: {},
          pass: {
            'API_KEY': 'CUBE214_ABSENT_KEY',
            'GITHUB_TOKEN': 'GITHUB_TOKEN',
          },
        ),
      );
      expect(
        list.where((e) => e.startsWith('API_KEY')),
        isEmpty,
        reason:
            'D4: the winner host var is absent => no such name in the '
            'child (printenv exits 1), NEVER an empty string',
      );
      expect(list, contains('GITHUB_TOKEN=fixture-github'));
    });

    test('a host var set to "" => the key is present and empty', () {
      final list = envp(
        host: hostEnv,
        policy: const EnvPolicy(
          base: {},
          pass: {'CUBE214_EMPTY': 'CUBE214_EMPTY'},
        ),
      );
      expect(
        list,
        contains('CUBE214_EMPTY='),
        reason: 'set-but-empty IS forwarded, as empty (EC1)',
      );
    });
  });

  group('UT-3/AC11: agentRootEnv rides outside the base set', () {
    test('set on the host => forwarded verbatim under its own name', () {
      final list = envp(
        host: hostEnv,
        policy: const EnvPolicy(
          base: {'PATH': '/usr/bin:/bin'},
          agentRootEnv: 'MYAGENT_DIR',
        ),
      );
      expect(list, contains('MYAGENT_DIR=/Users/me/alt'));
    });

    test('unset on the host => the name is absent', () {
      final list = envp(
        host: {'PATH': '/usr/bin:/bin'},
        policy: const EnvPolicy(
          base: {'PATH': '/usr/bin:/bin'},
          agentRootEnv: 'MYAGENT_DIR',
        ),
      );
      expect(
        list.where((e) => e.startsWith('MYAGENT_DIR')),
        isEmpty,
        reason: 'the auto-passed variable exists iff set on the host (AC11)',
      );
    });

    test('EC14: agentRootEnv set to "" is forwarded as set-but-empty', () {
      // The launcher ignores it for the GRANT (runtime.dart:334 trims),
      // but the child receives it as set (D4 set-but-empty rule).
      final list = envp(
        host: {'MYAGENT_DIR': '', 'PATH': '/usr/bin:/bin'},
        policy: const EnvPolicy(
          base: {'PATH': '/usr/bin:/bin'},
          agentRootEnv: 'MYAGENT_DIR',
        ),
      );
      expect(list, contains('MYAGENT_DIR='));
    });

    test('no agentRootEnv => no extra entry', () {
      final list = envp(
        host: hostEnv,
        policy: const EnvPolicy(base: {'PATH': '/usr/bin:/bin'}),
      );
      expect(
        list.where((e) => e.startsWith('MYAGENT_DIR')),
        isEmpty,
        reason: 'hostEnv carries MYAGENT_DIR but no policy names it',
      );
    });
  });

  group('UT-3/AC3: inject replaces, never merges (EC13)', () {
    test('inject TZ replaces the host/base TZ with a SINGLE entry', () {
      final list = envp(
        host: hostEnv,
        policy: const EnvPolicy(base: {'TZ': 'host/TZ'}, inject: {'TZ': 'UTC'}),
      );
      expect(
        list.where((e) => e.startsWith('TZ=')),
        ['TZ=UTC'],
        reason:
            'the inject value REPLACES the base value — one entry, '
            'never two TZ lines',
      );
    });
  });

  group('UT-3/A8: one host name under several sandbox names is a union', () {
    test('every mapped sandbox name is present with the host value', () {
      final list = envp(
        host: hostEnv,
        policy: const EnvPolicy(
          base: {},
          pass: {
            'API_KEY': 'ANTHROPIC_API_KEY',
            'ANTHROPIC_API_KEY': 'ANTHROPIC_API_KEY',
          },
        ),
      );
      // Sorted order: 'ANTHROPIC_API_KEY' precedes 'API_KEY' ('N' < 'P').
      expect(list, [
        'ANTHROPIC_API_KEY=fixture-anthropic',
        'API_KEY=fixture-anthropic',
      ]);
    });
  });
}
