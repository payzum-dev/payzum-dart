# Changelog

All notable changes to the Payzum Dart SDK are documented here.
This project follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.1] — 2026-12-04

### Changed
- Package metadata now points at the documentation
  (`merchant.payzum.com/docs`) and the issue tracker, and the README links the
  docs, the site and the agent index. Nothing in the library changed; 0.1.1
  exists so the published page carries those links.

## [0.1.0] — 2026-12-04

### Added
- `PayzumClient` on `dart:io`, with an injectable `PayzumTransport`, an injectable
  sleeper and a per-request deadline the client owns and passes to whatever
  transport it is given.
- `payments` (`create`, `get`, `list`), `invoices.status`, `currencies` (cached,
  `find`, `onChain`) and `rates`.
- `WebhookVerifier` for the three signature families, with a bidirectional 600 s
  replay window, raw-byte HMAC and deduplication on the event id inside the
  signed body.
- Exact decimal handling in both directions: numbers decode to their source text
  and `price_amount` is emitted unquoted with every supplied digit.
- Retry policy matching the API: three retryable codes, `Retry-After` honoured
  and clamped, creates never retried without an idempotency key, and a 60-second
  consistency-window floor when one is supplied.
- 41 tests, `dart analyze` clean under strict casts and inference, and a
  conformance runner covering the same 49 checks as the other SDKs.
