import 'error_codes.dart';

/// Base class for everything this SDK throws.
class PayzumException implements Exception {
  PayzumException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Raised locally, before any network call, when the caller's input cannot work.
class PayzumValidationException extends PayzumException {
  PayzumValidationException(this.field, String message)
      : super('$field: $message');

  final String field;
}

/// No HTTP response came back at all: DNS, TLS, timeout or reset.
///
/// The server's state is unknown, which is why a create is not retried after one
/// unless it carried an idempotency key.
class PayzumTransportException extends PayzumException {
  PayzumTransportException(super.message);
}

/// A structured error returned by the API.
class PayzumApiException extends PayzumException {
  PayzumApiException({
    required this.statusCode,
    required this.code,
    required String message,
    this.legacySlug,
    this.retryAfterSeconds,
  })  : serverMessage = message,
        super('payzum: $statusCode $code: $message');

  final int statusCode;

  /// The raw code, even when the API adds one this SDK does not know.
  final String code;

  /// The message the server sent. Diagnostic only.
  final String serverMessage;

  /// The buyer surface's legacy `error` slug, when the API sent one.
  final String? legacySlug;

  /// Seconds the server asked us to wait, when it said so.
  final int? retryAfterSeconds;

  bool get isKnownCode => ErrorCodes.isKnown(code);

  bool get isRetryable => ErrorCodes.isRetryable(code);
}

/// The API sent a status this SDK version does not know.
///
/// Deliberately not a validation error: the caller's input is fine, the server's
/// vocabulary changed, and guessing would be worse than failing.
class PayzumUnknownStatusException extends PayzumException {
  PayzumUnknownStatusException(this.surface, this.value)
      : super('payzum: unknown $surface status "$value"');

  final String surface;
  final String value;
}

/// A webhook signature did not verify.
///
/// An exception and never a boolean: a boolean can be ignored by accident.
class PayzumSignatureException extends PayzumException {
  PayzumSignatureException(this.reason, String message)
      : super('payzum webhook signature: $reason: $message');

  static const String missingHeader = 'missing_header';
  static const String badSignature = 'bad_signature';
  static const String staleEvent = 'stale_event';
  static const String malformedPayload = 'malformed_payload';

  final String reason;
}

/// A create succeeded but carries no checkout URL.
class PayzumMissingInvoiceUrlException extends PayzumException {
  PayzumMissingInvoiceUrlException(this.paymentId)
      : super(
          paymentId == null
              ? 'payzum: invoice has no invoice_url'
              : 'payzum: invoice has no invoice_url (payment_id $paymentId)',
        );

  final String? paymentId;
}
