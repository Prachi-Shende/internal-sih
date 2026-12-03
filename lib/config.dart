class AppConfig {
  static const demoMode = bool.fromEnvironment('SAFETRAVEL_DEMO');
  static const apiBaseUrl = String.fromEnvironment(
    'SAFETRAVEL_API_URL',
    defaultValue: 'http://127.0.0.1:8000',
  );
}
