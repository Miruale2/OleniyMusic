import 'dart:convert';
import 'package:http/http.dart' as http;

class AppUpdate {
  const AppUpdate(this.tag, this.page, this.apk);
  final String tag;
  final Uri page;
  final Uri apk;
}

/// GitHub Release discovery only. Android verifies APK signer when installing.
class AppUpdates {
  static const currentVersion = '1.3.1';
  static const releases = 'https://github.com/Miruale2/OleniyMusic/releases';
  static const endpoint =
      'https://api.github.com/repos/Miruale2/OleniyMusic/releases/latest';
  static Future<AppUpdate?> check({http.Client? client}) async {
    final httpClient = client ?? http.Client();
    try {
      final response = await httpClient
          .get(
            Uri.parse(endpoint),
            headers: {'Accept': 'application/vnd.github+json'},
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode == 404) return null;
      if (response.statusCode != 200 ||
          response.bodyBytes.length > 1024 * 1024) {
        throw StateError('GitHub не ответил на проверку обновлений');
      }
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final tag = '${data['tag_name']}';
      final match = RegExp(r'(\d+)\.(\d+)\.(\d+)').firstMatch(tag);
      if (match == null ||
          data['draft'] == true ||
          data['prerelease'] == true) {
        return null;
      }
      final version = [for (var i = 1; i <= 3; i++) int.parse(match.group(i)!)];
      final current = currentVersion.split('.').map(int.parse).toList();
      var newer = false;
      for (var i = 0; i < 3; i++) {
        if (version[i] != current[i]) {
          newer = version[i] > current[i];
          break;
        }
      }
      if (!newer) return null;
      final page = Uri.tryParse('${data['html_url']}');
      if (page == null ||
          page.scheme != 'https' ||
          page.host != 'github.com' ||
          !page.path.startsWith('/Miruale2/OleniyMusic/releases/')) {
        return null;
      }
      for (final row in data['assets'] as List? ?? []) {
        final url = Uri.tryParse('${row['browser_download_url']}');
        if (url != null &&
            url.scheme == 'https' &&
            url.host == 'github.com' &&
            url.path.startsWith('/Miruale2/OleniyMusic/releases/download/') &&
            url.path.endsWith('.apk')) {
          return AppUpdate(tag, page, url);
        }
      }
      return null;
    } finally {
      if (client == null) httpClient.close();
    }
  }
}
