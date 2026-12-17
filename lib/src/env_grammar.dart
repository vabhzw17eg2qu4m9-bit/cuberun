/// The shared `pass:`/`inject:` env grammar (issue #214): ONE parser feeds
/// the manifest `spec.env`, the `--use-env` env files and the services.yaml
/// `env:` overlay, so the SANDBOX_NAME: HOST_NAME order, the shorthand list
/// form, list-or-map (never mixed), duplicates, name charset, scalar inject
/// values and the invariant-3 base-key split never drift between sources.
///
/// Base set (the pinned table): `pass:` may NEVER name a base key on either
/// side; `inject:` may set the injectable base keys (TZ/TERM/COLORTERM/LANG/
/// LC_*) and never the forbidden ones (PATH/HOME/TMPDIR/PWD/USER/LOGNAME/
/// SHELL/TERMINFO/TERMINFO_DIRS). Errors name the caller-supplied source
/// prefix (manifest `<path>.spec.env…`, env file / services `<path>:<line>: …`).
library;

import 'package:yaml/yaml.dart';

import 'exceptions.dart';
import 'paths.dart';

/// Env-var name discipline (both sides of every mapping; same validator as
/// `agentRootEnv`).
final RegExp kEnvNamePattern = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');

/// The pinned base-set names (AC1 table). `pass:` may never name any of
/// these on EITHER side; `LC_*` is a prefix rule handled by [isBaseEnvName].
const Set<String> kBaseEnvNames = <String>{
  'PATH',
  'HOME',
  'TMPDIR',
  'PWD',
  'USER',
  'LOGNAME',
  'SHELL',
  'TERMINFO',
  'TERMINFO_DIRS',
  'LANG',
  'TZ',
  'TERM',
  'COLORTERM',
};

/// The base keys `inject:` MAY set (D6): the inject value replaces the host
/// value. `LC_*` is injectable by prefix (see [isInjectableBase]).
const Set<String> kInjectableBaseNames = <String>{
  'TZ',
  'TERM',
  'COLORTERM',
  'LANG',
};

/// The base keys `inject:` may NEVER name (the SBPL profile and tool
/// identity depend on them): exit 2.
const Set<String> kForbiddenInjectBaseNames = <String>{
  'PATH',
  'HOME',
  'TMPDIR',
  'PWD',
  'USER',
  'LOGNAME',
  'SHELL',
  'TERMINFO',
  'TERMINFO_DIRS',
};

/// Whether [name] is a base-set key (exact name or the `LC_*` prefix rule).
bool isBaseEnvName(String name) =>
    kBaseEnvNames.contains(name) || name.startsWith('LC_');

/// Whether [name] is a base key `inject:` may set (the injectable family,
/// including the `LC_*` prefix).
bool isInjectableBase(String name) =>
    kInjectableBaseNames.contains(name) || name.startsWith('LC_');

/// Accepts yaml scalars (string/int/bool/double) as a string; null for
/// collections/null — inject values and descriptions must be scalars.
String? scalarEnvValue(Object? v) =>
    v is String || v is int || v is bool || v is double ? v.toString() : null;

/// Validates an env name against the charset, throwing [ConfigException]
/// naming [where] on a violation. Returns the name unchanged.
String checkEnvName(Object? value, String where) {
  if (value is! String || !kEnvNamePattern.hasMatch(value)) {
    throw ConfigException(
      '$where: env name must match [A-Za-z_][A-Za-z0-9_]*, '
      'got ${renderValue(value)}',
    );
  }
  return value;
}

/// Parses a `pass:` node into {SANDBOX_NAME: HOST_NAME}. A list is the
/// shorthand identity form (`[FOO]` ≡ `FOO: FOO`); a map is the explicit
/// form. List-or-map, never mixed; duplicates and base-key names refused.
Map<String, String> parsePassNode(Object? node, String where) {
  if (node == null) return const {};
  if (node is YamlList) return _parsePassList(node, where);
  if (node is YamlMap) return _parsePassMap(node, where);
  throw ConfigException(
    '$where: pass must be a list or a map, got ${node.runtimeType}',
  );
}

