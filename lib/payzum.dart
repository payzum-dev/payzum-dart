/// Official Dart SDK for the Payzum crypto payment API.
///
/// ```dart
/// final client = PayzumClient(apiKey);
///
/// final invoice = await client.payments.create(
///   const CreatePaymentParams(
///     priceAmount: '49.99',
///     priceCurrency: 'usd',
///     payCurrency: 'all', // let the buyer choose
///     orderId: 'ORDER-12345',
///   ),
/// );
///
/// print(invoice.invoiceUrl);
/// ```
///
/// The dangerous parts — signature verification, exact decimals, the retry
/// policy — are owned here so integrators do not implement them differently.
library;

export 'src/client.dart';
export 'src/config.dart';
export 'src/error_codes.dart';
export 'src/errors.dart';
export 'src/json_exact.dart' show JsonExact;
export 'src/status.dart';
export 'src/transport.dart';
export 'src/webhooks.dart';
