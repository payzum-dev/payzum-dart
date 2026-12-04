/// The sixteen error codes the API emits.
///
/// Branch on the code, never on the message: message text changes between
/// releases.
abstract final class ErrorCodes {
  static const String apiKeyMissing = 'API_KEY_MISSING';
  static const String apiKeyMalformed = 'API_KEY_MALFORMED';
  static const String apiKeyNotFound = 'API_KEY_NOT_FOUND';
  static const String merchantSuspended = 'MERCHANT_SUSPENDED';
  static const String rateLimitExceeded = 'RATE_LIMIT_EXCEEDED';
  static const String invalidRequest = 'INVALID_REQUEST';
  static const String currencyNotSupported = 'CURRENCY_NOT_SUPPORTED';
  static const String rateProviderDown = 'RATE_PROVIDER_DOWN';
  static const String quotaExceeded = 'QUOTA_EXCEEDED';
  static const String paymentNotFound = 'PAYMENT_NOT_FOUND';
  static const String internalError = 'INTERNAL_ERROR';
  static const String amountBelowMinimum = 'AMOUNT_BELOW_MINIMUM';
  static const String noEligibleCurrencies = 'NO_ELIGIBLE_CURRENCIES';
  static const String rangeTooLarge = 'RANGE_TOO_LARGE';
  static const String exportHistoryUnavailable = 'EXPORT_HISTORY_UNAVAILABLE';
  static const String reportNotFound = 'REPORT_NOT_FOUND';

  static const Set<String> all = {
    apiKeyMissing,
    apiKeyMalformed,
    apiKeyNotFound,
    merchantSuspended,
    rateLimitExceeded,
    invalidRequest,
    currencyNotSupported,
    rateProviderDown,
    quotaExceeded,
    paymentNotFound,
    internalError,
    amountBelowMinimum,
    noEligibleCurrencies,
    rangeTooLarge,
    exportHistoryUnavailable,
    reportNotFound,
  };

  /// Only three are worth retrying.
  ///
  /// [quotaExceeded] arrives as a 429 and is deliberately excluded: it means too
  /// many invoices are open at once, so retrying makes it worse.
  static const Set<String> retryable = {
    rateLimitExceeded,
    internalError,
    rateProviderDown,
  };

  static bool isKnown(String? code) => code != null && all.contains(code);

  static bool isRetryable(String? code) =>
      code != null && retryable.contains(code);
}
