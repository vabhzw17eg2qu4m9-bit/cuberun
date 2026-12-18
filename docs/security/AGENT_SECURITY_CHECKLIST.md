# cuberun agent security checklist

Mandatory for every agent and orchestrator working on `cube-sandbox`. These rules
come from real defects found in this project. Do not declare work ready without
walking every applicable item.

## 0. Process rules

1. **Never merge, push to `main`, tag, or release without the owner's explicit
   signal.** CI green is necessary, not sufficient.
2. **Do not fix unverified findings.** Every reported defect must be reproduced
   with a minimal fixture before a fix is written. Fabricated or guessed findings
   are rejected, not patched.
3. **One writer per checkout/worktree.** Parallel agents must be isolated or
   strictly file-disjoint; never let two children edit the same cwd.
4. **No open-ended probes.** Kernel/TUI/expect probes need hard timeouts, orphan
   cleanup (`claude`, `sandbox-exec`, `expect`), and bounded runs. A hung probe is
   captured and abandoned, not left running.
5. **Loud skips only.** If a host/dependency cannot run a security leg, skip with a
   printed reason and exact evidence. Never silent green.
6. **Issue/PR hygiene.** Assign the issue, keep `in progress`, and post decision
   comments for owner rulings, security findings, and scope changes.

## 1. Security rules

Each rule comes from a defect that was found in this project.

### R1. Files that the tool reads are closed to the launched program where the profile denies them.

