import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config.dart';
import '../p1/resilience/core/resilience_engine.dart';
import '../p1/resilience/models/position_estimate.dart';
import '../p1/resilience/models/position_source.dart';
import '../p1/resilience/models/resilience_state.dart';
import '../p1/resilience/sensors/android_wifi_scanner.dart';
import '../p1/safety/core/safety_engine.dart';
import '../p1/safety/models/safety_event.dart';
import '../p1/safety/storage/file_safety_event_store.dart';
import '../p1/safety/transport/real_http_safety_event_transport.dart';
import 'api_service.dart';
import 'models.dart';
import 'risk_engine.dart';
import 'safe_haven_engine.dart';
import 'session_service.dart';

class AppState extends ChangeNotifier with WidgetsBindingObserver {
  AppState() {
    WidgetsBinding.instance.addObserver(this);
    _positions = _resilience.stateStream.listen(_onResilience);
    if (AppConfig.demoMode) {
      unawaited(_setAccount(null));
    } else {
      _auth = FirebaseAuth.instance.authStateChanges().listen(
        (user) => unawaited(_setAccount(user)),
      );
    }
  }

  static const _layersKey =
      'travara_safety_layers_v1_${AppConfig.demoMode}_${AppConfig.apiBaseUrl}';
  final _preferences = SharedPreferencesAsync();
  final _resilience = ResilienceEngine(
    wifiScanner: !kIsWeb && defaultTargetPlatform == TargetPlatform.android
        ? AndroidWifiScanner()
        : null,
  );
  StreamSubscription<User?>? _auth;
  StreamSubscription<ResilienceState>? _positions;
  StreamSubscription<SafetyEvent>? _events;
  StreamSubscription<dynamic>? _syncReports;
  RealHttpSafetyEventTransport? _transport;
  SafetyEngine? _safety;
  Timer? _poller;
  String? _session;
  int _generation = 0;
  bool _disposed = false;
  bool _online = false;
  bool _gps = false;
  bool _assist = false;
  bool _sending = false;
  bool _refreshing = false;
  bool _cached = false;
  bool _demoDataset = false;
  bool _timelineReachable = false;
  DateTime? _layersAt;
  DateTime? _postedAt;
  String? _lastRiskKey;
  String? _queueError;
  String? _emergencyPhone;
  final _secureStorage = const FlutterSecureStorage();
  String _userName = 'Explorer';
  String _userEmail = '';
  PositionEstimate? _position;
  LocationEstimate? _location;
  List<Hotspot> _hotspots = [];
  List<SafeLocation> _places = [];
  List<SafetyEvent> _localEvents = [];
  List<Map<String, dynamic>> _incidents = [];
  RiskAssessment _assessment = const RiskAssessment(
    risk: RiskLevel.unknown,
    score: 0,
    reasons: ['Waiting for a position and safety data'],
  );

  String get userName => _userName;
  String get userEmail => _userEmail;
  LocationEstimate? get currentLocation => _location;
  RiskAssessment get assessment => _assessment;
  RiskLevel get currentRisk =>
      isEmergencyActive ? RiskLevel.critical : _assessment.risk;
  bool get gpsAvailable => _gps;
  bool get sending => _sending;
  bool get timelineReachable => _timelineReachable;
  bool get readyForSos => _safety != null && !_sending;
  bool get isEmergencyActive =>
      _localEvents.any(
        (event) =>
            event.eventType == SafetyEventType.sos &&
            event.eventStatus.isPendingOrQueued,
      ) ||
      _incidents.any(
        (incident) =>
            incident['status'] == 'ACTIVE' &&
            (incident['events'] as List).any(
              (event) => event['event_type'] == 'SOS_TRIGGERED',
            ),
      );
  List<SafetyEvent> get localEvents => List.unmodifiable(_localEvents);
  List<Map<String, dynamic>> get incidents => List.unmodifiable(_incidents);
  List<Hotspot> get hotspots => List.unmodifiable(_hotspots);
  String? get queueError => _queueError;
  String? get emergencyPhone => AppConfig.demoMode ? null : _emergencyPhone;

  Future<void> saveEmergencyPhone(String phone) async {
    final session = _session;
    if (session == null || AppConfig.demoMode)
      throw StateError('A live account is required');
    final normalized = phone.replaceAll(RegExp(r'[ ()-]'), '');
    if (normalized.isNotEmpty &&
        !RegExp(r'^\+?[0-9]{7,15}$').hasMatch(normalized)) {
      throw FormatException('Invalid phone number');
    }
    final key = 'travara_contact_${base64Url.encode(utf8.encode(session))}';
    await _secureStorage.write(
      key: key,
      value: normalized.isEmpty ? null : normalized,
    );
    if (_session == session) {
      _emergencyPhone = normalized.isEmpty ? null : normalized;
      _notify();
    }
  }

