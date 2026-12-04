import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show Hmac, sha512;

import 'package:payzum/payzum.dart';
import 'package:test/test.dart';

/// Records requests and replays a scripted response queue.
class FakeTransport implements PayzumTransport {
  final List<PayzumRequest> calls = [];
  final List<PayzumResponse> responses = [];
  final List<PayzumException> errors = [];

  FakeTransport respond(PayzumResponse response) {
    responses.add(response);
    return this;
  }

  FakeTransport fail(PayzumException error) {
    errors.add(error);
    return this;
  }

  @override
  Future<PayzumResponse> send(PayzumRequest request) async {
    calls.add(request);

    final index = calls.length - 1;

    if (index < errors.length) {
      throw errors[index];
    }

    return index < responses.length
        ? responses[index]
        : PayzumResponse(200, '{}');
  }
}

final String testKey = 'k' * 64;

PayzumClient client(FakeTransport transport, List<Duration> sleeps) =>
    PayzumClient(
      testKey,
      timeout: const Duration(seconds: 2),
      transport: transport,
      sleeper: (delay) async => sleeps.add(delay),
    );

PayzumResponse errorResponse(int status, String code,
        [Map<String, String>? headers]) =>
    PayzumResponse(
        status, '{"statusCode":$status,"code":"$code","message":"x"}', headers);

PayzumResponse created([String id = 'pzi_x']) => PayzumResponse(
      201,
      '{"payment_id":"$id","payment_status":"waiting",'
      '"invoice_url":"https://checkout.example/$id","pay_currency":null}',
    );

