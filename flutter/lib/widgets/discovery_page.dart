import 'dart:async';

import 'package:flutter/material.dart';

import '../controller.dart';
import '../models.dart';
import 'artwork.dart';

void openArtist(
  BuildContext context,
  MusicController controller,
  String name, {
  String id = '',
}) {
  if (name.trim().isEmpty) return;
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          DiscoveryPage(controller: controller, artist: name, artistId: id),
    ),
  );
}

void openAlbum(BuildContext context, MusicController controller, Album album) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => DiscoveryPage(
        controller: controller,
        artist: album.artist,
        album: album,
      ),
    ),
  );
}

class AlbumGrid extends StatelessWidget {
  const AlbumGrid({required this.albums, required this.controller, super.key});
  final List<Album> albums;
  final MusicController controller;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth < 400
          ? (constraints.maxWidth - 12) / 2
          : 166.0;
      return Wrap(
        spacing: 12,
        runSpacing: 12,
        children: [
          for (final album in albums)
            SizedBox(
              width: width,
              child: Card(
                margin: EdgeInsets.zero,
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => openAlbum(context, controller, album),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Artwork(track: albumArtwork(album), size: width - 24),
                        const SizedBox(height: 10),
                        Text(
                          album.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          album.artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}

Track albumArtwork(Album album) => Track(
  id: 'album-cover:${album.id}',
  title: album.title,
  artist: album.artist,
  album: album.title,
  source: '',
  kind: 'album',
  artwork: album.artwork,
);

/// The artist track list follows the provider's ranking; albums retain disc order.
class DiscoveryPage extends StatefulWidget {
  const DiscoveryPage({
    required this.controller,
    required this.artist,
    this.artistId = '',
    this.album,
    super.key,
  });
  final MusicController controller;
  final String artist;
  final String artistId;
  final Album? album;

  @override
  State<DiscoveryPage> createState() => _DiscoveryPageState();
}

class _DiscoveryPageState extends State<DiscoveryPage> {
  MusicController get c => widget.controller;
  List<Track> _tracks = [];
  List<Album> _albums = [];
  bool _loading = true;
  bool _albumsLoading = false;
  bool _ranked = false;
  bool _preferTop = true;
  String? _topNotice;
  String? _error;
  String? _albumsError;
  int? _nextOffset;
  String _resolvedArtistId = '';
  String? _starting;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
    unawaited(_load());
    if (widget.album == null) unawaited(_loadAlbums());
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _revision++;
    c.removeListener(_changed);
    super.dispose();
  }

  Future<void> _load({bool more = false}) async {
    final revision = ++_revision;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final album = widget.album;
      if (album != null) {
        final tracks = album.id.startsWith('library:')
            ? c.localAlbumTracks(album)
            : await c.metadata.albumTracks(album);
        if (!mounted || revision != _revision) return;
        setState(() {
          _tracks = tracks;
          _nextOffset = null;
        });
      } else {
        if (!more && _preferTop) {
          try {
            final top = await c.artistTop.songs(widget.artist);
            if (!mounted || revision != _revision) return;
            if (top.isNotEmpty) {
              setState(() {
                _tracks = top;
                _ranked = true;
                _nextOffset = null;
                _topNotice = null;
              });
              return;
            }
            _topNotice =
                'Топ этого исполнителя не найден. Показаны песни каталога.';
          } catch (_) {
            if (!mounted || revision != _revision) return;
            _topNotice = 'Топ временно недоступен. Показаны песни каталога.';
          }
        }
        final candidateId = _resolvedArtistId.isNotEmpty
            ? _resolvedArtistId
            : widget.artistId;
        final page = await c.catalog.artistPage(
          widget.artist,
          id: RegExp(r'^[0-9]{1,20}$').hasMatch(candidateId) ? candidateId : '',
          offset: more ? _nextOffset ?? 0 : 0,
        );
        if (!mounted || revision != _revision) return;
        final unique = {
          for (final t in [...(more ? _tracks : <Track>[]), ...page.tracks])
            t.id: t,
        };
        setState(() {
          _tracks = unique.values.toList();
          _ranked = false;
          if (!_preferTop) _topNotice = null;
          _nextOffset = page.nextOffset;
          if (page.artists.isNotEmpty) {
            _resolvedArtistId = page.artists.first.id;
          }
        });
      }
    } catch (error) {
      if (mounted && revision == _revision) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted && revision == _revision) setState(() => _loading = false);
    }
  }

  Future<void> _loadAlbums() async {
    setState(() {
      _albumsLoading = true;
      _albumsError = null;
    });
    try {
      final albums = await c.metadata.albums(widget.artist);
      if (mounted) setState(() => _albums = albums);
    } catch (error) {
      if (mounted) setState(() => _albumsError = error.toString());
    } finally {
      if (mounted) setState(() => _albumsLoading = false);
    }
  }

  Future<void> _play(Track track) async {
    if (_starting != null) return;
    setState(() => _starting = track.id);
    try {
      // Discovery metadata contains no full stream. Controller resolves the exact
      // recording against available full tracks; never plays Apple previews.
      await c.play(track, List<Track>.from(_tracks));
      if (mounted && c.playbackError != null) _showError(c.playbackError!);
    } finally {
      if (mounted) setState(() => _starting = null);
    }
  }

  Future<void> _playAll() async {
    if (_starting != null || _tracks.isEmpty) return;
    setState(() => _starting = _tracks.first.id);
    try {
      for (final track in _tracks) {
        if (!mounted) return;
        setState(() => _starting = track.id);
        if (await c.play(track, List<Track>.from(_tracks))) return;
      }
      if (mounted) {
        _showError('Полные версии песен пока не найдены в доступном каталоге');
      }
    } finally {
      if (mounted) setState(() => _starting = null);
    }
  }

  void _showError(String error) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error)));
  }

  @override
  Widget build(BuildContext context) {
    final album = widget.album;
    final title = album?.title ?? widget.artist;
    final cover = album != null ? albumArtwork(album) : _tracks.firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            onPressed: _loading ? null : () => _load(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      bottomNavigationBar: c.current == null
          ? null
          : SafeArea(
              top: false,
              child: Material(
                color: Theme.of(context).colorScheme.surfaceContainerHigh,
                child: ListTile(
                  leading: Artwork(track: c.displayTrack(c.current!), size: 40),
                  title: Text(
                    c.current!.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    c.current!.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: StreamBuilder<bool>(
                    stream: c.playback.player.stream.playing,
                    initialData: c.playback.player.state.playing,
                    builder: (_, state) => IconButton(
                      tooltip: state.data! ? 'Пауза' : 'Продолжить',
                      onPressed: () => c.playback.toggle(),
                      icon: Icon(state.data! ? Icons.pause : Icons.play_arrow),
                    ),
                  ),
                ),
              ),
            ),
      body: CustomScrollView(
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.all(24),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (cover != null) ...[
                    Artwork(track: c.displayTrack(cover), size: 156),
                    const SizedBox(height: 20),
                  ],
                  Text(
                    album == null ? 'Исполнитель' : 'Альбом',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    title,
                    style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (album != null)
                    TextButton.icon(
                      onPressed: () => openArtist(context, c, album.artist),
                      icon: const Icon(Icons.person_outline),
                      label: Text(album.artist),
                    ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _tracks.isEmpty || _starting != null
                        ? null
                        : _playAll,
                    icon: _starting != null
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.play_arrow),
                    label: Text(
                      album == null
                          ? (_ranked ? 'Слушать топ' : 'Слушать песни')
                          : 'Слушать альбом',
                    ),
                  ),
                  const SizedBox(height: 24),
                  if (album == null) ...[
                    Wrap(
                      spacing: 8,
                      children: [
                        ChoiceChip(
                          label: const Text('Топ'),
                          selected: _preferTop,
                          onSelected: _loading
                              ? null
                              : (_) {
                                  setState(() {
                                    _preferTop = true;
                                    _tracks = [];
                                  });
                                  unawaited(_load());
                                },
                        ),
                        ChoiceChip(
                          label: const Text('Все песни'),
                          selected: !_preferTop,
                          onSelected: _loading
                              ? null
                              : (_) {
                                  setState(() {
                                    _preferTop = false;
                                    _tracks = [];
                                  });
                                  unawaited(_load());
                                },
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                  ],
                  Text(
                    album == null
                        ? (_ranked ? 'Популярные песни' : 'Песни исполнителя')
                        : 'Треки альбома',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    album == null
                        ? (_ranked
                              ? 'Топ Deezer · полные версии из вашей библиотеки и Hitmox'
                              : _topNotice ?? 'В порядке каталога Hitmox')
                        : album.id.startsWith('library:')
                        ? 'Из вашей библиотеки'
                        : 'Полные версии ищутся в каталоге при воспроизведении',
                  ),
                ],
              ),
            ),
          ),
          if (_error != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      onPressed: () => _load(more: _tracks.isNotEmpty),
                      child: const Text('Повторить'),
                    ),
                  ],
                ),
              ),
            ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            sliver: SliverList.builder(
              itemCount: _tracks.length,
              itemBuilder: (context, index) {
                final track = c.displayTrack(_tracks[index]);
                return ListTile(
                  selected:
                      c.current?.id == track.id || (_starting == track.id),
                  leading: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(width: 26, child: Text('${index + 1}')),
                      Artwork(track: track, size: 42),
                    ],
                  ),
                  title: Text(
                    track.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: _starting == null ? () => _play(track) : null,
                  trailing: PopupMenuButton<String>(
                    tooltip: 'Действия с треком',
                    onSelected: (action) async {
                      if (action == 'artist') {
                        openArtist(
                          context,
                          c,
                          track.artist,
                          id: track.artistId,
                        );
                      }
                      if (action == 'favorite') await c.favorite(track);
                      if (action == 'album') {
                        try {
                          final metadata =
                              await c.enrichMetadata(track) ?? track;
                          if (!context.mounted) return;
                          if (metadata.album.isEmpty) {
                            _showError('Альбом для этого трека не найден');
                            return;
                          }
                          openAlbum(
                            context,
                            c,
                            Album(
                              id: metadata.albumId.isEmpty
                                  ? 'library:${metadata.artist}|${metadata.album}'
                                  : metadata.albumId,
                              title: metadata.album,
                              artist: metadata.artist,
                              artwork: metadata.artwork,
                            ),
                          );
                        } catch (e) {
                          _showError(e.toString());
                        }
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'favorite',
                        child: Text(
                          track.liked ? 'Убрать из избранного' : 'В избранное',
                        ),
                      ),
                      if (track.artist.isNotEmpty)
                        const PopupMenuItem(
                          value: 'artist',
                          child: Text('Перейти к исполнителю'),
                        ),
                      const PopupMenuItem(
                        value: 'album',
                        child: Text('Открыть альбом'),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          if (_loading)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
            )
          else if (_tracks.isEmpty && _error == null)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text('В этом каталоге пока нет доступных песен'),
              ),
            ),
          if (!_loading && _nextOffset != null)
            SliverToBoxAdapter(
              child: Center(
                child: OutlinedButton(
                  onPressed: () => _load(more: true),
                  child: const Text('Загрузить ещё'),
                ),
              ),
            ),
          if (album == null)
            SliverPadding(
              padding: const EdgeInsets.all(24),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Альбомы',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 16),
                    if (_albumsLoading)
                      const Center(child: CircularProgressIndicator())
                    else if (_albumsError != null)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(_albumsError!),
                          TextButton(
                            onPressed: _loadAlbums,
                            child: const Text('Повторить загрузку альбомов'),
                          ),
                        ],
                      )
                    else if (_albums.isEmpty)
                      const Text('Альбомы не найдены')
                    else
                      AlbumGrid(albums: _albums, controller: c),
                  ],
                ),
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    );
  }
}
