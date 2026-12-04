import 'dart:math';

import 'config.dart';
import 'errors.dart';
import 'json_exact.dart';
import 'status.dart';
import 'transport.dart';
import 'webhooks.dart';

/// An invoice on the merchant surface.
///
/// Monetary fields are decimal **strings**, exactly as the server sent them.
class Payment {
  Payment(this.raw);

  /// Every field the API returned.
  final Map<String, Object?> raw;

  String? get paymentId => raw['payment_id'] as String?;
  String? get wireStatus => raw['payment_status'] as String?;
  String? get payAddress => raw['pay_address'] as String?;
  String? get priceAmount => raw['price_amount'] as String?;
  String? get priceCurrency => raw['price_currency'] as String?;
  String? get payAmount => raw['pay_amount'] as String?;
  String? get payCurrency => raw['pay_currency'] as String?;
  String? get actuallyPaid => raw['actually_paid'] as String?;
  String? get amountReceived => raw['amount_received'] as String?;
  String? get orderId => raw['order_id'] as String?;
  String? get invoiceUrl => raw['invoice_url'] as String?;
  String? get network => raw['network'] as String?;

  /// The canonical status, or null when the API sent a value this version does
  /// not know. A new value is never treated as paid.
  PaymentStatus? get status {
    final wire = wireStatus;

    if (wire == null) {
      return null;
    }

    try {
      return PaymentStatus.fromMerchant(wire);
    } on PayzumUnknownStatusException {
      return null;
    }
  }
}

/// One page of invoices.
///
/// Pagination is `page` (zero-based) plus `limit`, not an offset.
class PaymentPage {
  PaymentPage(this.raw);

  final Map<String, Object?> raw;

  List<Payment> get items {
    final rows = raw['data'];

    if (rows is! List) {
      return const [];
    }

    return [
      for (final row in rows)
        if (row is Map<String, Object?>) Payment(row),
    ];
  }

  int get limit => _int(raw['limit']);
  int get page => _int(raw['page']);
  int get pagesCount => _int(raw['pagesCount']);
  int get total => _int(raw['total']);

  static int _int(Object? value) => switch (value) {
        String text => int.tryParse(text) ?? 0,
        int number => number,
        _ => 0,
      };
}

/// The buyer-surface view of an invoice.
///
/// The buyer surface is camelCase on the wire, unlike the merchant surface, and
/// its amounts are decimal strings — which is the whole reason to read it.
class BuyerInvoice {
  BuyerInvoice(this.id, this.status, this.raw);

  final String id;
  final PaymentStatus status;
  final Map<String, Object?> raw;

  String? get payAddress => raw['payAddress'] as String?;
  String? get payAmount => raw['payAmount'] as String?;
  String? get payCurrency => raw['payCurrency'] as String?;
  String? get priceAmount => raw['priceAmount'] as String?;
  String? get priceCurrency => raw['priceCurrency'] as String?;
  String? get amountReceived => raw['amountReceived'] as String?;
  String? get amountRemaining => raw['amountRemaining'] as String?;
  String? get expiresAt => raw['expiresAt'] as String?;
  String? get paidAt => raw['paidAt'] as String?;
}

/// One (asset, chain) pair from the catalogue.
class Currency {
  Currency(this.raw);

  final Map<String, Object?> raw;

  String? get code => raw['code'] as String?;
  String? get symbol => raw['symbol'] as String?;
  String? get network => raw['chain'] as String?;
  String? get standard => raw['standard'] as String?;
  String? get minAmountUsd => raw['min_amount_usd'] as String?;
  String? get decimals => raw['decimals'] as String?;
  String? get contractAddress => raw['contract_address'] as String?;
}

/// The input to `PaymentsResource.create`.
class CreatePaymentParams {
  const CreatePaymentParams({
    required this.priceAmount,
    required this.priceCurrency,
    required this.payCurrency,
    this.pricingMode = 'fiat',
    this.orderId,
    this.orderDescription,
    this.network,
    this.ipnCallbackUrl,
    this.successUrl,
    this.cancelUrl,
    this.idempotencyKey,
  });

