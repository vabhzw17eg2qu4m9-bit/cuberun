# cuberun agent security checklist

Mandatory for every agent/orchestrator working on `cube-sandbox`. These checks come from real defects. An agent performs all applicable checks for each change in `lib/` or `bin/`. Some checks are currently failing; they are merge blockers until fixed or owner-ruled as documented limits.

## Process rules

1. **Never merge, push `main`, tag, or release without the owner's explicit signal.** CI green is necessary, not sufficient.
2. **Reproduce a claimed defect before fixing.** No unverified fixes; fabricated/guessed findings are rejected.
3. **One writer per checkout/worktree.** Parallel agents isolated or strictly file-disjoint.
4. **No open-ended probes.** Hard timeouts; kill `claude`/`sandbox-exec`/`expect` orphans; bounded runs.
5. **Loud skips only.** Printed reason + evidence; never silent green.
6. **Issue/PR hygiene.** Assign issue, keep `in progress`, comment owner decisions and security findings.

## All security checks — cube-sandbox

Format: action → pass condition. [K] = needs a real kernel.

### 1. Child environment

1. Host has `UNRELATED_TOKEN=fixture`; launch; print child env → only base + `pass:` + `inject:`.
2. Item 1 for each shape: exec, spawn, `--wait`, probe, preflight.
3. Search `lib/`, `bin/` for `Process.start|run|runSync` (with and without `io.`) and FFI `execve` → explicit env, `includeParentEnvironment: false` as code, not a comment.
4. Launch function with `environment: null` → refused.
5. `pass:` with an absent host variable → variable absent in the child.
6. `inject:` of `PATH`, `HOME`, `TMPDIR`, `PWD`, `USER`, `SHELL`, `TERMINFO*` → refused.
7. `inject:` of `DYLD_*`, `LD_*`, `NODE_OPTIONS`, `BASH_ENV`, `ENV`, `PYTHONPATH`, `PYTHONSTARTUP`, `PERL5OPT`, `RUBYOPT`, `GIT_*`, `SSH_AUTH_SOCK`, proxy and `*_BASE_URL` names from an untrusted source → refused.
8. Same name in two sets, set + manifest, services.yaml, `pass:` + `inject:` → documented winner.
9. Child PATH with a relative entry, `.`, an empty entry, or a child-writable folder → refused or removed.
10. `PWD`, `HOME`, `TMPDIR` in the child = values used for the profile.
11. `TERMINFO`, `TERMINFO_DIRS` that point to a child-writable folder → refused.
12. Value with newline or NUL, in `inject:` or from the host → refused.
13. `agentRootEnv` variable goes to the child only from a trusted source.

### 2. Source trust

Sources: project profile, user profile, preset, `--file`, `--use-env <name>`, `--use-env <path>`, inline `--yaml`, TTY stdin, piped stdin.

14. Project profile with `pass:` → refused.
15. Project profile with `agentRootEnv` → ignored, with a note.
16. Piped stdin with `pass:` → refused.
17. File inside a write grant of the same run, with `pass:` → refused.
18. Item 17 for each grant source: `extraWrite`, `extraWritePrefix`, `CUBE_SANDBOX_EXTRA_WRITE`, services, folder groups, HOME, TMPDIR, project folder, agent root, `agentRootEnv` override, `widenToDotParent`.
19. Each override is applied before the trust verdict.
20. Source null or unknown → not trusted.
21. Order of `--use-env` items swapped → same result.
22. `--file` / `--use-env <path>` file under a write grant → its grants, command, inject are refused too.
23. Env file or user profile not owned by the current user, or writable by group or others → refused.
24. `~/.cube-sandbox` not owned by the current user, or writable by others → refused.

### 3. Project profile (untrusted)

