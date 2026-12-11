import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;

enum MlAuthFailure implements Exception { signInRequired, accountForbidden }

/// Client for the PRISM forecast API (prism-ml/api.py).
class MlService {
  static const String baseUrl = String.fromEnvironment(
    'PRISM_ML_BASE_URL',
    defaultValue: 'https://prism-ml-opge.onrender.com',
  );

  // Allow the free Render service to wake after an idle period.
  static const Duration _timeout = Duration(seconds: 90);

  /// Latest pig surface temperature forecast (+15 / +30 min) and risk level.
  ///
  /// Check `status` first. Only "ok" carries a forecast.
  static Future<Map<String, dynamic>> fetchForecast({required User? user}) async {
    if (user == null) throw MlAuthFailure.signInRequired;

    final uri = Uri.parse('$baseUrl/predict');
    var response = await _request(uri, await _getIdToken(user));
    if (response.statusCode == 401) {
      final refreshedToken = await _getIdToken(user, forceRefresh: true);
      response = await _request(uri, refreshedToken);
    }

    switch (response.statusCode) {
      case 401:
        throw MlAuthFailure.signInRequired;
      case 403:
        throw MlAuthFailure.accountForbidden;
      case 200:
      case 503:
        return jsonDecode(response.body) as Map<String, dynamic>;
      default:
        throw Exception('Forecast failed: ${response.statusCode}');
    }
  }

  static Future<String> _getIdToken(User user, {bool forceRefresh = false}) async {
    try {
      final token = await user.getIdToken(forceRefresh);
      if (token != null && token.isNotEmpty) return token;
    } on FirebaseAuthException catch (error) {
      if (!forceRefresh && error.code == 'network-request-failed') rethrow;
    }
    throw MlAuthFailure.signInRequired;
  }

  static Future<http.Response> _request(Uri uri, String token) {
    return http
        .get(uri, headers: {'Authorization': 'Bearer $token'})
        .timeout(_timeout);
  }
}
