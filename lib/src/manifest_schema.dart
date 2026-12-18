/// The shared cube-sandbox YAML schema constants: EVERY document — the
/// harness manifest, services.yaml, env files and folders.yaml — carries
/// the same `apiVersion: cube-sandbox/v1` top-level header. ONE spelling
/// keeps the strict parsers, the emitter and the error text from drifting
/// (issue #214).
library;

/// The required top-level version key of every cube-sandbox YAML document.
const String kApiVersionKey = 'apiVersion';

/// The single supported [kApiVersionKey] value (strict equality checked at
/// parse time by every document parser).
const String kManifestApiVersion = 'cube-sandbox/v1';
