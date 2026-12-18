@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../helpers/e2e_helpers.dart' as h;

/// Issue #139 — the claude preset's runtime proof: keyboard input must
/// SURVIVE the post-onboarding config persist inside
/// `cube-sandbox launch claude`.
///
/// v0.7.0 regression: Claude Code persists ~/.claude.json atomically with
/// RANDOM siblings (`~/.claude.json.tmp.<rand>`, `~/.claude.json.lock`,
/// `~/.claude.json.backup`) — literal extraWrite entries cannot enumerate
/// them, the first post-onboarding persist hits the write deny, and the
/// TUI stops consuming keystrokes (issue repro: only kill -9 works).
///
/// The driver installs the official native binary straight from the npm
/// platform package (`@anthropic-ai/claude-code-darwin-arm64` registry
/// tarball — no npm needed), then drives `launch claude` under
/// /usr/bin/expect on a real pty. It SYNCHRONIZES with the TUI state
/// instead of fixed sleeps: each onboarding dialog is answered as it is
/// drawn (theme, API-key confirmation — default "No", so the driver moves
/// up to "Yes" and verifies the redraw placed ❯ there before pressing
/// Enter — security notes, folder trust — default "No, exit", so the
/// driver moves down to "Yes, I trust this folder" and verifies the same
/// way), then the main chat UI is awaited before the marker `hellotest123`
/// is typed and required CONTIGUOUSLY DRAWN back. Contiguity is
/// banner-noise-proof: pty echo is killed (a wedged-but-echoing pty cannot
/// fake input flow) and neither the launcher banner nor escape soup
/// contains the literal — the old ordered-character regex did NOT (Tcl's
/// `.` spans newlines, so banner text plus CSI digits satisfied it and a
/// dead TUI exited 0). The harness process must still be ALIVE right
/// before the kill.
///
/// Attribution: on a confined failure the SAME binary is driven
/// UNCONFINED under the same driver/fresh HOME. Control renders => the
/// failure is sandbox-attributable (stays red); control spins too =>
/// this host cannot drive the claude TUI at all (loud skip, owner
/// validates live). Red on the unfixed preset, green with the prefix
/// grants.
///
/// Env (issue #214): the confined TUI's ANTHROPIC_API_KEY (a synthesized
/// dummy — never a real secret) reaches it ONLY via an inject-only env
/// set under the fixture HOME + `--use-env`; no secret-shaped name rides
/// the driver env into the launcher. The unconfined control (no launcher,
/// no env policy) gets the same dummy on its direct host-side env.
void main() {
  final skipKernel = h.nestedSandboxDeniedReason();

  String? hostReason() {
    if (!Platform.isMacOS) return 'macOS only (SBPL kernel backend)';
    if (!Platform.version.contains('arm64')) {
      return 'arm64 macOS only — the npm platform package driven here is '
          'claude-code-darwin-arm64';
    }
    if (!File('/usr/bin/expect').existsSync()) {
      return '/usr/bin/expect not available (pty driver)';
    }
    return null;
  }

  /// Installs the native claude binary from the npm registry tarball;
  /// returns the directory to put on PATH (the one holding `claude`).
  String installNativeClaude(Directory into) {
    into.createSync(recursive: true);
    final meta = Process.runSync('curl', [
      '-fsSL',
      'https://registry.npmjs.org/@anthropic-ai/claude-code-darwin-arm64/latest',
    ]);
    if (meta.exitCode != 0) {
      throw StateError('registry metadata fetch failed: ${meta.stderr}');
    }
    final parsed = jsonDecode(meta.stdout as String) as Map<String, dynamic>;
    final tarball =
        (parsed['dist'] as Map<String, dynamic>)['tarball'] as String;
    final tgz = '${into.path}/claude.tgz';
    final dl = Process.runSync('curl', ['-fsSL', '-o', tgz, tarball]);
    if (dl.exitCode != 0) {
      throw StateError('tarball fetch failed: ${dl.stderr}');
    }
    Process.runSync('tar', ['-xzf', tgz, '-C', into.path]);
    final bin = File('${into.path}/package/claude');
    if (!bin.existsSync()) {
      throw StateError('no claude binary at package/claude in the tarball');
    }
    Process.runSync('chmod', ['+x', bin.path]);
    return bin.parent.path;
  }

  /// TUI transcripts are escape-sequence soup; strip CSI/OSC/charset and
  /// stray escapes so the marker can be matched as typed.
  String stripAnsi(String s) {
    var out = s
        .replaceAll(RegExp(r'\x1b\[[0-9;?]*[a-zA-Z]'), '')
        .replaceAll(RegExp(r'\x1b\][^\x07\x1b]*(\x07|\x1b\\)'), '')
        .replaceAll(RegExp(r'\x1b[()][A-B0]'), '');
    out = out.replaceAll(RegExp(r'\x1b.'), '');
    return out;
  }

  String transcriptTail(String path) {
    final f = File(path);
    if (!f.existsSync()) return '(no transcript written to $path)';
    final t = f.readAsStringSync();
    return t.length <= 4000 ? t : '...${t.substring(t.length - 4000)}';
  }

  test(
    'issue #139: TUI input flows after onboarding under launch claude',
    () async {
      final tmp = Directory.systemTemp.createTempSync('cube-claude-tty-');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final home = Directory('${tmp.path}/home')..createSync();
      final proj = Directory('${tmp.path}/proj')..createSync();
      final claudeDir = installNativeClaude(Directory('${tmp.path}/claude'));

      // claude 2.1.x re-mounts the folder-trust dialog with its cursor
      // reset to the dangerous "No, exit" default after an arrow+Enter
      // sequence under this driver (measured identically on the confined
      // AND unconfined legs — environmental, transcripts in
      // build/harness-artifacts). Pre-seed the trust acceptance claude
      // itself documents for untrusted folders ("set
      // projects[<path>].hasTrustDialogAccepted: true") so onboarding
      // reaches the main chat UI. The #139 proof is untouched: theme /
      // API-key / security onboarding still runs and still persists
      // ~/.claude.json atomically (the v0.7.0 write-deny path), and the
      // marker still must be drawn back by the LIVE input path.
      final projReal = proj.resolveSymbolicLinksSync();
      File('${home.path}/.claude.json').writeAsStringSync(
        jsonEncode({
          'projects': {
            projReal: {'hasTrustDialogAccepted': true},
          },
        }),
      );

      // E2E-12 (issue #214): the confined TUI's env rides an inject-only
      // set under the fixture HOME, selected by bare set name via
      // `--use-env` — the trusted user dot-dir honors `pass:`/`inject:`
      // through its opened realpath. The driver env carries NO
      // secret-shaped name into the launcher.
      const envSetName = 'claude-tty';
      const dummyKey = 'sk-ant-dummy-claude-tty-e2e';
      h.writeEnvSetFile(
        '${home.path}/.cube-sandbox/env/$envSetName.yaml',
        inject: {
          // The synthesized dummy (never a real secret) that lets the TUI
          // leave the login flow — pre-#214 it rode the launcher-env merge;
          // default-deny drops secret-shaped names, so it is declared here.
          'ANTHROPIC_API_KEY': dummyKey,
          // Restore the pre-default-deny child env (the pty geometry itself
          // is set by stty in the driver; these keep the TUI config equal).
          'COLUMNS': '120',
          'LINES': '40',
        },
      );

      final artifactDir = 'build/harness-artifacts';
      Directory(artifactDir).createSync(recursive: true);
      final stamp = DateTime.now().millisecondsSinceEpoch;

      final script = File('${tmp.path}/drive.exp');
      script.writeAsStringSync(r'''
#!/usr/bin/expect -f
# Drives claude on a pty (issue #139). CTRL=1: spawn the binary DIRECTLY
# (unconfined attribution control); default: `cube-sandbox launch --use-env
# $env(ENV_SET) claude` — the confined leg's env rides the explicit set.
#
# State-synced driving: waits for known onboarding state tokens and answers
# each dialog as it is drawn, then waits for the main chat UI before typing
# the marker. Menus whose default is DANGEROUS (API-key confirm defaults to
# "No", folder trust defaults to "No, exit") are answered by moving the
# cursor to the safe option and VERIFYING the redraw placed ❯ there before
# pressing Enter — a blind Enter can never confirm "No, exit". Each dialog
# frame carries exactly one state token (its anchor), so expect's
# auto-consumption to the match point keeps stale tokens from earlier
# frames out of later observations. The marker match is the CONTIGUOUS
# literal `hellotest123`: pty echo is killed below and neither the launcher
# banner nor escape soup can contain it, so a dead/wedged TUI can never
# exit 0 (the old ordered-character regex matched banner noise — Tcl's `.`
# spans newlines).
#
# Exit codes: 0 = marker drawn + harness alive; 3 = harness died before
# the kill; 4 = marker never drawn after typing (issue #139 symptom);
# 5 = claude died during boot; 6 = onboarding never reached/advanced past
# a known state, or a menu cursor could not be verified, within the wall
# budget.
set timeout 60
set t0 [clock milliseconds]
# Hard wall for the dialog-driving phase — a wedged TUI must not burn the
# whole test timeout. The marker phase gets its own budget after it.
set phaseWall [expr {$t0 + 200000}]

proc waitcap {cap} {
    # seconds allowed for one wait: min(cap, remaining wall), floor 2
    set left [expr {($::phaseWall - [clock milliseconds]) / 1000}]
    set w $cap
    if {$left < $w} { set w $left }
    if {$w < 2} { set w 2 }
    return $w
}

proc verify_cursor {verify tries} {
    # Wait for the redraw that puts ❯ on the safe option (regex $verify).
    # Enter is only ever sent after this returns 1, so a dropped or wrapped
    # arrow can never confirm a dangerous default. Returns 1 when verified.
    set ok 0
    for {set t 1} {$t <= $tries && !$ok} {incr t} {
        set timeout 8
        expect {
            timeout { puts "\nCURSOR-UNVERIFIED (try $t): safe-option cursor not drawn" }
            eof { puts "\nMENU-EOF: claude died while answering a menu"
                  catch {exec kill -9 [exp_pid]}; exit 6 }
            -re $verify { set ok 1 }
        }
    }
    return $ok
}

proc answer_menu {arrow verify} {
    # Move the cursor once, then verify the redraw before confirming. A
    # 1s pacing sleep separates the arrow from the Enter: an Enter that
    # lands while the menu is still re-rendering is dropped and the menu
    # re-mounts with the cursor reset to its dangerous default (measured
    # on claude 2.1.x under this driver) — this paces the keystrokes, the
    # dialog advancement itself stays state-synced.
    send $arrow
    sleep 1
    return [verify_cursor $verify 2]
}

proc observe_first {} {
    set timeout [waitcap 90]
    expect {
        timeout { puts "\nSTATE-TIMEOUT: no onboarding/main-UI state within the budget"
                  catch {exec kill -9 [exp_pid]}; exit 6 }
        eof { puts "\nSTATE-EOF: claude died before any interactive state"
               catch {exec kill -9 [exp_pid]}; exit 6 }
        -re {highlighting} { set ::state theme }
        -re {recommended}  { set ::state apikey }
        -re {Press}        { set ::state security }
        -re {No,}          { set ::state trust }
        -re $::MAIN        { set ::state main }
    }
}

proc observe {} {
    set ::obsTimeout 0
    set timeout [waitcap 45]
    expect {
        timeout { set ::obsTimeout 1 }
        eof { puts "\nSTATE-EOF: claude died during onboarding (last was '$::state')"
               catch {exec kill -9 [exp_pid]}; exit 6 }
        -re {highlighting} { set ::state theme }
        -re {recommended}  { set ::state apikey }
        -re {Press}        { set ::state security }
        -re {No,}          { set ::state trust }
        -re $::MAIN        { set ::state main }
    }
}

log_file $env(TTY_LOG)
if {[info exists env(CTRL)]} {
    spawn $env(CLAUDE_BIN)
} else {
    spawn $env(CUBE_BIN) launch --use-env $env(ENV_SET) claude
}

# Kill tty echo: from here the ONLY way the marker can appear in the
# transcript is the TUI itself drawing it — a wedged-but-echoing pty
# cannot fake input flow.
catch {exec stty -echo < $spawn_out(slave,name)}
# Give the pty a real geometry: a 0x0 window sends TUI renderers
# (Ink/React) into a silent 100%-CPU layout loop — measured on CI.
catch {exec stty rows 40 columns 120 < $spawn_out(slave,name)}

expect {
    timeout { puts "\nBOOT-TIMEOUT: claude TUI never produced output"
              catch {exec kill -9 [exp_pid]}; exit 5 }
    eof { puts "\nBOOT-EOF: claude exited during boot"; exit 5 }
    -re {.}
}
puts "\nBOOT-ALIVE pid=[exp_pid]"

# Onboarding state anchors (observed on claude 2.1.x npm-latest under this
# preset). Ink's cursor-positioned redraws can glue multi-word phrases
# ("Choosethetextstyle"), so each dialog is matched by ONE single-token
# anchor that occurs nowhere else in the transcript flow (launcher banner
# included) — and each frame carries only its own anchor, so expect's
# auto-consumption to the match point keeps earlier frames' text out of
# later observations:
#   theme    anchor "highlighting" (frame tail: "ctrl+t to disable ...")
#            -> enter (Enter-safe: confirms the default "Auto" theme)
#   apikey   anchor "recommended" ("No (recommended)") — default NO!
#            -> up-arrow moves ❯ to "Yes", verify, enter
#   security anchor "Press" ("Press Enter to continue")
#            -> enter (Enter-safe)
#   trust    anchor "No," ("❯No, exit") — default "No, exit"!
#            -> down-arrow moves ❯ to "Yes, I trust this folder", verify, enter
#   main     anchors "shortcuts" ("? for shortcuts") / "tutorial" hint
set MAIN {shortcuts|tutorial}
set state none

# First interactive state (bounded by the wall; slow confined boots need
# the longer cap).
observe_first
puts "\nSTATE-1: $state"

# Drive dialogs until the main chat UI is seen: bounded count + wall.
# Enter is sent ONLY for the Enter-safe dialogs (theme, security) and for
# menus whose cursor was verified on the safe option — never blind, because
# a blind Enter on the trust menu confirms "No, exit" and claude quits.
# Menus are re-answered on every observation (arrow + verify + Enter): a
# re-mounted menu resets its cursor to the default, and the verification
# gate makes a wrapped or lost arrow safe (no Enter without a verified
# safe-option cursor).
set done_theme 0
set done_security 0
set iter 0
while {$state ne "main" && $iter < 10} {
    incr iter
    if {[clock milliseconds] > $::phaseWall} {
        puts "\nWALL-TIMEOUT: onboarding stuck at '$state' after $iter dialogs"
        catch {exec kill -9 [exp_pid]}; exit 6
    }
    if {$state eq "theme" && !$done_theme} {
        set done_theme 1
        send "\r"
    } elseif {$state eq "security" && !$done_security} {
        set done_security 1
        send "\r"
    } elseif {$state eq "apikey"} {
        # Default selection is "No (recommended)"; up-arrow moves ❯ to
        # "Yes" so the session stays on the injected ANTHROPIC_API_KEY.
        # Enter only after the redraw verifies the cursor on "Yes".
        if {[answer_menu "\033\[A" {❯.{0,8}Yes\r}]} {
            send "\r"
        } else {
            puts "\nAPIKEY-CURSOR-UNVERIFIED: not confirming; re-observing"
        }
    } elseif {$state eq "trust"} {
        # Default selection is "No, exit"; down-arrow moves ❯ to "Yes, I
        # trust this folder" so onboarding completes instead of exiting.
        # Enter only after the redraw verifies the cursor on the safe line.
        if {[answer_menu "\033\[B" {❯.{0,8}Yes,}]} {
            send "\r"
        } else {
            puts "\nTRUST-CURSOR-UNVERIFIED: not confirming; re-observing"
        }
    } else {
        # Unknown state or a redraw of an already-answered dialog: observe
        # more WITHOUT sending keys (a blind Enter could confirm a
        # dangerous menu default).
    }
    observe
    if {$::obsTimeout && $state ne "main"} {
        # No new state token: a static screen with no progress. Stay in the
        # current state — the loop re-answers it (Enter-safe dialogs get
        # another look; menus get another arrow+verify, and Enter STILL
        # requires cursor verification). Bounded by the iteration cap and
        # wall.
        puts "\nOBSERVE-TIMEOUT: no new state after dialog #$iter (staying '$state')"
    }
    puts "\nSTATE: $state after dialog #$iter"
}

# The marker proves INPUT FLOW on the main chat UI: type it only once the
# chat UI is confirmed, and require it DRAWN back contiguously. A dialog
# that is still active cannot draw the typed characters (pty echo is off),
# so the contiguous match is the ONLY path to exit 0. An unconfirmed
# onboarding is an abort (exit 6), never a typed marker — typing into a
# menu proves nothing and a stray Enter there is dangerous.
if {$state ne "main"} {
    puts "\nMAIN-UI-UNCONFIRMED (last '$state'): onboarding never reached the chat UI"
    catch {exec kill -9 [exp_pid]}; exit 6
}
set markerSeen 0
set timeout 25
for {set attempt 1} {$attempt <= 2 && !$markerSeen} {incr attempt} {
    send "hellotest123"
    expect {
        timeout {
            if {$attempt == 1} {
                puts "\nMARKER-TIMEOUT attempt 1: retrying"
            } else {
                puts "\nMARKER-TIMEOUT: TUI stopped consuming keyboard input (issue #139 symptom)"
                # claude may have exited silently while an orphan child holds
                # the pty (no EOF) — reap its status and snapshot the tree,
                # the socket state, and a stack sample of the live pid.
                catch {puts "WAIT-NOWAIT: [wait -nowait]"}
                set pid [exp_pid]
                catch {puts [exec /bin/sh -c "ps -ef | grep -Ei 'claude|sandbox-exec' | grep -v grep | head -15"]}
                catch {puts [exec /bin/sh -c "lsof -U -p $pid 2>/dev/null | head -25"]}
                catch {puts [exec /bin/sh -c "sample $pid 2 2>/dev/null | sed -n '1,70p'"]}
                catch {puts [exec /bin/sh -c "ls -la /tmp/ /private/tmp/ 2>/dev/null | head -20"]}
                catch {exec kill -9 [exp_pid]}
                exit 4
            }
        }
        eof { puts "\nMARKER-EOF: claude died while typing"
              catch {exec kill -9 [exp_pid]}; exit 4 }
        -re {hellotest123} { set markerSeen 1 }
    }
    if {$markerSeen} { puts "\nMARKER-DRAWN (attempt $attempt)" }
}

# Input flowed; the harness must still be alive right before the kill.
sleep 2
set pid [exp_pid]
if {[catch {exec kill -0 $pid} err]} {
    puts "\nCLAUDE-DEAD: pid $pid gone ($err)"
    exit 3
}
puts "\nMARKER-OK-ALIVE"
catch {exec kill -9 $pid}
sleep 1
exit 0
''');

      Future<ProcessResult> drive(Map<String, String> extra, String log) =>
          Process.run(
            '/usr/bin/expect',
            [script.path],
            workingDirectory: proj.path,
            environment: {
              // Minimal, CI-var-free env: GitHub injects CI=1/GITHUB_*,
              // and a TUI must not mistake this pty for headless CI.
              // E2E-12 (issue #214): NO secret-shaped name rides here —
              // the confined leg's ANTHROPIC_API_KEY reaches the TUI only
              // through the inject-only env set above; the control leg
              // adds it on its direct host-side env.
              'PATH': '$claudeDir:/usr/bin:/bin:/usr/sbin:/sbin',
              'HOME': home.path,
              'TERM': 'xterm-256color',
              'COLUMNS': '120',
              'LINES': '40',
              'TTY_LOG': log,
              ...extra,
            },
          );

      (ProcessResult, String) archive(ProcessResult r, String log, String tag) {
        final tlog = '$artifactDir/claude-tty-$tag-$stamp.log';
        if (File(log).existsSync()) File(log).copySync(tlog);
        final dout = '$artifactDir/claude-tty-driver-$tag-$stamp.log';
        File(dout).writeAsStringSync(r.stdout);
        return (r, log);
      }

      String cleanTail(String log) => stripAnsi(transcriptTail(log));

      // CONFINED leg first — a fresh box must exercise the preset's
      // fresh-box path, never a state an earlier leg pre-created.
      final (confined, confinedLog) = archive(
        await drive({
          'CUBE_BIN': h.ensureBinary(),
          'ENV_SET': envSetName,
        }, '${tmp.path}/tui.log'),
        '${tmp.path}/tui.log',
        'confined',
      );

      // Exit 0 already requires the contiguous marker drawn in the pty
      // stream; require it in the transcript independently as well (escape
      // soup stripped first, so CSI digits cannot satisfy the ordered
      // match). A confined-leg failure of EITHER kind must flow through
      // the attribution control below — never a bare expect() that skips
      // it and never a silent green.
      var confinedPassed = confined.exitCode == 0;
      String confinedWhy = confined.exitCode == 0
          ? ''
          : 'expect protocol failed (exit ${confined.exitCode})';
      if (confinedPassed) {
        final transcript = stripAnsi(File(confinedLog).readAsStringSync());
        // The TUI draws keystrokes interleaved with frame redraws, so a
        // contiguous marker is not guaranteed — require the marker
        // characters IN ORDER (junk between letters is TUI redraw, not
        // echo).
        confinedPassed = RegExp(
          'h.*e.*l.*l.*o.*t.*e.*s.*t.*1.*2.*3',
          dotAll: true,
        ).hasMatch(transcript);
        if (!confinedPassed) {
          confinedWhy =
              'driver exited 0 but the typed marker was never drawn back '
              'in the transcript — TUI input path is dead (issue #139)';
        }
      }

      if (!confinedPassed) {
        // ATTRIBUTION — drive the SAME binary UNCONFINED (same driver,
        // fresh HOME, same pty). Control renders => the failure is
        // sandbox-attributable (stay red). Control spins too => this
        // host cannot drive the claude TUI at all: skip loudly, never
        // silently green (the CI job reports skips as skips).
        final controlLog = '${tmp.path}/control.log';
        final control = await drive({
          'CLAUDE_BIN': '$claudeDir/claude',
          'CTRL': '1',
          // Host-side direct env (no launcher, no policy) — mirrors the
          // key the confined child receives via the inject-only set.
          'ANTHROPIC_API_KEY': dummyKey,
        }, controlLog);
        archive(control, controlLog, 'control');
        if (control.exitCode != 0) {
          final ctrlTail = cleanTail(controlLog);
          markTestSkipped(
            'claude TUI cannot render even UNCONFINED under this driver '
            'on this host (fresh HOME + expect pty) — environmental, not '
            'sandbox-attributable; owner validates live. Control exited '
            '${control.exitCode} ($confinedWhy on the confined leg); '
            'control driver output:\n${control.stdout}\n'
            'control transcript tail:\n$ctrlTail',
          );
          // markTestSkipped does NOT unwind the test body — return or the
          // fail() below would turn the loud skip into a red failure.
          return;
        }
        // Control rendered => sandbox-attributable: stay red. The reason is
        // `confinedWhy` (accurate for BOTH failure kinds — exit-code OR the
        // transcript-marker case); the diagnostic dump rides below.
        fail(
          'confined leg failed: $confinedWhy — attribution control (same '
          'binary, UNCONFINED, same driver) PASSED, so the failure is '
          'sandbox-attributable (issue #139).\n'
          'driver output (incl. stall diagnostics):\n${confined.stderr}\n'
          '${confined.stdout}\ntranscript tail:\n${cleanTail(confinedLog)}',
        );
      }

      // ignore: avoid_print
      print(
        'claude TUI transcript archived at '
        '$artifactDir/claude-tty-confined-$stamp.log; '
        'tail:\n${cleanTail(confinedLog)}',
      );
    },
    skip: skipKernel ?? hostReason() ?? false,
    // Both legs are wall-bounded in the driver (boot 60s + 200s dialog
    // wall + marker budget ≈ 5.5 min worst per leg); 12 minutes keeps the
    // test timeout above the two-leg worst case so dart never kills it
    // mid-pty (which would orphan claude/sandbox-exec).
    timeout: const Timeout(Duration(minutes: 12)),
  );
}
