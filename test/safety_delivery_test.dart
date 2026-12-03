import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:travara/p1/safety/models/safety_event.dart';
import 'package:travara/p1/safety/storage/file_safety_event_store.dart';
import 'package:travara/p1/safety/transport/real_http_safety_event_transport.dart';

SafetyEvent offlineEvent() {
  final time = DateTime.utc(2026, 8, 22, 20, 42);
  return SafetyEvent(
    eventId: 'mobile-event',
    eventType: SafetyEventType.sos,
    timestamp: time,
    internetAvailable: false,
    createdAt: time,
    metadata: {'session_id': 'test-account'},
  );
}

void main() {
  test(
    'queued SOS survives reopen and a sending event stays eligible for retry',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/queue.json';
      final store = FileSafetyEventStore(customFilePath: path);
      final event = offlineEvent();
      await store.saveEvent(event);
      await store.updateEventStatus(event.eventId, EventDeliveryStatus.sending);

      final reopened = FileSafetyEventStore(customFilePath: path);
      final queued = await reopened.getPendingEvents();
      expect(queued.single.eventId, event.eventId);
      expect(queued.single.timestamp, event.timestamp);
      expect(queued.single.latitude, isNull);
    },
  );

  test(
    'filesystem failure propagates instead of reporting a queued event',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final store = FileSafetyEventStore(customFilePath: dir.path);
      await expectLater(
        store.saveEvent(offlineEvent()),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test(
    'transport requires a matching server receipt and carries account credentials',
    () async {
      for (final matches in [false, true]) {
        final transport = RealHttpSafetyEventTransport(
          client: MockClient((request) async {
            expect(request.url.path, '/api/safety-events');
            expect(request.headers['authorization'], 'Bearer test-token');
            expect(jsonDecode(request.body)['eventId'], 'mobile-event');
            return http.Response(
              jsonEncode({
                'status': 'accepted',
                'eventId': matches ? 'mobile-event' : 'different-event',
                'incident_id': 'server-incident',
              }),
              201,
            );
          }),
          headersForEvent: (_) async => {'Authorization': 'Bearer test-token'},
        );
        final result = await transport.transmit(offlineEvent());
        expect(result.success, matches);
        expect(result.incidentId, matches ? 'server-incident' : null);
      }
    },
  );
}