Applies to profiles, env files, `services.yaml`, folder groups, the staged `.sb`
profile, and the `.src` stamp. The dot-dir files (`~/.cube-sandbox`,
`<proj>/.cube-sandbox`) are denied read AND write on the path as typed and on the
real path, and the carve-out holds under every grant. The dot-dir config files
(`services.yaml`, folder groups, the `.src` stamp) are closed to the child by
these denies; they carry no trust verdict and are NOT required to be read
through open-once — open-once (R6, issue #214 AC16) pins the manifest and env
files, where the opened bytes and realpath decide the trust verdict. A file
given by `--file` or
`--use-env <path>` that lies UNDER a write grant is NOT closed: the confined child
can read it via that grant. The trust refusal stops `pass:`/`agentRootEnv`
escalation from an untrusted source; it does not make the source's bytes
unreadable (`inject:` literals in it are plain text on disk). State that limit;
do not promise a granted file is unreadable.

### R2. The child environment is an allow-list.

The child gets the base set, `pass:`, `inject:`, and nothing else. Every process
start has an explicit map and `includeParentEnvironment: false`. The exec shape uses
`execve` with an explicit envp. No parameter has a default that means "inherit".

### R3. Deny rules are the last rules of the profile.

No allow rule from any source comes after them. A new grant source goes into the
sorted block, never after the denies.

### R4. No raw string goes into the profile text.

One guard at the emitter rejects `"`, newline, and NUL in each path. This includes
the current folder, HOME, TMPDIR, and real paths of symlinks.

### R5. Everything that the project folder controls is untrusted.

Untrusted: project profiles, symlinks, folder names, tracked files, the name of the
current folder. An untrusted source cannot use `pass:` or `agentRootEnv`, and cannot
grant access to a place that holds secrets.

### R6. Trust is decided on the opened file.

Make each path absolute before a check. Open the file one time, and use the real
path of the opened file. Check the path as typed and the real path.

### R7. Fail closed.

On an error, the tool exits with a non-zero code and nothing runs. No default means
"trusted" (null is not trusted). The backend path is absolute.

### R8. No secret value in any output.

Applies to errors, show, sbpl, probe, the banner, the stamp, the spawn log, and the
profile text. Names only.

### R9. A statement about the kernel needs a kernel test.

A rule for Seatbelt is not "done" from reading. It needs a test on a real host with
a positive control. Without that test, the statement is "not proven" in the code,
the docs, and the PR.

### R10. A security test must be able to fail.

It asserts the text `Operation not permitted`, not only a non-zero exit. It fails
when the protection is absent. It does not skip. Each rule has a unit test that fails
when the rule is changed.

### R11. Docs state limits and do not promise.

Do not use "impossible", "invisible", or "can never". State the known limits:

- a confined child can read the environment of other non-platform processes of the
  same user;
- `inject:` values are plain text on disk;
- secrets must not be in a project profile.

## 2. Threat model before code

For any change touching sandbox profiles, env forwarding, trust, staging, or the
launcher, write down the escape channels first. At minimum:

- file read/write grants (`extraRead`, `extraWrite`, `extraWritePrefix`, HOME,
  TMPDIR, project dir, agent root);
- dot-dirs (`~/.cube-sandbox`, `<proj>/.cube-sandbox`) read and write;
- symlinks, hardlinks, ancestor renames, missing-dir creation;
- manifest/env-file source trust (project, user, `--file`, stdin, inline yaml);
- relative paths, `..` climbs, symlink-out-of-grant, open-once TOCTOU;
- child env inheritance (`exec`, spawn-and-exit, `--wait`, probe, preflight);
- cross-process reads (`sysctl(KERN_PROCARGS2)`, `ps eww`);
- secret leakage into SBPL text, `key10`, `.src` stamp, spawn log, listings,
  warnings, and archived transcripts.

Every channel needs a negative test or a documented, accepted limit.

## 3. Pre-commit checklist (any change touching `lib/`)

1. `dart format --set-exit-if-changed .` and `dart analyze --fatal-infos` are clean.
2. `dart test --exclude-tags integration` has 0 failed and 0 skipped.
3. CRAP: max is below the threshold, and no function shows N/A.
4. `grep -rn "Process\.\(start\|run\)" lib/` — each call has an explicit environment
   and `includeParentEnvironment: false`.
5. `grep -rn "readAsString" lib/` — manifest and env files are read only
   through the open-once function; the remaining bare reads are dot-dir config
   files (`services.yaml`, folder groups, `.src` stamps) — closed to the child
   by the dot-dir denies (R1) and outside the open-once scope (AC16 pins
   manifest/env files only).
6. For a change in `lib/src/sbpl.dart` or in grants: run
   `cube-sandbox sbpl <profile> | tail -12` for a preset, for `extraWrite: ~`, and
   for a project profile with `extraRead: ~/.cube-sandbox`. The deny rules must be
   the last lines.
7. For a new input that goes into the profile text: add a test with `"` in the value.
8. For a new config source or flag: answer two questions in the PR text. Can the
   launched program read or write this file? Can a project file set it?
9. For a new rule: change the rule in a scratch copy and confirm that a unit test
   fails.
10. Run the tool with fixture values and search all output and all created files for
    the fixture string. The result must be 0 matches.

Operational notes (issue #214 audit gap — which items are automated vs manual):

- Item 4 is AUTOMATED by `.githooks/pre-commit`: a process-start env gate that runs
  only when lib/bin Dart sources are staged and fails loudly if any
  `io.Process.start`/`io.Process.run` call site lacks a nearby CONTROLLED
  `includeParentEnvironment:` — the gate accepts `false` or the
  `environment == null` seam and rejects a literal `true` (inheritance). A new
  call site that omits the explicit child env or inherits is blocked until the
  author makes it explicit (R2). The manual grep remains the true gate for the
  explicit `environment:` argument itself.
- Items 5, 6 and 10 remain MANUAL PR steps — they need reviewer judgment or the
  compiled binary, so they are not a safe grep gate:
  - Item 5: run `grep -rn "readAsString" lib/` and confirm every manifest/env-file
    read goes through `openOnceText` (`lib/src/open_once.dart`); a bare
    `readAsString` on a manifest or env path is the defect. The bare reads that
    remain in lib/ (`loadServiceProfiles`, `loadFolderGroups`, `readSourceStamp`)
    are dot-dir config files — closed to the child by the dot-dir denies (R1),
    carrying no trust verdict, and outside AC16's open-once scope (manifest/env
    files only). Do not flag them as defects.
  - Item 6: build the binary (`just build`), then run
    `cube-sandbox sbpl <profile> | tail -12` for a preset, for `extraWrite: ~`, and
    for a project profile with `extraRead: ~/.cube-sandbox`; the deny rules must be
    the last lines.
  - Item 10: run the tool with fixture values and search all output and all created
    files for the fixture string (0 matches). The default-deny e2e suite pins the
    probe-verb output secret scan.

## 4. Pre-merge checklist

1. The integration suite passes on a real macOS host, and no security test is
   skipped.
2. The kernel proof script prints no `LEAK` line.
3. Each "plausible" item in the review is closed by a test or is written in the docs
   as a known limit.
4. The issue text and the docs agree with the code.
5. CI analyze/test/integration/build are green on the exact head.
6. Clean-context review and adversarial audit are complete.
7. The owner's explicit merge signal is received.

## 5. Documentation surfaces

When behavior changes, update all operator-facing surfaces in the same change:
`README.md`, `docs/config.md`, `GOAL.md`, `skills/cube-sandbox-config/SKILL.md`,
`lib/src/agents_md.dart` (generated manual), `_usage`, and docs-contract pins. No
surface may keep describing env as inherited or claim a channel is closed when it is
not.