/// The shorthand list form: `[FOO]` ≡ `FOO: FOO` (identity mapping).
Map<String, String> _parsePassList(YamlList node, String where) {
  final pass = <String, String>{};
  for (var i = 0; i < node.length; i++) {
    final name = _shorthandItemName(node.nodes[i].value, where, i);
    if (pass.containsKey(name)) {
      throw ConfigException('$where[$i]: duplicate pass name $name');
    }
    pass[name] = name;
  }
  return pass;
}

/// One shorthand list item's name: a map item inside the list is the
/// mixed form — refused, naming the key; then the charset and base-key
/// rules apply.
String _shorthandItemName(Object? value, String where, int i) {
  if (value is YamlMap) {
    // Mixed: a map item inside the shorthand list. Name the key.
    final key = value.keys.isNotEmpty ? value.keys.first : value;
    throw ConfigException(
      '$where: pass: is a list or a map, never mixed '
      '(map item ${renderValue(key)} at index $i)',
    );
  }
  final name = checkEnvName(value, '$where[$i]');
  if (isBaseEnvName(name)) {
    throw ConfigException(
      '$where[$i]: pass may not name a base key ($name) on either side',
    );
  }
  return name;
}

/// The explicit map form: SANDBOX_NAME: HOST_NAME. Duplicate sandbox
/// names are caught by the yaml loader (duplicate key) before we get here,
/// so no intra-map duplicate check is needed.
Map<String, String> _parsePassMap(YamlMap node, String where) {
  final pass = <String, String>{};
  for (final entry in node.nodes.entries) {
    final sandbox = checkEnvName(entry.key.value, '$where (sandbox side)');
    if (isBaseEnvName(sandbox)) {
      throw ConfigException(
        '$where: pass may not name a base key ($sandbox) on the sandbox side',
      );
    }
    final host = checkEnvName(entry.value.value, '$where.$sandbox (host side)');
    if (isBaseEnvName(host)) {
      throw ConfigException(
        '$where.$sandbox: pass may not name a base key ($host) on the host side',
      );
    }
    pass[sandbox] = host;
  }
  return pass;
}

/// Parses an `inject:` node into {NAME: scalar value}. The injectable base
/// keys (TZ/TERM/COLORTERM/LANG/LC_*) are allowed; the forbidden ones are
/// refused; non-scalar values are refused.
Map<String, String> parseInjectNode(Object? node, String where) {
  if (node == null) return const {};
  if (node is! YamlMap) {
    throw ConfigException(
      '$where: inject must be a map of NAME: value, got ${node.runtimeType}',
    );
  }
  final inject = <String, String>{};
  for (final entry in node.nodes.entries) {
    final name = checkEnvName(entry.key.value, '$where (key)');
    if (kForbiddenInjectBaseNames.contains(name)) {
      throw ConfigException(
        '$where.$name: base key cannot be injected '
        '(injectable base keys: COLORTERM, LANG, LC_*, TERM, TZ)',
      );
    }
    final value = scalarEnvValue(entry.value.value);
    if (value == null) {
      throw ConfigException(
        '$where.$name: must be a scalar value, got ${entry.value.value.runtimeType}',
      );
    }
    inject[name] = value;
  }
  return inject;
}

/// Parses a `pass:` + `inject:` pair from one source, then refuses a
/// `pass` target ⊗ `inject` key collision on the SAME sandbox name within
/// that source (parse-time, single file). Returns the two maps.
({Map<String, String> pass, Map<String, String> inject}) parseEnvMaps({
  required Object? passNode,
  required Object? injectNode,
  required String passWhere,
  required String injectWhere,
}) {
  final pass = parsePassNode(passNode, passWhere);
  final inject = parseInjectNode(injectNode, injectWhere);
  for (final name in pass.keys) {
    if (inject.containsKey(name)) {
      throw ConfigException(
        '$passWhere: pass target "$name" and inject key "$name" target one '
        'sandbox name — a name cannot be both forwarded and injected',
      );
    }
  }
  return (pass: pass, inject: inject);
}
