import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models.dart';

/// Extract metadata before encrypting audio, using an app-private [directory].
/// The returned Track must be persisted by the caller alongside the import.
/// Neither the source audio nor existing track identity is changed.
class LocalMetadata {
  LocalMetadata(this.directory);

  final Directory directory;

  static const _maxArtworkBytes = 8 * 1024 * 1024;

  Future<Track> read(Track track) async {
    try {
      final file =
          await _localFile(track.localPath) ?? await _localFile(track.source);
      if (file == null) return track;

      // 1.8.1 exposes a synchronous, file-backed API. Keep parsing off the UI
      // isolate; never read the whole audio file into a byte array here.
      final metadata = await Isolate.run(() => _parse(file.path));
      if (metadata == null) return track;

      var title = _text(metadata.title);
      var artist = _text(metadata.artist);
      if (artist == null && track.artist.trim().isEmpty) {
        // Imports may already have the original filename as their title, while
        // the stored audio filename is a content hash.
        final name = track.title.trim().isNotEmpty
            ? p.basenameWithoutExtension(track.title)
            : p.basenameWithoutExtension(file.path);
        final separator = name.indexOf(' - ');
        if (separator > 0) {
          final fallbackArtist = name.substring(0, separator).trim();
          final fallbackTitle = name.substring(separator + 3).trim();
          if (fallbackArtist.isNotEmpty && fallbackTitle.isNotEmpty) {
            artist = fallbackArtist;
            title ??= fallbackTitle;
          }
        }
      }

      String? artwork;
      // Prefer a front cover; unsupported pictures must not hide a later one.
      final pictures = [
        ...metadata.pictures.where(
          (p) => p.pictureType == PictureType.coverFront,
        ),
        ...metadata.pictures.where(
          (p) => p.pictureType != PictureType.coverFront,
        ),
      ];
      for (final picture in pictures) {
        final extension = _imageExtension(picture);
        if (extension == null) continue;
        try {
          artwork = await _saveArtwork(track.id, picture.bytes, extension);
        } catch (_) {
          // A cache write failure must not discard successfully parsed tags.
        }
        if (artwork != null) break;
      }

      final durationMs = metadata.duration?.inMilliseconds;
      return track.copyWith(
        title: title,
        artist: artist,
        album: _text(metadata.album),
        artwork: artwork,
        durationMs: durationMs != null && durationMs > 0 ? durationMs : null,
      );
    } catch (_) {
      // Optional enrichment cannot make an otherwise importable file disappear.
      return track;
    }
  }

  static String? _text(String? value) {
    final text = value?.replaceAll('\u0000', '').trim();
    return text == null || text.isEmpty ? null : text;
  }

  static Future<File?> _localFile(String? value) async {
    if (value == null || value.isEmpty) return null;
    try {
      final uri = Uri.tryParse(value);
      // Drive-letter paths on Windows are not URI schemes.
      final nativeWindowsPath = Platform.isWindows && p.isAbsolute(value);
      if (!nativeWindowsPath &&
          uri != null &&
          uri.hasScheme &&
          uri.scheme != 'file') {
        return null;
      }
      final file = !nativeWindowsPath && uri?.scheme == 'file'
          ? File.fromUri(uri!)
          : File(value);
      if (p.extension(file.path).toLowerCase() == '.opv') return null;
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      return file;
    } catch (_) {
      return null;
    }
  }

  static String? _imageExtension(Picture picture) {
    final bytes = picture.bytes;
    if (bytes.isEmpty || bytes.length > _maxArtworkBytes) return null;
    final mime = picture.mimetype.trim().toLowerCase();
    bool starts(List<int> magic) =>
        bytes.length >= magic.length &&
        List.generate(
          magic.length,
          (i) => bytes[i] == magic[i],
        ).every((match) => match);

    // Whitelist raster formats and verify signatures; never publish SVG, URLs,
    // or an arbitrary blob simply because a tag labels it as an image.
    if (mime == 'image/png' && starts([137, 80, 78, 71, 13, 10, 26, 10])) {
      return '.png';
    }
    if ((mime == 'image/jpeg' || mime == 'image/jpg') &&
        starts([255, 216, 255])) {
      return '.jpg';
    }
    if (mime == 'image/gif' &&
        (starts(ascii.encode('GIF87a')) || starts(ascii.encode('GIF89a')))) {
      return '.gif';
    }
    if (mime == 'image/webp' &&
        bytes.length >= 12 &&
        starts(ascii.encode('RIFF')) &&
        ascii.decode(bytes.sublist(8, 12), allowInvalid: true) == 'WEBP') {
      return '.webp';
    }
    return null;
  }

  Future<String?> _saveArtwork(
    String id,
    Uint8List bytes,
    String extension,
  ) async {
    final rootType = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (rootType == FileSystemEntityType.notFound) {
      await directory.create(recursive: true);
    } else if (rootType != FileSystemEntityType.directory) {
      return null;
    }
    final root = await directory.resolveSymbolicLinks();
    final artworkDirectory = Directory(p.join(root, 'artwork'));
    final type = await FileSystemEntity.type(
      artworkDirectory.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      await artworkDirectory.create();
    } else if (type != FileSystemEntityType.directory) {
      return null;
    }

    final name = sha256.convert(utf8.encode(id)).toString();
    final destination = File(p.join(artworkDirectory.path, '$name$extension'));
    final destinationType = await FileSystemEntity.type(
      destination.path,
      followLinks: false,
    );
    if (destinationType != FileSystemEntityType.notFound &&
        destinationType != FileSystemEntityType.file) {
      return null;
    }
    // Same-filesystem rename publishes a complete cover. Unique staging also
    // allows concurrent imports of the same ID without partial final files.
    final staging = await artworkDirectory.createTemp('.metadata-');
    try {
      final temporary = File(p.join(staging.path, 'cover'));
      await temporary.writeAsBytes(bytes, flush: true);
      return (await temporary.rename(destination.path)).path;
    } finally {
      await staging.delete(recursive: true);
    }
  }
}

