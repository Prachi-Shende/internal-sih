import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../models/safety_event.dart';
import 'safety_event_store.dart';

/// Serializes queue updates and publishes them in memory only after persistence succeeds.
class FileSafetyEventStore implements SafetyEventStore {
  FileSafetyEventStore({
    this.customFilePath,
    this.secureStorage,
    this.storageKey = 'sih_safety_events',
  });

  final String? customFilePath;
  final FlutterSecureStorage? secureStorage;
  final String storageKey;

  Future<void> _tail = Future.value();
  Map<String, SafetyEvent>? _events;

  Future<T> _serialize<T>(Future<T> Function() action) {
    final next = _tail.then((_) => action());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<File> _file() async {
    if (customFilePath case final path?) return File(path);
    final directory = await getApplicationDocumentsDirectory();
    return File('${directory.path}${Platform.pathSeparator}$storageKey.json');
  }

  Future<Map<String, SafetyEvent>> _load() async {
    if (_events case final events?) return events;
    final String? content;
    if (secureStorage case final storage?) {
      content = await storage.read(key: storageKey);
    } else {
      final file = await _file();
      final kind = await FileSystemEntity.type(file.path);
      content = kind == FileSystemEntityType.notFound
          ? null
          : await file.readAsString();
    }
    final rows = content == null ? <dynamic>[] : jsonDecode(content) as List;
    return _events = {
      for (final row in rows)
        (row as Map<String, dynamic>)['eventId'] as String:
            SafetyEvent.fromJson(row),
    };
  }

  Future<void> _mutate(void Function(Map<String, SafetyEvent>) update) =>
      _serialize(() async {
        final next = Map.of(await _load());
        update(next);
        final content = jsonEncode(
          next.values.map((event) => event.toJson()).toList(),
        );
        if (secureStorage case final storage?) {
          await storage.write(key: storageKey, value: content);
        } else {
          final file = await _file();
          await file.parent.create(recursive: true);
          final temporary = File('${file.path}.tmp');
          await temporary.writeAsString(content, flush: true);
          await temporary.rename(file.path);
        }
        _events = next;
      });

  @override
  Future<void> init({bool forceReload = false}) => _serialize(() async {
    if (forceReload) _events = null;
    await _load();
  });

  @override
  Future<void> reload() => init(forceReload: true);

  @override
  Future<void> saveEvent(SafetyEvent event) =>
      _mutate((events) => events[event.eventId] = event);

  @override
  Future<List<SafetyEvent>> getAllEvents() => _serialize(
    () async =>
        (await _load()).values.toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt)),
  );

  @override
  Future<List<SafetyEvent>> getPendingEvents() async => (await getAllEvents())
      .reversed
      .where((event) => event.eventStatus.isPendingOrQueued)
      .toList();

  @override
  Future<SafetyEvent?> getEventById(String id) =>
      _serialize(() async => (await _load())[id]);

  @override
  Future<void> updateEvent(SafetyEvent event) => saveEvent(event);

  @override
  Future<void> updateEventStatus(
    String id,
    EventDeliveryStatus status, {
    String? failureReason,
    String? deliveryChannel,
  }) => _mutate((events) {
    final event = events[id];
    if (event == null) return;
    events[id] = event.copyWith(
      eventStatus: status,
      failureReason: failureReason,
      deliveryChannel: deliveryChannel ?? event.deliveryChannel,
      lastAttemptAt: DateTime.now(),
    );
  });

  @override
  Future<void> incrementRetryCount(String id) => _mutate((events) {
    final event = events[id];
    if (event != null) {
      events[id] = event.copyWith(
        retryCount: event.retryCount + 1,
        lastAttemptAt: DateTime.now(),
      );
    }
  });

  @override
  Future<void> deleteEvent(String id) => _mutate((events) => events.remove(id));

  @override
  Future<void> clear() => _mutate((events) => events.clear());
}
