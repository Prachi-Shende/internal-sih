import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;

import '../config.dart';
import 'models.dart';

class ApiService {
  static const _timeout = Duration(seconds: 6);
  static String? sessionId;

  static Uri uri(String path, [Map<String, String>? query]) {
    final base = AppConfig.apiBaseUrl.replaceFirst(RegExp(r'/$'), '');
    return Uri.parse('$base$path').replace(queryParameters: query);
  }

  static Future<Map<String, String>> headers({String? session}) async {
    final headers = {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
    if (AppConfig.demoMode) return headers;

    final user = FirebaseAuth.instance.currentUser;
    if (user == null || (session != null && user.uid != session)) {
      throw StateError('The trip account has changed');
    }
    final token = await user.getIdToken();
    if (token == null || token.isEmpty) throw StateError('Sign in to sync');
    headers['Authorization'] = 'Bearer $token';
    return headers;
  }

  static LocationConfidence parseConfidence(num value) {
    if (value >= 0.80) return LocationConfidence.high;
    if (value >= 0.50) return LocationConfidence.medium;
    return LocationConfidence.low;
  }

  static RiskLevel parseRiskLevel(String? value) => RiskLevel.values.firstWhere(
    (level) => level.name.toUpperCase() == value?.toUpperCase(),
    orElse: () => RiskLevel.unknown,
  );

  static Future<Object?> _read(http.Response response) async {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('SafeTravel API returned HTTP ${response.statusCode}');
    }
    return jsonDecode(utf8.decode(response.bodyBytes));
  }

  static Future<Map<String, dynamic>> _publicObject(String path) async {
    final result = await _read(await http.get(uri(path)).timeout(_timeout));
    return (result as Map).cast<String, dynamic>();
  }

  static Future<Map<String, dynamic>> getSafetyLayers() async {
    final responses = await Future.wait([
      _publicObject('/hotspots'),
      http
          .get(uri('/safe-locations', {'limit': '100'}))
          .timeout(_timeout)
          .then(_read),
    ]);
    final hotspots = responses.first as Map<String, dynamic>;
    return {
      'hotspots': hotspots['hotspots'],
      'data_source': hotspots['data_source'],
      'places': responses.last,
      'cached_at': DateTime.now().toUtc().toIso8601String(),
    };
  }

  static List<Hotspot> decodeHotspots(Map<String, dynamic> data) =>
      (data['hotspots'] as List)
          .map(
            (item) => Hotspot(
              id: item['id'].toString(),
              name: 'Reported incident area',
              risk: parseRiskLevel(item['risk_level'] as String?),
              reportedIncidents: item['reported_incidents'] as int,
              recentIncidents: item['recent_incidents'] as int,
              score: (item['hotspot_score'] as num).toDouble(),
              radius: (item['radius_m'] as num).toDouble(),
              centerLat: (item['center_lat'] as num).toDouble(),
              centerLon: (item['center_lon'] as num).toDouble(),
            ),
          )
          .toList();

  static List<SafeLocation> decodePlaces(Map<String, dynamic> data) =>
      (data['places'] as List).map((item) {
        final availability = item['availability'] as String?;
        return SafeLocation(
          id: item['id'].toString(),
          name: item['name'] as String,
          type: item['type'] as String,
          distance: 0,
          score: 0,
          isOpen: availability == '24x7' || availability == 'open',
          isStaffed: availability == 'staffed',
          lat: (item['latitude'] as num).toDouble(),
          lon: (item['longitude'] as num).toDouble(),
        );
      }).toList();

  static Future<void> postPosition({
    required String session,
    required LocationEstimate estimate,
    required double confidence,
    required DateTime timestamp,
  }) async {
    final response = await http
        .post(
          uri('/location'),
          headers: await headers(session: session),
          body: jsonEncode({
            'session_id': session,
            'lat': estimate.lat,
            'lon': estimate.lon,
            'source': estimate.source,
            'confidence': confidence,
            'timestamp': timestamp.toUtc().toIso8601String(),
          }),
        )
        .timeout(_timeout);
    await _read(response);
  }

  static Future<void> postRisk(String session, RiskAssessment risk) async {
    final response = await http
        .post(
          uri('/risk'),
          headers: await headers(session: session),
          body: jsonEncode({
            'session_id': session,
            'risk_level': risk.risk.name.toUpperCase(),
            'score': risk.score,
            'reasons': risk.reasons,
          }),
        )
        .timeout(_timeout);
    await _read(response);
  }

  static Future<List<dynamic>> getIncidents() async {
    final session = sessionId;
    if (session == null) return [];
    final response = await http
        .get(
          uri('/incident', {'session_id': session}),
          headers: await headers(session: session),
        )
        .timeout(_timeout);
    return await _read(response) as List<dynamic>;
  }

  static Future<Map<String, dynamic>> resolveIncident(
    String id,
    String session,
  ) async {
    final response = await http
        .post(
          uri('/incident/${Uri.encodeComponent(id)}/resolve'),
          headers: await headers(session: session),
        )
        .timeout(_timeout);
    return (await _read(response) as Map).cast<String, dynamic>();
  }
}
