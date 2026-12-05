import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../p1/safety/models/safety_event.dart';
import '../services/app_state.dart';

class IncidentTimelineScreen extends StatelessWidget {
  const IncidentTimelineScreen({super.key, this.eventId});

  final String? eventId;

  String _time(Object? value) {
    final date = DateTime.tryParse(value?.toString() ?? '');
    return date == null
        ? ''
        : DateFormat.yMMMd().add_jm().format(date.toLocal());
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final local = app.localEvents.where(
      (event) => eventId == null || event.eventId == eventId,
    );
    final linkedIds = local
        .map((event) => event.metadata?['incident_id'])
        .whereType<String>()
        .toSet();
    final incidents = app.incidents
        .where(
          (incident) =>
              eventId == null ||
              linkedIds.contains(incident['id']) ||
              (incident['events'] as List).any(
                (event) =>
                    event['data'] is Map &&
                    event['data']['event_id'] == eventId,
              ),
        )
        .toList();
    final displayedIds = incidents.map((incident) => incident['id']).toSet();
    final saved = local
        .where(
          (event) => !displayedIds.contains(event.metadata?['incident_id']),
        )
        .toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Incident timeline'),
        actions: [
          IconButton(
            icon: const Icon(Icons.sync),
            tooltip: 'Sync and refresh',
            onPressed: app.refresh,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: app.refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(24),
          children: [
            if (!app.timelineReachable)
              const Text(
                'Server timeline unavailable. Showing events saved on this device.',
              ),
            if (app.queueError case final error?) Text(error),
            if (saved.isEmpty && incidents.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 24),
                child: Text('No incident events to display.'),
              ),
            for (final event in saved)
              Card(
                child: ListTile(
                  leading: Icon(
                    event.eventStatus.isFinal
                        ? Icons.cloud_done_outlined
                        : Icons.save_outlined,
                  ),
                  title: Text(
                    event.eventType == SafetyEventType.sos
                        ? 'SOS'
                        : event.eventType.label,
                  ),
                  subtitle: Text(
                    '${_time(event.timestamp)}\n${event.eventStatus.isFinal ? 'Recorded by SafeTravel server' : 'Saved on device · awaiting server confirmation'}',
                  ),
                ),
              ),
            for (final incident in incidents)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        incident['status'] == 'RESOLVED'
                            ? 'Resolved'
                            : 'Recorded by SafeTravel server',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      for (final event in incident['events'] as List)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            (event['event_type'] as String).replaceAll(
                              '_',
                              ' ',
                            ),
                          ),
                          subtitle: Text(
                            '${_time(event['timestamp'])}\n${event['description']}',
                          ),
                        ),
                      if (incident['status'] == 'ACTIVE')
                        OutlinedButton(
                          onPressed: () async {
                            try {
                              await app.resolveIncident(
                                incident['id'] as String,
                              );
                            } catch (_) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'Could not confirm resolution with the server.',
                                    ),
                                  ),
                                );
                              }
                            }
                          },
                          child: const Text('Mark resolved'),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
