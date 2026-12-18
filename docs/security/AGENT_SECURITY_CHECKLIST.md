# cuberun agent security checklist

Mandatory for every agent/orchestrator working on `cube-sandbox`. These checks come from real defects. An agent performs all applicable checks for each change in `lib/` or `bin/`. Some checks are currently failing; they are merge blockers until fixed or owner-ruled as documented limits.

## Process rules

1. **Never merge, push `main`, tag, or release without the owner's explicit signal.** CI green is necessary, not sufficient.
2. **Reproduce a claimed defect before fixing.** No unverified fixes; fabricated/guessed findings are rejected.
3. **One writer per checkout/worktree.** Parallel agents isolated or strictly file-disjoint.
4. **No open-ended probes.** Hard timeouts; kill `claude`/`sandbox-exec`/`expect` orphans; bounded runs.
5. **Loud skips only.** Printed reason + evidence; never silent green.
6. **Issue/PR hygiene.** Assign issue, keep `in progress`, comment owner decisions and security findings.

## 1. Child environment

1. Host has `UNRELATED_TOKEN=fixture`; launch; print child env → only base + `pass:` + `inject:`.
2. Item 1 for each shape: exec, spawn, `--wait`, probe, preflight.
3. Search `lib/`, `bin/` for `Process.start|run|runSync` (with/without `io.`) and FFI `execve` → explicit env, `includeParentEnvironment: false` as code, not comment.
4. Launch function with `environment: null` → refused.
5. `pass:` with an absent host variable → variable absent in child.
6. `inject:` of `PATH`, `HOME`, `TMPDIR`, `PWD`, `USER`, `SHELL`, `TERMINFO*` → refused.
7. `inject:` of `DYLD_*`, `LD_*`, `NODE_OPTIONS`, `BASH_ENV`, `ENV`, `PYTHONPATH`, `PYTHONSTARTUP`, `PERL5OPT`, `RUBYOPT`, `GIT_*`, `SSH_AUTH_SOCK`, proxy and `*_BASE_URL` names from an untrusted source → refused.
8. Same name in two sets, set + manifest, services.yaml, `pass:` + `inject:` → documented winner.
9. Child PATH with a relative entry, `.`, an empty entry, or a child-writable folder → refused or removed.
10. `PWD`, `HOME`, `TMPDIR` in child = values used for profile.
11. `TERMINFO`, `TERMINFO_DIRS` pointing to a child-writable folder → refused.
12. Value with newline or NUL, in `inject:` or from host → refused.
13. `agentRootEnv` variable goes to child only from a trusted source.

## 2. Source trust

Sources: project profile, user profile, preset, `--file`, `--use-env <name>`, `--use-env <path>`, inline `--yaml`, TTY stdin, piped stdin.

14. Project profile with `pass:` → refused.
15. Project profile with `agentRootEnv` → ignored, with note.
16. Piped stdin with `pass:` → refused.
17. File inside a write grant of the same run, with `pass:` → refused.
18. Item 17 for each grant source: `extraWrite`, `extraWritePrefix`, `CUBE_SANDBOX_EXTRA_WRITE`, services, folder groups, HOME, TMPDIR, project folder, agent root, `agentRootEnv` override, `widenToDotParent`.
19. Each override applied before trust verdict.
20. Source null or unknown → not trusted.
21. Order of `--use-env` items swapped → same result.
22. `--file`/`--use-env <path>` file under a write grant → its grants, command, inject refused too.
23. Env file or user profile not owned by current user, or writable by group/others → refused.
24. `~/.cube-sandbox` not owned by current user, or writable by others → refused.

## 3. Project profile (untrusted)

25. Project profile with `extraWrite: ~`, `agentRoot: ~`, `widenToDotParent`, or grant to secret/persistence place → refused.
26. Project profile with name of a preset or user profile → loud warning.
27. Banner shows source and full command.
28. Profile name `../x`, absolute, with `/`, leading `-` → refused.
29. File stem from `--file` → validated as name.
30. `inject:` in project profile → names only from allowed set, or refused.

## 4. Path spelling

For the checked file and each grant; each gives same result as canonical absolute path.

31. Relative, `./x`.
32. `..`, also more than path depth.
33. `//`, `/./`, trailing `/`.
34. Case variant on APFS.
35. Unicode NFC and NFD.
36. `/tmp`/`/private/tmp`; `/var`/`/private/var`.
37. `/System/Volumes/Data/…` and `/.vol/<dev>/<inode>`. [K]
38. Symlink as file → real path checked.
39. Symlinked folder mid-path → each hop checked.
40. Symlink child can re-point → refused.
41. Hard link → refused, or limit with test. [K]
42. Ancestor rename under write grant → refused, or limit with test. [K]
43. Missing folder child can create → refused, or limit.
44. File changed between check and open → one open; opened file checked.
45. Relative HOME or TMPDIR → refused.
46. `CUBE_SANDBOX_EXTRA_READ`/`_WRITE` relative or `..` → refused.
47. Write grant typed `/tmp/x` → profile has two spellings.
48. Project on second volume, network share, or case-sensitive volume → same result.

