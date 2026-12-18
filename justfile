# cube-sandbox — justfile (dart is expected on PATH)

default:
    @just --list

# Format the whole tree (self-healing pre-commit style).
format:
    dart format .

# Gate: format must already be clean (CI parity).
format-check:
    dart format --set-exit-if-changed .

analyze:
    dart analyze --fatal-infos

# Unit + integration-filesystem + REG suites (no kernel sandbox needed).
test:
    dart pub get
    dart test --exclude-tags integration

# CRAP ratchet (< 10): unit suite + coverage + crap4dart (pre-commit parity).
crap:
    dart test --coverage=coverage --exclude-tags integration
    dart run coverage:format_coverage --lcov -i coverage -o coverage/lcov.info
    dart pub global run crap4dart analyze
    dart pub global run crap4dart check

# Full E2E: probe battery + tool-compat matrices + harness suites.
# Needs a host where sandbox-exec can apply profiles (bare metal / CI).
integration:
    dart pub get
    dart test --tags integration

build:
    dart pub get
    mkdir -p build
    dart compile exe bin/cube_sandbox.dart -o build/cube-sandbox-macos-arm64

# Release artifacts: cube-sandbox-<os>-<arch>.tar.gz (archive contains
# cube-sandbox/cube-sandbox) + cube-sandbox-checksums.sha256.
dist: build
    mkdir -p build/dist-stage/cube-sandbox
    cp build/cube-sandbox-macos-arm64 build/dist-stage/cube-sandbox/cube-sandbox
    tar -czf build/cube-sandbox-macos-arm64.tar.gz -C build/dist-stage cube-sandbox
    rm -rf build/dist-stage
    cd build && shasum -a 256 cube-sandbox-macos-arm64.tar.gz > cube-sandbox-checksums.sha256

# Wire the pre-commit hook (J7): git runs .githooks/pre-commit only when
# core.hooksPath points at it. Run once per clone.
hooks:
    git config core.hooksPath .githooks

# Cut a release in ONE command — assets can never be forgotten:
# build -> dist -> create the GitHub release WITH all three assets
# (tarball, checksums, install.sh) -> verify the latest-download URLs.
# Bump the version first (pubspec.yaml + lib/src/cli.dart kCubeSandboxVersion).
# Usage: just release v0.10.0 "release notes"
release tag notes:
    just dist
    gh release create $tag \
        build/cube-sandbox-macos-arm64.tar.gz \
        build/cube-sandbox-checksums.sha256 \
        install.sh \
        --title "cube-sandbox $tag" --notes "$notes"
    @curl -fsSL -o /dev/null \
        "https://github.com/vabhzw17eg2qu4m9-bit/cuberun/releases/latest/download/install.sh"
    @curl -fsSL -o /dev/null \
        "https://github.com/vabhzw17eg2qu4m9-bit/cuberun/releases/latest/download/cube-sandbox-macos-arm64.tar.gz"
    @echo "release $tag published with all 3 assets; latest-download URLs verified"

# Everything CI runs, in order.
ci: format-check analyze test
