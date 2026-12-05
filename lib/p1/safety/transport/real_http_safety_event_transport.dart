import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/delivery_result.dart';
import '../models/safety_event.dart';
import 'safety_event_transport.dart';

/// Only an acknowledgement that names this event and its server incident clears the queue.
class RealHttpSafetyEventTransport implements SafetyEventTransport {
  String baseUrl;
  final String endpointPath;
  final http.Client _client;
  final bool _ownsClient;
  final Duration timeout;
  final Future<Map<String, String>> Function(SafetyEvent)? headersForEvent;

  static const defaultBaseUrl = 'http://127.0.0.1:8000';

  RealHttpSafetyEventTransport({
    String? baseUrl,
    this.endpointPath = '/api/safety-events',
    http.Client? client,
    this.timeout = const Duration(seconds: 6),
    this.headersForEvent,
  }) : baseUrl = baseUrl ?? defaultBaseUrl,
       _client = client ?? http.Client(),
       _ownsClient = client == null;

  Uri get targetUri => Uri.parse(
    "${baseUrl.replaceFirst(RegExp(r'/$'), '')}/${endpointPath.replaceFirst(RegExp(r'^/'), '')}",
  );

  @override
  Future<DeliveryResult> transmit(SafetyEvent event) async {
    try {
      final response = await _client
          .post(
            targetUri,
            headers: {
              'Content-Type': 'application/json; charset=UTF-8',
              'Accept': 'application/json',
              if (headersForEvent != null) ...await headersForEvent!(event),
            },
            body: jsonEncode(event.toJson()),
          )
          .timeout(timeout);
      if (response.statusCode == 200 || response.statusCode == 201) {
        final ack = jsonDecode(response.body);
        if (ack is Map &&
            ack['status'] == 'accepted' &&
            ack['eventId'] == event.eventId &&
            ack['incident_id'] is String &&
            (ack['incident_id'] as String).isNotEmpty) {
          return DeliveryResult.success(
            channelName: 'INTERNET',
            resultingStatus: EventDeliveryStatus.acknowledged,
            reason: 'Recorded by SafeTravel server',
            incidentId: ack['incident_id'] as String,
          );
        }
      }
      return DeliveryResult.failure(
        channelName: 'INTERNET',
        reason:
            'Server did not confirm this event (HTTP ${response.statusCode})',
      );
    } on TimeoutException {
      return DeliveryResult.failure(
        channelName: 'INTERNET',
        reason: 'Server acknowledgement timed out',
      );
    } catch (_) {
      return DeliveryResult.failure(
        channelName: 'INTERNET',
        reason: 'Server acknowledgement unavailable',
      );
    }
  }

  void dispose() {
    if (_ownsClient) _client.close();
  }
}
