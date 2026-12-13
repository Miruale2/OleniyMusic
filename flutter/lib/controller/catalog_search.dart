part of '../controller.dart';

/// Online catalog and discovery search.
mixin _CatalogSearch on _ControllerCore {
  Future<void> _searchDiscovery(String query, int revision) async {
    try {
      final found = await deezer.search(query);
      if (revision != _catalogRevision) return;
      discovery = found;
    } catch (e) {
      if (revision != _catalogRevision) return;
      discoveryError = e.toString();
    }
    notifyListeners();
  }

  Future<void> searchCatalog(String query, {bool more = false}) async {
    if (!online) {
      report(StateError('Офлайн: доступны только скачанные треки'));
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
    }
    notifyListeners();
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
    } catch (e) {
      if (revision == _catalogRevision) {
        catalogError = e.toString();
        report(e);
        if (requireAccount) unawaited(checkConnection());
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
