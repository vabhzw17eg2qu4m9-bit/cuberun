@Tags(['integration'])
library;

import 'dart:io';

import 'package:test/test.dart';

import '../helpers/e2e_helpers.dart' as h;

/// N3 kernel proof — a backslash inside an SBPL quoted literal BREAKS the
/// Seatbelt string parser: `(subpath "/a\")` has its closing quote ESCAPED by
/// the backslash, so the literal never terminates and sandbox-exec refuses the
/// whole profile ("Error reading string", a non-zero exit WITHOUT running the
/// command). A crafted continuation mis-parses into "unbound variable".
///
/// The effect is a BROKEN/MIS-PARSED profile, NOT a proven rule-injection
/// bypass — the kernel fails closed on the malformed literal. The launcher
/// still refuses backslash/control characters at the parse AND emit seams
/// (containsForbiddenPathChar) so it never emits such a profile; this test is
/// the kernel-side evidence for that fail-closed policy, driven directly
/// against sandbox-exec (no launcher, no env policy — default-deny never
/// touches this path). It rides the integration tag and skips LOUDLY when the
/// host denies nested profile application.
void main() {
  final skipKernel = h.nestedSandboxDeniedReason();

  void kernelTest(String name, dynamic Function() body) =>
      test(name, body, skip: skipKernel);

  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cube-sandbox-sbpl-literal-');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  ProcessResult apply(String profilePath) => Process.runSync(
    '/usr/bin/sandbox-exec',
    ['-f', profilePath, '/usr/bin/true'],
  );

  kernelTest(
    'N3 kernel proof: a backslash in an SBPL literal is refused by the '
    'kernel (parse error, not a proven injection)',
    () {
      // Positive control: a clean profile APPLIES (exit 0) — proves
      // sandbox-exec works here, so the hostile refusal below is
      // attributable to the backslash, not the host.
      final clean = '${tmp.path}/clean.sb';
      File(clean).writeAsStringSync(
        '(version 1)\n(allow default)\n(allow file-read* (subpath "/tmp"))\n',
      );
      final ok = apply(clean);
      expect(ok.exitCode, 0, reason: 'the clean profile must apply (control)');

      // The hostile literal: the backslash escapes the closing quote, so the
      // string never terminates — the kernel refuses the profile and never
      // runs the command (non-zero exit).
      final hostile = '${tmp.path}/hostile.sb';
      File(hostile).writeAsStringSync(
        '(version 1)\n(allow default)\n(allow file-read* (subpath "/a\\"))\n',
      );
      final bad = apply(hostile);
      expect(
        bad.exitCode,
        isNot(0),
        reason: 'the kernel must refuse the backslash literal',
      );
      expect(
        '${bad.stderr}',
        contains('string'),
        reason: 'the refusal names the unterminated string',
      );
    },
  );
}
