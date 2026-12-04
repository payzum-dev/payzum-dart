import 'dart:convert';

import 'errors.dart';

/// JSON that does not silently round money.
///
/// The payments surface returns monetary fields as JSON numbers, frozen for
/// NowPayments compatibility. `jsonDecode` turns those into `double`, and
/// `0.123456789012345678` becomes `0.12345678901234568` with no error.
///
/// So every number literal is wrapped in quotes before decoding and comes back
/// as its exact source text, and the writer validates a literal against a strict
/// grammar before it is emitted unquoted.
abstract final class JsonExact {
  static final RegExp _decimal =
      RegExp(r'^-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?$');

  /// Whether a string is a plain JSON number literal.
  static bool isDecimal(String? value) =>
      value != null && _decimal.hasMatch(value);

  /// Whether a string is a decimal literal greater than zero.
  ///
  /// Decided on the mantissa, so `0e10` is not mistaken for a positive amount.
  static bool isPositiveDecimal(String? value) {
    if (!isDecimal(value) || value!.startsWith('-')) {
      return false;
    }

    final exponent = value.indexOf(RegExp('[eE]'));
    final mantissa = exponent >= 0 ? value.substring(0, exponent) : value;

    return mantissa.contains(RegExp('[1-9]'));
  }

  /// Decode a JSON object, keeping every number as its exact source text.
  static Map<String, Object?> decode(String text) {
    final Object? decoded;

    try {
      decoded = jsonDecode(quoteNumbers(text));
    } on FormatException catch (error) {
      throw PayzumValidationException(
          'response', 'malformed JSON in API response: ${error.message}');
    }

    if (decoded is! Map<String, Object?>) {
      throw PayzumValidationException(
          'response', 'malformed JSON in API response: expected an object');
    }

    return decoded;
  }

  /// Encode a flat payload, emitting the named fields as JSON numbers with every
  /// supplied digit.
  static String encodeExact(
      Map<String, Object?> payload, Iterable<String> numericFields) {
    final numeric = numericFields.toSet();
    final buffer = StringBuffer('{');
    var first = true;

    for (final entry in payload.entries) {
      final value = entry.value;

      if (value is Map || value is List) {
        throw PayzumValidationException(
            'payload', 'field "${entry.key}" is a container');
      }

      if (!first) {
        buffer.write(',');
      }

      first = false;
      buffer
        ..write(jsonEncode(entry.key))
        ..write(':');

      if (value == null) {
        buffer.write('null');
      } else if (value is bool) {
        buffer.write(value ? 'true' : 'false');
      } else if (value is String) {
        if (numeric.contains(entry.key)) {
          if (!isDecimal(value)) {
            throw PayzumValidationException(
                entry.key, '"$value" is not a plain decimal number');
          }

          buffer.write(value);
        } else {
          buffer.write(jsonEncode(value));
        }
      } else if (numeric.contains(entry.key) && value is num) {
        buffer.write(value);
      } else {
        throw PayzumValidationException(
            'payload', 'field "${entry.key}" cannot be encoded safely');
      }
    }

    return (buffer..write('}')).toString();
  }

  /// Wrap every JSON number literal in quotes, leaving string contents alone.
  ///
  /// Single pass, two states: inside a string or outside it. Inside, the only
  /// thing that matters is honouring backslash escapes so an escaped quote does
  /// not look like the end of the string.
  static String quoteNumbers(String json) {
    final out = StringBuffer();
    var inString = false;
    var index = 0;

    while (index < json.length) {
      final char = json[index];

      if (inString) {
        out.write(char);

        if (char == r'\' && index + 1 < json.length) {
          out.write(json[index + 1]);
          index += 2;
          continue;
        }

        if (char == '"') {
          inString = false;
        }

        index++;
        continue;
      }

      if (char == '"') {
        inString = true;
        out.write(char);
        index++;
        continue;
      }

      if (char == '-' ||
          (char.compareTo('0') >= 0 && char.compareTo('9') <= 0)) {
        final end = _endOfNumber(json, index);
        out
          ..write('"')
          ..write(json.substring(index, end))
          ..write('"');
        index = end;
        continue;
      }

      out.write(char);
      index++;
    }

    return out.toString();
  }

  static int _endOfNumber(String json, int start) {
    var index = start;

    if (index < json.length && json[index] == '-') {
      index++;
    }

    index = _skipDigits(json, index);

    if (index < json.length && json[index] == '.') {
      index = _skipDigits(json, index + 1);
    }

    if (index < json.length && (json[index] == 'e' || json[index] == 'E')) {
      index++;

      if (index < json.length && (json[index] == '+' || json[index] == '-')) {
        index++;
      }

      index = _skipDigits(json, index);
    }

    return index;
  }

  static int _skipDigits(String json, int index) {
    while (index < json.length &&
        json[index].compareTo('0') >= 0 &&
        json[index].compareTo('9') <= 0) {
      index++;
    }

    return index;
  }
}
