import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../services/app_state.dart';
import '../map_screen.dart';

class OfflineMapsScreen extends StatelessWidget {
  const OfflineMapsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('Offline safety map')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            app.safetyDataStatus,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          const Text(
            'Travara saves incident areas and places for offline use. Street tiles and walking routes depend on the map provider.',
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () => app.refresh(forceLayers: true),
            icon: const Icon(Icons.download_outlined),
            label: const Text('Refresh saved map layers'),
          ),
          if (app.hasSafetyLayers)
            OutlinedButton.icon(
              onPressed: () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const MapScreen())),
              icon: const Icon(Icons.map_outlined),
              label: const Text('Open safety map'),
            ),
        ],
      ),
    );
  }
}
