// Defines used by local builds and the release script. The legacy defines are
// accepted while the existing build runner is moved to the new repository.
const appVersion = String.fromEnvironment(
  'ORKEST_GO_VERSION',
  defaultValue: String.fromEnvironment('ATELIER_GO_VERSION', defaultValue: '0.0.1'),
);
const buildCommit = String.fromEnvironment(
  'ORKEST_GO_COMMIT',
  defaultValue: String.fromEnvironment('ATELIER_GO_COMMIT', defaultValue: 'dev'),
);
