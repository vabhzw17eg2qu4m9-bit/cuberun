# cuberun agent security checklist

Mandatory for every agent/orchestrator working on `cube-sandbox`. These checks come from real defects. An agent performs all applicable checks for each change in `lib/` or `bin/`. Some checks are currently failing; they are merge blockers until fixed or owner-ruled as documented limits.

## Current failures (merge blockers until fixed or owner-ruled)

- **J4** — CRAP `check` reports 16 N/A rows (15 in `lib/src/cli.dart`, 1 in `bin/cube_sandbox.dart`): CLI/bin entry points are not pure functions. Owner exception or refactor pending.
- **J7** — the pre-commit hook is not wired: `core.hooksPath` is unset, so `.githooks/pre-commit` never runs and the CRAP gate is skipped silently when `crap4dart` is absent.
- **J9/R8** — the kernel-proof script is not in the repository; kernel claims rest on external runs, not a repo gate.
- **B11/B12** — env-file/user-profile and `~/.cube-sandbox` ownership/writability are NOT checked: `dart:io` exposes no file uid and the mode bits are unverified (666 env file / 777 dot-dir are accepted). Documented limit; the realpath-based trust boundary is unaffected.
- **A3/A4** — the legacy `environment: null` launch seam still inherits the parent environ (`launch_exit_test`: "no environment: the child environ is untouched"); A4 requires refusal. Pending.
- **A8/A12** — dangerous `inject:` names (`NODE_OPTIONS`, `BASH_ENV`, `GIT_SSH_COMMAND`, `DYLD_*`, …) from a project profile are honored, not refused; impact is limited to the sandboxed program itself. Pending.
- **B6** — the null/unknown source-kind trust verdict lacks a dedicated pin (reviewer-flagged; reproduction pending).

## Process rules

1. **Never merge, push `main`, tag, or release without the owner's explicit signal.** CI green is necessary, not sufficient.
2. **Reproduce a claimed defect before fixing.** No unverified fixes; fabricated/guessed findings are rejected.
3. **One writer per checkout/worktree.** Parallel agents isolated or strictly file-disjoint.
4. **No open-ended probes.** Hard timeouts; kill `claude`/`sandbox-exec`/`expect` orphans; bounded runs.
5. **Loud skips only.** Printed reason + evidence; never silent green.
6. **Issue/PR hygiene.** Assign issue, keep `in progress`, comment owner decisions and security findings.

## A. Child environment

| # | Check | Pass |
|---|---|---|
| A1 | Set `UNRELATED_TOKEN=fixture` on host, launch, print child env | Child has only base + `pass:` + `inject:` |
| A2 | Same for each shape: exec, spawn, `--wait`, probe, preflight | Same result in each shape |
| A3 | Search `lib/`/`bin/` for `Process.start/run/runSync` (with/without `io.`) | Each call has explicit `environment:` map and `includeParentEnvironment: false` **as code, not comment** |
| A4 | Call each launch function with `environment: null` | Refused; does not inherit |
| A5 | `pass:` with absent host variable | Variable does not exist in child |
| A6 | `inject:` with `PATH`, `HOME`, `TMPDIR` | Refused |
| A7 | Same name in two sets, set + manifest, `pass:` + `inject:` | Documented winner; unit test fails when order changed |
| A8 | `inject:` of `DYLD_*`, `LD_*`, `NODE_OPTIONS`, `BASH_ENV`, `PYTHONPATH`, `GIT_*`, proxy, `*_BASE_URL` from untrusted source | Refused |
| A9 | Child PATH has relative entry, `.`, or child-writable folder | Refused or removed |
| A10 | `PWD`, `HOME`, `TMPDIR` in child equal values used for profile | Equal |
| A11 | `inject:` of `PWD`, `USER`, `SHELL`, `TERMINFO*` | Refused |
| A12 | `inject:` of `ENV`, `PYTHONSTARTUP`, `PERL5OPT`, `RUBYOPT`, `SSH_AUTH_SOCK` from untrusted source | Refused |
| A13 | Child PATH empty entry | Refused or removed |
| A14 | `TERMINFO`/`TERMINFO_DIRS` pointing to child-writable folder | Refused |
| A15 | `inject:` value with newline or NUL | Refused |
| A16 | `agentRootEnv` variable source trust | Child receives only from trusted source |

