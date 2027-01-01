import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

/// Avoid starting an isolate for small responses. Only bytes cross the
/// boundary, keeping HTTP clients, credentials and open files out of closures.
Future<dynamic> decodeJsonBytes(Uint8List bytes) async {
  if (bytes.length < 65536) return jsonDecode(utf8.decode(bytes));
  return Isolate.run(() => jsonDecode(utf8.decode(bytes)));
}
