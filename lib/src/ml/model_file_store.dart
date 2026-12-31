import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Shared download-and-cache logic behind the model downloaders.
///
/// A model is written to a `.part` file, checked, and only then moved to its
/// final name, so an interrupted or tampered download is never used.
class ModelFileStore {
  const ModelFileStore({
    required this.tag,
    required this.fileName,
    required this.bundledUrl,
    required this.minValidBytes,
    this.bundledSha256,
    this.bundledBytes,
  });

  final String tag;

  /// Cache file name for the bundled model. Custom URLs get their own name.
  final String fileName;
  final String bundledUrl;
  final int minValidBytes;

  /// Checksum and size of the bundled model; not applied to custom URLs.
  final String? bundledSha256;
  final int? bundledBytes;

  static const _connectTimeout = Duration(seconds: 30);
  static const _stallTimeout   = Duration(seconds: 30);

  // Two callers asking for the same model share one download.
  static final Map<String, Future<bool>> _inFlight = {};

  /// Cache file name for [url]: a different URL never reuses another model.
  String fileNameFor(String url) {
    if (url == bundledUrl) return fileName;
    final id = sha256.convert(utf8.encode(url)).toString().substring(0, 12);
    return fileName.replaceFirst('.tflite', '_$id.tflite');
  }

  /// Returns the cached path for [url], downloading if needed, or null when
  /// neither [url] nor [fallbackUrl] produced a valid file.
  Future<String?> ensure(
    String url, {
    String? fallbackUrl,
    void Function(double progress)? onProgress,
    @visibleForTesting http.Client Function()? clientFactory,
  }) async {
    final dir  = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/${fileNameFor(url)}');
    final bundled = url == bundledUrl;

    if (await _isValid(file, bundled)) {
      debugPrint('[$tag] Using cached model at ${file.path}');
      return file.path;
    }

    final ok = await (_inFlight[file.path] ??= () async {
      try {
        for (final u in [url, ?fallbackUrl]) {
          debugPrint('[$tag] Downloading model from $u');
          if (await _download(u, file, bundled, onProgress,
              clientFactory ?? http.Client.new)) {
            return true;
          }
        }
        return false;
      } finally {
        unawaited(_inFlight.remove(file.path));
      }
    }());
    if (!ok) return null;
    debugPrint('[$tag] Model ready: ${file.path}');
    return file.path;
  }

  Future<void> clear([String? url]) async {
    final dir  = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/${fileNameFor(url ?? bundledUrl)}');
    if (await file.exists()) await file.delete();
    debugPrint('[$tag] Cache cleared');
  }

  Future<bool> _isValid(File file, bool bundled) async {
    if (!await file.exists()) return false;
    final size = await file.length();
    if (bundled && bundledBytes != null) return size == bundledBytes;
    return size >= minValidBytes;
  }

  Future<bool> _download(
    String url,
    File dest,
    bool bundled,
    void Function(double)? onProgress,
    http.Client Function() clientFactory,
  ) async {
    final part   = File('${dest.path}.part');
    final client = clientFactory();
    IOSink? sink;
    try {
      final response = await client
          .send(http.Request('GET', Uri.parse(url)))
          .timeout(_connectTimeout);
      if (response.statusCode != 200) {
        debugPrint('[$tag] HTTP ${response.statusCode} from $url');
        return false;
      }

      final total = response.contentLength ?? 0;
      int received = 0;
      Digest? digest;
      final hasher = sha256.startChunkedConversion(
        ChunkedConversionSink<Digest>.withCallback((d) => digest = d.single),
      );
      sink = part.openWrite();
      await for (final chunk in response.stream.timeout(_stallTimeout)) {
        sink.add(chunk);
        hasher.add(chunk);
        received += chunk.length;
        if (total > 0) onProgress?.call((received / total).clamp(0.0, 1.0));
      }
      await sink.flush();
      await sink.close();
      sink = null;
      hasher.close();

      if (total > 0 && received != total) {
        debugPrint('[$tag] Incomplete download from $url ($received of $total bytes)');
        return false;
      }
      if (bundled && bundledSha256 != null && digest.toString() != bundledSha256) {
        debugPrint('[$tag] Checksum mismatch for $url — file rejected');
        return false;
      }
      if (!await _isValid(part, bundled)) {
        debugPrint('[$tag] Unexpected file size from $url — file rejected');
        return false;
      }
      await part.rename(dest.path);
      onProgress?.call(1.0);
      return true;
    } catch (e) {
      debugPrint('[$tag] Download error from $url: $e');
      return false;
    } finally {
      client.close();
      try {
        await sink?.close();
      } catch (_) {}
      if (await part.exists()) await part.delete();
    }
  }
}