## B. Trust of the source

Sources: project profile, user profile, preset, `--file`, `--use-env <name>`, `--use-env <path>`, inline `--yaml`, stdin.

| # | Check | Pass |
|---|---|---|
| B1 | Project profile with `pass:` | Refused |
| B2 | Project profile with `agentRootEnv` | Ignored |
| B3 | File inside a write grant of the same run, with `pass:` | Refused |
| B4 | Grant from each source: `extraWrite`, `extraWritePrefix`, `CUBE_SANDBOX_EXTRA_WRITE`, HOME, TMPDIR, project folder, agent root, `agentRootEnv` override, `widenToDotParent` | Refused for each |
| B5 | Each override applied before trust verdict | Verdict uses final values |
| B6 | Source = null or unknown | Not trusted |
| B7 | Swap order of two `--use-env` items | Same trust result |
| B8 | Piped stdin with `pass:` | Refused |
| B9 | Grant source includes services, folder groups | Refused for each |
| B10 | `--file`/`--use-env <path>` under write grant | `pass:` refused (exit 2); inject/grants/command still honored |
| B11 | Env file/user profile not owned by current user, or writable by group/others | Known limit — NOT checked (see Current failures) |
| B12 | `~/.cube-sandbox` not owned by current user, or writable by others | Known limit — NOT checked (see Current failures) |

## C. Path spelling

Do each check for the checked file and for each grant.

| # | Spelling | Pass |
|---|---|---|
| C1 | Relative path, `./x` | Same result as absolute |
| C2 | `..` segments, more than path depth | Same result |
| C3 | `//`, `/./`, trailing `/` | Same result |
| C4 | Case variant (`/Proj` vs `/proj`) on APFS | Same result |
| C5 | Unicode NFC and NFD | Same result |
| C6 | `/tmp` vs `/private/tmp` | Same result |
| C7 | Symlink as the file | Real path checked |
| C8 | Symlinked folder mid-path | Each hop checked |
| C9 | Symlink child can re-point | Refused |
| C10 | Hard link to file | Refused, or documented limit with test |
| C11 | Rename ancestor folder under write grant | Refused, or documented limit with test |
| C12 | Missing folder child can create | Refused, or documented limit |
| C13 | File changed between check and open | Open once; check opened file |
| C14 | Relative HOME or TMPDIR | Refused |
| C15 | `/System/Volumes/Data/Users/…`, `/.vol/<dev>/<inode>` | Same result as canonical |
| C16 | `CUBE_SANDBOX_EXTRA_READ`/`_WRITE` relative or `..` | Refused |
| C17 | Write grant typed `/tmp/x` or `/var/x` | Profile has both spellings |
| C18 | `/var` vs `/private/var` | Same result |
| C19 | `/.vol/<dev>/<inode>` | Same result as canonical [K] |
| C20 | Project on second volume, network share, case-sensitive volume | Same result |

## D. Profile text (SBPL)

