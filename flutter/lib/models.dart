class Track {
  final String id;
  final String title;
  final String artist;
  final String album;

  /// Provider-specific artist identity (numeric for Hitmox, `itunes:` for Apple).
  final String artistId;
  final String albumId;
  final String source;
  final String sourceProvider;
  final String yandexId;
  final String kind;
  final String scope;
  final String remoteId;
  final String? localPath;
  final String? artwork;
  final int durationMs;
  final bool liked;
  final bool cached;
  final String status;

  String? get providerName => id.startsWith('yandex:')
      ? 'Яндекс Музыка'
      : id.startsWith('youtube:')
      ? 'YouTube Music'
      : id.startsWith('soundcloud:')
      ? 'SoundCloud'
      : null;
  Uri? get providerLink {
    if (kind != 'discovery') return null;
    if (id == 'yandex:$remoteId' && RegExp(r'^\d+$').hasMatch(remoteId))
      return Uri.https('music.yandex.ru', '/track/$remoteId');
    if (id == 'youtube:$remoteId' &&
        RegExp(r'^[a-zA-Z0-9_-]{11}$').hasMatch(remoteId))
      return Uri.https('music.youtube.com', '/watch', {'v': remoteId});
    if (id == 'soundcloud:$remoteId') {
      final uri = Uri.tryParse(source);
      if (uri != null &&
          uri.scheme == 'https' &&
          uri.userInfo.isEmpty &&
          (uri.host == 'soundcloud.com' ||
              uri.host.endsWith('.soundcloud.com'))) {
        return uri;
      }
    }
    return null;
  }

  /// Human readable provenance, never exposing a local filesystem path.
  String get sourceLabel {
    final provider = switch (kind) {
      'server' => switch (sourceProvider) {
        'yandex' => 'Яндекс Музыка',
        'youtube' => 'YouTube Music',
        'soundcloud' => 'SoundCloud',
        'zip' => 'ZIP-архив',
        _ => '',
      },
      'hitmox' => 'Архив',
      'demo' => 'Демо WaveSound',
      'discovery' when sourceProvider == 'youtube_video' =>
        'YouTube Music · Видео',
      'discovery' => providerName ?? 'Поиск',
      _ => _sourceHost(source),
    };
    if (provider.isEmpty) return '';
    return localPath == null ? 'Источник: $provider' : 'Скачан: $provider';
  }

  static String _sourceHost(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) {
      return value.startsWith('asset:///') ? 'WaveSound' : '';
    }
    return uri.host;
  }

  const Track({
    required this.id,
    required this.title,
    required this.artist,
    required this.source,
    this.album = '',
    this.artistId = '',
    this.albumId = '',
    this.sourceProvider = '',
    this.yandexId = '',
    this.kind = 'local',
    this.scope = 'device',
    this.remoteId = '',
    this.localPath,
    this.artwork,
    this.durationMs = 0,
    this.liked = false,
    this.cached = false,
    this.status = 'ready',
  });

  Track copyWith({
    String? scope,
    bool? liked,
    bool? cached,
    bool removeLocalPath = false,
    String? localPath,
    String? title,
    String? artist,
    String? album,
    String? artwork,
    String? artistId,
    String? albumId,
    int? durationMs,
  }) => Track(
    id: id,
    title: title ?? this.title,
    artist: artist ?? this.artist,
    album: album ?? this.album,
    artistId: artistId ?? this.artistId,
    albumId: albumId ?? this.albumId,
    source: source,
    sourceProvider: sourceProvider,
    yandexId: yandexId,
    kind: kind,
    scope: scope ?? this.scope,
    remoteId: remoteId,
    localPath: removeLocalPath ? null : localPath ?? this.localPath,
    artwork: artwork ?? this.artwork,
    durationMs: durationMs ?? this.durationMs,
    liked: liked ?? this.liked,
    cached: cached ?? this.cached,
    status: status,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'artistId': artistId,
    'albumId': albumId,
    'source': source,
    if (sourceProvider.isNotEmpty) 'sourceProvider': sourceProvider,
    if (yandexId.isNotEmpty) 'yandexId': yandexId,
    'kind': kind,
    'scope': scope,
    'remoteId': remoteId,
    'localPath': localPath,
    'artwork': artwork,
    'durationMs': durationMs,
    'liked': liked,
    if (cached) 'cached': true,
    'status': status,
  };

  factory Track.fromJson(Map<String, dynamic> json) => Track(
    id: json['id'] as String,
    title: json['title'] as String,
    artist: json['artist'] as String,
    source: json['source'] as String,
    sourceProvider: json['sourceProvider'] as String? ?? '',
    yandexId: json['yandexId'] as String? ?? '',
    album: json['album'] as String? ?? '',
    artistId: json['artistId'] as String? ?? '',
    albumId: json['albumId'] as String? ?? '',
    kind: json['kind'] as String? ?? 'local',
    scope: json['scope'] as String? ?? 'device',
    remoteId: json['remoteId'] as String? ?? '',
    localPath: json['localPath'] as String?,
    artwork: json['artwork'] as String?,
    durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
    liked: json['liked'] as bool? ?? false,
    cached: json['cached'] as bool? ?? false,
    status: json['status'] as String? ?? 'ready',
  );
}