25. Project profile with `extraWrite: ~`, `agentRoot: ~`, `widenToDotParent`, or a grant to a secret or persistence place → refused.
26. Project profile with the name of a preset or a user profile → loud warning.
27. Banner shows the source and the full command.
28. Profile name `../x`, absolute, with `/`, with a leading `-` → refused.
29. File stem from `--file` → validated as a name.
30. `inject:` in a project profile → names only from an allowed set, or refused.

### 4. Path spelling

For the checked file and for each grant; each gives the same result as the canonical absolute path.

31. Relative, `./x`.
32. `..`, also more than the depth of the path.
33. `//`, `/./`, trailing `/`.
34. Case variant on APFS.
35. Unicode NFC and NFD.
36. `/tmp` and `/private/tmp`; `/var` and `/private/var`.
37. `/System/Volumes/Data/…` and `/.vol/<dev>/<inode>`. [K]
38. Symlink as the file → real path checked.
39. Symlinked folder in the middle → each hop checked.
40. Symlink that the child can re-point → refused.
41. Hard link → refused, or a limit with a test. [K]
42. Ancestor rename under a write grant → refused, or a limit with a test. [K]
43. Missing folder that the child can create → refused, or a limit.
44. File changed between check and open → one open; the opened file is checked.
45. Relative HOME or TMPDIR → refused.
46. `CUBE_SANDBOX_EXTRA_READ` / `_WRITE` with a relative path or `..` → refused.
47. Write grant typed as `/tmp/x` → the profile has the two spellings.
48. Project on a second volume, a network share, or a case-sensitive volume → same result.

### 5. Profile text