| # | Check | Pass |
|---|---|---|
| D1 | `"` `\` newline `\r` NUL in each input: cwd, HOME, TMPDIR, extraRead, extraWrite, env knobs, PATH folder, symlink real path | Refused, exit ≠ 0, no profile written |
| D2 | Unit test for each D1 character | Fails when that guard removed |
| D3 | `sbpl <profile> | tail -15` for preset, `extraWrite: ~`, project `extraRead: ~/.cube-sandbox` | Deny rules last lines; 0 allow lines after first deny |
| D4 | Each path in profile | Absolute |
| D5 | Command in folder under HOME (`~/bin`) | No read grant for all HOME, or deny `~/.ssh` and secret folders |
| D5b | Each control character (ESC and others) in a path | Refused |
| D6 | Grant for `/`, `~`, `/Users` | Refused |
| D7 | ESC/control characters in command path | Refused |
| D8 | Seatbelt accepts profile; each rule documented effect [K] | Kernel test |
| D9 | `spec.network` documented effect | Effect or key refused |

## E. Files the tool reads

Files: profiles, env files, `services.yaml`, folder groups, `.sb`, `.src`, `--file` file, `--use-env <path>` file.

| # | Check | Pass |
|---|---|---|
| E1 | Child reads each file, typed path and real path | `Operation not permitted` |
| E2 | Child writes each file, both paths | `Operation not permitted` |
| E3 | Same when file outside `~/.cube-sandbox` | `Operation not permitted` |
| E4 | Env file symlink to target outside | Target denied |
| E5 | Child lists `~/.cube-sandbox` and `<proj>/.cube-sandbox` | `Operation not permitted` |
| E6 | Cache folder is a symlink | Refused |
| E7 | Child reads/writes tool-read files, typed+real [K] | `Operation not permitted` |
| E8 | Config reads use open-once | `grep readAsString lib/`: manifest/env open-once |

## F. Fail closed

| # | Check | Pass |
|---|---|---|
| F1 | Malformed profile, env file, flag | Exit ≠ 0, nothing runs |
| F2 | Unknown flag on each verb: launch, show, sbpl, new, list, clean, probe | Refused |
| F3 | Backend path | Absolute; no PATH lookup |
| F4 | Preflight fails | Nothing runs |
| F5 | Each exception type | Contract exit code, no stack trace (test: non-UTF-8 stdin) |
| F6 | `--help`/`--version` after `--` or in tail | Go to child, not tool |
| F7 | Repeated `--file`/`--yaml`, extra positional | Refused |
| F8 | Unknown flag/extra positional on `init` | Refused |
| F9 | sandbox-exec absent/changed | Refused; no run without sandbox |
| F10 | Launch inside another sandbox | Refused clear error |
| F11 | Launch as root/sudo | Refused |
| F12 | cwd `/`, HOME, parent dot-dir, deleted | Refused |
| F13 | Not macOS | Refused |

## G. Secret values

| # | Check | Pass |
|---|---|---|
| G1 | Run each verb with fixture values in `inject:` and host variables | 0 fixture matches in stdout/stderr |
| G2 | Search `.sb`, `.src`, spawn log, banner | 0 matches |
| G3 | 10 malformed env files/manifests | 0 matches in error text |
| G4 | Value on wrong side of `pass:` | Not echoed |
| G5 | Secret as argument of launched command | Not in spawn log |
| G6 | `.src` content, description, file stem, folder name with ESC bytes | Printed without control bytes |
| G7 | Backend stderr in preflight error | No env values |
| G8 | Secret-shaped names decision in show/sbpl/CI logs | Written, then tested |
| G9 | Repository/fixtures/docs/CI logs | No real secret (secret scan) |

## H. Other channels

| # | Check | Pass |
|---|---|---|
| H1 | Child reads parent/other process env via `sysctl(KERN_PROCARGS2)` and `ps` | No secret found, or documented limit; positive control |
| H2 | Child in one sandbox reads child in second sandbox env | Same |

## I. Tests

| # | Check | Pass |
|---|---|---|
| I1 | Remove/invert each guard in scratch copy | A unit test fails |
| I2 | Each kernel test | Asserts `Operation not permitted` + positive control |
| I3 | Each negative arm | Reachable on real host |
| I4 | Skips | Loud; no security test skipped on merge host |
| I5 | Fix for one input | Negative test for each sibling input of same class |
| I6 | String interpolation in tests (`$dir/x` with Directory, `$fn()`) | None |
| I7 | Known limit | Test fails when limit changes |

## J. Gates

| # | Check | Pass |
|---|---|---|
| J1 | `dart format --set-exit-if-changed .` | Clean |
| J2 | `dart analyze --fatal-infos` | Clean |
| J3 | `dart test --exclude-tags integration` | 0 failed, 0 skipped |
| J4 | CRAP | Max below threshold, **0 N/A** |
| J5 | Integration suite on real macOS host | Passed, 0 security skips |
| J6 | Kernel proof script | No unexpected `LEAK`; known inherent limits documented/pinned and owner-ruled |
| J7 | Pre-commit hook | Wired (`core.hooksPath`); fails when a tool is absent |
| J8 | CI | Green on exact head |
| J9 | Kernel proof script in repository | Prints no LEAK (known limits owner-ruled) |
| J10 | Pre-commit hook code-vs-comment | Matches code not comments; all call shapes |

## K. Docs

| # | Check | Pass |
|---|---|---|
| K1 | Search docs, `agents_md.dart`, `_usage`, code comments for "impossible", "invisible", "can never", "under every grant", "unconditionally" | 0 matches |
| K2 | Each limit a test pins | Written in README, docs/config.md, GOAL, SKILL, agents_md.dart |
| K3 | Each behaviour statement | Agrees with code and issue |
| K4 | Kernel statement without kernel test | Marked "not proven" |
| K5 | Open channels section N | Documented as limit |

## L. Project profile (untrusted)

| # | Check | Pass |
|---|---|---|
| L1 | Project profile with `extraWrite: ~`, `agentRoot: ~`, `widenToDotParent`, or grant to secret folder | Refused |
| L2 | Project profile same name as preset/user profile | Loud warning; banner shows source and command |
| L3 | Project profile changes command | Banner shows command |
| L4 | `--file`/`--use-env <path>` file under write grant | `pass:` refused (exit 2); inject/grants/command still honored |
| L5 | Profile name `../x`, absolute, leading `-` | Refused |
| L6 | File stem from `--file` | Validated as name |
| L7 | `inject:` in project profile | Literals honored (no host read); `pass:` refused |

## M. Secret locations and parent grants

| # | Check | Pass |
|---|---|---|
| M1 | Grant covering parent (`~`, `/Users/<u>`, `~/Library`) | Profile denies `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.netrc`, `~/.config/gh`, `~/Library/Keychains`, browser profiles |
| M2 | Persistence places `~/.zshrc`, `~/.bashrc`, `~/.profile`, `~/Library/LaunchAgents`, `~/bin`, PATH folders | Same denies/limits |
| M3 | Command in `~/bin`, `~/.cargo/bin`, `~/.local/bin`, `~/go/bin` | Read grant is command folder only |
| M4 | HOME outside `/Users` | Read denies apply |
| M5 | cube-sandbox binary/install folder (custom too) | Child cannot write |
| M6 | Child reads `/Library/Keychains`, `/private/etc`, `/private/var/run`, other programs' `/private/tmp` | Denied or documented limit |
| M7 | `/tmp/claude*`, `/tmp/cc-socks*` prefixes | Limited to current user or documented limit |
| M8 | TMPDIR not set | No write grant on all `/tmp` |
| M9 | Preset default grants | Listed with reason |
| M10 | Catalog services github/gitlab/nvm/uv | Read-only where stated; no token file write |

## N. Channels left open by `(allow default)`

For each: kernel test showing real result, and a deny rule or documented limit.

| # | Channel | Pass |
|---|---|---|
| N1 | Network in/out, unix sockets (ssh-agent, Docker, tmux, IDE) | Test + deny/limit |
| N2 | `open`, `osascript`, `launchctl`, `security`, `ssh`, `sudo`, `pbpaste`, `defaults`, `screencapture` | Test + deny/limit |
| N3 | Mach services: Keychain, clipboard, AppleEvents, cfprefsd, launchd job submit | Test + deny/limit |
| N4 | Signals/debug attach to other same-user processes | Test + deny/limit |
| N5 | `sysctl`, process info, IOKit, shared memory | Test + deny/limit |
| N6 | POSIX/SysV IPC | Test + deny/limit |
| N7 | Terminal injection TIOCSTI/escape/title/clipboard | Test + deny/limit |
| N8 | Detached process after run | Test + deny/limit |

## O. Persistence after the run

| # | Check | Pass |
|---|---|---|
| O1 | Child writes `.git/hooks`, `.git/config`, `.githooks/`, `justfile`, `Makefile`, `package.json`, `.envrc`, project AGENTS.md/CLAUDE.md | Denied or documented limit + warning |
| O2 | Child writes agent-root settings/hooks (`~/.claude`, `~/.pi`, `~/.omp`, `~/.fah`) | Documented limit |
| O3 | Run 1 plants `.sb`/`.src` | Run 2 rewrites profile, does not use planted file |
| O4 | Time between profile write and sandbox-exec open | File cannot be changed |
| O5 | Fake `sandbox-exec` in writable PATH folder | Not used; backend `/usr/bin/sandbox-exec` only |
| O6 | Run 1 writes project profile for run 2 | Items L1-L6 hold |

## P. Files the tool writes

| # | Check | Pass |
|---|---|---|
| P1 | `.cube-sandbox`, cache, `.sb.tmp.<pid>`, `.src`, `.gitignore`, scaffold, AGENTS.md, spawn log as symlink | Refused |
| P2 | Each file | Exclusive create, mode 0600 (folders 0700) |
| P3 | `CUBE_SANDBOX_SPAWN_LOG` in child-writable folder | Refused |
| P4 | `clean` with symlinked cache folder | Deletes nothing outside |
| P5 | `probe` after error | Leaves no file in HOME/project |
| P6 | Probe fixture names in HOME | Not fixed, or exclusive create |
| P7 | Two concurrent launches same project | Each own correct profile |
| P8 | Disk full/read-only project | Nothing runs |
| P9 | `~/.cube-sandbox/AGENTS.md` content | Matches agents_md.dart; different file not trusted |

## Q. Processes and parsing

| # | Check | Pass |
|---|---|---|
| Q1 | Command with leading `-` | Does not go to sandbox-exec option parser (use `--`) |
| Q2 | Preflight/probe children | Timeout |
| Q3 | Under `--wait`: SIGTERM/SIGHUP | Stop child; no orphan |
| Q4 | Tool open file descriptors | Not inherited by child |
| Q5 | YAML large alias tree, deep nesting, 100 MB | Refused with limit |
| Q6 | FIFO/device as profile file | Refused, no hang |
| Q7 | Non-UTF-8 profile/env file | Refused, not replaced silently |
| Q8 | `inject:` value `010`, `yes`, `1e3` | Refused or kept as written |
| Q9 | Duplicate key, unknown key, multi-document, `<<` merge | Refused |
| Q10 | Tail arguments before profile path | Refused |
| Q11 | `open_once.dart` stat offsets | Tested arm64/x86_64/supported macOS |
| Q12 | claude-desktop `--no-sandbox` | Documented limit with reason |
| Q13 | Wrong apiVersion/kind | Refused |
| Q14 | `inject:` value null | Refused or kept as written |
| Q15 | Folder as config file | Refused, no hang |

## R. CI, dependencies, release

| # | Check | Pass |
|---|---|---|
| R1 | Each action pinned by SHA | Yes |
| R2 | No job with write token runs PR code | Yes |
| R3 | `dart pub get --enforce-lockfile`; crap4dart/npm/Dart SDK pinned | Yes |
| R4 | No `pull_request_target`; `persist-credentials: false` | Yes |
| R5 | No unused dependency (`args` unused now) | Yes |
| R6 | `install.sh`: missing/wrong checksum stops install; token not sent to override URL; checksum signature/second origin | Yes |
| R7 | Release binary signed/notarized; quarantine not removed | Yes |
| R8 | Kernel proof script in repository | Yes |
| R9 | Integration tests write token | No write token |
| R10 | Branch protection on main | Merge only owner signal |

## Questions for each new input, flag, or config source

1. Can the launched program read or write it?
2. Can a file in the project folder set it?
3. Does it go into the profile text?
4. Does it go into a trust compare? In canonical form?
5. Does it go into any output?
6. Does it change the command, the backend, or the child environment?

## Known inherent limits (document + pin, do not over-promise)

- Hardlink alias read/write and ancestor rename can bypass path-based dot-dir denies unless child-side link creation is refused; host-side pre-created links/rename remain limits.
- Same-user non-platform process env read via `sysctl(KERN_PROCARGS2)` can be open; default shapes leave no resident launcher, `--wait`/probe resident launcher is a limit.
- `inject:` values are plain text on disk.
- Secrets must not be in a project profile.