  bool get usingDemoSafetyData => _demoDataset;
  bool get hasSafetyLayers => _layersAt != null;
  String get safetyDataStatus {
    if (_layersAt == null) return 'Safety data unavailable';
    final source = _demoDataset ? 'Sample data' : 'Operator data';
    return _cached ? '$source · saved on device' : source;
  }

  SystemState get systemState => !_online
      ? SystemState.offline
      : !_gps || _location == null
      ? SystemState.gpsDegraded
      : SystemState.normal;

  int get pendingCount =>
      _localEvents.where((event) => event.eventStatus.isPendingOrQueued).length;
  CommunicationStatus get communicationStatus => CommunicationStatus(
    internet: _online,
    sms: false,
    relay: false,
    offlineQueue: pendingCount > 0,
    selectedChannel: pendingCount > 0
        ? 'Offline queue'
        : _online
        ? 'Network available'
        : 'Offline',
  );

  List<SafeLocation> get safeLocations {
    final here = _location;
    if (here == null) return [];
    final nearby = _places
        .where(
          (place) =>
              Geolocator.distanceBetween(
                here.lat,
                here.lon,
                place.lat,
                place.lon,
              ) <=
              5000,
        )
        .toList();
    return SafeHavenEngine.rankLocations(
      locations: nearby,
      userLat: here.lat,
      userLon: here.lon,
      locationConfidence: here.confidence,
      hotspots: _hotspots,
    );
  }

  Future<void> _setAccount(User? user) async {
    final generation = ++_generation;
    final session = await SessionService.getSessionId();
    if (_disposed || generation != _generation) return;
    if (session == _session && _safety != null) return;

    _poller?.cancel();
    await _events?.cancel();
    await _syncReports?.cancel();
    if (_disposed || generation != _generation) return;
    _safety?.dispose();
    _transport?.dispose();
    _safety = null;
    _transport = null;
    _session = session;
    ApiService.sessionId = session;
    _localEvents = [];
    _incidents = [];
    _location = null;
    _position = null;
    _postedAt = null;
    _lastRiskKey = null;
    _queueError = null;
    _emergencyPhone = null;
    _assist = false;
    _sending = false;
    _timelineReachable = false;
    _assessment = const RiskAssessment(
      risk: RiskLevel.unknown,
      score: 0,
      reasons: ['Waiting for a position and safety data'],
    );
    _userName = AppConfig.demoMode
        ? 'Demo traveler'
        : user?.displayName ?? 'Explorer';
    _userEmail = user?.email ?? '';
    _notify();

    if (session == null) return;
    if (user != null) {
      unawaited(_loadProfile(user.uid));
      final key = 'travara_contact_${base64Url.encode(utf8.encode(session))}';
      unawaited(
        _secureStorage
            .read(key: key)
            .then((phone) {
              if (_session == session) {
                _emergencyPhone = phone;
                _notify();
              }
            })
            .catchError((Object _) {}),
      );
    }

    final transport = RealHttpSafetyEventTransport(
      baseUrl: AppConfig.apiBaseUrl,
      headersForEvent: (event) async {
        if (_session != session || event.metadata?['session_id'] != session) {
          throw StateError('The trip account has changed');
        }
        return ApiService.headers(session: session);
      },
    );
    final store = FileSafetyEventStore(
      secureStorage: const FlutterSecureStorage(),
      storageKey: 'travara_queue_${base64Url.encode(utf8.encode(session))}',
    );
    final safety = SafetyEngine(
      resilienceEngine: _resilience,
      transport: transport,
      store: store,
    );
    _safety = safety;
    _transport = transport;
    _events = safety.eventStream.listen((_) => unawaited(_readQueue(safety)));
    _syncReports = safety.syncManager.syncReportStream.listen((_) {
      unawaited(_readQueue(safety));
      unawaited(_loadIncidents(session));
    });

    try {
      await safety.start();
      await _readQueue(safety);
    } catch (error) {
      if (_safety == safety) {
        _queueError =
            'Protected storage is unavailable. An SOS cannot be queued.';
        _notify();
      }
    }

    try {
      final saved = await _preferences.getString(_layersKey);
      if (saved != null && _session == session) {
        _applyLayers(
          (jsonDecode(saved) as Map).cast<String, dynamic>(),
          cached: true,
        );
      }
    } catch (_) {
      // Invalid public map cache is replaced after the next successful refresh.
    }
    if (_disposed || generation != _generation) return;
    try {
      await _resilience.start();
      _onResilience(_resilience.currentState);
    } catch (_) {
      // The phone may lack a positioning sensor. SOS still works without a fix.
      _notify();
    }
    if (_disposed || generation != _generation) return;
    _poller = Timer.periodic(
      const Duration(seconds: 15),
      (_) => unawaited(refresh()),
    );
    await refresh();
  }

