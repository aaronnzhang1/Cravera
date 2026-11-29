import 'package:flutter/foundation.dart';

import '../models/place_details.dart';
import '../models/restaurant.dart' show PhotoAuthor;
import 'places_service.dart';

/// What a place's full page needs to show its photos and reviewers' avatars.
/// The search ([CravingSearch]) provides it for the pick; [PlaceViewer] for a
/// place opened from Saved.
abstract interface class PlacePageMedia implements Listenable {
  /// The page's photos, in a fixed order.
  List<DetailPhoto> get pageGallery;

  /// The gallery photo [name], once loaded.
  Uint8List? galleryPhoto(String name);

  /// Fetches one gallery photo when it scrolls into view. Never notifies
  /// synchronously, so a page may call it while building.
  void loadGalleryPhoto(DetailPhoto photo, {bool retry = false});

  /// True when the gallery photo [name] failed to load (offer Try again).
  bool galleryFailed(String name);

  /// The gallery photo [name] arrived but can't be shown (not a readable
  /// image): forget its bytes and offer Try again, like a failed download.
  void galleryPhotoBroken(String name);

  /// The avatar at [avatarUri], once loaded; null shows an initial.
  Uint8List? avatar(String? avatarUri);

  /// Loads the avatars of [authors]; each loads once.
  void loadAvatars(List<PhotoAuthor> authors);
}

enum PlaceViewStatus { loading, loaded, failed }

/// One place's full page opened from Saved (TASK-004): its details load when
/// the page opens (one Place Details request, never for places not opened),
/// and its photos and avatars as they are shown. Nothing is stored: it lives
/// as long as the page. After [close] (or [dispose]), late answers are
/// dropped and nothing new is requested.
class PlaceViewer extends ChangeNotifier implements PlacePageMedia {
  PlaceViewer({required this.places, required this.placeId});

  final PlacesService? places;
  final String placeId;

  /// The most photos the page shows (as on the smart card).
  static const maxGallery = 5;

  PlaceViewStatus _status = PlaceViewStatus.loading;
  PlaceViewStatus get status => _status;

  PlaceDetails? _details;
  PlaceDetails? get details => _details;

  bool _closed = false;
  bool _loading = false;

  /// Loads the details (again after a failure). Calls while one is on its
  /// way share it.
  Future<void> load() async {
    final p = places;
    if (_closed || _loading) return;
    if (p == null) {
      _status = PlaceViewStatus.failed;
      notifyListeners();
      return;
    }
    _loading = true;
    if (_status != PlaceViewStatus.loading) {
      _status = PlaceViewStatus.loading;
      notifyListeners();
    }
    // No craving: the take describes the place on its own (ADR 0005).
    final d = await p.details(placeId).catchError((Object _) => null);
    _loading = false;
    if (_closed) return;
    _details = d;
    _status = d == null ? PlaceViewStatus.failed : PlaceViewStatus.loaded;
    notifyListeners();
  }

  @override
  List<DetailPhoto> get pageGallery => (_details?.photos ?? const <DetailPhoto>[]).take(maxGallery).toList();

  /// Photo bytes by name; a key with a null value means "asked, on its way".
  final Map<String, Uint8List?> _photos = {};
  final Set<String> _photoFailed = {};
  final Map<String, Uint8List?> _avatars = {};

  @override
  Uint8List? galleryPhoto(String name) => _photos[name];

  @override
  bool galleryFailed(String name) => _photoFailed.contains(name) && _photos[name] == null;

  @override
  void galleryPhotoBroken(String name) {
    if (_closed || _photoFailed.contains(name)) return;
    _photos.remove(name);
    _photoFailed.add(name);
    notifyListeners();
  }

  @override
  void loadGalleryPhoto(DetailPhoto photo, {bool retry = false}) {
    final p = places;
    if (p == null || _closed) return;
    if (_photos[photo.name] != null) {
      loadAvatars(photo.authors);
      return;
    }
    if (_photoFailed.contains(photo.name)) {
      if (!retry) return;
      _photoFailed.remove(photo.name);
      notifyListeners();
    }
    if (_photos.containsKey(photo.name)) return;
    _photos[photo.name] = null;
    p.photoBytes(photo.name).then((bytes) {
      if (_closed) return;
      if (bytes == null) {
        _photos.remove(photo.name);
        _photoFailed.add(photo.name);
      } else {
        _photos[photo.name] = bytes;
        loadAvatars(photo.authors);
      }
      notifyListeners();
    }, onError: (Object _) {
      if (_closed) return;
      _photos.remove(photo.name);
      _photoFailed.add(photo.name);
      notifyListeners();
    });
  }

  @override
  Uint8List? avatar(String? avatarUri) => avatarUri == null ? null : _avatars[avatarUri];

  @override
  void loadAvatars(List<PhotoAuthor> authors) {
    final p = places;
    if (p == null || _closed) return;
    for (final author in authors) {
      final link = author.avatarUri;
      if (link == null || _avatars.containsKey(link)) continue;
      _avatars[link] = null;
      p.avatarBytes(link).then((bytes) {
        if (_closed || bytes == null) return;
        _avatars[link] = bytes;
        notifyListeners();
      }, onError: (Object _) {});
    }
  }

  /// Stops all loading: from now on answers are dropped and nothing new is
  /// requested. Called as soon as the page is popped, before its exit
  /// animation ends (it may still rebuild then).
  void close() => _closed = true;

  @override
  void dispose() {
    close();
    super.dispose();
  }
}