  /// The price, as a decimal string: nothing is rounded on the way in.
  final String priceAmount;
  final String priceCurrency;

  /// An NP code (`usdttrc20`), a bare symbol combined with [network], or `all`.
  final String payCurrency;

  final String pricingMode;
  final String? orderId;
  final String? orderDescription;
  final String? network;
  final String? ipnCallbackUrl;
  final String? successUrl;
  final String? cancelUrl;
  final String? idempotencyKey;
}

/// Entry point for the SDK.
class PayzumClient {
  PayzumClient(
    String apiKey, {
    String baseUrl = PayzumConfig.production,
    Duration timeout = const Duration(seconds: 30),
    int maxRetries = 3,
    PayzumTransport? transport,
    Future<void> Function(Duration)? sleeper,
  }) : config = PayzumConfig(
          apiKey,
          baseUrl: baseUrl,
          timeout: timeout,
          maxRetries: maxRetries,
        ) {
    _transport = transport ?? HttpTransport();
    _sleeper = sleeper ?? ((delay) => Future<void>.delayed(delay));

    payments = PaymentsResource(this);
    invoices = InvoicesResource(this);
    currencies = CurrenciesResource(this);
    rates = RatesResource(this);
  }

  /// Creates a client for staging, which has isolated data and separate keys.
  factory PayzumClient.sandbox(
    String apiKey, {
    PayzumTransport? transport,
    Future<void> Function(Duration)? sleeper,
  }) =>
      PayzumClient(
        apiKey,
        baseUrl: PayzumConfig.sandbox,
        transport: transport,
        sleeper: sleeper,
      );

  /// Seconds to wait before the first safe retry of a create call.
  static const int consistencyWindowSeconds = 60;

  static const int _maxBackoffSeconds = 60;

  static const List<String> _priceAmountFields = ['price_amount'];

  final PayzumConfig config;

  late final PayzumTransport _transport;
  late final Future<void> Function(Duration) _sleeper;

  late final PaymentsResource payments;
  late final InvoicesResource invoices;
  late final CurrenciesResource currencies;
  late final RatesResource rates;

  /// A webhook verifier for the given signing secret.
  static WebhookVerifier webhooks(String webhookSecret) =>
      WebhookVerifier(webhookSecret);

  /// Query `GET /v1/status`, unauthenticated.
  Future<Map<String, Object?>> health() => _send(_RequestOptions(
        method: 'GET',
        path: '/v1/status',
        authenticated: false,
      ));

  Future<Map<String, Object?>> _send(_RequestOptions options) async {
    final headers = <String, String>{
      'Accept': 'application/json',
      'User-Agent': 'payzum-dart/0.1.0',
      ...?options.extraHeaders,
    };

    if (options.authenticated) {
      headers['x-api-key'] = config.apiKey;
    }

    String? body;

    if (options.json != null) {
      headers['Content-Type'] = 'application/json';
      body =
          JsonExact.encodeExact(options.json!, options.exactFields ?? const []);
    }

    final query = options.query;
    final url =
        '${config.baseUrl.replaceAll(RegExp(r'/+$'), '')}${options.path}'
        '${query == null || query.isEmpty ? '' : '?${Uri(queryParameters: query).query}'}';

    var attempt = 0;

    while (true) {
      final PayzumResponse response;

      try {
        response = await _transport.send(
            PayzumRequest(options.method, url, headers, body, config.timeout));
      } on PayzumTransportException {
        // No response came back, so the server's state is unknown.
        if (!options.retryable || attempt >= config.maxRetries) {
          rethrow;
        }

        await _backoff(++attempt, null, options.minRetryDelay);
        continue;
      }

      if (response.statusCode >= 200 && response.statusCode < 300) {
        return response.body.isEmpty
            ? <String, Object?>{}
            : JsonExact.decode(response.body);
      }

      final error = _toApiException(response);

      if (!options.retryable ||
          !error.isRetryable ||
          attempt >= config.maxRetries) {
        throw error;
      }

      await _backoff(++attempt, error.retryAfterSeconds, options.minRetryDelay);
    }
  }

