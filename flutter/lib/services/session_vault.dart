import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models.dart';
import 'api_client.dart';

/// Serializes secure storage mutations, so a pending refresh cannot recreate
/// a session after logout. Credentials are never written to the library JSON.
class SessionVault {
  SessionVault(this.storage);

  final FlutterSecureStorage storage;
  Future<void> _pending = Future<void>.value();
  String? _lastWritten;
  Future<void> _revocations = Future<void>.value();

  Future<Session?> read() async {
    await _pending;
    final raw = await storage.read(key: 'oleniy.session');
    if (raw == null) return null;
    try {
      final value = Session.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
      if (value.token.isEmpty || value.userId.isEmpty) {
        throw const FormatException();
      }
      _lastWritten = raw;
      return value;
    } catch (_) {
      await write(null);
      return null;
    }
  }

  Future<void> write(Session? session) {
    final raw = session == null ? null : jsonEncode(session.toJson());
    final operation = _pending.then((_) async {
      if (raw != null && raw == _lastWritten) return;
      if (raw == null) {
        await storage.delete(key: 'oleniy.session');
      } else {
        await storage.write(key: 'oleniy.session', value: raw);
      }
      _lastWritten = raw;
    });
    _pending = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> deferRevocation(Session session) {
    final operation = _revocations.then((_) async {
      final raw = await storage.read(key: 'oleniy.pending-revocations');
      List<dynamic> rows;
      try {
        rows = raw == null ? <dynamic>[] : jsonDecode(raw) as List<dynamic>;
      } catch (_) {
        rows = [];
      }
      rows.removeWhere(
        (row) =>
            row is Map &&
            row['refreshToken'] == session.refreshToken &&
            row['token'] == session.token,
      );
      rows.add(session.toJson());
      await storage.write(
        key: 'oleniy.pending-revocations',
        value: jsonEncode(rows),
      );
    });
    _revocations = operation.catchError((Object _) {});
    return operation;
  }

  /// If logout happens without a network, remember only the revocation task in
  /// secure storage. Retried at startup/login; never restore it as an account.
  Future<void> flushRevocations({
    ApiClient Function()? clientFactory,
    Future<void> Function(Session)? revoke,
  }) {
    final operation = _revocations.then((_) async {
      final raw = await storage.read(key: 'oleniy.pending-revocations');
      if (raw == null) return;
      List<dynamic> rows;
      try {
        rows = jsonDecode(raw) as List<dynamic>;
      } catch (_) {
        await storage.delete(key: 'oleniy.pending-revocations');
        return;
      }
      final pending = <dynamic>[];
      for (final row in rows) {
        final client =
            clientFactory?.call() ??
            ApiClient(timeout: const Duration(seconds: 5));
        try {
          final session = Session.fromJson(
            Map<String, dynamic>.from(row as Map),
          );
          if (revoke != null) {
            await revoke(session);
          } else {
            client.session = session;
            await client.logout();
          }
        } on ApiException catch (e) {
          if (e.statusCode != 401 && e.statusCode != 404) pending.add(row);
        } catch (_) {
          pending.add(row);
        } finally {
          client.close();
        }
      }
      if (pending.isEmpty) {
        await storage.delete(key: 'oleniy.pending-revocations');
      } else {
        await storage.write(
          key: 'oleniy.pending-revocations',
          value: jsonEncode(pending),
        );
      }
    });
    _revocations = operation.catchError((Object _) {});
    return operation;
  }
}
