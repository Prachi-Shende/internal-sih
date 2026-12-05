import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../config.dart';
import '../services/app_state.dart';

class ResilienceScreen extends StatelessWidget {
  const ResilienceScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final fix = app.currentLocation;
    return Scaffold(
      appBar: AppBar(title: const Text('Resilience status')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          ListTile(
            leading: const Icon(Icons.satellite_alt),
            title: const Text('GPS'),
            subtitle: Text(
              app.gpsAvailable ? 'Fix available' : 'Searching or unavailable',
            ),
          ),
          ListTile(
            leading: const Icon(Icons.location_searching),
            title: const Text('Current estimate'),
            subtitle: Text(
              fix == null
                  ? 'Unavailable'
                  : '${fix.source} · ${fix.confidence.name} confidence',
            ),
          ),
          ListTile(
            leading: const Icon(Icons.wifi),
            title: const Text('Network link'),
            subtitle: Text(
              app.communicationStatus.internet ? 'Available' : 'Offline',
            ),
          ),
          ListTile(
            leading: const Icon(Icons.save_outlined),
            title: const Text('Protected offline queue'),
            subtitle: Text('${app.pendingCount} awaiting server confirmation'),
          ),
          if (app.queueError case final error?) Text(error),
          FilledButton(onPressed: app.refresh, child: const Text('Sync now')),
          if (AppConfig.demoMode) ...[
            const SizedBox(height: 24),
            Text(
              'Demo controls',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const Text('These controls simulate device conditions.'),
            OutlinedButton(
              onPressed: app.demoGpsFix,
              child: const Text('Simulate GPS fix'),
            ),
            OutlinedButton(
              onPressed: app.demoLoseGps,
              child: const Text('Simulate GPS loss'),
            ),
            OutlinedButton(
              onPressed: () => app.demoSetOnline(false),
              child: const Text('Simulate offline'),
            ),
            OutlinedButton(
              onPressed: () => app.demoSetOnline(true),
              child: const Text('Simulate reconnect'),
            ),
          ],
        ],
      ),
    );
  }
}
