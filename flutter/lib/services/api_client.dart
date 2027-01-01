import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models.dart';
import 'json_bytes.dart';

class ApiException implements Exception {
  final String message;

  /// Zero indicates a local validation, transport, or unsupported-operation error.
  final int statusCode;

  const ApiException(this.message, {this.statusCode = 0});

  @override
  String toString() => message;
}

class ApiClient {
  static const defaultBase = 'https://music.astolfo.ru';
  final http.Client _client;
  final bool _ownsClient;
  final Duration timeout;
  Session? session;
  Future<void> Function(Session)? persistSession;
  Future<Session>? _refreshing;
  Session? _refreshOwner;

  ApiClient({
    http.Client? client,
    this.session,
    this.timeout = const Duration(seconds: 60),
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  /// The backend is served at an origin, without an /api prefix or URL options.
  static String normalizeBase(String value) {
    try {
      if (_hasUserInfo(value.trim())) throw const FormatException();
      final uri = Uri.parse(value.trim());
      if ((uri.scheme != 'http' && uri.scheme != 'https') ||
          !uri.hasAuthority ||
          uri.host.isEmpty ||
          uri.authority.contains('@') ||
          uri.hasQuery ||
          uri.hasFragment ||
          (uri.path.isNotEmpty && uri.path != '/') ||
          (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
        throw const FormatException();
      }
      if (uri.scheme == 'http' && !_localHost(uri.host)) {
        throw const ApiException('Для удалённого сервера обязателен HTTPS');
      }
      return Uri(
        scheme: uri.scheme,
        host: uri.host.toLowerCase(),
        port: uri.hasPort ? uri.port : null,
      ).toString();
    } on FormatException {
      throw const ApiException(
        'Введите адрес сервера http:// или https:// без пути, параметров и логина',
      );
    }
  }

  static bool _localHost(String host) {
    if (host == 'localhost' || host == '::1') return true;
    final parts = host.split('.').map(int.tryParse).toList();
    if (parts.length != 4 || parts.any((p) => p == null || p < 0 || p > 255)) {
      return false;
    }
    final a = parts[0]!, b = parts[1]!;
    return a == 127 ||
        a == 10 ||
        (a == 192 && b == 168) ||
        (a == 172 && b >= 16 && b <= 31);
  }

  Future<Session> authenticate(
    String base,
    String email,
    String password, {
    String? name,
  }) async {
    final normalized = normalizeBase(base);
    final result = await _send(
      normalized,
      '/api/auth/${name == null ? 'login' : 'register'}',
      method: 'POST',
      body: {
        'email': email.trim(),
        'password': password,
        'persistent': true,
        if (name != null) 'display_name': name.trim(),
      },
    );
    final user = _object(result['user']);
    final authenticated = Session(
      base: normalized,
      email: _string(user, 'email'),
      displayName: _string(user, 'display_name'),
      userId: _string(user, 'id'),
      token: _string(result, 'token'),
      refreshToken: result['refresh_token'] as String? ?? '',
      expiresAt:
          DateTime.now().millisecondsSinceEpoch +
          ((result['expires_in'] as num?)?.toInt() ?? 604800) * 1000,
      role: user['role'] as String? ?? 'user',
      subscriptionRequired: user['subscription_required'] == true,
      subscriptionUntil:
          (user['settings'] as Map?)?['subscription_until'] as int? ?? 0,
      recommendationsConsent:
          (user['settings'] as Map?)?['recommendations_consent'] == true,
    );
    session = authenticated;
    return authenticated;
  }

  Future<List<Track>> tracks() {
    final current = _requireSession();
    return _trackPages('/api/catalog/tracks', current);
  }

  Future<Session> refreshSession() async {
    final current = _requireSession();
    final user = await _authenticated('/api/auth/me', current);
    return _applyProfile(current, user);
  }

  Future<Session> editProfile(Map<String, String> changes) async {
    final current = _requireSession();
    final user = await _authenticated(
      '/api/auth/profile',
      current,
      method: 'PATCH',
      body: changes,
    );
    return _applyProfile(current, user);
  }

  Session _applyProfile(Session current, Map<String, dynamic> user) {
    if (_string(user, 'id') != current.userId) {
      throw const ApiException('Сервер вернул другой аккаунт');
    }
    _checkSession(current);
    final refreshed = Session(
      base: current.base,
      email: _string(user, 'email'),
      displayName: _string(user, 'display_name'),
      userId: current.userId,
      token: session!.token,
      refreshToken: session!.refreshToken,
      expiresAt: session!.expiresAt,
      role: user['role'] as String? ?? 'user',
      subscriptionRequired: user['subscription_required'] == true,
      subscriptionUntil:
          (user['settings'] as Map?)?['subscription_until'] as int? ?? 0,
      recommendationsConsent:
          (user['settings'] as Map?)?['recommendations_consent'] == true,
    );
    session = refreshed;
    return refreshed;
  }

  Future<void> setRecommendationsConsent(bool enabled) async {
    final current = _requireSession();
    final user = await _authenticated(
      '/api/auth/settings',
      current,
      method: 'PATCH',
      body: {'recommendations_consent': enabled},
    );
    _checkSession(current);
    session = Session(
      base: current.base,
      email: _string(user, 'email'),
      displayName: _string(user, 'display_name'),
      userId: current.userId,
      token: session!.token,
      refreshToken: session!.refreshToken,
      expiresAt: session!.expiresAt,
      role: user['role'] as String? ?? 'user',
      subscriptionRequired: user['subscription_required'] == true,
      subscriptionUntil:
          (user['settings'] as Map?)?['subscription_until'] as int? ?? 0,
      recommendationsConsent:
          (user['settings'] as Map?)?['recommendations_consent'] == true,
    );
  }

  /// The server only reranks verified candidates; it cannot inject URLs/tracks
  /// or clear local bans. Offline, old servers and timeouts keep the local mix.
  Future<List<Track>> rankWave(List<Track> tracks) async {
    final current = session;
    if (current == null || !current.recommendationsConsent || tracks.isEmpty) {
      return tracks;
    }
    final candidates = tracks.take(100).toList();
    try {
      final result = await _authenticated(
        '/api/recommendations/rank',
        current,
        method: 'POST',
        body: {
          'candidates': [
            for (final track in candidates)
              {'id': track.id, 'artist': track.artist},
          ],
        },
      ).timeout(const Duration(seconds: 2));
      _checkSession(current);
      final byId = {for (final track in candidates) track.id: track};
      final ranked = <Track>[];
      final seen = <String>{};
      for (final item in _items(result)) {
        final id = _string(item, 'id');
        if (!byId.containsKey(id) || !seen.add(id)) return tracks;
        ranked.add(byId[id]!);
      }
      if (ranked.length != candidates.length) return tracks;
      return [...ranked, ...tracks.skip(100)];
    } catch (_) {
      return tracks;
    }
  }

  Future<void> recordWaveEvent(
    Track track,
    String kind, {
    int seconds = 0,
  }) async {
    final current = session;
    if (current == null ||
        !current.recommendationsConsent ||
        track.kind == 'demo' ||
        (track.scope != 'device' && track.scope != current.scope)) {
      return;
    }
    try {
      await _authenticated(
        '/api/recommendations/events',
        current,
        method: 'POST',
        body: {
          'event_id': '${DateTime.now().microsecondsSinceEpoch}-$kind',
          'track_id': track.id,
          'title': track.title,
          'artist': track.artist,
          'kind': kind,
          'seconds': seconds,
        },
      ).timeout(const Duration(seconds: 2));
    } catch (_) {
      // Telemetry is opt-in and best effort; it must never interrupt playback.
    }
  }

  Future<List<Playlist>> playlists() async {
    final current = _requireSession();
    final result = await _authenticated('/api/catalog/playlists', current);
    final playlists = <Playlist>[];
    for (final item in _items(result)) {
      final remoteId = _string(item, 'id');
      // The list endpoint returns a count only; fetch membership separately.
      final tracks = await _trackPages(
        '/api/catalog/playlists/${Uri.encodeComponent(remoteId)}/tracks',
        current,
      );
      playlists.add(
        Playlist(
          id: 'server:${current.scope}:$remoteId',
          title: _string(item, 'title'),
          scope: current.scope,
          trackIds: tracks.map((track) => track.id).toList(),
        ),
      );
    }
    return playlists;
  }

  Future<List<Track>> playlistTracks(String id) {
    final current = _requireSession();
    final remoteId = _remoteId(id, current);
    return _trackPages(
      '/api/catalog/playlists/${Uri.encodeComponent(remoteId)}/tracks',
      current,
    );
  }

  Future<void> favorite(Track track, bool liked) async {
    final current = _requireSession();
    if (track.kind != 'server' || track.scope != current.scope) {
      throw const ApiException('Войдите в аккаунт владельца трека');
    }
    final remoteId = _remoteId(track.id, current);
    if (track.remoteId.isNotEmpty && track.remoteId != remoteId) {
      throw const ApiException('Идентификатор трека не соответствует аккаунту');
    }
    await _authenticated(
      '/api/catalog/tracks/${Uri.encodeComponent(remoteId)}/favorite',
      current,
      method: liked ? 'PUT' : 'DELETE',
    );
  }

  Future<void> logout() async {
    final current = session;
    if (current == null) return;
    session = null;
    await revokeSession(current);
  }

  Future<void> revokeSession(Session current) async {
    if (current.refreshToken.isNotEmpty) {
      await _send(
        current.base,
        '/api/auth/revoke',
        method: 'POST',
        body: {'refresh_token': current.refreshToken},
      ).timeout(const Duration(seconds: 5));
    } else {
      await _send(
        current.base,
        '/api/auth/logout',
        method: 'POST',
        authorization: current,
      ).timeout(const Duration(seconds: 5));
    }
  }

  Future<Map<String, dynamic>> importUrl(String url) async {
    // import_api.py exposes ZIP upload and Yandex device OAuth, not URL import.
    throw const ApiException(
      'Сервер не поддерживает импорт по ссылке. Доступны ZIP и импорт Яндекс Музыки',
    );
  }

  Future<List<Map<String, dynamic>>> importJobs() async {
    final result = await request('/api/upload/imports');
    return _items(result);
  }

  Future<Map<String, dynamic>> request(
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) => _authenticated(path, _requireSession(), method: method, body: body);

  Future<void> uploadSong(String path, String title, String artist) async {
    final current = _requireSession();
    await _authenticated('/api/auth/me', current);
    final file = await http.MultipartFile.fromPath('file', path);
    _checkSession(current);
    final req =
        http.MultipartRequest(
            'POST',
            Uri.parse('${normalizeBase(current.base)}/api/upload/tracks'),
          )
          ..followRedirects = false
          ..headers.addAll(mediaHeaders)
          ..fields.addAll({'title': title, 'artist': artist})
          ..files.add(file);
    final res = await _client.send(req).timeout(const Duration(minutes: 10));
    await res.stream.drain<void>();
    _checkSession(current);
    if (res.statusCode != 202) {
      throw ApiException(switch (res.statusCode) {
        413 => 'Файл слишком большой',
        415 => 'Неподдерживаемый формат аудио',
        _ => 'Загрузка не удалась (${res.statusCode})',
      }, statusCode: res.statusCode);
    }
  }

  Uri streamUri(String remoteId) {
    final current = _requireSession();
    return _streamUri(_remoteId(remoteId, current), current);
  }

  /// Apply only to this session's streamUri, never to external media/artwork.
  Map<String, String> get mediaHeaders {
    if (session == null) return const {};
    final current = _requireSession();
    return Map<String, String>.unmodifiable({
      'Authorization': 'Bearer ${current.token}',
    });
  }

  void close() {
    if (_ownsClient) _client.close();
  }

  Session _requireSession() {
    final current = session;
    if (current == null || current.token.isEmpty || current.userId.isEmpty) {
      throw const ApiException('Подключите сервер и войдите в аккаунт');
    }
    normalizeBase(current.base);
    return current;
  }

  void _checkSession(Session current) {
    if (!_sameSession(current)) {
      throw const ApiException('Аккаунт изменился. Повторите запрос');
    }
  }

  bool _sameSession(Session current) =>
      identical(session, current) ||
      (session != null &&
          current.refreshToken.isNotEmpty &&
          session!.refreshToken == current.refreshToken &&
          session!.scope == current.scope);

  Future<Session> _renew(Session current) {
    _checkSession(current);
    if (_refreshing != null &&
        _refreshOwner?.refreshToken == current.refreshToken) {
      return _refreshing!;
    }
    late final Future<Session> operation;
    operation = (() async {
      try {
        final result = await _send(
          current.base,
          '/api/auth/refresh',
          method: 'POST',
          body: {'refresh_token': current.refreshToken},
        );
        _checkSession(current);
        final user = _object(result['user']);
        if (_string(user, 'id') != current.userId) {
          throw const ApiException('Сервер вернул другой аккаунт');
        }
        final value = Session(
          base: current.base,
          email: _string(user, 'email'),
          displayName: _string(user, 'display_name'),
          userId: current.userId,
          token: _string(result, 'token'),
          refreshToken: current.refreshToken,
          expiresAt:
              DateTime.now().millisecondsSinceEpoch +
              ((result['expires_in'] as num?)?.toInt() ?? 86400) * 1000,
          role: user['role'] as String? ?? 'user',
          subscriptionRequired: user['subscription_required'] == true,
          subscriptionUntil:
              (user['settings'] as Map?)?['subscription_until'] as int? ?? 0,
          recommendationsConsent:
              (user['settings'] as Map?)?['recommendations_consent'] == true,
        );
        session = value;
        await persistSession?.call(value);
        _checkSession(value);
        return value;
      } on ApiException catch (error) {
        if (error.statusCode == 401 && _sameSession(current)) session = null;
        rethrow;
      } finally {
        if (identical(_refreshing, operation)) {
          _refreshing = null;
          _refreshOwner = null;
        }
      }
    })();
    _refreshOwner = current;
    _refreshing = operation;
    return operation;
  }

  Future<Map<String, dynamic>> _authenticated(
    String path,
    Session current, {
    String method = 'GET',
    Map<String, dynamic>? body,
  }) async {
    _checkSession(current);
    try {
      var authorization = session!;
      if (authorization.refreshToken.isNotEmpty &&
          authorization.expiresAt > 0 &&
          authorization.expiresAt <= DateTime.now().millisecondsSinceEpoch) {
        authorization = await _renew(authorization);
      }
      final result = await _send(
        current.base,
        path,
        method: method,
        body: body,
        authorization: authorization,
      );
      _checkSession(current);
      return result;
    } on ApiException catch (error) {
      if (error.statusCode == 401 && _sameSession(current)) {
        if (current.refreshToken.isNotEmpty) {
          final renewed = await _renew(current);
          try {
            final result = await _send(
              renewed.base,
              path,
              method: method,
              body: body,
              authorization: renewed,
            );
            _checkSession(renewed);
            return result;
          } on ApiException catch (retryError) {
            if (retryError.statusCode == 401 && _sameSession(renewed)) {
              session = null;
            }
            rethrow;
          }
        }
        session = null;
      }
      rethrow;
    }
  }

  Future<List<Track>> _trackPages(String path, Session current) async {
    final result = <Track>[];
    while (true) {
      final page = await _authenticated(
        '$path?limit=200&offset=${result.length}',
        current,
      );
      final items = _items(page);
      for (final item in items) {
        final remoteId = _string(item, 'id');
        result.add(
          Track(
            id: 'server:${current.scope}:$remoteId',
            remoteId: remoteId,
            title: _string(item, 'title'),
            artist: _string(item, 'artist'),
            album: item['album'] as String? ?? '',
            durationMs: (item['duration_ms'] as num?)?.toInt() ?? 0,
            liked: item['liked'] as bool? ?? false,
            status: item['status'] as String? ?? 'ready',
            source: _streamUri(remoteId, current).toString(),
            kind: 'server',
            yandexId: item['yandex_id'] as String? ?? '',
            sourceProvider: item['source_provider'] as String? ?? '',
            scope: current.scope,
          ),
        );
      }
      final total = page['total'];
      if (total is! int || total < 0) {
        throw const ApiException('В ответе сервера отсутствует число треков');
      }
      if (items.isEmpty || result.length >= total) return result;
    }
  }

  Uri _streamUri(String remoteId, Session current) => Uri.parse(
    '${normalizeBase(current.base)}/api/stream/${Uri.encodeComponent(remoteId)}',
  );

  String _remoteId(String id, Session current) {
    final prefix = 'server:${current.scope}:';
    if (id.startsWith(prefix)) {
      id = id.substring(prefix.length);
    } else if (id.startsWith('server:')) {
      throw const ApiException(
        'Объект принадлежит другому серверу или аккаунту',
      );
    }
    if (id.isEmpty || id == '.' || id == '..') {
      throw const ApiException('Пустой или неверный идентификатор');
    }
    return id;
  }

  static bool _sameOrigin(Uri first, Uri second) =>
      first.scheme == second.scheme &&
      first.host.toLowerCase() == second.host.toLowerCase() &&
      first.port == second.port;

  // Uri canonicalization can remove an empty userinfo (https://@host).
  static bool _hasUserInfo(String value) =>
      RegExp(r'^(?:[a-zA-Z][a-zA-Z0-9+.-]*:)?//[^/?#]*@').hasMatch(value);

  Future<Map<String, dynamic>> _send(
    String base,
    String path, {
    String method = 'GET',
    Map<String, dynamic>? body,
    Session? authorization,
  }) async {
    final origin = Uri.parse(normalizeBase(base));
    late final Uri uri;
    try {
      uri = origin.resolve(path);
      if (_hasUserInfo(path) ||
          !_sameOrigin(origin, uri) ||
          uri.authority.contains('@') ||
          uri.hasFragment ||
          (authorization != null &&
              !_sameOrigin(
                uri,
                Uri.parse(normalizeBase(authorization.base)),
              ))) {
        throw const ApiException(
          'Запрос разрешён только к адресу вашего сервера',
        );
      }
    } on FormatException {
      throw const ApiException('Неверный адрес запроса');
    }
    final request = http.Request(method.toUpperCase(), uri)
      ..followRedirects = false
      ..maxRedirects = 0
      ..headers['Accept'] = 'application/json';
    if (authorization != null) {
      request.headers['Authorization'] = 'Bearer ${authorization.token}';
    }
    if (body != null) {
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
      request.body = jsonEncode(body);
    }
    late final http.Response response;
    try {
      // One deadline covers both receiving headers and consuming the body.
      response = await (() async {
        final streamed = await _client.send(request);
        const maxBytes = 4 * 1024 * 1024;
        if ((streamed.contentLength ?? 0) > maxBytes) {
          throw const ApiException('Ответ сервера слишком большой');
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in streamed.stream) {
          if (bytes.length + chunk.length > maxBytes) {
            throw const ApiException('Ответ сервера слишком большой');
          }
          bytes.add(chunk);
        }
        return http.Response.bytes(
          bytes.takeBytes(),
          streamed.statusCode,
          headers: streamed.headers,
          request: request,
          reasonPhrase: streamed.reasonPhrase,
        );
      })().timeout(timeout);
    } on TimeoutException {
      throw const ApiException('Сервер не ответил вовремя. Повторите запрос');
    } on http.ClientException {
      throw const ApiException('Не удалось подключиться к серверу');
    }
    final status = response.statusCode;
    if (status >= 300 && status < 400) {
      throw ApiException(
        'Сервер вернул перенаправление HTTP $status. Укажите конечный адрес сервера',
        statusCode: status,
      );
    }
    dynamic decoded;
    try {
      decoded = response.bodyBytes.isEmpty
          ? <String, dynamic>{}
          : await decodeJsonBytes(response.bodyBytes);
    } on FormatException {
      throw ApiException(
        'Сервер вернул HTTP $status вместо JSON',
        statusCode: status,
      );
    }
    if (status < 200 || status >= 300) {
      throw ApiException(_errorMessage(decoded, status), statusCode: status);
    }
    if (decoded is! Map<String, dynamic>) {
      throw ApiException('Неверный формат ответа сервера', statusCode: status);
    }
    return decoded;
  }

  static String _errorMessage(dynamic json, int status) {
    final detail = json is Map ? json['detail'] : null;
    if (detail is String && detail.trim().isNotEmpty) return detail;
    if (detail is List) {
      final messages = detail.whereType<Map>().map((error) {
        final location = error['loc'];
        final field = location is List
            ? location.where((part) => part != 'body').join('.')
            : '';
        return '${field.isEmpty ? '' : '$field: '}${error['msg'] ?? 'Неверное значение'}';
      }).toList();
      if (messages.isNotEmpty) return messages.join('; ');
    }
    return 'Ошибка запроса: HTTP $status';
  }

  static Map<String, dynamic> _object(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    throw const ApiException('Неверный формат объекта в ответе сервера');
  }

  static String _string(Map<String, dynamic> json, String key) {
    final value = json[key];
    if (value is String && value.isNotEmpty) return value;
    throw ApiException('В ответе сервера отсутствует поле $key');
  }

  static List<Map<String, dynamic>> _items(Map<String, dynamic> json) {
    final items = json['items'];
    if (items is! List) {
      throw const ApiException('В ответе сервера отсутствует список items');
    }
    return items.map(_object).toList();
  }
}
