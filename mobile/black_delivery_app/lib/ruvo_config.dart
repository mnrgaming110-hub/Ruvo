/// Centralized RUVO API & Web Portal origin configuration.
///
/// Override at build time with:
///   `--dart-define=API_BASE_URL=https://<service>.hostless.app`
/// (legacy `--dart-define=RUVO_API_URL=...` is also supported).
const String kRuvoDefaultApiBaseUrl = 'https://ruvo-test.hostless.app';
const String kRuvoDefaultOrderUrl = '$kRuvoDefaultApiBaseUrl/app/order/';