  Future<void> _loadProfile(String uid) async {
    try {
      final profile = await FirebaseFirestore.instance
          .collection('users')
          .doc(uid)
          .get();
      final name = profile.data()?['fullName'];
      if (_session == uid && name is String) {
        _userName = name;
        _notify();
      }
    } catch (_) {
      // Authentication still supplies the account identity if the profile is offline.
    }
  }

  void _onResilience(ResilienceState state) {
    if (_session == null || _disposed) return;
    final reconnecting = !_online && state.capabilities.internetAvailable;
    _online = state.capabilities.internetAvailable;
    _gps = state.capabilities.gpsAvailable;
    final position = state.position;
    if (position != null && (position.isAbsolute || state.pdrAnchor != null)) {
      _position = position;
      _location = LocationEstimate(
        lat: position.latitude,
        lon: position.longitude,
        source: switch (position.source) {
          PositionSource.gps => 'GPS',
          PositionSource.pdr => 'PDR',
          PositionSource.wifiFingerprint || PositionSource.wifiRtt => 'WIFI',
          PositionSource.lastKnown => 'LAST_KNOWN',
          _ => 'COMBINED',
        },
        confidence: ApiService.parseConfidence(position.confidence),
      );
    } else {
      _position = null;
      _location = null;
    }
    _assess();
    _notify();
    if (reconnecting) unawaited(refresh());
  }

  void _assess() {
    final here = _location;
    if (here == null || _layersAt == null || _hotspots.isEmpty) {
      _assessment = RiskAssessment(
        risk: _assist ? RiskLevel.medium : RiskLevel.unknown,
        score: _assist ? 40 : 0,
        reasons: [
          if (_assist) 'You reported feeling unsafe',
          if (here == null) 'Position unavailable',
          if (_layersAt == null || _hotspots.isEmpty)
            'Reported incident coverage unavailable',
        ],
      );
      return;
    }
    Hotspot? nearest;
    var gap = double.infinity;
    var distance = double.infinity;
    for (final hotspot in _hotspots.where(
      (h) => h.risk == RiskLevel.high || h.risk == RiskLevel.medium,
    )) {
      final distanceToCenter = Geolocator.distanceBetween(
        here.lat,
        here.lon,
        hotspot.centerLat,
        hotspot.centerLon,
      );
      final candidateGap = distanceToCenter - hotspot.radius;
      if (candidateGap < gap) {
        nearest = hotspot;
        gap = candidateGap;
        distance = distanceToCenter;
      }
    }
    final covered =
        here.lat >= 18.8 &&
        here.lat <= 19.3 &&
        here.lon >= 72.7 &&
        here.lon <= 73.1;
    final result = RiskEngine.assess(
      TelemetryData(
        lat: here.lat,
        lon: here.lon,
        locationSource: here.source,
        locationConfidence: here.confidence,
        uncertaintyMeters: _position?.uncertaintyMeters ?? 0,
        isDegraded: here.source != 'GPS',
        isStationary: false,
        geofenceState: gap <= 0
            ? 'INSIDE'
            : gap <= 150
            ? 'APPROACHING'
            : 'OUTSIDE',
        hotspotDistanceMeters: distance,
        nearbyHotspot: nearest,
        hotspotRiskLevel: nearest?.risk.name,
        reportedIncidents: nearest?.reportedIncidents ?? 0,
        currentTime: DateTime.now(),
        userReportedUnsafe: _assist,
      ),
    );
    _assessment = !covered && !_assist
        ? const RiskAssessment(
            risk: RiskLevel.unknown,
            score: 0,
            reasons: ['Outside the available Mumbai dataset'],
          )
        : result;
  }

  void _applyLayers(Map<String, dynamic> layers, {required bool cached}) {
    final hotspots = ApiService.decodeHotspots(layers);
    final places = ApiService.decodePlaces(layers);
    _layersAt = DateTime.parse(layers['cached_at'] as String);
    _hotspots = hotspots;
    _places = places;
    _cached = cached;
    _demoDataset = layers['data_source'] == 'demo';
    _assess();
    _notify();
  }