## 5. Profile text

49. `"`, `\`, newline, `\r`, NUL, ESC and each control character in cwd, HOME, TMPDIR, extraRead, extraWrite, extraWritePrefix, env knobs, PATH folder, command path, symlink real path → refused, no profile written.
50. One unit test for each character and each input of item 49.
51. `sbpl <profile> | tail -15` for preset, `extraWrite: ~`, project `extraRead: ~/.cube-sandbox` → denies last; 0 allow after first deny.
52. Each path in profile absolute.
53. Grant for `/`, `~`, `/Users`, `/Users/<u>` → refused.
54. Seatbelt accepts profile and each rule has documented effect. [K]
55. `spec.network` has documented effect, or key refused.

## 6. Secret and persistence locations

56. Grant covering parent → denies `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.netrc`, `~/.config/gh`, `~/.docker`, `~/.kube`, `~/Library/Keychains`, browser profiles, mail, messages.
57. Same for `~/.zshrc`, `~/.zshenv`, `~/.bashrc`, `~/.profile`, `~/Library/LaunchAgents`, `~/bin`, PATH folders, `~/.gitconfig`, `~/.config/git`.
58. Command in `~/bin`, `~/.cargo/bin`, `~/.local/bin`, `~/go/bin`, and its shebang interpreter → read grant is that folder only.
59. HOME outside `/Users` → read denies apply.
60. cube-sandbox binary/install folder (custom) → child cannot write.
61. Child reads `/Library/Keychains`, `/private/etc`, `/private/var/run`, other programs' `/private/tmp` and `$TMPDIR` files → denied or documented limit. [K]
62. `/tmp/claude*`, `/tmp/cc-socks*` prefixes → current-user limited or documented limit.
63. TMPDIR not set → no write grant on all `/tmp`.
64. Each preset: default grants listed with reason.
65. Each catalog service (github, gitlab, nvm, uv): read-only where stated, no token file write.

## 7. Files the tool reads

Files: profiles, env files, services.yaml, folders.yaml, AGENTS.md, `.sb`, `.src`, `--file` file, `--use-env <path>` file.

66. Child reads each, typed path and real path → `Operation not permitted`. [K]
67. Child writes each, both paths → `Operation not permitted`. [K]
68. Items 66–67 for file outside `~/.cube-sandbox`. [K]
69. Env file symlink → target denied.
70. Child lists two dot-dirs → denied. [K]
71. Each config read uses open-once (`grep readAsString lib/`).

## 8. Channels left open by `(allow default)`

For each: kernel test with real result, then deny rule or documented limit. [K] all.

72. Network in and out.
73. Unix sockets: ssh-agent, Docker, tmux, IDE, gpg-agent.
74. `open`, osascript, launchctl, security, ssh, sudo, pbpaste, pbcopy, defaults, screencapture, crontab, at.
75. Mach services: Keychain, clipboard, AppleEvents, cfprefsd, launchd job submit, URL handlers.
76. Signals/debug attach of other same-user processes.
77. `sysctl(KERN_PROCARGS2)` and ps: parent/other process environ; positive control.
78. Child of sandbox 1 reads child of sandbox 2 environ.
79. IOKit, shared memory, POSIX/SysV IPC.
80. Input injection into operator terminal (TIOCSTI, escape/title/clipboard sequences).
81. Detached process living after run.

## 9. Persistence after the run

82. Child writes `.git/hooks`, `.git/config`, `.githooks/`, justfile, Makefile, package.json, `.envrc`, `.vscode/`, project AGENTS.md/CLAUDE.md → denied or documented limit + warning.
83. Child writes agent-root settings/hooks → documented limit.
84. Child of run 1 plants `.sb`/`.src` → run 2 rewrites profile.
85. Time between profile write and sandbox-exec open → file cannot change.
86. Fake sandbox-exec in writable PATH folder → not used; backend `/usr/bin/sandbox-exec` only.
87. Child of run 1 writes project profile for run 2 (another project's grant) → items 25–30 hold.

## 10. Files the tool writes

88. `.cube-sandbox`, cache, `.sb.tmp.<pid>`, `.sb`, `.src`, `.gitignore`, scaffold, AGENTS.md, spawn log as symlink → refused.
89. Each file: exclusive create, mode 0600; folders 0700.
90. `CUBE_SANDBOX_SPAWN_LOG` in child-writable folder → refused.
91. `clean` with symlinked cache → deletes nothing outside.
92. `probe` after error → no file left in HOME/project.
93. Probe fixture names in HOME → not fixed, or exclusive create.
94. Two launches same project concurrently → each gets own correct profile.
95. Disk full/read-only project → nothing runs.
96. `~/.cube-sandbox/AGENTS.md` = agents_md.dart text; different file not trusted silently.

## 11. Fail closed

97. Malformed profile, env file, services.yaml, folders.yaml, flag → exit ≠ 0, nothing runs.
98. Unknown flag/extra positional on each verb (launch, show, sbpl, new, init, list, clean, probe) → refused.
99. Repeated `--file`/`--yaml` → refused.
100. `--help`/`--version` after `--` or in tail → go to child.
101. Preflight fails → nothing runs.
102. Each exception type → contract exit code, no stack trace.
103. sandbox-exec absent/changed in new macOS → refused; no run without sandbox.
104. Launch inside another sandbox → refused clear error.
105. Launch as root/sudo → refused.
106. cwd `/`, HOME, parent of `~/.cube-sandbox`, or deleted → refused.
107. Not macOS → refused.

## 12. Processes

108. Command leading `-` → not parsed by sandbox-exec as option.
109. Tail arguments cannot go before profile path.
110. Preflight/probe children timeout.
111. Under `--wait`: SIGTERM/SIGHUP/SIGINT stop child; no orphan.
112. Tool open file descriptors → not inherited by child.
113. `open_once.dart` struct stat offsets → tested on arm64/x86_64 and each supported macOS.
114. Preset claude-desktop `--no-sandbox` → documented limit with reason.

## 13. Parsing

115. YAML large alias tree, deep nesting, 100 MB → refused with limit.
116. FIFO/device/folder as config file → refused, no hang.
117. Non-UTF-8 config/stdin → refused, not replaced silently.
118. `inject:` value `010`, `yes`, `1e3`, null → refused or kept as written.
119. Duplicate key, unknown key, multi-document, `<<` merge → refused.
120. Wrong apiVersion/kind → refused.

## 14. Secret values in output

121. Each verb with fixture values in `inject:` and host vars → 0 matches stdout/stderr.
122. `.sb`, `.src`, spawn log, banner, AGENTS.md, scaffold → 0 matches.
123. Malformed env files/manifests → 0 matches in errors.
124. Value on host side of `pass:` → not echoed.
125. Secret as argument of launched command → not in spawn log.
126. `.src` content, description, file stem, folder name, YAML keys with ESC bytes → printed without control bytes.
127. Backend stderr in preflight error → no env values.
128. Decision on secret-shaped names in show/sbpl/CI logs → written, then tested.
129. Repository/fixtures/docs examples/CI logs → no real secret (secret scan).

## 15. Tests

130. Remove/invert each guard in scratch copy → unit test fails.
131. Each kernel test asserts `Operation not permitted` + positive control.
132. Each negative arm reachable on real host.
133. Skips loud; 0 security skips on merge host.
134. Fix for one input → negative test for each sibling input.
135. No wrong interpolation in tests (`$dir/x` with Directory, `$fn()`).
136. Each known limit has test failing when limit changes.

## 16. Gates

137. `dart format --set-exit-if-changed .` clean.
138. `dart analyze --fatal-infos` clean.
139. `dart test --exclude-tags integration` → 0 failed, 0 skipped.
140. CRAP: max below threshold, 0 N/A.
141. Integration real macOS, 0 security skips.
142. Kernel proof script in repository, no LEAK.
143. Pre-commit hook: wired, fails when tool absent, matches code not comments, covers all call shapes.
144. CI green on exact head.

## 17. Docs

145. No "impossible", "invisible", "can never", "under every grant", "unconditionally" in docs, agents_md.dart, _usage, comments.
146. Each limit a test pins is in README, docs/config.md, GOAL, SKILL, agents_md.dart.
147. Each statement agrees with code and issue.
148. Kernel statement without kernel test → "not proven".
149. Each open channel of section 8 in docs as limit.

## 18. CI, dependencies, release

150. Each action pinned by SHA.
151. No job with write token runs PR code; integration tests get no write token.
152. No `pull_request_target`; `persist-credentials: false`; job timeouts.
153. `dart pub get --enforce-lockfile`; pinned crap4dart/npm/Dart SDK.
154. No unused dependency; each new dependency reviewed.
155. `install.sh`: missing/wrong checksum stops install; token not sent to override URL; checksum signed or second origin.
156. Release binary signed/notarized; quarantine not removed; tags signed.
157. Branch protection on main; merge only with owner signal.

## 19. For each new input, flag, or config source

158. Can the launched program read or write it?
159. Can a project file set it?
160. Does it go into the profile text?
161. Does it go into a trust compare, in canonical form?
162. Does it go into any output or written file?
163. Does it change the command, backend, or child environment?

Limit of this list: from a full read of lib/, bin/, CI, hook, install.sh. No [K] item was run in the drafting session.

## Known inherent limits (document + pin, do not over-promise)

- Hardlink alias read/write and ancestor rename can bypass path-based dot-dir denies unless child-side link creation is refused; host-side pre-created links/rename remain limits.
- Same-user non-platform process env read via `sysctl(KERN_PROCARGS2)` can be open; default shapes leave no resident launcher, `--wait`/probe resident launcher is a limit.
- `inject:` values are plain text on disk.
- Secrets must not be in a project profile.