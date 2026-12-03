import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/app_state.dart';
import '../services/models.dart';
import '../theme/app_colors.dart';
import 'incident_timeline_screen.dart';

class SafetyAssistScreen extends StatefulWidget {
  const SafetyAssistScreen({super.key});

  @override
  State<SafetyAssistScreen> createState() => _SafetyAssistScreenState();
}

class _SafetyAssistScreenState extends State<SafetyAssistScreen> {
  late final AppState _app;

  @override
  void initState() {
    super.initState();
    _app = context.read<AppState>();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _app.activateSafetyAssist();
    });
  }

  Future<void> _confirmSos() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Record an SOS?'),
        content: const Text(
          'Travara saves this on your device, then syncs with the SafeTravel server. Use a phone call or message to reach someone directly.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Record SOS'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final event = await _app.sendSos();
    if (!mounted || event == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => IncidentTimelineScreen(eventId: event.eventId),
      ),
    );
  }

  Future<void> _directions(SafeLocation place) async {
    final url = Uri.https('www.google.com', '/maps/dir/', {
      'api': '1',
      'destination': '${place.lat},${place.lon}',
      'travelmode': 'walking',
    });
    var opened = false;
    try {
      opened = await launchUrl(url, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Leave the cached destination visible if no route app can open.
    }
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open directions.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final location = app.currentLocation;
    final places = app.safeLocations;
    return PopScope(
      onPopInvokedWithResult: (popped, _) {
        if (popped) _app.closeSafetyAssist();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Safety Assist')),
        body: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(
              'Find somewhere to get help',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            Text(
              location == null
                  ? 'Location unavailable. You can still record an SOS.'
                  : '${location.source} estimate · ${location.confidence.name} confidence',
            ),
            const SizedBox(height: 24),
            Text(
              'Nearby places',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            Text(app.safetyDataStatus),
            if (places.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text('No nearby places available.'),
              ),
            for (final place in places.take(6))
              Card(
                child: ListTile(
                  leading: const Icon(Icons.place_outlined),
                  title: Text(place.name),
                  subtitle: Text(
                    '${place.distance.round()} m straight-line · ${place.type}\nConfirm hours before going.',
                  ),
                  trailing:
                      app.communicationStatus.internet &&
                          !app.usingDemoSafetyData
                      ? IconButton(
                          icon: const Icon(Icons.directions_walk),
                          tooltip: 'Open walking directions',
                          onPressed: () => _directions(place),
                        )
                      : null,
                ),
              ),
            const SizedBox(height: 20),
            if (!app.communicationStatus.internet && places.isNotEmpty)
              const Text(
                'Saved places are visible offline. Walking routes need a connection or a map app with a downloaded region.',
              ),
            if (app.queueError case final error?) ...[
              const SizedBox(height: 12),
              Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.emergency,
              ),
              onPressed: app.readyForSos ? _confirmSos : null,
              icon: const Icon(Icons.sos),
              label: Text(app.sending ? 'Saving SOS…' : 'Emergency SOS'),
            ),
            if (app.emergencyPhone != null)
              OutlinedButton.icon(
                onPressed: () => _openSms(app),
                icon: const Icon(Icons.sms_outlined),
                label: const Text('Open SMS to trusted contact'),
              ),
            TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const IncidentTimelineScreen(),
                ),
              ),
              child: const Text('Incident timeline'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openSms(AppState app) async {
    final phone = app.emergencyPhone;
    if (phone == null) return;
    final location = app.currentLocation;
    final body = location == null
        ? 'I feel unsafe. Please contact me. My location is unavailable.'
        : 'I feel unsafe. Please contact me. Estimated location (${location.source}, ${location.confidence.name} confidence): ${location.lat.toStringAsFixed(5)}, ${location.lon.toStringAsFixed(5)}.';
    final uri = Uri(
      scheme: 'sms',
      path: phone,
      query: 'body=${Uri.encodeComponent(body)}',
    );
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // The user can still use the phone or another messaging app.
    }
    if (!opened && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('SMS composer unavailable.')),
      );
    }
  }
}
