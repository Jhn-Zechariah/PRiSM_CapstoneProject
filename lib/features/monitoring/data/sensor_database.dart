import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:prism_app/core/services/account_cache_policy.dart';

const sensorDatabaseUrl = 'https://prism-3cd2c-default-rtdb.firebaseio.com';
final sensorDatabase = FirebaseDatabase.instanceFor(
  app: Firebase.app(),
  databaseURL: sensorDatabaseUrl,
);

/// For accounts whose data must come directly from the server.
Future<dynamic> getSensorDataFromServer(
  String path, {
  Map<String, String> query = const {},
}) async {
  final user = FirebaseAuth.instance.currentUser;
  final token = await user?.getIdToken();
  if (user == null || token == null) throw StateError('Sign in to read sensor data.');
  final uri = Uri.parse('$sensorDatabaseUrl/$path.json')
      .replace(queryParameters: {...query, 'auth': token});
  late final http.Response response;
  try {
    response = await http.get(uri).timeout(const Duration(seconds: 20));
  } catch (_) {
    // Client exceptions can contain the authenticated request URL.
    throw StateError('The sensor database could not be reached.');
  }
  AccountCachePolicy.checkSession(user.uid);
  if (response.statusCode != 200) {
    throw StateError('Sensor database request failed (HTTP ${response.statusCode}).');
  }
  return jsonDecode(response.body);
}

/// Reads (after, through] in timestamp order. Each ESP32 slot has one key.
Future<List<Map<String, dynamic>>> sensorHistoryPage(
  DateTime after,
  DateTime through, {
  int limit = 1000,
}) async {
  final user = FirebaseAuth.instance.currentUser;
  if (user == null || (await user.getIdTokenResult()).claims?['farm'] != true) {
    throw StateError('Farm access is required to read sensor history.');
  }
  AccountCachePolicy.checkSession(user.uid);
  final first = after.millisecondsSinceEpoch + 1;
  if (first > through.millisecondsSinceEpoch) return [];
  List<Map<String, dynamic>> parse(Iterable<dynamic> values) {
    final rows = values.map((value) {
      final row = Map<String, dynamic>.from(value as Map);
      row['timestamp'] = Timestamp.fromMillisecondsSinceEpoch(row['timestamp'] as int);
      return row;
    }).toList();
    rows.sort((a, b) => (a['timestamp'] as Timestamp).compareTo(b['timestamp'] as Timestamp));
    return rows;
  }

  if (!AccountCachePolicy.allowsUid(user.uid)) {
    final value = await getSensorDataFromServer('sensor_readings_seconds', query: {
      'orderBy': '"timestamp"',
      'startAt': first.toString(),
      'endAt': through.millisecondsSinceEpoch.toString(),
      'limitToFirst': limit.toString(),
    });
    AccountCachePolicy.checkSession(user.uid);
    return parse(value is Map ? value.values : const []);
  }
  final result = await sensorDatabase.ref('sensor_readings_seconds')
      .orderByChild('timestamp')
      .startAt(first)
      .endAt(through.millisecondsSinceEpoch)
      .limitToFirst(limit)
      .get()
      .timeout(const Duration(seconds: 30));
  AccountCachePolicy.checkSession(user.uid);
  return parse(result.children.map((child) => child.value));
}