  /// Create an invoice, retrying only when it is safe.
  Future<Payment> _createPayment(
      Map<String, Object?> payload, String? idempotencyKey) async {
    final headers = <String, String>{};

    if (idempotencyKey != null && idempotencyKey.isNotEmpty) {
      if (idempotencyKey.length > 255) {
        throw PayzumValidationException(
            'idempotencyKey', 'must be 1-255 characters');
      }

      headers['Idempotency-Key'] = idempotencyKey;
    }

    final created = await _send(_RequestOptions(
      method: 'POST',
      path: '/v1/payment',
      json: payload,
      extraHeaders: headers,
      retryable: idempotencyKey != null && idempotencyKey.isNotEmpty,
      exactFields: _priceAmountFields,
      minRetryDelay: const Duration(seconds: consistencyWindowSeconds),
    ));

    final url = created['invoice_url'];

    if (url is! String || url.isEmpty) {
      final id = created['payment_id'];
      throw PayzumMissingInvoiceUrlException(id is String ? id : null);
    }

    return Payment(created);
  }

  /// Honour Retry-After when the server sends it; otherwise exponential backoff
  /// with jitter, so a fleet does not resynchronise after a shared outage.
  ///
  /// The delay never dips below the per-request floor (the consistency window, for
  /// creates) and never exceeds [_maxBackoffSeconds], so a hostile Retry-After
  /// cannot park a caller for months.
  Future<void> _backoff(
      int attempt, int? retryAfterSeconds, Duration floor) async {
    final base = retryAfterSeconds != null && retryAfterSeconds > 0
        ? min(retryAfterSeconds, _maxBackoffSeconds)
        : min(pow(2, attempt).toDouble(), _maxBackoffSeconds);

    var seconds = max(base.toDouble(), floor.inSeconds.toDouble());
    seconds = min(seconds, _maxBackoffSeconds.toDouble());

    final jitter = Random().nextDouble();

    await _sleeper(Duration(milliseconds: ((seconds + jitter) * 1000).round()));
  }

  PayzumApiException _toApiException(PayzumResponse response) {
    final Map<String, Object?> decoded;

    try {
      decoded = JsonExact.decode(response.body);
    } on PayzumValidationException {
      // A proxy error page is not an API error, but it still has to surface as
      // something typed rather than crash the caller.
      final text = response.body.trim();
      return PayzumApiException(
        statusCode: response.statusCode,
        code: 'UNKNOWN',
        message: text.isEmpty ? 'non-JSON error response' : text,
        retryAfterSeconds: response.retryAfterSeconds,
      );
    }

    final code = decoded['code'];
    final message = decoded['message'];
    final slug = decoded['error'];

    return PayzumApiException(
      statusCode: response.statusCode,
      code: code is String && code.isNotEmpty ? code : 'UNKNOWN',
      message: message is String ? message : 'unknown API error',
      legacySlug: slug is String ? slug : null,
      retryAfterSeconds: response.retryAfterSeconds,
    );
  }
}

/// Invoices on the merchant surface.
class PaymentsResource {
  PaymentsResource(this._client);

  final PayzumClient _client;

