import 'dart:async' show TimeoutException;
import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'errors.dart';

/// A raw HTTP response. The body stays text so signatures and decimals survive.
class PayzumResponse {
  PayzumResponse(this.statusCode, this.body, [Map<String, String>? headers])
      : headers = {
          for (final entry in (headers ?? const <String, String>{}).entries)
            entry.key.toLowerCase(): entry.value,
        };

  final int statusCode;

  /// The body, exactly as received.
  final String body;

  /// Response headers, names lower-cased.
  final Map<String, String> headers;

  /// Seconds the server asked us to wait, when it said so.
  int? get retryAfterSeconds {
    final value = headers['retry-after'];
    final seconds = value == null ? null : int.tryParse(value.trim());

    return seconds != null && seconds >= 0 ? seconds : null;
  }

  /// Set only when the API replayed an earlier idempotent request.
  bool get isIdempotentReplay =>
      headers['x-payzum-idempotent-replay'] == 'true';
}

/// A request to send.
class PayzumRequest {
  PayzumRequest(this.method, this.url, this.headers, this.body, this.timeout);

  final String method;
  final String url;
  final Map<String, String> headers;
  final String? body;

  /// The deadline this attempt must respect, body read included.
  ///
  /// The client owns the policy, so the transport is told the limit instead of
  /// holding one of its own.
  final Duration timeout;
}

/// The seam between the SDK and the network.
///
/// Exists so callers can supply their own HTTP stack and so tests run without
/// sockets. A payment SDK with no dependencies is a smaller supply-chain surface,
/// which matters more here than a fluent HTTP library.
abstract class PayzumTransport {
  Future<PayzumResponse> send(PayzumRequest request);
}

/// The default transport: `dart:io`, which is in the SDK.
class HttpTransport implements PayzumTransport {
  static const int maxBodyBytes = 8 * 1024 * 1024;

  /// Creates a transport.
  ///
  /// [caFile] lets a host trust its own bundle — a corporate proxy, or a test
  /// harness. Verification is never disabled.
  HttpTransport({this.caFile});

  final String? caFile;

  @override
  Future<PayzumResponse> send(PayzumRequest request) async {
    final uri = Uri.parse(request.url);

    final context = caFile == null
        ? null
        : (SecurityContext(withTrustedRoots: true)
          ..setTrustedCertificates(caFile!));

    final client = HttpClient(context: context)
      ..connectionTimeout = request.timeout
      ..findProxy = (_) => 'DIRECT';

    try {
      final httpRequest =
          await client.openUrl(request.method, uri).timeout(request.timeout);

      request.headers.forEach(httpRequest.headers.set);
      httpRequest.followRedirects = false;

      if (request.body != null) {
        httpRequest.write(request.body!);
      }

      final response = await httpRequest.close().timeout(request.timeout);

      final buffer = BytesBuilder(copy: false);
      var total = 0;

      await for (final chunk in response.timeout(request.timeout)) {
        total += chunk.length;

        if (total > maxBodyBytes) {
          throw PayzumTransportException('payzum: response body exceeds 8 MiB');
        }

        buffer.add(chunk);
      }

      final headers = <String, String>{};
      response.headers
          .forEach((name, values) => headers[name] = values.join(', '));

      return PayzumResponse(
          response.statusCode, utf8.decode(buffer.takeBytes()), headers);
    } on SocketException catch (error) {
      throw PayzumTransportException(
          'payzum: ${request.method} ${uri.path}: ${error.message}');
    } on HttpException catch (error) {
      throw PayzumTransportException(
          'payzum: ${request.method} ${uri.path}: ${error.message}');
    } on HandshakeException catch (error) {
      throw PayzumTransportException(
          'payzum: ${request.method} ${uri.path}: ${error.message}');
    } on TimeoutException catch (_) {
      throw PayzumTransportException(
        'payzum: ${request.method} ${request.url} timed out after ${request.timeout.inSeconds}s',
      );
    } finally {
      client.close(force: true);
    }
  }
}
