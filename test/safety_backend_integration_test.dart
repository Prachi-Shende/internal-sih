import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:travara/p1/resilience/models/position_source.dart';
import 'package:travara/p1/resilience/sensors/connectivity_service.dart';
import 'package:travara/p1/safety/core/communication_orchestrator.dart';
import 'package:travara/p1/safety/core/sync_manager.dart';
import 'package:travara/p1/safety/models/safety_event.dart';
import 'package:travara/p1/safety/storage/file_safety_event_store.dart';
import 'package:travara/p1/safety/transport/real_http_safety_event_transport.dart';
import 'package:uuid/uuid.dart';

void main() {
  final endpoint = Platform.environment['SAFETRAVEL_TEST_API_URL'];
  test(
    'real Dart queue to P5 survives restart and a lost receipt',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'travara-live-queue-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final key = const Uuid().v4();
      final session = 'continuation-$key';
      final path = '${directory.path}/queue.json';
      final base = endpoint!;
      final timestamp = DateTime.utc(2026, 12, 6, 0, 15);
      final transport = RealHttpSafetyEventTransport(baseUrl: base);
      addTearDown(transport.dispose);
      final network = ConnectivityService()..setSimulatedStatus(false);
      addTearDown(network.dispose);
      final event = SafetyEvent(
        eventId: key,
        eventType: SafetyEventType.sos,
        timestamp: timestamp,
        createdAt: timestamp,
        internetAvailable: false,
        latitude: 19.076,
        longitude: 72.8777,
        positionSource: PositionSource.pdr,
        confidence: 0.63,
        metadata: {'session_id': session},
      );

      Future<List<dynamic>> savedIncidents() async {
        final uri = Uri.parse(
          '$base/incident',
        ).replace(queryParameters: {'session_id': session});
        final response = await http.get(uri);
        expect(response.statusCode, 200);
        return jsonDecode(response.body) as List<dynamic>;
      }

      final originalStore = FileSafetyEventStore(customFilePath: path);
      await originalStore.saveEvent(event);
      final offline = CommunicationOrchestrator(
        connectivityService: network,
        store: originalStore,
        transport: transport,
      );
      expect(
        (await offline.deliver(event)).resultingStatus,
        EventDeliveryStatus.queued,
      );
      expect(await savedIncidents(), isEmpty);

      final restartedStore = FileSafetyEventStore(customFilePath: path);
      final reopened = (await restartedStore.getPendingEvents()).single;
      expect(reopened.eventId, key);
      expect(reopened.timestamp, timestamp);

      network.setSimulatedStatus(true);
      final lostReceipt = await transport.transmit(reopened);
      expect(lostReceipt.success, isTrue);
      expect((await restartedStore.getPendingEvents()).single.eventId, key);

      final orchestrator = CommunicationOrchestrator(
        connectivityService: network,
        store: restartedStore,
        transport: transport,
      );
      final sync = SyncManager(
        connectivityService: network,
        store: restartedStore,
        orchestrator: orchestrator,
      );
      addTearDown(sync.dispose);
      expect((await sync.syncNow()).successfullySent, 1);
      expect(await restartedStore.getPendingEvents(), isEmpty);

      final incident = (await savedIncidents()).single as Map;
      expect(incident['id'], lostReceipt.incidentId);
      expect(incident['location_source'], 'PDR');
      expect(incident['location_confidence'], 0.63);
      final events = incident['events'] as List;
      expect(events.single['timestamp'], '2026-12-06T00:15:00Z');
      expect(events.single['event_type'], 'SOS_TRIGGERED');
      expect(events.single['data']['captured_channel'], 'OFFLINE_QUEUE');
    },
    skip: endpoint == null
        ? 'Set SAFETRAVEL_TEST_API_URL to a local demo backend'
        : false,
  );
}
