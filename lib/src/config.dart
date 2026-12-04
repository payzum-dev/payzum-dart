import 'errors.dart';

/// Client configuration, validated once at construction.
class PayzumConfig {
  /// The production API host.
  ///
  /// Note that `api.payzum.com` does NOT serve the API; this host does.
  static const String production = 'https://merchant.payzum.com';

  /// Staging: isolated data and separate API keys.
  static const String sandbox = 'https://staging.payzum.com';

  PayzumConfig(
    this.apiKey, {
    this.baseUrl = production,
    this.timeout = const Duration(seconds: 30),
    this.maxRetries = 3,
  }) {
    // The server checks length >= 32 and nothing else — no hex, no fixed 64.
    // Being stricter here would reject keys the API accepts.
    if (apiKey.length < 32) {
      throw PayzumValidationException(
        'apiKey',
        'must be at least 32 characters; keys come from Dashboard → Settings → API Keys',
      );
    }

    if (!baseUrl.startsWith('https://')) {
      throw PayzumValidationException(
          'baseUrl', 'must be https — the API key travels in a header');
    }

    if (timeout < const Duration(seconds: 1)) {
      throw PayzumValidationException('timeout', 'must be at least 1 second');
    }

    if (maxRetries < 0) {
      throw PayzumValidationException('maxRetries', 'cannot be negative');
    }
  }

  final String apiKey;
  final String baseUrl;
  final Duration timeout;
  final int maxRetries;
}
