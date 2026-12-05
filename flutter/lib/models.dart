class Track {
  final String id;
  final String title;
  final String artist;
  final String album;

  /// Provider-specific artist identity (numeric for Hitmox, `itunes:` for Apple).
  final String artistId;
  final String albumId;
  final String source;
  final String kind;
  final String scope;
  final String remoteId;
  final String? localPath;
  final String? artwork;
  final int durationMs;
  final bool liked;
  final String status;

  const Track({
    required this.id,
    required this.title,
    required this.artist,
    required this.source,
    this.album = '',
    this.artistId = '',
    this.albumId = '',
    this.kind = 'local',
    this.scope = 'device',
    this.remoteId = '',
    this.localPath,
    this.artwork,
    this.durationMs = 0,
    this.liked = false,
    this.status = 'ready',
  });

  Track copyWith({
    String? scope,
    bool? liked,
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
    kind: kind,
    scope: scope ?? this.scope,
    remoteId: remoteId,
    localPath: localPath ?? this.localPath,
    artwork: artwork ?? this.artwork,
    durationMs: durationMs ?? this.durationMs,
    liked: liked ?? this.liked,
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
    'kind': kind,
    'scope': scope,
    'remoteId': remoteId,
    'localPath': localPath,
    'artwork': artwork,
    'durationMs': durationMs,
    'liked': liked,
    'status': status,
  };

  factory Track.fromJson(Map<String, dynamic> json) => Track(
    id: json['id'] as String,
    title: json['title'] as String,
    artist: json['artist'] as String,
    source: json['source'] as String,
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
    recommendationsConsent: json['recommendationsConsent'] as bool? ?? false,
    refreshToken: json['refreshToken'] as String? ?? '',
    expiresAt: (json['expiresAt'] as num?)?.toInt() ?? 0,
  );
}
