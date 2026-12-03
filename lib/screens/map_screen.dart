import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/app_state.dart';
import '../services/models.dart';
import '../theme/app_colors.dart';
import 'safety_assist_screen.dart';

class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  final _controller = MapController();
  bool _centered = false;

  Color _riskColor(RiskLevel risk) => switch (risk) {
    RiskLevel.critical || RiskLevel.high => AppColors.emergency,
    RiskLevel.medium => AppColors.warning,
    RiskLevel.low => AppColors.sage,
    RiskLevel.unknown => AppColors.textSecondary,
  };

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final location = app.currentLocation;
    final here = location == null ? null : LatLng(location.lat, location.lon);
    final linkAvailable = app.communicationStatus.internet;
    if (here != null && !_centered) {
      _centered = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _controller.move(here, 15);
      });
    }

    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            child: ColoredBox(
              color: AppColors.background,
              child: FlutterMap(
                mapController: _controller,
                options: MapOptions(
                  initialCenter: here ?? const LatLng(19.076, 72.8777),
                  initialZoom: 13,
                  onTap: (_, point) {
                    for (final hotspot in app.hotspots) {
                      final center = LatLng(
                        hotspot.centerLat,
                        hotspot.centerLon,
                      );
                      if (const Distance().as(
                            LengthUnit.Meter,
                            point,
                            center,
                          ) <=
                          hotspot.radius) {
                        _showHotspot(hotspot);
                        break;
                      }
                    }
                  },
                ),
                children: [
                  if (linkAvailable)
                    TileLayer(
                      urlTemplate:
                          'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                      userAgentPackageName: 'com.example.travara',
                    ),
                  CircleLayer(
                    circles: [
                      for (final hotspot in app.hotspots)
                        CircleMarker(
                          point: LatLng(hotspot.centerLat, hotspot.centerLon),
                          radius: hotspot.radius,
                          useRadiusInMeter: true,
                          color: _riskColor(
                            hotspot.risk,
                          ).withValues(alpha: 0.23),
                          borderColor: _riskColor(hotspot.risk),
                          borderStrokeWidth: 1,
                        ),
                    ],
                  ),
                  MarkerLayer(
                    markers: [
                      for (final place in app.safeLocations.take(20))
                        Marker(
                          point: LatLng(place.lat, place.lon),
                          child: GestureDetector(
                            onTap: () => _showPlace(place),
                            child: const Icon(
                              Icons.place,
                              color: AppColors.sage,
                              size: 30,
                            ),
                          ),
                        ),
                      if (here != null)
                        Marker(
                          point: here,
                          child: const Icon(
                            Icons.my_location,
                            color: AppColors.primary,
                            size: 30,
                          ),
                        ),
                    ],
                  ),
                  if (linkAvailable)
                    RichAttributionWidget(
                      attributions: [
                        TextSourceAttribution(
                          'OpenStreetMap contributors',
                          onTap: () => launchUrl(
                            Uri.https('www.openstreetmap.org', '/copyright'),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
          Positioned(
            top: MediaQuery.paddingOf(context).top + 12,
            left: 16,
            right: 16,
            child: Card(
              child: ListTile(
                title: Text(app.safetyDataStatus),
                subtitle: Text(
                  [
                    if (location == null)
                      'Position unavailable'
                    else
                      '${location.source} · ${location.confidence.name} confidence',
                    if (!linkAvailable) 'Street tiles offline',
                  ].join(' · '),
                ),
                trailing: here == null
                    ? null
                    : IconButton(
                        tooltip: 'Center on estimate',
                        onPressed: () => _controller.move(here, 15),
                        icon: const Icon(Icons.my_location),
                      ),
              ),
            ),
          ),
          Positioned(
            bottom: 110,
            right: 20,
            child: FilledButton.icon(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const SafetyAssistScreen()),
              ),
              icon: const Icon(Icons.shield_outlined),
              label: const Text('I Feel Unsafe'),
            ),
          ),
        ],
      ),
    );
  }

  void _showHotspot(Hotspot hotspot) {
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => SafeArea(
        child: ListTile(
          leading: Icon(Icons.warning_amber, color: _riskColor(hotspot.risk)),
          title: Text('${hotspot.reportedIncidents} reported incidents'),
          subtitle: Text(
            '${hotspot.risk.name.toUpperCase()} concentration · ${hotspot.recentIncidents} recent',
          ),
        ),
      ),
    );
  }

  void _showPlace(SafeLocation place) {
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => SafeArea(
        child: ListTile(
          leading: const Icon(Icons.place_outlined),
          title: Text(place.name),
          subtitle: Text(
            '${place.distance.round()} m straight-line · ${place.type}',
          ),
        ),
      ),
    );
  }
}