  /// Create an invoice.
  Future<Payment> create(CreatePaymentParams params) async {
    if (params.pricingMode != 'fiat' && params.pricingMode != 'direct') {
      throw PayzumValidationException(
          'pricingMode', 'must be "fiat" or "direct"');
    }

    // The API rejects this combination with INVALID_REQUEST; catching it here
    // saves a round trip and names the problem plainly.
    if (params.pricingMode == 'direct' && params.payCurrency == 'all') {
      throw PayzumValidationException(
        'payCurrency',
        'pricing_mode "direct" cannot be combined with pay_currency "all"',
      );
    }

    if (params.priceAmount.isEmpty) {
      throw PayzumValidationException('priceAmount', 'is required');
    }

    if (!JsonExact.isPositiveDecimal(params.priceAmount)) {
      throw PayzumValidationException(
          'priceAmount', 'must be a positive decimal string');
    }

    if (params.priceCurrency.isEmpty) {
      throw PayzumValidationException('priceCurrency', 'is required');
    }

    if (params.payCurrency.isEmpty) {
      throw PayzumValidationException('payCurrency', 'is required');
    }

    _requireHttps('ipnCallbackUrl', params.ipnCallbackUrl);
    _requireHttps('successUrl', params.successUrl);
    _requireHttps('cancelUrl', params.cancelUrl);

    final payload = <String, Object?>{
      'price_amount': params.priceAmount,
      'price_currency': params.priceCurrency,
      'pay_currency': params.payCurrency,
      'pricing_mode': params.pricingMode,
      if (params.orderId != null) 'order_id': params.orderId,
      if (params.orderDescription != null)
        'order_description': params.orderDescription,
      if (params.network != null) 'network': params.network,
      if (params.ipnCallbackUrl != null)
        'ipn_callback_url': params.ipnCallbackUrl,
      if (params.successUrl != null) 'success_url': params.successUrl,
      if (params.cancelUrl != null) 'cancel_url': params.cancelUrl,
    };

    return _client._createPayment(payload, params.idempotencyKey);
  }

  /// Read one invoice by Payzum `payment_id` or by your own `order_id`.
  Future<Payment> get(String idOrOrderId) async {
    if (idOrOrderId.isEmpty) {
      throw PayzumValidationException('idOrOrderID', 'is required');
    }

    final document = await _client._send(_RequestOptions(
      method: 'GET',
      path: '/v1/payment/${Uri.encodeComponent(idOrOrderId)}',
    ));

    return Payment(document);
  }

  /// List invoices, newest first by default.
  ///
  /// The arguments are validated strictly, because the server silently falls back
  /// to `created_at` for an unrecognised sort, which turns a typo into quietly
  /// wrong ordering.
  Future<PaymentPage> list({
    int limit = 10,
    int page = 0,
    String sortBy = 'created_at',
    String orderBy = 'desc',
  }) async {
    if (limit < 1 || limit > 100) {
      throw PayzumValidationException('limit', 'must be between 1 and 100');
    }

    if (page < 0) {
      throw PayzumValidationException(
          'page', 'is zero-based and cannot be negative');
    }

    if (sortBy != 'created_at' && sortBy != 'updated_at') {
      throw PayzumValidationException(
          'sortBy', 'must be "created_at" or "updated_at"');
    }

    if (orderBy != 'asc' && orderBy != 'desc') {
      throw PayzumValidationException('orderBy', 'must be "asc" or "desc"');
    }

    final document = await _client._send(_RequestOptions(
      method: 'GET',
      path: '/v1/payment',
      query: {
        'limit': '$limit',
        'page': '$page',
        'sortBy': sortBy,
        'orderBy': orderBy
      },
    ));

    return PaymentPage(document);
  }

  static void _requireHttps(String field, String? value) {
    if (value == null || value.isEmpty) {
      return;
    }

    final uri = Uri.tryParse(value);

    if (uri == null || !uri.isAbsolute || uri.scheme != 'https') {
      throw PayzumValidationException(field, 'must be an absolute https URL');
    }
  }
}

/// The buyer surface.
class InvoicesResource {
  InvoicesResource(this._client);

  static final RegExp _invoiceId = RegExp(r'^pzi_[a-z0-9]{24,32}$');

  final PayzumClient _client;