  Future<void> refresh({bool forceLayers = false}) async {
    final session = _session;
    if (_refreshing || session == null || _disposed) return;
    _refreshing = true;
    try {
      final safety = _safety;
      if (safety != null) {
        try {
          await safety.syncNow();
          await _readQueue(safety);
        } catch (_) {
          _queueError = 'Could not read or update the protected queue.';
        }
      }
      if (!_online || _session != session) {
        _timelineReachable = false;
        _cached = _layersAt != null;
        return;
      }
      final snapshot = _position;
      final current = _location;
      if (_online &&
          snapshot != null &&
          current != null &&
          snapshot.timestamp != _postedAt) {
        try {
          await ApiService.postPosition(
            session: session,
            estimate: current,
            confidence: snapshot.confidence,
            timestamp: snapshot.timestamp,
          );
          if (_session == session) _postedAt = snapshot.timestamp;
        } catch (_) {
          // The next reachable refresh uploads the current fix.
        }
      }
      if (_online &&
          _session == session &&
          _assessment.risk != RiskLevel.unknown) {
        final current = _assessment;
        final key =
            '${current.risk.name}:${current.score}:${current.reasons.join('|')}';
        if (key != _lastRiskKey) {
          try {
            await ApiService.postRisk(session, current);
            if (_session == session) _lastRiskKey = key;
          } catch (_) {
            // Recompute locally and retry on the next refresh.
          }
        }
      }
      final last = _layersAt;
      if (forceLayers ||
          last == null ||
          DateTime.now().difference(last) > const Duration(minutes: 10)) {
        try {
          final layers = await ApiService.getSafetyLayers();
          if (_session == session) {
            _applyLayers(layers, cached: false);
            await _preferences.setString(_layersKey, jsonEncode(layers));
          }
        } catch (_) {
          if (_session == session) _cached = _layersAt != null;
        }
      }
      await _loadIncidents(session);
    } finally {
      _refreshing = false;
      _notify();
    }
  }

  Future<void> _readQueue(SafetyEngine safety) async {
    try {
      final events = await safety.getAllEvents();
      if (_safety != safety || _disposed) return;
      _localEvents = events;
      _queueError = null;
    } catch (_) {
      if (_safety == safety)
        _queueError = 'Could not read the protected queue.';
    }
    _notify();
  }

  Future<void> _loadIncidents(String session) async {
    if (_session != session || _disposed || !_online) return;
    try {
      final incidents = await ApiService.getIncidents();
      if (_session != session || _disposed) return;
      _incidents = incidents.cast<Map<String, dynamic>>();
      _timelineReachable = true;
    } catch (_) {
      if (_session == session) _timelineReachable = false;
    }
    _notify();
  }

  void activateSafetyAssist() {
    _assist = true;
    _assess();
    _notify();
  }

  void closeSafetyAssist() {
    _assist = false;
    _assess();
    _notify();
  }

  Future<SafetyEvent?> sendSos() async {
    final safety = _safety;
    final session = _session;
    if (safety == null || session == null || _sending) return null;
    _sending = true;
    _notify();
    try {
      final event = await safety.createSos(metadata: {'session_id': session});
      await _readQueue(safety);
      await _loadIncidents(session);
      return event;
    } catch (_) {
      _queueError =
          'The SOS could not be saved or confirmed. Check storage and try again.';
      return null;
    } finally {
      _sending = false;
      _notify();
    }
  }

  Future<void> resolveIncident(String id) async {
    final session = _session;
    if (session == null) throw StateError('Sign in to manage an incident');
    await ApiService.resolveIncident(id, session);
    await _loadIncidents(session);
  }

  void demoGpsFix() {
    if (!AppConfig.demoMode) return;
    final target = _hotspots.isEmpty ? null : _hotspots.first;
    _resilience.setOverrideMode(ResilienceOverrideMode.auto);
    _resilience.gpsProvider.injectSimulatedPosition(
      PositionEstimate(
        latitude: target?.centerLat ?? 19.076,
        longitude: target?.centerLon ?? 72.8777,
        source: PositionSource.gps,
        confidence: 0.94,
        uncertaintyMeters: 7,
        timestamp: DateTime.now(),
        isAbsolute: true,
        isDegraded: false,
      ),
    );
  }

  void demoLoseGps() {
    if (AppConfig.demoMode)
      _resilience.setOverrideMode(ResilienceOverrideMode.simulateGpsLoss);
  }

  void demoSetOnline(bool online) {
    if (AppConfig.demoMode)
      _resilience.connectivityService.setSimulatedStatus(online);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(refresh());
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _poller?.cancel();
    unawaited(_auth?.cancel());
    unawaited(_positions?.cancel());
    unawaited(_events?.cancel());
    unawaited(_syncReports?.cancel());
    _safety?.dispose();
    _transport?.dispose();
    _resilience.dispose();
    super.dispose();
  }
}
