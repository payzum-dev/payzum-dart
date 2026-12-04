import 'dart:convert' show utf8;

import 'package:crypto/crypto.dart' show Hmac, sha256, sha512;

import 'errors.dart';
import 'json_exact.dart';

/// Verification for the three webhook families Payzum sends.
///
/// They are NOT interchangeable, and confusing them is the most expensive
/// mistake you can make with this API — 20 of the 21 Payzum cart plugins read
/// `x-payzum-signature` (the mass-payout header) for a payment IPN. The signature
/// never verifies, deliveries 401, the gateway retries five times and
/// dead-letters, and the order is silently never fulfilled.
///
/// * payment IPN — HMAC-SHA-512, `x-nowpayments-sig`, key-sorted JSON
/// * CoinPayments IPN — HMAC-SHA-512, `HMAC`, form-urlencoded
/// * mass payout — HMAC-SHA-256, `X-Payzum-Signature`, JSON as sent
///
/// Header names are fixed and owned by this class. They are deliberately not
/// parameters: a setting is an invitation to fill it with the wrong value.
class WebhookVerifier {
  WebhookVerifier(this.secret,
      {this.replayWindow = const Duration(seconds: 600)}) {
    if (secret.isEmpty) {
      throw PayzumSignatureException(
        PayzumSignatureException.malformedPayload,
        'webhook secret is empty; it is shown once, at merchant creation or rotation',
      );
    }

    if (replayWindow <= Duration.zero) {
      throw PayzumSignatureException(
        PayzumSignatureException.malformedPayload,
        'replay window must be positive',
      );
    }
  }

  /// The five event types the payment IPN emits — five, not two.
  ///
  /// An integration that handles only paid/expired silently discards the three
  /// others, including the two that matter for security.
  static const List<String> ipnEventTypes = [
    'invoice.paid',
    'invoice.expired',
    'late_deposit_received',
    'wrong_token_received',
    'suspicious_token_received',
  ];

  static const String paymentIpnHeader = 'x-nowpayments-sig';
  static const String massPayoutHeader = 'x-payzum-signature';
  static const String coinPaymentsHeader = 'hmac';
  static const String eventIdHeader = 'x-payzum-event-id';

  static const List<String> _eventIdKeys = ['event_id', 'eventId', 'ipn_id'];

  final String secret;
  final Duration replayWindow;

  /// Verify a payment IPN and return its decoded payload.
  ///
  /// [rawBody] must be the bytes exactly as received, before any parsing.
  Map<String, Object?> verifyPaymentIpn(
    String rawBody,
    Map<String, String> headers, {
    DateTime? now,
  }) {
    _assertSignature(rawBody, headers, paymentIpnHeader, sha512: true);

    final payload = JsonExact.decode(rawBody);
    _assertFresh(payload['event_at'], now);

    // The event id is signed inside the body; the header is only an optimisation.
    // If they disagree, this is not the delivery that was signed.
    final headerId = eventId(headers);
    if (headerId != null && headerId != eventIdFromPayload(payload)) {
      throw PayzumSignatureException(
        PayzumSignatureException.badSignature,
        'x-payzum-event-id does not match the signed event_id',
      );
    }

    return payload;
  }

  /// Verify a mass-payout webhook and return its payload.
  Map<String, Object?> verifyMassPayout(
    String rawBody,
    Map<String, String> headers, {
    DateTime? now,
  }) {
    _assertSignature(rawBody, headers, massPayoutHeader, sha512: false);

    final payload = JsonExact.decode(rawBody);
    _assertFresh(payload['eventAt'], now);

    final headerId = eventId(headers);
    if (headerId != null && headerId != eventIdFromPayload(payload)) {
      throw PayzumSignatureException(
        PayzumSignatureException.badSignature,
        'x-payzum-event-id does not match the signed eventId',
      );
    }

    return payload;
  }

  /// Verify a CoinPayments-shaped IPN and return its form fields.
  ///
  /// No freshness check: the payload carries no timestamp, so a replay window is
  /// impossible. Deduplicating on `ipn_id` is the only defence available.
  Map<String, String> verifyCoinPaymentsIpn(
      String rawBody, Map<String, String> headers) {
    _assertSignature(rawBody, headers, coinPaymentsHeader, sha512: true);

    final fields = <String, String>{};

    for (final pair in rawBody.split('&')) {
      if (pair.isEmpty) {
        continue;
      }

      final separator = pair.indexOf('=');
      final key = separator < 0 ? pair : pair.substring(0, separator);
      final value = separator < 0 ? '' : pair.substring(separator + 1);

      fields[_decodeForm(key)] = _decodeForm(value);
    }

    return fields;
  }