  /// Read `GET /v1/invoices/{id}/status`. Unauthenticated.
  Future<BuyerInvoice> status(String paymentId) async {
    if (!_invoiceId.hasMatch(paymentId)) {
      throw PayzumValidationException(
        'paymentID',
        'must look like "pzi_" followed by 24-32 lowercase alphanumerics',
      );
    }

    final document = await _client._send(_RequestOptions(
      method: 'GET',
      path: '/v1/invoices/$paymentId/status',
      authenticated: false,
    ));

    final wire = document['status'];
    final status = PaymentStatus.fromBuyer(wire is String ? wire : '');
    final id = document['id'];

    return BuyerInvoice(
        id is String && id.isNotEmpty ? id : paymentId, status, document);
  }
}

/// The platform-wide catalogue.
///
/// It is not a merchant's allowlist: no endpoint exposes that outside a draft, so
/// an integration must not build its own coin picker from this list.
class CurrenciesResource {
  CurrenciesResource(this._client);

  final PayzumClient _client;

  List<Currency>? _cached;

  /// The catalogue, cached for the life of the client.
  Future<List<Currency>> list() async {
    final cached = _cached;

    if (cached != null) {
      return List<Currency>.unmodifiable(cached);
    }

    final document = await _client._send(_RequestOptions(
      method: 'GET',
      path: '/v1/currencies',
      authenticated: false,
    ));

    final rows = document['currencies_detailed'];

    final collected = [
      if (rows is List)
        for (final row in rows)
          if (row is Map<String, Object?>) Currency(row),
    ];

    _cached = collected;

    return List<Currency>.unmodifiable(collected);
  }

  /// The entry for an exact code, when the catalogue has it.
  Future<Currency?> find(String code) async {
    for (final currency in await list()) {
      if (currency.code == code) {
        return currency;
      }
    }

    return null;
  }

  /// Every asset the catalogue lists on a chain.
  Future<List<Currency>> onChain(String network) async {
    final matches = [
      for (final currency in await list())
        if (currency.network == network) currency,
    ];

    return List<Currency>.unmodifiable(matches);
  }

  /// Drops the cache, so the next call fetches again.
  void invalidate() => _cached = null;
}

/// The public estimate and minimum-amount endpoints.
class RatesResource {
  RatesResource(this._client);

  final PayzumClient _client;

  /// Convert an amount between two currencies.
  ///
  /// Marked `async` so a validation failure arrives on the returned future, the
  /// same way a network failure does: a caller awaiting it should not need a
  /// try/catch around the call *and* around the await.
  Future<Map<String, Object?>> estimate({
    required String amount,
    required String from,
    required String to,
  }) async {
    if (!JsonExact.isPositiveDecimal(amount)) {
      throw PayzumValidationException(
          'amount', 'must be a positive decimal string');
    }

    _requireCurrencies(from, to);

    return _client._send(_RequestOptions(
      method: 'GET',
      path: '/v1/estimate',
      authenticated: false,
      query: {'amount': amount, 'currency_from': from, 'currency_to': to},
    ));
  }

  /// The minimum amount for a currency pair.
  ///
  /// The endpoint ignores the network — `eth` reports the mainnet minimum even
  /// when the cheapest chain is 20x lower — so treat it as a floor.
  Future<Map<String, Object?>> minAmount(
      {required String from, required String to}) async {
    _requireCurrencies(from, to);

    return _client._send(_RequestOptions(
      method: 'GET',
      path: '/v1/min-amount',
      authenticated: false,
      query: {'currency_from': from, 'currency_to': to},
    ));
  }

  static void _requireCurrencies(String from, String to) {
    if (from.isEmpty || to.isEmpty) {
      throw PayzumValidationException('currency', 'from and to are required');
    }
  }
}

/// Describes one request internally.
class _RequestOptions {
  _RequestOptions({
    required this.method,
    required this.path,
    this.query,
    this.json,
    this.extraHeaders,
    this.authenticated = true,
    this.retryable = true,
    this.exactFields,
    this.minRetryDelay = Duration.zero,
  });

  final String method;
  final String path;
  final Map<String, String>? query;
  final Map<String, Object?>? json;
  final Map<String, String>? extraHeaders;
  final bool authenticated;
  final bool retryable;
  final List<String>? exactFields;
  final Duration minRetryDelay;
}
