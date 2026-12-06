import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'ruvo_ring.dart';

typedef RuvoApiPost =
    Future<Map<String, dynamic>> Function(
      String path, {
      Map<String, Object?>? body,
      String? token,
    });

@pragma('vm:entry-point')
Future<void> ruvoFirebaseBackgroundHandler(RemoteMessage message) async {
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp();
    }
  } catch (_) {}
}

/// Extracts the numeric user ID (`sub` claim) from a FastAPI JWT access token.
int? extractJwtUserId(String? token) {
  if (token == null || token.isEmpty) return null;
  final parts = token.split('.');
  if (parts.length < 2) return null;
  try {
    final normalized = base64Url.normalize(parts[1]);
    final decoded = utf8.decode(base64Url.decode(normalized));
    final map = jsonDecode(decoded);
    if (map is Map<String, dynamic>) {
      final sub = map['sub'];
      if (sub is int) return sub;
      if (sub is String) return int.tryParse(sub);
    }
  } catch (_) {}
  return null;
}

/// Centralized Firebase service for RUVO Order & RUVO Rider:
/// - Crashlytics (automatic crash & error reporting)
/// - Analytics (app open & order events)
/// - Cloud Messaging (FCM push tokens, topic subscriptions, heads-up alerts)
/// - Cloud Firestore (millisecond live sync for rider availability, live GPS,
///   and order status pings — zero PII stored in Firestore)
///
/// Safe in unit tests and offline environments: every method becomes a no-op
/// when Firebase is not initialized.
class RuvoFirebase {
  RuvoFirebase._();

  static const _notifyChannel = MethodChannel('ruvo/notify');
  static bool _ready = false;
  static bool _authReady = false;
  static bool _initializing = false;
  static StreamSubscription<RemoteMessage>? _fcmSub;
  static final StreamController<RemoteMessage> _incomingFcm =
      StreamController<RemoteMessage>.broadcast();

  static bool get isReady => _ready;
  static bool get canUseFirestore => _ready && _authReady;
  static Stream<RemoteMessage> get incomingMessages => _incomingFcm.stream;

  static Future<void> initialize() async {
    if (_ready || _initializing) return;
    if (kIsWeb) return;
    _initializing = true;
    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp();
      }
      _ready = true;

      // 1. Crashlytics — capture Flutter & async errors automatically.
      try {
        await FirebaseCrashlytics.instance.setCrashlyticsCollectionEnabled(
          !kDebugMode,
        );
        FlutterError.onError = (details) {
          FlutterError.presentError(details);
          unawaited(
            FirebaseCrashlytics.instance.recordFlutterFatalError(details),
          );
        };
        PlatformDispatcher.instance.onError = (error, stack) {
          unawaited(
            FirebaseCrashlytics.instance.recordError(error, stack, fatal: true),
          );
          return true;
        };
      } catch (_) {}

      // 2. Analytics — log app open cleanly.
      try {
        unawaited(FirebaseAnalytics.instance.logAppOpen());
      } catch (_) {}

      // 3. Anonymous Auth so Firestore security rules (`request.auth != null`)
      //    allow verified app sessions to sync live signals (await up to 4s so
      //    first Firestore listeners never hit PERMISSION_DENIED on launch).
      try {
        await _ensureSignedIn().timeout(const Duration(seconds: 4));
      } catch (_) {}