  /// The deduplication id from the header.
  ///
  /// The header is NOT covered by the signature, so prefer [eventIdFromPayload].
  String? eventId(Map<String, String> headers) =>
      _headerValue(headers, eventIdHeader);

  /// The deduplication id carried INSIDE the signed body.
  static String? eventIdFromPayload(Map<String, Object?> payload) {
    for (final key in _eventIdKeys) {
      final value = payload[key];

      if (value is String && value.isNotEmpty) {
        return value;
      }
    }

    return null;
  }

  /// Whether the event is one of the five documented types.
  static bool isIpnEventType(String? eventType) =>
      eventType != null && ipnEventTypes.contains(eventType);

  void _assertSignature(
    String rawBody,
    Map<String, String> headers,
    String headerName, {
    required bool sha512,
  }) {
    final provided = _headerValue(headers, headerName);

    if (provided == null || provided.isEmpty) {
      throw PayzumSignatureException(
        PayzumSignatureException.missingHeader,
        'missing "$headerName" header. If you are seeing "x-payzum-signature" instead, '
        'that is the mass-payout header and this is a different webhook family.',
      );
    }

    final expected = _hmac(rawBody, sha512);
    final given = provided.trim().toLowerCase();

    // Hex is case-insensitive. Compare lengths before anything else, so a
    // truncated signature cannot reach the comparison at all.
    if (given.length != expected.length) {
      throw PayzumSignatureException(
        PayzumSignatureException.badSignature,
        'webhook signature has the wrong length',
      );
    }

    if (!_constantTimeEquals(expected, given)) {
      throw PayzumSignatureException(
        PayzumSignatureException.badSignature,
        'signature does not match. Verify against the RAW request bytes before parsing the JSON — '
        're-serialising reorders keys and breaks it.',
      );
    }
  }

  /// The expected signature as lowercase hex.
  String _hmac(String rawBody, bool useSha512) =>
      Hmac(useSha512 ? sha512 : sha256, utf8.encode(secret))
          .convert(utf8.encode(rawBody))
          .toString();

  /// Compare two hex strings without an early exit.
  bool _constantTimeEquals(String expected, String given) {
    var difference = 0;

    for (var index = 0; index < expected.length; index++) {
      difference |= expected.codeUnitAt(index) ^ given.codeUnitAt(index);
    }

    return difference == 0;
  }

  void _assertFresh(Object? rawTimestamp, DateTime? now) {
    if (rawTimestamp is! String || rawTimestamp.isEmpty) {
      throw PayzumSignatureException(
        PayzumSignatureException.malformedPayload,
        'signed payload carries no usable timestamp, so replay cannot be ruled out',
      );
    }

    final seconds = int.tryParse(rawTimestamp);

    if (seconds == null || seconds < 0) {
      throw PayzumSignatureException(
        PayzumSignatureException.malformedPayload,
        'event timestamp is not a unix second',
      );
    }

    final current = (now ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;

    // Guard both directions: a far-future timestamp is clock skew or a forged
    // replay, and neither should be accepted.
    if ((current - seconds).abs() > replayWindow.inSeconds) {
      throw PayzumSignatureException(
        PayzumSignatureException.staleEvent,
        'event timestamp $seconds is outside the ${replayWindow.inSeconds}s window around $current. '
        'The signature is valid — this is a replay guard.',
      );
    }
  }

  /// Case-insensitive header lookup, including the CGI form.
  ///
  /// Frameworks normalise header casing differently — shelf passes lower-case,
  /// some proxies keep the CGI underscore form — and matching case-sensitively
  /// would work in development and fail in production.
  static String? _headerValue(Map<String, String> headers, String name) {
    final direct = headers[name];

    if (direct != null) {
      return direct;
    }

    final want = name.toLowerCase().replaceAll('_', '-');

    for (final entry in headers.entries) {
      final normalised = entry.key.toLowerCase().replaceAll('_', '-');

      if (normalised == want || normalised == 'http-$want') {
        return entry.value;
      }
    }

    return null;
  }

  static String _decodeForm(String value) {
    try {
      // In form encoding a '+' is a space, and a literal plus arrives as %2B.
      return Uri.decodeQueryComponent(value.replaceAll('+', ' '));
    } on ArgumentError {
      return value;
    }
  }
}
