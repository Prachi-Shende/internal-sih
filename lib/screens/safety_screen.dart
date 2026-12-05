import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/app_state.dart';
import 'safety_assist_screen.dart';
import 'incident_timeline_screen.dart';
import 'resilience_screen.dart';

class SafetyScreen extends StatelessWidget {
  const SafetyScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final location = app.currentLocation;
    return Scaffold(
      appBar: AppBar(title: const Text('Safety')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(24, 12, 24, 128),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    app.currentRisk.name.toUpperCase(),
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  Text(app.safetyDataStatus),
                  const SizedBox(height: 10),
                  for (final reason in app.assessment.reasons) Text(reason),
                ],
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.my_location),
            title: Text(
              location == null
                  ? 'Position unavailable'
                  : '${location.source} estimate',
            ),
            subtitle: location == null
                ? null
                : Text('${location.confidence.name} confidence'),
          ),
          if (app.pendingCount > 0)
            ListTile(
              leading: const Icon(Icons.save_outlined),
              title: Text(
                '${app.pendingCount} event(s) awaiting server confirmation',
              ),
            ),
          FilledButton.icon(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SafetyAssistScreen()),
            ),
            icon: const Icon(Icons.shield_outlined),
            label: const Text('I Feel Unsafe'),
          ),
          TextButton.icon(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const IncidentTimelineScreen()),
            ),
            icon: const Icon(Icons.history),
            label: const Text('Incident timeline'),
          ),
          TextButton.icon(
            onPressed: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const ResilienceScreen())),
            icon: const Icon(Icons.sensors),
            label: const Text('Resilience status'),
          ),
        ],
      ),
    );
  }
}