49. `"`, `\`, newline, `\r`, NUL, ESC and each control character in: cwd, HOME, TMPDIR, extraRead, extraWrite, extraWritePrefix, env knobs, PATH folder, command path, symlink real path → refused, no profile written.
50. One unit test for each character and each input of item 49.
51. `sbpl <profile> | tail -15` for a preset, `extraWrite: ~`, project `extraRead: ~/.cube-sandbox` → denies last; 0 allow after the first deny.
52. Each path in the profile is absolute.
53. Grant for `/`, `~`, `/Users`, `/Users/<u>` → refused.
54. Seatbelt accepts the profile and each rule has the documented effect. [K]
55. `spec.network` has the documented effect, or the key is refused.

### 6. Secret and persistence locations

56. Grant that covers a parent → denies `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.netrc`, `~/.config/gh`, `~/.docker`, `~/.kube`, `~/Library/Keychains`, browser profiles, mail, messages.
57. Same for `~/.zshrc`, `~/.zshenv`, `~/.bashrc`, `~/.profile`, `~/Library/LaunchAgents`, `~/bin`, each folder in PATH, `~/.gitconfig`, `~/.config/git`.
58. Command in `~/bin`, `~/.cargo/bin`, `~/.local/bin`, `~/go/bin`, and its shebang interpreter → read grant is that folder only.
59. HOME outside `/Users` → read denies apply.
60. cube-sandbox binary and install folder (also custom) → child cannot write.
61. Child reads `/Library/Keychains`, `/private/etc`, `/private/var/run`, files of other programs in `/private/tmp` and `$TMPDIR` → denied, or a documented limit. [K]
62. `/tmp/claude*`, `/tmp/cc-socks*` prefixes → limited to the current user, or a documented limit.
63. TMPDIR not set → no write grant on all of `/tmp`.
64. Each preset: each default grant is listed and has a reason.
65. Each service in the catalog (github, gitlab, nvm, uv): the grant is read-only where stated, and gives no token file write.

### 7. Files that the tool reads

Files: profiles, env files, services.yaml, folders.yaml, AGENTS.md, `.sb`, `.src`, the `--file` file, the `--use-env <path>` file.

66. Child reads each, typed path and real path → `Operation not permitted`. [K]
67. Child writes each, both paths → `Operation not permitted`. [K]
68. Items 66–67 for a file outside `~/.cube-sandbox`. [K]
69. Env file is a symlink → target denied.
70. Child lists the two dot-dirs → denied. [K]
71. Each config read uses the open-once function (`grep readAsString lib/`).

### 8. Channels left open by `(allow default)`

For each: a kernel test with the real result, then a deny rule or a documented limit. [K] all.

72. Network in and out.
73. Unix sockets: ssh-agent, Docker, tmux, IDE, gpg-agent.
74. Start of `open`, osascript, launchctl, security, ssh, sudo, pbpaste, pbcopy, defaults, screencapture, crontab, at.
75. Mach services: Keychain, clipboard, AppleEvents, cfprefsd, launchd job submit, URL handlers.
76. Signals to, and debug attach of, other processes of the same user.
77. `sysctl(KERN_PROCARGS2)` and ps: environ of the parent and other processes; with a positive control.
78. Child of sandbox 1 reads the environ of a child of sandbox 2.
79. IOKit, shared memory, POSIX and SysV IPC.
80. Input injection into the operator terminal (TIOCSTI, escape sequences, title or clipboard sequences).
81. Detached process that lives after the run.

### 9. Persistence after the run

82. Child writes `.git/hooks`, `.git/config`, `.githooks/`, justfile, Makefile, package.json, `.envrc`, `.vscode/`, project AGENTS.md / CLAUDE.md → denied, or a documented limit with a warning.
83. Child writes settings and hooks in the agent root → documented limit.
84. Child of run 1 plants `.sb` or `.src` → run 2 writes the profile again.
85. Time between the profile write and the open by sandbox-exec → the file cannot be changed.
86. Fake sandbox-exec in a writable PATH folder → not used; backend is `/usr/bin/sandbox-exec` only.
87. Child of run 1 writes a project profile for run 2 (through another project's grant) → items 25–30 hold.

### 10. Files that the tool writes

88. `.cube-sandbox`, cache, `.sb.tmp.<pid>`, `.sb`, `.src`, `.gitignore`, scaffold, AGENTS.md, spawn log as a symlink → refused.
89. Each file: exclusive create, mode 0600; folders 0700.
90. `CUBE_SANDBOX_SPAWN_LOG` in a child-writable folder → refused.
91. `clean` with a symlinked cache → deletes nothing outside.
92. `probe` after an error → no file left in HOME or in the project.
93. Probe fixture names in HOME → not fixed, or exclusive create.
94. Two launches at the same time in one project → each gets its own correct profile.
95. Disk full or read-only project → nothing runs.
96. `~/.cube-sandbox/AGENTS.md` content = the text in agents_md.dart; a different file is not trusted silently.

### 11. Fail closed

97. Malformed profile, env file, services.yaml, folders.yaml, flag → exit not 0, nothing runs.
98. Unknown flag or extra positional on each verb (launch, show, sbpl, new, init, list, clean, probe) → refused.
99. Repeated `--file` or `--yaml` → refused.
100. `--help` / `--version` after `--` or in the tail → go to the child.
101. Preflight fails → nothing runs.
102. Each exception type → exit code from the contract, no stack trace.
103. sandbox-exec absent or changed in a new macOS → refused; no run without a sandbox.
104. Launch from inside another sandbox → refused with a clear error.
105. Launch as root or with sudo → refused.
106. cwd is `/`, HOME, a parent of `~/.cube-sandbox`, or deleted → refused.
107. Not macOS → refused.

### 12. Processes

108. command with a leading `-` → not parsed by sandbox-exec as an option.
109. Tail arguments cannot go before the profile path.
110. Preflight and probe children have a timeout.
111. Under `--wait`: SIGTERM, SIGHUP, SIGINT stop the child; no orphan.
112. Open file descriptors of the tool → not inherited by the child.
113. `open_once.dart` struct stat offsets → tested on arm64 and x86_64 and each supported macOS.
114. Preset claude-desktop `--no-sandbox` → documented limit with the reason.

### 13. Parsing

115. YAML with a large alias tree, deep nesting, 100 MB → refused with a limit.
116. FIFO, device, folder as a config file → refused, no hang.
117. Non-UTF-8 config or stdin → refused, not replaced silently.
118. `inject:` value `010`, `yes`, `1e3`, null → refused or kept as written.
119. Duplicate key, unknown key, multi-document, `<<` merge → refused.
120. Wrong apiVersion or kind → refused.

### 14. Secret values in output

121. Each verb with fixture values in `inject:` and host variables → 0 matches in stdout, stderr.
122. `.sb`, `.src`, spawn log, banner, AGENTS.md, scaffold → 0 matches.
123. Malformed env files and manifests → 0 matches in errors.
124. Value on the host side of `pass:` → not echoed.
125. Secret as an argument of the launched command → not in the spawn log.
126. `.src` content, description, file stem, folder name, YAML keys with ESC bytes → printed without control bytes.
127. Backend stderr in the preflight error → no env values.
128. Decision on secret-shaped variable names in show, sbpl, CI logs → written, then tested.
129. Repository, fixtures, docs examples, CI logs → no real secret (secret scan).

### 15. Tests

130. Remove or invert each guard in a scratch copy → a unit test fails.
131. Each kernel test asserts `Operation not permitted` and has a positive control.
132. Each negative arm can be reached on a real host.
133. Skips are loud; 0 security skips on the merge host.
134. A fix for one input has a negative test for each sibling input.
135. No wrong interpolation in tests (`$dir/x` with a Directory, `$fn()`).
136. Each known limit has a test that fails when the limit changes.

### 16. Gates

137. `dart format --set-exit-if-changed .` clean.
138. `dart analyze --fatal-infos` clean.
139. `dart test --exclude-tags integration` → 0 failed, 0 skipped.
140. CRAP: max below threshold, 0 N/A.
141. Integration on real macOS, 0 security skips.
142. Kernel proof script is in the repository and prints no LEAK.
143. Pre-commit hook: wired, fails when a tool is absent, matches code and not comments, covers all call shapes.
144. CI green on the exact head.

### 17. Docs

145. No "impossible", "invisible", "can never", "under every grant", "unconditionally" in docs, agents_md.dart, _usage, comments.
146. Each limit that a test pins is in README, docs/config.md, GOAL, SKILL, agents_md.dart.
147. Each statement agrees with the code and the issue.
148. Kernel statement without a kernel test → "not proven".
149. Each open channel of section 8 is in the docs as a limit.

### 18. CI, dependencies, release

150. Each action pinned by SHA.
151. No job with a write token runs PR code; integration tests get no write token.
152. No `pull_request_target`; `persist-credentials: false`; job timeouts.
153. `dart pub get --enforce-lockfile`; pinned crap4dart, npm package, Dart SDK.
154. No unused dependency; each new dependency reviewed.
155. `install.sh`: missing or wrong checksum stops the install; token not sent to an override URL; checksum signed or from a second origin.
156. Release binary signed and notarized; quarantine attribute not removed; tags signed.
157. Branch protection on main; merge only with the owner signal.

### 19. For each new input, flag, or config source

158. Can the launched program read or write it?
159. Can a project file set it?
160. Does it go into the profile text?
161. Does it go into a trust compare, in canonical form?
162. Does it go into any output or written file?
163. Does it change the command, the backend, or the child environment?

Limit of this list: it comes from a full read of lib/, bin/, CI, hook and install.sh. No item marked [K] was run in this session.

## Known inherent limits (document + pin, do not over-promise)

- Hardlink alias read/write and ancestor rename can bypass path-based dot-dir denies unless child-side link creation is refused; host-side pre-created links/rename remain limits.
- Same-user non-platform process env read via `sysctl(KERN_PROCARGS2)` can be open; default shapes leave no resident launcher, `--wait`/probe resident launcher is a limit.
- `inject:` values are plain text on disk.
- Secrets must not be in a project profile.