void main() {
  group('JsonExact', () {
    test('keeps every digit when decoding', () {
      final decoded = JsonExact.decode(
        '{"pay_amount":0.123456789012345678,"actually_paid":12345678901234567890}',
      );

      expect(decoded['pay_amount'], '0.123456789012345678');
      expect(decoded['actually_paid'], '12345678901234567890');
    });

    test('leaves digits inside strings alone', () {
      final decoded = JsonExact.decode(
        '{"order_id":"ORDER-12345","desc":"say \\"42\\" now","amount":1.5}',
      );

      expect(decoded['order_id'], 'ORDER-12345');
      expect(decoded['desc'], 'say "42" now');
      expect(decoded['amount'], '1.5');
    });

    test('rejects malformed input', () {
      for (final input in ['', '{', '[1,2]', 'null']) {
        expect(() => JsonExact.decode(input),
            throwsA(isA<PayzumValidationException>()),
            reason: input);
      }
    });

    test('emits the named field as an exact number and keeps lookalikes quoted',
        () {
      final body = JsonExact.encodeExact(
        {'price_amount': '0.123456789012345678', 'order_id': 'ORDER-49.99'},
        ['price_amount'],
      );

      expect(body, contains('"price_amount":0.123456789012345678'));
      expect(body, isNot(contains('"price_amount":"')));
      expect(body, contains('"order_id":"ORDER-49.99"'));
    });

    test('refuses anything that is not a plain decimal', () {
      for (final amount in [
        '1,"admin":true',
        '1 ',
        '1_000',
        '0x1p-2',
        'NaN',
        'Infinity',
        '+1',
        ''
      ]) {
        expect(
          () =>
              JsonExact.encodeExact({'price_amount': amount}, ['price_amount']),
          throwsA(isA<PayzumValidationException>()),
          reason: amount,
        );
      }
    });

    test('refuses a container because unquoting would be ambiguous', () {
      expect(
        () =>
            JsonExact.encodeExact({'metadata': <String, Object?>{}}, const []),
        throwsA(isA<PayzumValidationException>()),
      );
    });

    test('positivity is decided on the mantissa', () {
      expect(JsonExact.isPositiveDecimal('0e10'), isFalse);
      expect(JsonExact.isPositiveDecimal('49.99'), isTrue);
      expect(JsonExact.isPositiveDecimal('-1'), isFalse);
      expect(JsonExact.isPositiveDecimal('0.0'), isFalse);
    });
  });

  group('WebhookVerifier', () {
    late Map<String, Object?> corpus;
    late WebhookVerifier verifier;
    final fixedNow =
        DateTime.fromMillisecondsSinceEpoch(1788000000 * 1000, isUtc: true);

    setUpAll(() {
      final file = File('testdata/webhook-signatures.json');
      corpus = JsonExact.decode(file.readAsStringSync());
      verifier = WebhookVerifier(
        corpus['secret']! as String,
        replayWindow: const Duration(seconds: 600),
      );
    });

    Map<String, Object?> scheme(String name) =>
        (corpus['schemes']! as Map<String, Object?>)[name]!
            as Map<String, Object?>;

    test('matches every payment IPN vector', () {
      for (final testCase in scheme('payment_ipn')['cases']! as List<Object?>) {
        final entry = testCase! as Map<String, Object?>;
        var accepted = true;

        try {
          verifier.verifyPaymentIpn(
            entry['body']! as String,
            {'x-nowpayments-sig': entry['signature']! as String},
            now: fixedNow,
          );
        } on PayzumSignatureException {
          accepted = false;
        }

        expect(accepted, entry['valid'], reason: entry['name']! as String);
      }
    });

    test('matches every mass payout vector', () {
      for (final testCase in scheme('mass_payout')['cases']! as List<Object?>) {
        final entry = testCase! as Map<String, Object?>;
        var accepted = true;

        try {
          verifier.verifyMassPayout(
            entry['body']! as String,
            {'X-Payzum-Signature': entry['signature']! as String},
            now: fixedNow,
          );
        } on PayzumSignatureException {
          accepted = false;
        }

        expect(accepted, entry['valid'], reason: entry['name']! as String);
      }
    });

    test('matches every CoinPayments vector', () {
      for (final testCase
          in scheme('coinpayments_ipn')['cases']! as List<Object?>) {
        final entry = testCase! as Map<String, Object?>;
        var accepted = true;

        try {
          verifier.verifyCoinPaymentsIpn(
            entry['body']! as String,
            {'HMAC': entry['signature']! as String},
          );
        } on PayzumSignatureException {
          accepted = false;
        }

        expect(accepted, entry['valid'], reason: entry['name']! as String);
      }
    });

    test('rejects the mass-payout header for a payment IPN', () {
      final valid = (scheme('payment_ipn')['cases']! as List<Object?>).first!
          as Map<String, Object?>;

      expect(
        () => verifier.verifyPaymentIpn(
          valid['body']! as String,
          {'X-Payzum-Signature': valid['signature']! as String},
          now: fixedNow,
        ),
        throwsA(
          isA<PayzumSignatureException>().having(
            (error) => error.reason,
            'reason',
            PayzumSignatureException.missingHeader,
          ),
        ),
      );
    });

    test('accepts the three header spellings', () {
      final valid = (scheme('payment_ipn')['cases']! as List<Object?>).first!
          as Map<String, Object?>;

      for (final spelling in [
        'X-NowPayments-Sig',
        'x-nowpayments-sig',
        'HTTP_X_NOWPAYMENTS_SIG'
      ]) {
        expect(
          () => verifier.verifyPaymentIpn(
            valid['body']! as String,
            {spelling: valid['signature']! as String},
            now: fixedNow,
          ),
          returnsNormally,
        );
      }
    });

    test('rejects a header that disagrees with the signed event id', () {
      final payload = {
        'payment_status': 'finished',
        'event_at': fixedNow.millisecondsSinceEpoch ~/ 1000,
        'event_id': 'ipn_signed',
      };
      final body = jsonEncode(payload);
      final signature = Hmac(sha512, utf8.encode(corpus['secret']! as String))
          .convert(utf8.encode(body))
          .toString();

      expect(
        () => verifier.verifyPaymentIpn(
          body,
          {'x-nowpayments-sig': signature, 'x-payzum-event-id': 'ipn_forged'},
          now: fixedNow,
        ),
        throwsA(
          isA<PayzumSignatureException>().having(
            (error) => error.reason,
            'reason',
            PayzumSignatureException.badSignature,
          ),
        ),
      );
    });

    test('reads the signed event id from any of the three field names', () {
      expect(WebhookVerifier.eventIdFromPayload({'event_id': 'a'}), 'a');
      expect(WebhookVerifier.eventIdFromPayload({'eventId': 'b'}), 'b');
      expect(WebhookVerifier.eventIdFromPayload({'ipn_id': 'c'}), 'c');
      expect(WebhookVerifier.eventIdFromPayload(const {}), isNull);
    });

    test('types the five event types', () {
      expect(WebhookVerifier.ipnEventTypes, hasLength(5));
      expect(WebhookVerifier.isIpnEventType('wrong_token_received'), isTrue);
      expect(WebhookVerifier.isIpnEventType('invoice.partial'), isFalse);
    });

    test('rejects an empty secret and a flat window', () {
      expect(
          () => WebhookVerifier(''), throwsA(isA<PayzumSignatureException>()));
      expect(
        () => WebhookVerifier('secret', replayWindow: Duration.zero),
        throwsA(isA<PayzumSignatureException>()),
      );
    });

    test('rejects a stale and a future event', () {
      for (final offset in [-700, 700]) {
        final payload = {
          'payment_status': 'finished',
          'event_at': (fixedNow.millisecondsSinceEpoch ~/ 1000) + offset,
          'event_id': 'ipn_x',
        };
        final body = jsonEncode(payload);
        final signature = Hmac(sha512, utf8.encode(corpus['secret']! as String))
            .convert(utf8.encode(body))
            .toString();

        expect(
          () => verifier.verifyPaymentIpn(
            body,
            {'x-nowpayments-sig': signature},
            now: fixedNow,
          ),
          throwsA(
            isA<PayzumSignatureException>().having(
              (error) => error.reason,
              'reason',
              PayzumSignatureException.staleEvent,
            ),
          ),
        );
      }
    });

    test('rejects a payload with no timestamp', () {
      const body = '{"payment_status":"finished"}';
      final signature = Hmac(sha512, utf8.encode(corpus['secret']! as String))
          .convert(utf8.encode(body))
          .toString();

      expect(
        () => verifier.verifyPaymentIpn(body, {'x-nowpayments-sig': signature},
            now: fixedNow),
        throwsA(
          isA<PayzumSignatureException>().having(
            (error) => error.reason,
            'reason',
            PayzumSignatureException.malformedPayload,
          ),
        ),
      );
    });
  });

  group('Client', () {
    late List<Duration> sleeps;

    setUp(() => sleeps = []);

    test('retries a retryable code and then succeeds', () async {
      final transport = FakeTransport()
        ..respond(errorResponse(500, 'INTERNAL_ERROR'))
        ..respond(PayzumResponse(200, '{"status":"ok"}'));

      await client(transport, sleeps).health();

      expect(transport.calls, hasLength(2));
    });

    test('does not retry QUOTA_EXCEEDED, even though it is a 429', () async {
      final transport = FakeTransport()
        ..respond(errorResponse(429, 'QUOTA_EXCEEDED'));

      await expectLater(
        client(transport, sleeps).payments.list(),
        throwsA(isA<PayzumApiException>()
            .having((error) => error.isRetryable, 'retryable', isFalse)),
      );

      expect(transport.calls, hasLength(1));
    });

    test('honours Retry-After over backoff', () async {
      final transport = FakeTransport()
        ..respond(
            errorResponse(429, 'RATE_LIMIT_EXCEEDED', {'retry-after': '60'}))
        ..respond(PayzumResponse(200, '{"status":"ok"}'));

      await client(transport, sleeps).health();

      expect(sleeps.first.inSeconds, greaterThanOrEqualTo(60));
    });

    test('clamps an absurd Retry-After', () async {
      final transport = FakeTransport()
        ..respond(errorResponse(
            429, 'RATE_LIMIT_EXCEEDED', {'retry-after': '999999999999'}))
        ..respond(PayzumResponse(200, '{"status":"ok"}'));

      await client(transport, sleeps).health();

      expect(sleeps.first.inSeconds, lessThanOrEqualTo(61));
    });

    test('never retries a create without an idempotency key', () async {
      final transport = FakeTransport()
        ..respond(errorResponse(500, 'INTERNAL_ERROR'));

      await expectLater(
        client(transport, sleeps).payments.create(
              const CreatePaymentParams(
                  priceAmount: '1.00',
                  priceCurrency: 'usd',
                  payCurrency: 'all'),
            ),
        throwsA(isA<PayzumApiException>()),
      );

      expect(transport.calls, hasLength(1));
      expect(sleeps, isEmpty);
    });

    test('retries a create with a key after the consistency window', () async {
      final transport = FakeTransport()
        ..respond(errorResponse(500, 'INTERNAL_ERROR'))
        ..respond(created());

      await client(transport, sleeps).payments.create(
            const CreatePaymentParams(
              priceAmount: '1.00',
              priceCurrency: 'usd',
              payCurrency: 'all',
              idempotencyKey: 'order-1',
            ),
          );

      expect(transport.calls, hasLength(2));
      expect(transport.calls.first.headers['Idempotency-Key'], 'order-1');
      expect(sleeps.first.inSeconds, greaterThanOrEqualTo(60));
      expect(transport.calls.last.body, transport.calls.first.body);
    });

    test('does not retry a transport failure on create', () async {
      final transport = FakeTransport()
        ..fail(PayzumTransportException('timeout'));

      await expectLater(
        client(transport, sleeps).payments.create(
              const CreatePaymentParams(
                  priceAmount: '1.00',
                  priceCurrency: 'usd',
                  payCurrency: 'all'),
            ),
        throwsA(isA<PayzumTransportException>()),
      );

      expect(transport.calls, hasLength(1));
    });

    test('surfaces a non-JSON error as a typed error', () async {
      final transport = FakeTransport()
        ..respond(PayzumResponse(502, '<html>bad gateway</html>'));

      await expectLater(
        client(transport, sleeps).payments.get('x'),
        throwsA(
          isA<PayzumApiException>()
              .having((error) => error.statusCode, 'status', 502)
              .having((error) => error.code, 'code', 'UNKNOWN'),
        ),
      );
    });

    test('surfaces an unknown code instead of swallowing it', () async {
      final transport = FakeTransport()
        ..respond(errorResponse(400, 'SOMETHING_NEW'));

      await expectLater(
        client(transport, sleeps).payments.get('x'),
        throwsA(
          isA<PayzumApiException>()
              .having((error) => error.code, 'code', 'SOMETHING_NEW')
              .having((error) => error.isKnownCode, 'known', isFalse),
        ),
      );
    });

    test(
        'sends no API key on public endpoints and no Content-Type without a body',
        () async {
      final transport = FakeTransport()
        ..respond(PayzumResponse(200, '{"status":"ok"}'));

      await client(transport, sleeps).health();

      expect(transport.calls.first.headers.containsKey('x-api-key'), isFalse);
      expect(
          transport.calls.first.headers.containsKey('Content-Type'), isFalse);
      expect(transport.calls.first.url, endsWith('/v1/status'));
    });

    test('identifies itself in the User-Agent', () async {
      final transport = FakeTransport()
        ..respond(PayzumResponse(200, '{"status":"ok"}'));

      await client(transport, sleeps).health();

      expect(transport.calls.first.headers['User-Agent'],
          startsWith('payzum-dart/'));
    });

    test(
        'rejects a short key, plain http, a sub-second timeout and a negative budget',
        () {
      expect(() => PayzumConfig('too-short'),
          throwsA(isA<PayzumValidationException>()));
      expect(() => PayzumConfig('k' * 32), returnsNormally);
      expect(
        () => PayzumConfig(testKey, baseUrl: 'http://merchant.payzum.com'),
        throwsA(isA<PayzumValidationException>()),
      );
      expect(
        () => PayzumConfig(testKey, timeout: const Duration(milliseconds: 500)),
        throwsA(isA<PayzumValidationException>()),
      );
      expect(
        () => PayzumConfig(testKey, maxRetries: -1),
        throwsA(isA<PayzumValidationException>()),
      );
    });

    test('sandbox points at staging', () {
      final sandbox = PayzumClient.sandbox(testKey);

      expect(sandbox.config.baseUrl, PayzumConfig.sandbox);
      expect(PayzumClient.consistencyWindowSeconds, 60);
    });

    test('reports a create without a checkout URL', () async {
      final transport = FakeTransport()
        ..respond(
            PayzumResponse(201, '{"payment_id":"pzi_x","invoice_url":null}'));

      await expectLater(
        client(transport, sleeps).payments.create(
              const CreatePaymentParams(
                  priceAmount: '1', priceCurrency: 'usd', payCurrency: 'all'),
            ),
        throwsA(isA<PayzumMissingInvoiceUrlException>()),
      );
    });

    test('list validates its arguments locally', () async {
      final payzum = client(FakeTransport(), sleeps);

      for (final call in [
        () => payzum.payments.list(limit: 0),
        () => payzum.payments.list(limit: 101),
        () => payzum.payments.list(page: -1),
        () => payzum.payments.list(sortBy: 'nonsense'),
        () => payzum.payments.list(orderBy: 'sideways'),
      ]) {
        await expectLater(call(), throwsA(isA<PayzumValidationException>()));
      }
    });
  });

  group('resources', () {
    late List<Duration> sleeps;

    setUp(() => sleeps = []);

    test('reads currencies_detailed and caches a copy', () async {
      final transport = FakeTransport()
        ..respond(
          PayzumResponse(
            200,
            '{"currencies":[],"currencies_detailed":[{"code":"usdcmatic","symbol":"usdc",'
            '"chain":"matic","min_amount_usd":"2","decimals":"6"}]}',
          ),
        );

      final payzum = client(transport, sleeps);

      expect(await payzum.currencies.list(), hasLength(1));
      expect((await payzum.currencies.find('usdcmatic'))!.network, 'matic');
      expect(await payzum.currencies.find('nope'), isNull);
      expect(await payzum.currencies.onChain('matic'), hasLength(1));
      expect(transport.calls, hasLength(1));
      expect(transport.calls.first.headers.containsKey('x-api-key'), isFalse);

      payzum.currencies.invalidate();
      await payzum.currencies.list();
      expect(transport.calls, hasLength(2));
    });

    test('maps the camelCase buyer surface', () async {
      final transport = FakeTransport()
        ..respond(
          PayzumResponse(
            200,
            '{"id":"pzi_aaaaaaaaaaaaaaaaaaaaaaaa","status":"overpaid","payAmount":"49.99",'
            '"payCurrency":"usdcmatic","amountReceived":"50.00"}',
          ),
        );

      final invoice = await client(transport, sleeps)
          .invoices
          .status('pzi_aaaaaaaaaaaaaaaaaaaaaaaa');

      expect(invoice.status, PaymentStatus.finished);
      expect(invoice.payAmount, '49.99');
      expect(invoice.amountReceived, '50.00');
      expect(transport.calls.first.headers.containsKey('x-api-key'), isFalse);
    });

    test('rejects a malformed invoice id and an unknown status', () async {
      final payzum = client(FakeTransport(), sleeps);

      for (final id in [
        'not-an-id',
        'pzi_short',
        'pzi_UPPERaaaaaaaaaaaaaaaaaaaa'
      ]) {
        await expectLater(payzum.invoices.status(id),
            throwsA(isA<PayzumValidationException>()));
      }

      final transport = FakeTransport()
        ..respond(PayzumResponse(200, '{"status":"teleported"}'));

      await expectLater(
        client(transport, sleeps)
            .invoices
            .status('pzi_aaaaaaaaaaaaaaaaaaaaaaaa'),
        throwsA(isA<PayzumUnknownStatusException>()),
      );
    });

    test('parses the pagination envelope', () async {
      final transport = FakeTransport()
        ..respond(
          PayzumResponse(
            200,
            '{"data":[{"payment_id":"pzi_a"}],"limit":10,"page":0,"pagesCount":2,"total":2}',
          ),
        );

      final page = await client(transport, sleeps).payments.list();

      expect(page.items, hasLength(1));
      expect(page.total, 2);
      expect(page.pagesCount, 2);
      expect(page.limit, 10);
    });

    test('rates are public and validated', () async {
      final transport = FakeTransport()
        ..respond(PayzumResponse(200, '{"estimated_amount":"1"}'))
        ..respond(PayzumResponse(200, '{"min_amount":"2"}'));

      final payzum = client(transport, sleeps);

      expect(
        (await payzum.rates.estimate(
            amount: '49.99', from: 'usd', to: 'usdcmatic'))['estimated_amount'],
        '1',
      );
      expect(
          (await payzum.rates
              .minAmount(from: 'usd', to: 'usdcmatic'))['min_amount'],
          '2');
      expect(transport.calls.first.headers.containsKey('x-api-key'), isFalse);

      await expectLater(
        payzum.rates.estimate(amount: 'NaN', from: 'usd', to: 'usdcmatic'),
        throwsA(isA<PayzumValidationException>()),
      );
    });

    test('status mapping is strict on both surfaces', () {
      expect(PaymentStatus.fromMerchant('finished'), PaymentStatus.finished);
      expect(() => PaymentStatus.fromMerchant('unconfirmed'),
          throwsA(isA<PayzumUnknownStatusException>()));
      expect(PaymentStatus.fromBuyer('overpaid'), PaymentStatus.finished);
      expect(PaymentStatus.fromBuyer('cancelled'), PaymentStatus.failed);
      expect(PaymentStatus.finished.isPaid, isTrue);
      expect(PaymentStatus.partiallyPaid.isPaid, isFalse);
      expect(PaymentStatus.values, hasLength(5));
    });

    test('defines sixteen codes with exactly three retryable', () {
      expect(ErrorCodes.all, hasLength(16));
      expect(ErrorCodes.retryable, hasLength(3));
      expect(ErrorCodes.isRetryable('QUOTA_EXCEEDED'), isFalse);
      expect(ErrorCodes.isKnown('SOMETHING_NEW'), isFalse);
    });

    test('create guards reject input the API would reject', () async {
      final payzum = client(FakeTransport(), sleeps);

      await expectLater(
        payzum.payments.create(
          const CreatePaymentParams(
            priceAmount: '49.99',
            priceCurrency: 'usd',
            payCurrency: 'all',
            pricingMode: 'direct',
          ),
        ),
        throwsA(isA<PayzumValidationException>()),
      );

      for (final amount in [
        '0',
        '0.00',
        'NaN',
        'Infinity',
        '-1',
        '1_000',
        '+1'
      ]) {
        await expectLater(
          payzum.payments.create(
            CreatePaymentParams(
                priceAmount: amount, priceCurrency: 'usd', payCurrency: 'all'),
          ),
          throwsA(isA<PayzumValidationException>()),
          reason: amount,
        );
      }

      await expectLater(
        payzum.payments.create(
          const CreatePaymentParams(
            priceAmount: '1',
            priceCurrency: 'usd',
            payCurrency: 'all',
            ipnCallbackUrl: 'http://insecure.example/hook',
          ),
        ),
        throwsA(isA<PayzumValidationException>()),
      );
    });
  });
}
