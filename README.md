# Payzum — official Dart SDK

Non-custodial crypto and stablecoin payments for Dart and Flutter applications.
The SDK owns the four things that break payment integrations: webhook signature
verification, exact decimal amounts, the retry policy, and the status vocabulary.

**Docs** · https://merchant.payzum.com/docs  
**Site** · https://payzum.com  
**Agent index** · https://merchant.payzum.com/llms.txt

```yaml
dependencies:
  payzum: ^0.1.0
```

Dart 3.0 or newer. One dependency, `crypto`, which is the Dart team's own
package: HMAC is not in `dart:core`, and hand-rolling SHA-512 in a payment SDK
would be exactly the crypto not to invent.

## Charge a customer

```dart
final client = PayzumClient(apiKey);

final invoice = await client.payments.create(const CreatePaymentParams(
  priceAmount: '49.99',   // String: nothing is rounded on the way in
  priceCurrency: 'usd',
  payCurrency: 'all',     // the buyer picks the coin on the hosted checkout
  orderId: 'ORDER-12345',
  ipnCallbackUrl: 'https://shop.example/webhooks/payzum',
  successUrl: 'https://shop.example/thanks',
  cancelUrl: 'https://shop.example/cart',
  idempotencyKey: 'ORDER-12345',
));

// Send the buyer to invoice.invoiceUrl.
```

Always send an `idempotencyKey`: without one the SDK refuses to retry a create,
because a blind retry can mint a second real invoice and charge twice.

A 201 with no checkout URL throws `PayzumMissingInvoiceUrlException` carrying the
`paymentId`, so the draft can still be read.

## Get notified when it's paid

```dart
Future<Response> webhook(Request request) async {
  // Cap the unauthenticated body before reading it.
  final raw = await request.readAsString();
  if (raw.length > 1 << 20) {
    return Response('too large', statusCode: 413);
  }

  final verifier = PayzumClient.webhooks(webhookSecret);

  final Map<String, Object?> payload;
  try {
    payload = verifier.verifyPaymentIpn(raw, request.headers);
  } on PayzumSignatureException catch (error) {
    final status = error.reason == PayzumSignatureException.malformedPayload ? 400 : 401;
    return Response(error.reason, statusCode: status);
  }

  // Deduplicate on the id INSIDE the signed body, never on a header: the header
  // is not covered by the HMAC.
  final eventId = WebhookVerifier.eventIdFromPayload(payload);
  if (await alreadyApplied(eventId)) {
    return Response('duplicate');
  }

  final status = PaymentStatus.fromMerchant(payload['payment_status']! as String);
  if (status.isPaid) {
    await fulfil(payload['order_id']! as String);
  }

  return Response('ok');
}
```

The order is fulfilled **from the signed notification, never from the buyer's
return**. A closed tab must not lose a paid order.

## Statuses

| Merchant (`payment_status`) | Buyer (`status`) |
|---|---|
| `waiting` | `pending` |
| `partially_paid` | `partial` |
| `finished` | `paid`, **`overpaid`** |
| `expired` | `expired` |
| `failed` | `cancelled` |

`PaymentStatus.fromMerchant` and `fromBuyer` throw `PayzumUnknownStatusException`
for anything else instead of guessing. `Payment.status` returns `null` for a value
this version does not know, which is the safe default.

Five IPN event types exist, two of them security-relevant:
`wrong_token_received` and `suspicious_token_received`.

## Errors

Branch on the code, never on the message.

```dart
try {
  await client.payments.get('pzi_…');
} on PayzumApiException catch (error) {
  if (error.code == ErrorCodes.paymentNotFound) return notFound();
  if (error.isRetryable) return retryLater();
  rethrow;
} on PayzumTransportException {
  // No HTTP response at all: DNS, TLS, timeout, reset. The server's state is
  // unknown, so a create is not retried after one unless it carried a key.
}
```

Exactly three of the sixteen codes are retryable, and `QUOTA_EXCEEDED` — which
arrives as a 429 — is deliberately not one of them.

## Amounts are exact

Every monetary field decodes to its exact source text, never a `double`:

```dart
final invoice = await client.payments.get('pzi_…');
print(invoice.priceAmount); // "0.123456789012345678"
```

The reader keeps each number as the literal text between separators, and the
writer validates the literal against a strict grammar before emitting it
unquoted, so `NaN`, `Infinity`, `1_000` and hex floats are rejected before
anything is sent.

The buyer surface is the exact source for a settled amount:

```dart
final status = await client.invoices.status('pzi_…');
print('${status.payAmount} received ${status.amountReceived}');
```

The ceiling worth knowing: the gateway casts to double before serialising, so the
merchant surface may already have lost digits upstream.

## Testing your integration

- `PayzumClient.sandbox(key)` points at `https://staging.payzum.com`, which has
  isolated data and **separate API keys**.
- Unit tests: implement `PayzumTransport` and pass a fake plus a `sleeper`, so
  backoff is asserted instead of slept.
- Flutter: the SDK is pure Dart, no `dart:ui`, so it runs on mobile, desktop and
  the server. Use `HttpTransport(caFile: …)` only for a corporate proxy.
- Contract tests: `payzum-dev/payzum-conformance` runs this SDK against a real
  HTTPS fake API and compares it with the other languages.

MIT licensed. See `llms.txt` for the one-page summary agents read first.
