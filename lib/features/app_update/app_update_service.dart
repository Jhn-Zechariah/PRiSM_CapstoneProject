import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

class AppUpdateRelease {
  const AppUpdateRelease({
    required this.versionCode,
    required this.versionName,
    required this.notes,
    required this.apkUrl,
    required this.sha256Hex,
  });

  factory AppUpdateRelease.fromJson(Map<String, dynamic> json) {
    final versionCode = json['versionCode'];
    final versionName = json['versionName'];
    final notes = json['notes'];
    final checksum = json['sha256'];
    final rawApkUrl = json['apkUrl'];
    final apkUrl = rawApkUrl is String ? Uri.tryParse(rawApkUrl) : null;

    if (versionCode is! int ||
        versionCode <= 0 ||
        versionName is! String ||
        versionName.trim().isEmpty ||
        notes is! String ||
        checksum is! String ||
        !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(checksum) ||
        !_isHttpsUrl(apkUrl)) {
      throw const FormatException('Invalid update manifest.');
    }

    return AppUpdateRelease(
      versionCode: versionCode,
      versionName: versionName,
      notes: notes,
      apkUrl: apkUrl!,
      sha256Hex: checksum.toLowerCase(),
    );
  }

  final int versionCode;
  final String versionName;
  final String notes;
  final Uri apkUrl;
  final String sha256Hex;
}

class AppUpdateDownloadException implements Exception {
  const AppUpdateDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

class AppUpdateService {
  static const _manifestUrl = String.fromEnvironment('PRISM_UPDATE_MANIFEST_URL');
  static const _networkTimeout = Duration(seconds: 20);

  bool get isConfigured => _isHttpsUrl(Uri.tryParse(_manifestUrl));

  Future<AppUpdateRelease?> checkForUpdate() async {
    final manifestUrl = Uri.tryParse(_manifestUrl);
    if (!_isHttpsUrl(manifestUrl)) return null;

    final package = await PackageInfo.fromPlatform();
    final installedBuild = int.tryParse(package.buildNumber);
    if (installedBuild == null) return null;

    final client = http.Client();
    try {
      final response = await _get(client, manifestUrl!);
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('Unable to fetch the update manifest.');
      }

      final json = jsonDecode(
        await response.stream
            .timeout(_networkTimeout)
            .transform(utf8.decoder)
            .join(),
      );
      if (json is! Map<String, dynamic>) {
        throw const FormatException('Invalid update manifest.');
      }

      final release = AppUpdateRelease.fromJson(json);
      return release.versionCode > installedBuild ? release : null;
    } finally {
      client.close();
    }
  }

  Future<String> download(
    AppUpdateRelease release, {
    required void Function(double? progress) onProgress,
  }) async {
    final cache = await getTemporaryDirectory();
    final updates = await Directory('${cache.path}/updates').create(
      recursive: true,
    );
    const fileName = 'prism-update.apk';
    final partial = File('${updates.path}/$fileName.part');
    final client = http.Client();

    try {
      final response = await _get(client, release.apkUrl);
      if (response.statusCode == HttpStatus.notFound) {
        throw const AppUpdateDownloadException(
          'The release APK could not be found (HTTP 404). '
          'Check that update.json links to the uploaded APK.',
        );
      }
      if (response.statusCode != HttpStatus.ok) {
        throw AppUpdateDownloadException(
          'The release server returned HTTP ${response.statusCode}. '
          'Try again or check that the APK is publicly downloadable.',
        );
      }

      final total = response.contentLength;
      var received = 0;
      var lastPercent = 0;
      onProgress(total != null && total > 0 ? 0 : null);

      final output = partial.openWrite();
      try {
        await output.addStream(
          response.stream.timeout(_networkTimeout).map((chunk) {
            received += chunk.length;
            if (total != null && total > 0) {
              final percent = (received * 100 ~/ total).clamp(0, 100);
              if (percent != lastPercent) {
                lastPercent = percent;
                onProgress(percent / 100);
              }
            }
            return chunk;
          }),
        );
      } finally {
        await output.close();
      }

      if (received == 0 || (total != null && received != total)) {
        throw const AppUpdateDownloadException(
          'The APK download was incomplete. Try again on a stable connection.',
        );
      }
      final checksum = await sha256.bind(partial.openRead()).first;
      if (checksum.toString() != release.sha256Hex) {
        throw const AppUpdateDownloadException(
          'The APK failed verification. The publisher must check that '
          'update.json contains the SHA-256 of the uploaded APK.',
        );
      }

      await partial.rename('${updates.path}/$fileName');
      return fileName;
    } finally {
      client.close();
      if (await partial.exists()) await partial.delete();
    }
  }

  Future<http.StreamedResponse> _get(http.Client client, Uri url) async {
    for (var redirects = 0; redirects <= 5; redirects++) {
      if (!_isHttpsUrl(url)) {
        throw const FormatException('Update requests must use HTTPS.');
      }

      final request = http.Request('GET', url)..followRedirects = false;
      final response = await client.send(request).timeout(_networkTimeout);
      if (response.statusCode < 300 || response.statusCode >= 400) {
        return response;
      }

      final location = response.headers['location'];
      await response.stream.timeout(_networkTimeout).drain<void>();
      if (location == null) break;
      url = url.resolve(location);
    }

    throw HttpException('Unable to follow the update download redirect.');
  }
}

bool _isHttpsUrl(Uri? url) =>
    url != null &&
    url.scheme == 'https' &&
    url.host.isNotEmpty &&
    url.userInfo.isEmpty;
