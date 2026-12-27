part of '../controller.dart';

/// Online catalog and discovery search.
mixin _CatalogSearch on _ControllerCore {
  Future<void> _searchDiscovery(String query, int revision) async {
    try {
      final found = DiscoverySearch(tracks: await catalog.youtube(query));
      if (revision != _catalogRevision) return;
      discovery = found;
    } catch (_) {
      if (revision != _catalogRevision) return;
      discoveryError = 'YouTube Music временно недоступен';
    }
    notifyListeners();
  }

  Future<void> searchCatalog(String query, {bool more = false}) async {
    if (!online && connection != AccountConnection.checking) {
      // Local search remains available in the shell.
      return;
    }
    if (more && (catalogBusy || catalogNextOffset == null)) return;
    final revision = ++_catalogRevision;
    catalogBusy = true;
    catalogError = null;
    if (!more) {
      catalogQuery = query;
      catalogTracks = [];
      catalogArtists = [];
      catalogNextOffset = null;
      discovery = const DiscoverySearch();
      discoveryError = null;
      linkTrack = null;
      linkError = null;
    }
    notifyListeners();
    if (!more && ProviderResolver.looksLikeUrl(query)) {
      try {
        final track = await providerResolver.lookup(query);
        if (revision != _catalogRevision) return;
        linkTrack = track;
      } on ProviderException catch (error) {
        if (revision == _catalogRevision) linkError = error.toString();
      } catch (_) {
        if (revision == _catalogRevision) {
          linkError = 'Не удалось получить трек по ссылке';
        }
      } finally {
        if (revision == _catalogRevision) {
          catalogBusy = false;
          notifyListeners();
        }
      }
      return;
    }
    final cards = !more && query.trim().isNotEmpty
        ? _searchDiscovery(query, revision)
        : null;
    try {
      final page = await catalog.search(
        query: catalogQuery,
        offset: more ? catalogNextOffset! : 0,
      );
      if (revision != _catalogRevision) return;
      final unique = {
        for (final t in [...catalogTracks, ...page.tracks]) t.id: t,
      };
      catalogTracks = unique.values.toList();
      catalogNextOffset = page.nextOffset;
      catalogArtists = page.artists;
    } catch (_) {
      if (revision == _catalogRevision) {
        catalogError = 'Яндекс Музыка временно недоступна';
      }
    } finally {
      if (revision == _catalogRevision) notifyListeners();
      await cards;
      if (revision == _catalogRevision) {
        catalogBusy = false;
        notifyListeners();
      }
    }
  }
}
