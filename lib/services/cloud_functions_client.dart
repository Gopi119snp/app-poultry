import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

/// Callable Cloud Functions ko ek jagah se call karne ka helper.
///
/// Android / iOS / macOS par: pehle jaisa hi `cloud_functions` package use
/// hota hai (koi badlaav nahi).
///
/// Windows / Linux par: `cloud_functions` package desktop par kaam nahi
/// karta ("Unable to establish connection on channel ...CloudFunctionsHostApi.call"),
/// isliye wahan callable ke official HTTPS protocol se seedha call hoti hai:
///   POST https://<region>-<projectId>.cloudfunctions.net/<name>
///   body: {"data": {...}}   ->   response: {"result": {...}}
///
/// Errors dono raaston par `FirebaseFunctionsException` ke roop mein aate
/// hain, isliye existing `on FirebaseFunctionsException catch (e)` blocks
/// bina badlaav ke chalte rahenge.
class CloudFunctionsClient {
  CloudFunctionsClient._();

  /// `FirebaseFunctions.instance` ka default region (app mein koi custom
  /// region set nahi hai).
  static const String _region = 'us-central1';

  static bool get _useRest =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.linux);

  static Future<Map<String, dynamic>> call(
    String name,
    Map<String, dynamic> data,
  ) async {
    if (!_useRest) {
      final callable = FirebaseFunctions.instance.httpsCallable(name);
      final result = await callable.call<Map<String, dynamic>>(data);
      return Map<String, dynamic>.from(result.data as Map);
    }
    return _callViaHttps(name, data);
  }

  static Future<Map<String, dynamic>> _callViaHttps(
    String name,
    Map<String, dynamic> data,
  ) async {
    final projectId = Firebase.app().options.projectId;
    final uri = Uri.parse(
      'https://$_region-$projectId.cloudfunctions.net/$name',
    );

    // Logged-in user ho to uska ID token bhejte hain (jaise mobile SDK
    // bhejta hai). Login se pehle wali calls bina token ke jaati hain.
    String? idToken;
    try {
      idToken = await FirebaseAuth.instance.currentUser?.getIdToken();
    } catch (_) {
      idToken = null;
    }

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final request = await client.postUrl(uri);
      request.headers.set('Content-Type', 'application/json; charset=utf-8');
      if (idToken != null && idToken.isNotEmpty) {
        request.headers.set('Authorization', 'Bearer $idToken');
      }
      request.add(utf8.encode(jsonEncode({'data': data})));

      final response = await request.close().timeout(
        const Duration(seconds: 60),
      );
      final body = await response.transform(utf8.decoder).join();

      Map<String, dynamic> decoded = {};
      try {
        final raw = jsonDecode(body);
        if (raw is Map) decoded = Map<String, dynamic>.from(raw);
      } catch (_) {}

      if (response.statusCode == 200 && decoded.containsKey('result')) {
        final r = decoded['result'];
        // Kuch functions null/empty result dete hain — wo bhi success hai.
        return r is Map ? Map<String, dynamic>.from(r) : <String, dynamic>{};
      }

      final err = decoded['error'];
      if (err is Map) {
        final status = (err['status'] ?? 'UNKNOWN').toString();
        throw FirebaseFunctionsException(
          message: (err['message'] ?? 'Server error').toString(),
          code: status.toLowerCase().replaceAll('_', '-'),
          details: err['details'],
        );
      }

      throw FirebaseFunctionsException(
        message: 'Server error (HTTP ${response.statusCode})',
        code: 'unknown',
      );
    } on FirebaseFunctionsException {
      rethrow;
    } on SocketException {
      throw FirebaseFunctionsException(
        message: 'Internet connection check karo',
        code: 'unavailable',
      );
    } on TimeoutException {
      throw FirebaseFunctionsException(
        message: 'Server ne time par jawab nahi diya',
        code: 'deadline-exceeded',
      );
    } finally {
      client.close();
    }
  }
}
