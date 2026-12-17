# AGENTS.md — cuberun agent instructions

`cube-sandbox` is a macOS kernel-confined launcher for AI coding harnesses. Changes
to the sandbox profile, env forwarding, trust boundaries, staging, or launcher can
create secret leaks even when ordinary tests stay green. Every agent working in this
repository must follow the security checklist.

**Mandatory:** read and walk
[`docs/security/AGENT_SECURITY_CHECKLIST.md`](docs/security/AGENT_SECURITY_CHECKLIST.md)
before declaring any security-sensitive work ready.

## Quick rules

- Default-deny child env: base set + trusted `agentRootEnv` + explicit `pass:` +
  `inject:` only. No ambient inheritance on any launch shape.
- Trust is decided by the opened file's realpath, never by lookup label. Make paths
  absolute before trust checks; open once; check as-typed and real path.
- Deny rules are the last rules of the SBPL profile. Reject `"`, newline, and NUL in
  any path interpolated into profile text.
- Everything the project folder controls is untrusted: project profiles, symlinks,
  folder names, tracked files, current folder name.
- Fail closed: non-zero exit, nothing runs, no null-is-trusted default, absolute
  backend path.
- No secret value in any output: errors, show, sbpl, probe, banner, stamp, spawn log,
  profile text. Names only.
- Kernel statements require kernel tests with positive controls. Security tests must
  assert `Operation not permitted`, must fail when protection is absent, and must not
  silently skip.
- Docs state limits; do not promise "impossible", "invisible", or "can never".

## Gates before ready

- `dart format --set-exit-if-changed .`
- `dart analyze --fatal-infos`
- `dart test --exclude-tags integration` (0 failed, 0 skipped)
- Negative kernel proofs for the touched escape channels (no `LEAK`)
- CRAP/public-docs gate when `lib/` changes
- Build smoke: compile, `--version`, `list`, `sbpl fa`, `probe fa`
- CI analyze/test/integration/build green on the exact head

## Merge rule

Never merge, push to `main`, tag, or release without the owner's explicit signal.