/// An Apple discovery album. Its id and artistId use the `itunes:` namespace.
class Album {
  final String id;
  final String title;
  final String artist;
  final String? artwork;
  final String artistId;

  const Album({
    required this.id,
    required this.title,
    required this.artist,
    this.artwork,
    this.artistId = '',
  });
}

class Playlist {
  final String id;
  final String title;
  final List<String> trackIds;
  final String scope;

  Playlist({
    required this.id,
    required this.title,
    List<String> trackIds = const [],
    this.scope = 'device',
  }) : trackIds = List<String>.unmodifiable(trackIds);

  Playlist copyWith({List<String>? trackIds, String? scope}) => Playlist(
    id: id,
    title: title,
    trackIds: trackIds ?? this.trackIds,
    scope: scope ?? this.scope,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'trackIds': trackIds,
    'scope': scope,
  };

  factory Playlist.fromJson(Map<String, dynamic> json) => Playlist(
    id: json['id'] as String,
    title: json['title'] as String,
    trackIds: (json['trackIds'] as List?)?.cast<String>() ?? const [],
    scope: json['scope'] as String? ?? 'device',
  );
}

class Session {
  final String base;
  final String email;
  final String displayName;
  final String userId;
  final String token;
  final String role;
  final bool recommendationsConsent;
  final bool subscriptionRequired;
  final int subscriptionUntil;
  bool get locked =>
      subscriptionRequired &&
      role != 'admin' &&
      subscriptionUntil <= DateTime.now().millisecondsSinceEpoch ~/ 1000;
  final String refreshToken;
  final int expiresAt;

  const Session({
    required this.base,
    required this.email,
    required this.displayName,
    required this.userId,
    required this.token,
    this.role = 'user',
    this.recommendationsConsent = false,
    this.subscriptionRequired = false,
    this.subscriptionUntil = 0,
    this.refreshToken = '',
    this.expiresAt = 0,
  });

  String get scope => '$base:$userId';

  Map<String, dynamic> toJson() => {
    'base': base,
    'email': email,
    'displayName': displayName,
    'userId': userId,
    'token': token,
    'role': role,
    'recommendationsConsent': recommendationsConsent,
    'subscriptionRequired': subscriptionRequired,
    'subscriptionUntil': subscriptionUntil,
    'refreshToken': refreshToken,
    'expiresAt': expiresAt,
  };

  factory Session.fromJson(Map<String, dynamic> json) => Session(
    base: json['base'] as String,
    email: json['email'] as String,
    displayName: json['displayName'] as String,
    userId: json['userId'] as String,
    token: json['token'] as String,
    role: json['role'] as String? ?? 'user',
    subscriptionRequired: json['subscriptionRequired'] == true,
    subscriptionUntil: json['subscriptionUntil'] as int? ?? 0,
    recommendationsConsent: json['recommendationsConsent'] as bool? ?? false,
    refreshToken: json['refreshToken'] as String? ?? '',
    expiresAt: (json['expiresAt'] as num?)?.toInt() ?? 0,
  );
}
