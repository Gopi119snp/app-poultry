import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:open_file/open_file.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Update ka status: none = app up-to-date, soft = popup (baad mein bhi dabaa
/// sakte hain), hard = poori screen block (sirf Update button).
enum UpdateStatus { none, soft, hard }

class UpdateException implements Exception {
  final String message;
  UpdateException(this.message);
  @override
  String toString() => message;
}

class UpdateInfo {
  final String latest;
  final DateTime? forceAfter;
  final String notes;
  final String url;
  final String sha256;

  const UpdateInfo({
    required this.latest,
    required this.forceAfter,
    required this.notes,
    required this.url,
    required this.sha256,
  });
}

class UpdateCheckResult {
  final UpdateStatus status;
  final UpdateInfo? info;
  final String currentVersion;

  const UpdateCheckResult(this.status, this.info, this.currentVersion);

  static const none = UpdateCheckResult(UpdateStatus.none, null, '');
}

/// ============================================================================
/// UpdateService — app ke andar se self-update (Android APK + Windows installer)
/// ============================================================================
///
/// Website par ek chhoti `app-version.json` file hoti hai. App usse apna
/// version milata hai:
///   - purana ho to  -> soft popup (din mein ek baar, "Baad mein" ke saath)
///   - `forceAfter` date ke baad, ya `minimum` se bhi purana ho -> poori
///     screen block, sirf "Update karo" button
///
/// Update app ke ANDAR download hota hai (user website par nahi jaata):
///   1. HTTPS + allowed-host check
///   2. app ke private folder mein download
///   3. SHA-256 hash verify (galat/adhoori/badli hui file install nahi hoti)
///   4. Android: install screen khulti hai | Windows: installer chalta hai
///   5. File apne aap delete ho jati hai (agli baar app khulte hi, ya fail par turant)
///
/// Play Store build ke liye isse band karo:
///   flutter build appbundle --dart-define=SELF_UPDATE=false
/// (Play Store apne aap update karta hai, aur self-update wahan policy ke
/// khilaf hai.)
class UpdateService {
  UpdateService._();
  static final UpdateService instance = UpdateService._();

  static const bool enabled = bool.fromEnvironment(
    'SELF_UPDATE',
    defaultValue: true,
  );

  /// Version file ka link (website par rakhni hai).
  static const String versionUrl = 'https://trackoapp.in/app-version.json';

  /// Sirf in hosts se APK/EXE download hogi. Jahan files rakho wahi ka host
  /// yahan hona chahiye.
  static const List<String> _allowedHosts = [
    'trackoapp.in',
    'www.trackoapp.in',
    'github.com',
    'objects.githubusercontent.com',
    'firebasestorage.googleapis.com',
  ];

  static const _kSnoozeDate = 'update_snooze_date';
  static const _kSnoozeVersion = 'update_snooze_version';

  bool get _supported => !kIsWeb && (Platform.isAndroid || Platform.isWindows);

  // ── Version compare ("1.0.10" > "1.0.9") ─────────────────────────────────
  static int compareVersions(String a, String b) {
    List<int> parse(String v) => v
        .split('+')
        .first
        .split('.')
        .map((p) => int.tryParse(p.trim()) ?? 0)
        .toList();
    final x = parse(a);
    final y = parse(b);
    final n = x.length > y.length ? x.length : y.length;
    for (var i = 0; i < n; i++) {
      final xi = i < x.length ? x[i] : 0;
      final yi = i < y.length ? y[i] : 0;
      if (xi != yi) return xi < yi ? -1 : 1;
    }
    return 0;
  }

  // ── Check ────────────────────────────────────────────────────────────────
  /// Network/parse ki koi bhi dikkat ho to `none` (app chalti rahe — offline
  /// user ko kabhi block nahi karte).
  Future<UpdateCheckResult> checkForUpdate() async {
    if (!enabled || !_supported) return UpdateCheckResult.none;
    try {
      final pkg = await PackageInfo.fromPlatform();
      final current = pkg.version;

      final res = await http
          .get(Uri.parse(versionUrl), headers: {'Cache-Control': 'no-cache'})
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return UpdateCheckResult.none;

      final root = jsonDecode(res.body);
      if (root is! Map) return UpdateCheckResult.none;
      final json = Map<String, dynamic>.from(root);
      final platformKey = Platform.isAndroid ? 'android' : 'windows';
      final p = json[platformKey] is Map
          ? Map<String, dynamic>.from(json[platformKey] as Map)
          : <String, dynamic>{};

      // Platform ke andar likha ho to wo, warna upar wala common value.
      dynamic g(String k) => p[k] ?? json[k];

      final latest = (g('latest') ?? '').toString();
      final minimum = (g('minimum') ?? '0.0.0').toString();
      final forceAfter = DateTime.tryParse((g('forceAfter') ?? '').toString());
      final url = (p['url'] ?? '').toString();
      final hash = (p['sha256'] ?? '').toString();
      final notes = (g('notes') ?? '').toString();

      if (latest.isEmpty) return UpdateCheckResult.none;

      final belowLatest = compareVersions(current, latest) < 0;
      final belowMinimum = compareVersions(current, minimum) < 0;
      if (!belowLatest && !belowMinimum) return UpdateCheckResult.none;

      final info = UpdateInfo(
        latest: latest,
        forceAfter: forceAfter,
        notes: notes,
        url: url,
        sha256: hash,
      );

      final pastDeadline =
          forceAfter != null && !DateTime.now().isBefore(forceAfter);
      if (belowMinimum || pastDeadline) {
        return UpdateCheckResult(UpdateStatus.hard, info, current);
      }

      if (await _isSnoozedToday(latest)) return UpdateCheckResult.none;
      return UpdateCheckResult(UpdateStatus.soft, info, current);
    } catch (e) {
      debugPrint('[UpdateService] check failed: $e');
      return UpdateCheckResult.none;
    }
  }

  // ── "Baad mein" — din mein ek baar hi popup ─────────────────────────────
  static String _today() {
    final d = DateTime.now();
    return '${d.year}-${d.month}-${d.day}';
  }

  Future<bool> _isSnoozedToday(String version) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_kSnoozeVersion) == version &&
          prefs.getString(_kSnoozeDate) == _today();
    } catch (_) {
      return false;
    }
  }

  Future<void> snoozeToday(String version) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kSnoozeVersion, version);
      await prefs.setString(_kSnoozeDate, _today());
    } catch (_) {}
  }

  // ── Download folder (app ka private) ────────────────────────────────────
  Future<Directory> _updateDir() async {
    Directory base;
    if (Platform.isAndroid) {
      base =
          (await getExternalStorageDirectory()) ??
          await getTemporaryDirectory();
    } else {
      base = await getTemporaryDirectory();
    }
    final dir = Directory('${base.path}${Platform.pathSeparator}tracko_update');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Purani downloaded update files delete karta hai. App khulte hi call hota
  /// hai — isliye install ke baad APK/EXE kahin bachti nahi.
  Future<void> cleanupDownloads() async {
    if (!_supported) return;
    try {
      final dir = await _updateDir();
      await for (final f in dir.list()) {
        try {
          await f.delete(recursive: true);
        } catch (_) {
          // Windows par installer abhi chal raha ho to delete nahi hoga —
          // agli baar ho jayega.
        }
      }
    } catch (_) {}
  }

  bool _hostAllowed(String host) => _allowedHosts.contains(host.toLowerCase());

  // ── Download + verify + install ─────────────────────────────────────────
  Future<void> downloadAndInstall(
    UpdateInfo info, {
    required void Function(double progress) onProgress,
  }) async {
    final uri = Uri.tryParse(info.url);
    if (uri == null || uri.scheme != 'https' || !_hostAllowed(uri.host)) {
      throw UpdateException('Update ka link surakshit nahi hai.');
    }
    if (info.sha256.trim().isEmpty) {
      throw UpdateException('Update file verify nahi ho sakti (hash missing).');
    }

    await cleanupDownloads();
    final dir = await _updateDir();
    final ext = Platform.isAndroid ? 'apk' : 'exe';
    final file = File('${dir.path}${Platform.pathSeparator}tracko_update.$ext');

    final client = http.Client();
    try {
      final resp = await client
          .send(http.Request('GET', uri))
          .timeout(const Duration(seconds: 30));
      if (resp.statusCode != 200) {
        throw UpdateException('Download nahi ho paaya (${resp.statusCode}).');
      }

      final total = resp.contentLength ?? 0;
      var received = 0;
      final sink = file.openWrite();
      try {
        await for (final chunk in resp.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) onProgress(received / total);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      onProgress(1);

      // Hash verify — galat / adhoori / badli hui file install nahi hogi.
      final digest = (await sha256.bind(file.openRead()).first)
          .toString()
          .toLowerCase();
      if (digest != info.sha256.trim().toLowerCase()) {
        await _safeDelete(file);
        throw UpdateException(
          'Download ki hui file sahi nahi hai. Internet check karke dobara try karo.',
        );
      }

      if (Platform.isAndroid) {
        await _installAndroid(file);
      } else {
        await _installWindows(file);
      }
    } on UpdateException {
      await _safeDelete(file);
      rethrow;
    } on TimeoutException {
      await _safeDelete(file);
      throw UpdateException('Internet slow hai — dobara try karo.');
    } on SocketException {
      await _safeDelete(file);
      throw UpdateException('Internet connection check karo.');
    } catch (e) {
      await _safeDelete(file);
      throw UpdateException('Update fail ho gaya: $e');
    } finally {
      client.close();
    }
  }

  Future<void> _installAndroid(File file) async {
    if (!await Permission.requestInstallPackages.isGranted) {
      final st = await Permission.requestInstallPackages.request();
      if (!st.isGranted) {
        throw UpdateException(
          'Settings mein "Is source se install karne ki permission" allow karo, phir dobara Update dabao.',
        );
      }
    }
    final result = await OpenFile.open(
      file.path,
      type: 'application/vnd.android.package-archive',
    );
    if (result.type != ResultType.done) {
      throw UpdateException(
        'Install screen nahi khul paayi: ${result.message}',
      );
    }
    // File delete nahi karte (installer ise padh raha hai) — agli baar app
    // khulte hi cleanupDownloads() hata dega.
  }

  /// Windows — Inno Setup installer silent mode mein chalta hai (koi click
  /// nahi), purani app band hoti hai, update hota hai, aur app dobara khul
  /// jati hai. Ek chhoti .bat file ye sab kram se karti hai (hamari process
  /// exit hone ke baad bhi chalti rehti hai), aur end mein installer + khud
  /// ko delete kar deti hai.
  Future<void> _installWindows(File file) async {
    final installer = file.path;
    final appExe = Platform.resolvedExecutable;
    final bat = File(
      '${file.parent.path}${Platform.pathSeparator}run_update.bat',
    );
    final script = [
      '@echo off',
      'timeout /t 2 /nobreak >nul',
      '"$installer" /SILENT /SUPPRESSMSGBOXES /NORESTART /CLOSEAPPLICATIONS',
      'del /f /q "$installer"',
      'start "" "$appExe"',
      '(goto) 2>nul & del "%~f0"',
      '',
    ].join('\r\n');
    await bat.writeAsString(script);
    await Process.start(bat.path, const [], mode: ProcessStartMode.detached);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    exit(0); // installer purani app ko replace kar sake
  }

  Future<void> _safeDelete(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}
