import 'errors.dart';

/// One canonical payment status, mapped from the two vocabularies the API uses.
///
/// The merchant surface emits five values and the buyer surface emits six, with no
/// name in common. Without one mapping every integrator invents their own, and the
/// interesting cases are exactly where they get it wrong.
enum PaymentStatus {
  /// The invoice exists and nothing has arrived yet.
  waiting('waiting'),

  /// Some of the amount arrived. Not paid in full.
  partiallyPaid('partially_paid'),

  /// Paid in full. The only state safe to fulfil.
  finished('finished'),

  /// The invoice expired before it was paid.
  expired('expired'),

  /// The payment failed.
  failed('failed');

  const PaymentStatus(this.wire);

  /// The value the merchant surface uses.
  final String wire;

  /// No further transitions happen from here.
  bool get isTerminal => this == finished || this == expired || this == failed;

  /// The invoice was paid in full and is safe to fulfil.
  bool get isPaid => this == finished;

  /// Map `payment_status` from the merchant surface.
  ///
  /// Only these five ever appear. `unconfirmed` does not exist — older docs
  /// listed it. `overpaid` arrives as [finished] and `cancelled` as [failed].
  static PaymentStatus fromMerchant(String value) {
    for (final status in PaymentStatus.values) {
      if (status.wire == value) {
        return status;
      }
    }

    throw PayzumUnknownStatusException('merchant', value);
  }

  /// Map `status` from the buyer surface (`GET /v1/invoices/{id}/status`).
  ///
  /// `overpaid` collapses to [finished] and `cancelled` to [failed], so both
  /// surfaces produce the same canonical value for the same invoice.
  static PaymentStatus fromBuyer(String value) => switch (value) {
        'pending' => PaymentStatus.waiting,
        'partial' => PaymentStatus.partiallyPaid,
        'paid' || 'overpaid' => PaymentStatus.finished,
        'expired' => PaymentStatus.expired,
        'cancelled' => PaymentStatus.failed,
        _ => throw PayzumUnknownStatusException('buyer', value),
      };
}