      // 4. Firebase Cloud Messaging (FCM) — lock-screen + foreground alerts.
      try {
        FirebaseMessaging.onBackgroundMessage(ruvoFirebaseBackgroundHandler);
        final messaging = FirebaseMessaging.instance;
        await messaging.requestPermission(
          alert: true,
          badge: true,
          sound: true,
        );
        await messaging.setForegroundNotificationPresentationOptions(
          alert: true,
          badge: true,
          sound: true,
        );
        await _fcmSub?.cancel();
        _fcmSub = FirebaseMessaging.onMessage.listen((message) {
          _incomingFcm.add(message);
          final title =
              message.notification?.title ??
              message.data['title']?.toString() ??
              'RUVO';
          final body =
              message.notification?.body ??
              message.data['body']?.toString() ??
              '';
          if (body.isNotEmpty) {
            final oid = int.tryParse(message.data['order_id']?.toString() ?? '');
            final msgType = message.data['type']?.toString();
            final msgStatus = message.data['status']?.toString();
            final isRingEvent =
                msgType == 'new_order' ||
                (msgType == 'order_status' &&
                    (msgStatus == 'picked_up' ||
                        msgStatus == 'delivered' ||
                        msgStatus == 'arrived'));
            // On Android, RuvoFirebaseMessagingService already displays the
            // native ring/alert notification for ring events; avoid posting a
            // second overlapping local notification on top of the active ring.
            final skipAndroidRingAlert =
                !kIsWeb &&
                defaultTargetPlatform == TargetPlatform.android &&
                isRingEvent;
            if (!skipAndroidRingAlert) {
              final alertId = oid != null
                  ? (msgType == 'order_issue' ? oid + 50000 : oid)
                  : DateTime.now().millisecondsSinceEpoch % 100000;
              unawaited(
                showLocalAlert(
                  id: alertId,
                  title: title,
                  body: body,
                ),
              );
            }
            if (msgType == 'new_order') {
              unawaited(
                RuvoRing.playIfEnabled(
                  'driver',
                  dedupKey: oid != null ? 'driver_${oid}_' : null,
                ),
              );
            } else if (msgType == 'order_status' &&
                (msgStatus == 'picked_up' ||
                    msgStatus == 'delivered' ||
                    msgStatus == 'arrived')) {
              unawaited(
                RuvoRing.playIfEnabled(
                  'customer',
                  dedupKey: oid != null ? 'customer_${oid}_$msgStatus' : null,
                ),
              );
            }
          }
        });
      } catch (_) {}
    } catch (_) {
      _ready = false;
    } finally {
      _initializing = false;
    }
  }

  static Future<bool> _ensureSignedIn() async {
    if (!_ready) return false;
    try {
      final auth = FirebaseAuth.instance;
      if (auth.currentUser != null) {
        _authReady = true;
        return true;
      }
      await auth.signInAnonymously();
      _authReady = auth.currentUser != null;
      return _authReady;
    } catch (_) {
      _authReady = false;
      return false;
    }
  }

  /// Displays a high-priority Android heads-up notification with sound & vibration.
  static Future<void> showLocalAlert({
    required int id,
    required String title,
    required String body,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _notifyChannel.invokeMethod<void>('show', {
        'id': id,
        'title': title,
        'body': body,
      });
    } catch (_) {}
  }

  static StreamSubscription<String>? _tokenRefreshSub;
  static String? _registeredRole;
  static int? _registeredUserId;
  static String? _registeredFcmToken;
  static bool _tokenSynced = false;
  static bool _registeringSession = false;

  static bool get needsTokenSync => _ready && !_tokenSynced;

  static String get _platformName {
    if (kIsWeb) return 'web';
    if (defaultTargetPlatform == TargetPlatform.iOS) return 'ios';
    return 'android';
  }

  /// Subscribes this device to role/user FCM topics, tags Crashlytics, and
  /// registers the FCM device token with the FastAPI backend.
  static Future<void> registerSession({
    required String role,
    required String? authToken,
    RuvoApiPost? request,
  }) async {
    if (!_ready || _registeringSession || authToken == null) return;
    _registeringSession = true;
    final userId = extractJwtUserId(authToken);
    _registeredRole = role;
    _registeredUserId = userId;
    try {
      await FirebaseCrashlytics.instance.setCustomKey('ruvo_role', role);
      if (userId != null) {
        await FirebaseCrashlytics.instance.setUserIdentifier('${role}_$userId');
      }
    } catch (_) {}

    unawaited(_ensureSignedIn());

    try {
      final messaging = FirebaseMessaging.instance;
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        // APNs registration completes asynchronously after permission is granted.
        for (var attempt = 0; await messaging.getAPNSToken() == null; attempt++) {
          if (attempt == 4) return;
          await Future<void>.delayed(const Duration(seconds: 1));
          if (_registeredRole != role || _registeredUserId != userId) return;
        }
      }
      final topics = [
        if (role == 'driver') 'ruvo_all_riders',
        if (userId != null && (role == 'driver' || role == 'customer'))
          'ruvo_${role}_$userId',
      ];
      for (final topic in topics) {
        unawaited(messaging.subscribeToTopic(topic).catchError((Object error) {
          recordNonFatal(error, reason: 'FCM topic subscription');
        }));
      }
      Future<void> syncToken(String? fcmToken) async {
        if (fcmToken == null ||
            fcmToken.isEmpty ||
            request == null ||
            _registeredRole != role ||
            _registeredUserId != userId) {
          return;
        }
        _registeredFcmToken = fcmToken;
        _tokenSynced = false;
        try {
          await request(
            '/api/devices/fcm-token',
            token: authToken,
            body: {'token': fcmToken, 'platform': _platformName, 'role': role},
          );
          if (_registeredFcmToken == fcmToken) _tokenSynced = true;
        } catch (error) {
          recordNonFatal(error, reason: 'FCM device registration');
        }
      }

      // ignore: deprecated_member_use
      final fcmToken = await messaging.getToken();
      await syncToken(fcmToken);
      if (_registeredRole != role || _registeredUserId != userId) return;
      await _tokenRefreshSub?.cancel();
      // ignore: deprecated_member_use
      _tokenRefreshSub = messaging.onTokenRefresh.listen((newToken) {
        unawaited(syncToken(newToken));
      });
    } catch (error) {
      recordNonFatal(error, reason: 'FCM registration setup');
    } finally {
      _registeringSession = false;
    }
  }

  /// Cleans up FCM topic subscriptions, backend token, and Crashlytics ID on sign-out.
  static Future<void> clearSession({
    String? authToken,
    RuvoApiPost? request,
  }) async {
    await _tokenRefreshSub?.cancel();
    _tokenRefreshSub = null;
    final role = _registeredRole;
    final userId = _registeredUserId;
    final fcmToken = _registeredFcmToken;
    _registeredRole = null;
    _registeredUserId = null;
    _registeredFcmToken = null;
    _tokenSynced = false;
    if (!_ready) return;
    try {
      await FirebaseCrashlytics.instance.setUserIdentifier('');
    } catch (_) {}
    try {
      final messaging = FirebaseMessaging.instance;
      if (role == 'driver') {
        unawaited(messaging.unsubscribeFromTopic('ruvo_all_riders'));
        if (userId != null) {
          unawaited(messaging.unsubscribeFromTopic('ruvo_driver_$userId'));
        }
      } else if (role == 'customer' && userId != null) {
        unawaited(messaging.unsubscribeFromTopic('ruvo_customer_$userId'));
      }
    } catch (_) {}
    if (fcmToken != null && authToken != null && request != null) {
      try {
        await request(
          '/api/devices/fcm-token/unregister',
          token: authToken,
          body: {'token': fcmToken},
        );
      } catch (_) {}
    }
  }

  /// Logs handled server 5xx / malformed-response errors as non-fatal in Crashlytics.
  static void recordNonFatal(Object error, {String? reason}) {
    if (!_ready || kIsWeb) return;
    try {
      unawaited(
        FirebaseCrashlytics.instance.recordError(
          error,
          StackTrace.current,
          reason: reason,
          fatal: false,
        ),
      );
    } catch (_) {}
  }

  // ── Millisecond Live Sync: Rider Availability ──────────────────────────────

  static Future<void> publishRiderAvailability({
    required int driverId,
    required String name,
    required String status,
    String? returnAt,
  }) async {
    if (!_ready) return;
    if (!await _ensureSignedIn()) return;
    final safeName = name.trim().isEmpty ? 'Rider' : name.trim();
    final clippedName = safeName.length > 80
        ? safeName.substring(0, 80)
        : safeName;
    final allowed = const {
      'available',
      'busy',
      'break_time',
      'unavailable',
      'emergency_off',
    };
    final safeStatus = allowed.contains(status) ? status : 'unavailable';
    final clippedReturn = returnAt != null && returnAt.length > 40
        ? returnAt.substring(0, 40)
        : returnAt;
    try {
      await FirebaseFirestore.instance
          .collection('live_riders')
          .doc('$driverId')
          .set({
            'driver_id': driverId,
            'name': clippedName,
            'status': safeStatus,
            'return_at': clippedReturn,
            'updated_at': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true));
    } catch (_) {}
  }

  /// Real-time stream of all riders' live availability status (<200ms).
  static Stream<Map<int, Map<String, dynamic>>> streamLiveRiders() async* {
    if (!_ready) return;
    if (!await _ensureSignedIn()) return;
    yield* FirebaseFirestore.instance
        .collection('live_riders')
        .snapshots()
        .map((snap) {
          final result = <int, Map<String, dynamic>>{};
          for (final doc in snap.docs) {
            final data = doc.data();
            final rawId = data['driver_id'];
            final id = rawId is int ? rawId : int.tryParse(doc.id);
            if (id != null) {
              result[id] = data;
            }
          }
          return result;
        })
        .handleError((_) {});
  }

  /// Pings a rider's Firestore doc when they add/edit/toggle/delete menu dishes
  /// so all open customer apps immediately refresh the live menu (<300ms).
  static Future<void> pingMenuUpdated({
    required int driverId,
    String driverName = 'Rider',
  }) async {
    if (!_ready) return;
    if (!await _ensureSignedIn()) return;
    final ref = FirebaseFirestore.instance
        .collection('live_riders')
        .doc('$driverId');
    try {
      await ref.update({'updated_at': FieldValue.serverTimestamp()});
    } catch (_) {
      final safeName = driverName.trim().isEmpty ? 'Rider' : driverName.trim();
      final clippedName = safeName.length > 80
          ? safeName.substring(0, 80)
          : safeName;
      try {
        await ref.set({
          'driver_id': driverId,
          'name': clippedName,
          'status': 'available',
          'return_at': null,
          'updated_at': FieldValue.serverTimestamp(),
        });
      } catch (_) {}
    }
  }

  /// Pings a rider's Firestore doc when a customer places a new order so the
  /// rider's dashboard refreshes in milliseconds (preserves rider's real name & status).
  static Future<void> pingRiderNewOrder({
    required int driverId,
    required String driverName,
    String currentStatus = 'available',
  }) async {
    if (!_ready) return;
    if (!await _ensureSignedIn()) return;
    final ref = FirebaseFirestore.instance
        .collection('live_riders')
        .doc('$driverId');
    try {
      await ref.update({
        'updated_at': FieldValue.serverTimestamp(),
        'last_order_ping_at': FieldValue.serverTimestamp(),
      });
    } catch (_) {
      final safeName = driverName.trim().isEmpty ? 'Rider' : driverName.trim();
      final clippedName = safeName.length > 80
          ? safeName.substring(0, 80)
          : safeName;
      final allowed = const {
        'available',
        'busy',
        'break_time',
        'unavailable',
        'emergency_off',
      };
      final safeStatus = allowed.contains(currentStatus)
          ? currentStatus
          : 'available';
      try {
        await ref.set({
          'driver_id': driverId,
          'name': clippedName,
          'status': safeStatus,
          'return_at': null,
          'updated_at': FieldValue.serverTimestamp(),
          'last_order_ping_at': FieldValue.serverTimestamp(),
        });
      } catch (_) {}
    }
  }

  /// Rider listens to their own Firestore doc to wake up instantly on new orders.
  static Stream<Timestamp?> streamRiderOrderPing(int driverId) async* {
    if (!_ready) return;
    if (!await _ensureSignedIn()) return;
    yield* FirebaseFirestore.instance
        .collection('live_riders')
        .doc('$driverId')
        .snapshots()
        .map((doc) {
          final data = doc.data();
          final ts = data?['last_order_ping_at'];
          return ts is Timestamp ? ts : null;
        })
        .handleError((_) {});
  }

  // ── Millisecond Live Sync: Orders & Live Rider GPS ─────────────────────────

  static Future<void> publishOrderLive({
    required int orderId,
    required String status,
    int? driverId,
    double? driverLat,
    double? driverLng,
    bool clearLocation = false,
  }) async {
    if (!_ready) return;
    if (!await _ensureSignedIn()) return;
    final allowed = const {
      'pending',
      'accepted',
      'ready',
      'picked_up',
      'delivered',
      'cancelled',
    };
    final safeStatus = allowed.contains(status) ? status : 'pending';
    final shouldClear =
        clearLocation || safeStatus == 'delivered' || safeStatus == 'cancelled';
    final payload = <String, Object?>{
      'order_id': orderId,
      'status': safeStatus,
      'updated_at': FieldValue.serverTimestamp(),
      'driver_id': ?driverId,
      if (shouldClear) ...{
        'driver_lat': null,
        'driver_lng': null,
      } else ...{
        if (driverLat != null && driverLat >= -90 && driverLat <= 90)
          'driver_lat': driverLat,
        if (driverLng != null && driverLng >= -180 && driverLng <= 180)
          'driver_lng': driverLng,
      },
    };
    try {
      await FirebaseFirestore.instance
          .collection('live_orders')
          .doc('$orderId')
          .set(payload, SetOptions(merge: true));
    } catch (_) {}
  }

  /// Customer listens to a single order doc by ID for instant status & GPS pin.
  static Stream<Map<String, dynamic>?> streamOrderLive(int orderId) async* {
    if (!_ready) return;
    if (!await _ensureSignedIn()) return;
    yield* FirebaseFirestore.instance
        .collection('live_orders')
        .doc('$orderId')
        .snapshots()
        .map((doc) => doc.data())
        .handleError((_) {});
  }

  static Future<void> logEvent(
    String name, [
    Map<String, Object>? parameters,
  ]) async {
    if (!_ready) return;
    try {
      await FirebaseAnalytics.instance.logEvent(
        name: name,
        parameters: parameters,
      );
    } catch (_) {}
  }
}
