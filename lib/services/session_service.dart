import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../config.dart';

class SessionService {
  static Future<String?> getSessionId() async {
    if (!AppConfig.demoMode) return FirebaseAuth.instance.currentUser?.uid;
    final preferences = SharedPreferencesAsync();
    const key = 'safetravel_demo_session_v1';
    final stored = await preferences.getString(key);
    if (stored != null) return stored;
    final id = 'demo-${const Uuid().v4()}';
    await preferences.setString(key, id);
    return id;
  }
}
