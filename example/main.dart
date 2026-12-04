import 'dart:io';

import 'package:payzum/payzum.dart';

/// Creates an invoice and prints its checkout URL.
///
/// ```bash
/// PAYZUM_API_KEY=… dart run example/main.dart
/// ```
Future<void> main() async {
  final apiKey = Platform.environment['PAYZUM_API_KEY'];

  if (apiKey == null) {
    stderr.writeln('PAYZUM_API_KEY is required');
    exit(2);
  }

  final client = PayzumClient(apiKey);
  final invoice = await client.payments.create(const CreatePaymentParams(
    priceAmount: '5.00',
    priceCurrency: 'usd',
    payCurrency: 'all',
    orderId: 'example-order',
    idempotencyKey: 'example-order',
  ));

  stdout.writeln('${invoice.paymentId} -> ${invoice.invoiceUrl}');
}