// The dependency uses RandomAccessFile, but Buffer.read(size) allocates size
// bytes from tag-controlled lengths, even beyond EOF. Bound common ID3/WAV/
// FLAC metadata before entering it. This is NOT a global parser memory limit:
// MP4/Ogg/APE/WebM and nested format-specific lengths still lack a package-level
// allocation budget. Isolate.run avoids UI blocking, not process memory limits.
// Re-audit when upgrading audio_metadata_reader; no package source is patched.
AudioMetadata? _parse(String path) {
  final file = File(path);
  final reader = file.openSync();
  try {
    _guardMetadata(reader);
  } finally {
    reader.closeSync();
  }
  return readMetadata(file, getImage: true);
}

const _maxTagBytes = 16 * 1024 * 1024;
const _maxChunks = 4096;

void _guardMetadata(RandomAccessFile reader) {
  final length = reader.lengthSync();
  Uint8List at(int offset, int size) {
    if (offset < 0 || size < 0 || offset + size > length) {
      throw const FormatException('Truncated metadata');
    }
    reader.setPositionSync(offset);
    final result = reader.readSync(size);
    if (result.length != size) {
      throw const FormatException('Truncated metadata');
    }
    return result;
  }

  void id3(int offset, int available) {
    final header = at(offset, 10);
    final version = header[3];
    if (version != 3 && version != 4) {
      throw const FormatException('Unsupported ID3 version');
    }
    final size = _syncSafe(header.sublist(6, 10));
    if (size > _maxTagBytes || size + 10 > available) {
      throw const FormatException('Oversized or truncated ID3 tag');
    }
    var position = offset + 10;
    final end = position + size;
    if (header[5] & 0x40 != 0) {
      final bytes = at(position, 4);
      final extended = version == 4 ? _syncSafe(bytes) : _uint32(bytes);
      position += extended + (version == 3 ? 4 : 0);
      if (extended < 4 || position > end) {
        throw const FormatException('Invalid extended ID3 header');
      }
    }
    var frames = 0;
    while (position + 10 <= end) {
      if (++frames > _maxChunks) throw const FormatException('Too many frames');
      final frame = at(position, 10);
      if (frame[0] == 0) break;
      final frameSize = version == 4
          ? _syncSafe(frame.sublist(4, 8))
          : _uint32(frame.sublist(4, 8));
      if (frameSize > _maxTagBytes || position + 10 + frameSize > end) {
        throw const FormatException('Oversized or truncated ID3 frame');
      }
      position += 10 + frameSize;
    }
  }

  if (length < 12) throw const FormatException('Audio file too short');
  final header = at(0, 12);
  final magic = String.fromCharCodes(header.sublist(0, 4));
  if (String.fromCharCodes(header.sublist(0, 3)) == 'ID3') {
    id3(0, length);
  } else if (magic == 'RIFF' &&
      String.fromCharCodes(header.sublist(8, 12)) == 'WAVE') {
    var position = 12;
    var budget = _maxTagBytes;
    var chunks = 0;
    while (position + 8 <= length) {
      if (++chunks > _maxChunks) throw const FormatException('Too many chunks');
      final chunk = at(position, 8);
      final name = String.fromCharCodes(chunk.sublist(0, 4));
      final size = ByteData.sublistView(chunk).getUint32(4, Endian.little);
      position += 8;
      if (position + size > length) {
        throw const FormatException('Truncated WAV');
      }
      if (name != 'data') {
        budget -= size;
        if (budget < 0) throw const FormatException('Oversized WAV metadata');
        if (name == 'ID3 ' || name == 'id3 ') id3(position, size);
      }
      position += size + (size.isOdd ? 1 : 0);
    }
  } else if (magic == 'fLaC') {
    var position = 4;
    var budget = _maxTagBytes;
    for (var chunks = 0; chunks < _maxChunks; chunks++) {
      final block = at(position, 4);
      final size = (block[1] << 16) | (block[2] << 8) | block[3];
      position += 4;
      budget -= size;
      if (budget < 0 || position + size > length) {
        throw const FormatException('Oversized or truncated FLAC metadata');
      }
      if (block[0] & 0x7f == 6) {
        // PICTURE embeds separate MIME/data lengths. Check before the library
        // allocates either of these buffers, not just after extraction.
        final end = position + size;
        final mimeLength = _uint32(at(position + 4, 4));
        var cursor = position + 8 + mimeLength;
        if (cursor + 4 > end) throw const FormatException('Invalid FLAC MIME');
        final descriptionLength = _uint32(at(cursor, 4));
        cursor += 4 + descriptionLength + 16;
        if (cursor + 4 > end) {
          throw const FormatException('Invalid FLAC picture');
        }
        final pictureLength = _uint32(at(cursor, 4));
        if (pictureLength > LocalMetadata._maxArtworkBytes ||
            cursor + 4 + pictureLength > end) {
          throw const FormatException('Oversized or truncated FLAC picture');
        }
      }
      position += size;
      if (block[0] & 0x80 != 0) return;
    }
    throw const FormatException('Too many FLAC blocks');
  }
}

int _uint32(Uint8List bytes) => ByteData.sublistView(bytes).getUint32(0);

int _syncSafe(Uint8List bytes) {
  if (bytes.any((byte) => byte > 127)) {
    throw const FormatException('Invalid sync-safe size');
  }
  return (bytes[0] << 21) | (bytes[1] << 14) | (bytes[2] << 7) | bytes[3];
}
