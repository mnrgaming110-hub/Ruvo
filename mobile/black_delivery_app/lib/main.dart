import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import 'food_marketplace.dart';
import 'driver_marketplace.dart';
import 'marketplace_device.dart';
import 'ruvo_config.dart';
import 'ruvo_firebase.dart';
import 'ruvo_ring.dart';
import 'ruvo_web_push_stub.dart'
    if (dart.library.js_interop) 'ruvo_web_push.dart';
import 'ruvo_web_session_storage_stub.dart'
    if (dart.library.js_interop) 'ruvo_web_session_storage_web.dart';
import 'ruvo_theme.dart';
import 'seller_driver_access.dart';
import 'whatsapp_guest_order_card.dart';
import 'widgets/ruvo_onboarding_checklist.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  PaintingBinding.instance.imageCache.maximumSize = 250;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 120 << 20;
  await RuvoFirebase.initialize();
  unawaited(RuvoRing.load('driver'));
  unawaited(RuvoRing.load('customer'));
  runApp(const BlackDeliveryApp());
}

// =====================================================
// COLORS
// =====================================================

class AppColors {
  static const orange = Color(0xFFFF6900);
  static const orangeDark = Color(0xFFED4E00);
  static const green = Color(0xFF159B60);
  static const background = Color(0xFFFFFEFC);
  static const text = Color(0xFF202124);
  static const grey = Color(0xFF777777);
  static const white = Colors.white;
}

// =====================================================
// APP
// =====================================================

const int _ruvoAppBuildNumber = 2080;

class BlackDeliveryApp extends StatefulWidget {
  const BlackDeliveryApp({super.key, this.sessionRequest = ruvoRequest});

  final FoodRequest sessionRequest;

  @override
  State<BlackDeliveryApp> createState() => _BlackDeliveryAppState();
}

class _BlackDeliveryAppState extends State<BlackDeliveryApp>
    with WidgetsBindingObserver {
  late var _session = _RuvoSession.restore(widget.sessionRequest);
  final _messengerKey = GlobalKey<ScaffoldMessengerState>();
  DateTime? _lastUpdateCheck;
  int? _notifiedBuild;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_checkForAppUpdate());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_checkForAppUpdate());
    }
  }

  Future<void> _checkForAppUpdate() async {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.android ||
        widget.sessionRequest != ruvoRequest) {
      return;
    }
    final now = DateTime.now();
    if (_lastUpdateCheck != null &&
        now.difference(_lastUpdateCheck!) < const Duration(minutes: 5)) {
      return;
    }
    _lastUpdateCheck = now;
    try {
      final info = await widget.sessionRequest('/api/app/version');
      final latest = info['latest_build'];
      if (latest is! int || latest <= _ruvoAppBuildNumber) return;
      if (_notifiedBuild == latest || !mounted) return;
      _notifiedBuild = latest;
      final urlKey = _dedicatedRole == UserRole.driver
          ? 'driver_apk_url'
          : 'customer_apk_url';
      final rawUrl = (info[urlKey] as String?)?.trim() ?? '';
      final uri = Uri.tryParse(rawUrl);
      _messengerKey.currentState?.showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 12),
          content: const Text('A newer RUVO update is ready.'),
          action: uri != null && uri.scheme == 'https'
              ? SnackBarAction(
                  label: 'Update',
                  onPressed: () {
                    unawaited(
                      launchUrl(uri, mode: LaunchMode.externalApplication),
                    );
                  },
                )
              : null,
        ),
      );
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      scaffoldMessengerKey: _messengerKey,
      title: switch (_dedicatedRole) {
        UserRole.customer => 'RUVO Order',
        UserRole.driver => 'RUVO Rider',
        _ => 'RUVO',
      },
      debugShowCheckedModeBanner: false,
      theme: buildRuvoTheme(),
      home: FutureBuilder<_RuvoSession?>(
        future: _session,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            );
          }
          if (snapshot.hasError) {
            return Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('RUVO could not restore your session.'),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        alignment: WrapAlignment.center,
                        children: [
                          TextButton(
                            onPressed: () => setState(() {
                              _session = _RuvoSession.restore(
                                widget.sessionRequest,
                              );
                            }),
                            child: const Text('Try again'),
                          ),
                          FilledButton(
                            onPressed: () async {
                              await _RuvoSession.clearCorruptedStorage();
                              if (!mounted) return;
                              setState(() {
                                _session = Future.value(null);
                              });
                            },
                            child: const Text('Sign in again'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          }
          return snapshot.data?.home(context) ?? const WelcomeScreen();
        },
      ),
    );
  }
}

// =====================================================
// LOGO
// =====================================================

class BrandLogo extends StatelessWidget {
  final double size;

  const BrandLogo({super.key, this.size = 50});

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.speed_rounded, size: size, color: AppColors.orange),
        const SizedBox(width: 5),
        const Text(
          'RUVO',
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w900,
            color: Colors.black,
          ),
        ),
      ],
    );
  }
}

// =====================================================
// USER ROLE
// =====================================================

enum UserRole { customer, driver, seller }

class _RuvoSession {
  _RuvoSession(
    this.role,
    this.name,
    this._token, {
    this.phone,
    this.email,
    this._refreshToken,
    this._rotationId,
    this._send = ruvoRequest,
  });

  static const _storage = FlutterSecureStorage();
  static String get _key => kIsWeb && _dedicatedRole != null
      ? 'ruvo_web_session_${_dedicatedRole!.name}_v1'
      : 'ruvo_session_v1';
  static const _sessionEnded = RegistrationApiException(
    'Your session ended. Sign in again.',
    statusCode: 401,
  );

  final UserRole role;
  final String name;
  final String? phone;
  final String? email;
  final FoodRequest _send;
  String _token;
  String? _refreshToken;
  String? _rotationId;
  Future<void>? _refreshing;
  bool _signingOut = false;
  bool _closed = false;
  VoidCallback? onExpired;

  static Map<String, dynamic>? _claims(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 3) return null;
      final payload = utf8.decode(
        base64Url.decode(base64Url.normalize(parts[1])),
      );
      final data = jsonDecode(payload);
      if (data is Map<String, dynamic>) return data;
    } on FormatException {
      return null;
    }
    return null;
  }

  static DateTime? _expiresAt(String token) {
    final expiry = _claims(token)?['exp'];
    if (expiry is! int || expiry.abs() > 8640000000000) return null;
    return DateTime.fromMillisecondsSinceEpoch(expiry * 1000, isUtc: true);
  }

  static Future<void> clearCorruptedStorage() async {
    try {
      await _storage.delete(key: _key);
    } catch (_) {}
    if (kIsWeb) webSessionDelete(_key);
  }

  static Future<Map<String, dynamic>?> _readSaved() async {
    String? saved;
    try {
      saved = await _storage.read(key: _key);
    } catch (_) {
      // Do not wipe storage on transient iOS WebKit/IndexedDB errors;
      // fall back to localStorage mirror on Web below.
    }
    if ((saved == null || saved.isEmpty) && kIsWeb) {
      saved = webSessionRead(_key);
    }
    if (saved == null || saved.isEmpty) return null;
    try {
      final data = jsonDecode(saved);
      if (data is Map<String, dynamic>) return data;
    } on FormatException {
      return null;
    }
    return null;
  }

  static Future<_RuvoSession?> restore(FoodRequest send) async {
    final data = await _readSaved();
    if (data case {
      'role': final String role,
      'name': final String name,
      'token': final String token,
    }) {
      final savedRole = UserRole.values.asNameMap()[role];
      if (savedRole == null ||
          (_dedicatedRole != null && savedRole != _dedicatedRole)) {
        return null;
      }
      final refreshToken = data['refresh_token'];
      final rotationId = data['rotation_id'];
      final session = _RuvoSession(
        savedRole,
        name,
        token,
        phone: data['phone'] is String ? data['phone'] as String : null,
        email: data['email'] is String ? data['email'] as String : null,
        refreshToken: refreshToken is String && refreshToken.isNotEmpty
            ? refreshToken
            : null,
        rotationId: rotationId is String ? rotationId : null,
        send: send,
      );
      try {
        await session._ensureAccess();
        return session;
      } on RegistrationApiException catch (error) {
        if (error.statusCode == 401) return null;
        rethrow;
      }
    }
    return null;
  }

  Future<void> save() => _persist(_token, _refreshToken, _rotationId);

  Future<void> _persist(String access, String? refresh, String? rotationId) async {
    final encoded = jsonEncode({
      'role': role.name,
      'name': name,
      'phone': ?phone,
      'email': ?email,
      'token': access,
      'refresh_token': ?refresh,
      'rotation_id': ?rotationId,
    });
    if (kIsWeb) webSessionWrite(_key, encoded);
    try {
      await _storage.write(key: _key, value: encoded);
    } catch (_) {
      if (!kIsWeb) rethrow;
    }
  }

  bool _ownsStoredToken(String? storedToken) {
    if (storedToken == _token) return true;
    if (storedToken == null) return false;
    final localClaims = _claims(_token);
    final storedClaims = _claims(storedToken);
    final sessionId = localClaims?['sid'];
    return sessionId is String &&
        sessionId == storedClaims?['sid'] &&
        localClaims?['sub'] == storedClaims?['sub'];
  }

  Future<bool> _readOtherTabRenewal() async {
    final stored = await _readSaved();
    if (stored
        case {
          'token': final String access,
          'refresh_token': final String refresh,
        }
        when refresh.isNotEmpty && _ownsStoredToken(access)) {
      final pending = stored['rotation_id'];
      if (refresh != _refreshToken) {
        _token = access;
        _refreshToken = refresh;
        _rotationId = pending is String ? pending : null;
        return _expiresAt(access)?.isAfter(DateTime.now()) ?? false;
      }
      if (pending is String) _rotationId ??= pending;
    }
    return false;
  }

  Future<void> _clearSavedIfOwned() async {
    final stored = await _readSaved();
    if (stored?['token'] case final String access
        when _ownsStoredToken(access)) {
      if (kIsWeb) webSessionDelete(_key);
      try {
        await _storage.delete(key: _key);
      } catch (_) {}
    }
  }

  Future<void> _ensureAccess({String? rejectedToken}) async {
    if (_closed || _signingOut) throw _sessionEnded;
    if (rejectedToken != null && rejectedToken != _token) return;

    final expiration = _expiresAt(_token);
    final hasTime = expiration?.isAfter(DateTime.now()) ?? false;
    final nearExpiry =
        _refreshToken != null &&
        !(expiration?.isAfter(
              DateTime.now().add(const Duration(seconds: 60)),
            ) ??
            false);
    if (hasTime && !nearExpiry && rejectedToken == null) return;
    if (_refreshToken == null) {
      await _expire();
      throw _sessionEnded;
    }

    final renewal = _refreshing ??= _rotate().whenComplete(
      () => _refreshing = null,
    );
    try {
      await renewal;
    } on RegistrationApiException catch (error) {
      if (hasTime && rejectedToken == null && error.statusCode != 401) return;
      rethrow;
    }
  }

  Future<void> _rotate() async {
    try {
      if (await _readOtherTabRenewal()) return;
      final random = Random.secure();
      _rotationId ??= List.generate(
        24,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      await save();
      final data = await _send(
        '/api/auth/refresh',
        body: {'refresh_token': _refreshToken, 'rotation_id': _rotationId},
      );
      final newAccess = data['access_token'];
      final newRefresh = data['refresh_token'];
      if (data['role'] != role.name ||
          newAccess is! String ||
          !(_expiresAt(newAccess)?.isAfter(DateTime.now()) ?? false) ||
          newRefresh is! String ||
          newRefresh.isEmpty) {
        throw const RegistrationApiException(
          'RUVO returned an incomplete session.',
        );
      }
      await _persist(newAccess, newRefresh, null);
      _token = newAccess;
      _refreshToken = newRefresh;
      _rotationId = null;
    } on RegistrationApiException catch (error) {
      if (error.statusCode == 409) {
        // The winning tab may still be writing its rotated credentials.
        for (var attempt = 0; attempt < 2; attempt++) {
          if (await _readOtherTabRenewal()) return;
          if (attempt == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 250));
          }
        }
      }
      if (error.statusCode == 401) await _expire();
      rethrow;
    } on Exception {
      throw const RegistrationApiException(
        'RUVO could not save your renewed session.',
      );
    }
  }

  Future<void> _expire() async {
    if (_closed) return;
    _closed = true;
    try {
      await _clearSavedIfOwned();
    } on Exception {
      // The server has already rejected this session. Leave the signed-in UI.
    } finally {
      onExpired?.call();
    }
  }

  Future<Map<String, dynamic>> request(
    String path, {
    Map<String, Object?>? body,
    String? token,
  }) async {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle == AppLifecycleState.hidden ||
        lifecycle == AppLifecycleState.paused ||
        lifecycle == AppLifecycleState.detached) {
      final isLiveLocationUpdate =
          path == '/api/food/driver/location' ||
          (path.startsWith('/api/food/driver/orders/') &&
              path.endsWith('/location'));
      if (isLiveLocationUpdate && !_closed && !_signingOut) {
        return _send(path, body: body, token: _token);
      }
      throw const RegistrationApiException('Return to RUVO to continue.');
    }
    await _ensureAccess();
    if (_closed || _signingOut) throw _sessionEnded;
    final sentToken = _token;
    try {
      return await _send(path, body: body, token: sentToken);
    } on RegistrationApiException catch (error) {
      if (error.statusCode != 401) rethrow;
      await _ensureAccess(rejectedToken: sentToken);
      if (_closed || _signingOut) throw _sessionEnded;
      return _send(path, body: body, token: _token);
    }
  }

  Future<void> signOut() async {
    if (_signingOut || _closed) return;
    _signingOut = true;
    try {
      try {
        await _refreshing;
      } on RegistrationApiException {
        // A completed rotation keeps its latest token available for revocation.
      }
      if (!_closed) await _readOtherTabRenewal();
      final refreshToken = _refreshToken;
      final driverId = role == UserRole.driver ? extractJwtUserId(_token) : null;
      unawaited(RuvoFirebase.clearSession(authToken: _token, request: _send));
      if (kIsWeb) {
        try {
          final pushToken = await disableWebPush();
          if (pushToken.isNotEmpty) {
            await _send(
              '/api/devices/fcm-token/unregister',
              body: {'token': pushToken},
              token: _token,
            );
          }
        } catch (_) {
          // The browser subscription is removed even if the server is offline.
        }
      }
      if (refreshToken != null && !_closed) {
        try {
          await _send(
            '/api/auth/logout',
            body: {'refresh_token': refreshToken},
          );
        } on RegistrationApiException {
          // Always allow local sign-out even when offline or server unreachable.
        }
      }
      // Immediately notify open customer apps so this rider & menu hide in <200ms
      if (driverId != null) {
        unawaited(
          RuvoFirebase.publishRiderAvailability(
            driverId: driverId,
            name: name,
            status: 'unavailable',
          ),
        );
      }
      await _clearSavedIfOwned();
      _closed = true;
    } finally {
      _signingOut = false;
    }
  }

  Widget home(BuildContext context) => _SessionHome(session: this);
}

class _SessionHome extends StatefulWidget {
  const _SessionHome({required this.session});

  final _RuvoSession session;

  @override
  State<_SessionHome> createState() => _SessionHomeState();
}

class _SessionHomeState extends State<_SessionHome>
    with WidgetsBindingObserver {
  _RuvoSession get session => widget.session;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    session.onExpired = _goToWelcome;
    if (kIsWeb && _dedicatedRole != null && session.role != UserRole.seller) {
      unawaited(_restoreWebPush());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    session.onExpired = null;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_resume());
  }

  Future<void> _resume() async {
    try {
      await session._ensureAccess();
      if (mounted &&
          session.role != UserRole.seller &&
          RuvoFirebase.needsTokenSync) {
        unawaited(RuvoFirebase.registerSession(
          role: session.role.name,
          authToken: session._token,
          request: session.request,
        ));
      }
    } on RegistrationApiException {
      // Retain the session for a retry when the network is available.
    }
  }

  void _goToWelcome() {
    if (!mounted || _leaving) return;
    _leaving = true;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute<void>(builder: (_) => const WelcomeScreen()),
      (_) => false,
    );
  }

  Future<void> _signOut() async {
    try {
      await session.signOut();
      if (session._closed) _goToWelcome();
    } on Exception {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(behavior: SnackBarBehavior.floating, duration: Duration(seconds: 2), content: Text('RUVO could not sign out. Try again.')),
        );
      }
    }
  }

  bool _webPushEnabled = false;
  bool _updatingWebPush = false;

  Future<void> _restoreWebPush() async {
    try {
      final token = await currentWebPush();
      if (token.isEmpty || !mounted || _updatingWebPush) return;
      await session.request(
        '/api/devices/fcm-token',
        body: {'token': token, 'platform': 'web', 'role': session.role.name},
      );
      if (mounted && !_updatingWebPush) {
        setState(() => _webPushEnabled = true);
      }
    } catch (_) {
      // The user can retry from Enable alerts.
    }
  }


  Future<void> _toggleWebPush() async {
    if (_updatingWebPush) return;
    final enable = !_webPushEnabled;
    setState(() => _updatingWebPush = true);
    try {
      final token = await (enable ? enableWebPush() : disableWebPush());
      if (token.isNotEmpty) {
        await session.request(
          enable ? '/api/devices/fcm-token' : '/api/devices/fcm-token/unregister',
          body: {
            'token': token,
            if (enable) 'platform': 'web',
            if (enable) 'role': session.role.name,
          },
        );
      }
      if (mounted) setState(() => _webPushEnabled = enable && token.isNotEmpty);
    } catch (error) {
      if (!mounted) return;
      final detail = error.toString();
      final message = detail.contains('HOME_SCREEN')
          ? 'In Safari, use Share → Add to Home Screen, then open RUVO there.'
          : detail.contains('NOT_READY')
          ? 'Alerts are still getting ready. Try again in a moment.'
          : 'Notifications are blocked in browser settings—tap the site lock icon to allow alerts.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text(message)),
      );
    } finally {
      if (mounted) setState(() => _updatingWebPush = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final home = _roleHome(context);
    if (!kIsWeb || _dedicatedRole == null || session.role == UserRole.seller) {
      return home;
    }
    return Column(
      children: [
        Material(
          child: SafeArea(
            bottom: false,
            child: Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _updatingWebPush ? null : _toggleWebPush,
                icon: Icon(_webPushEnabled
                    ? Icons.notifications_active_outlined
                    : Icons.notifications_outlined),
                label: Text(_webPushEnabled ? 'Turn off alerts' : 'Enable alerts'),
              ),
            ),
          ),
        ),
        Expanded(child: home),
      ],
    );
  }

  Widget _roleHome(BuildContext context) => switch (session.role) {
    UserRole.driver => DriverDashboard(
      driverName: session.name,
      driverPhone: session.phone,
      driverEmail: session.email,
      token: session._token,
      request: session.request,
      onSignOut: _signOut,
    ),
    UserRole.seller => FoodSellerScreen(
      token: session._token,
      request: session.request,
      pickPhoto: pickDishPhoto,
      resolvePhotoPath: ruvoPhotoUrl,
      onManageDrivers: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SellerDriverAccessScreen(
            token: session._token,
            request: session.request,
          ),
        ),
      ),
      onSignOut: _signOut,
    ),
    UserRole.customer => FoodBuyerScreen(
      deliveryStorageKey: switch (_RuvoSession._claims(
        session._token,
      )?['sub']) {
        final String account => 'ruvo_delivery_$account',
        final int account => 'ruvo_delivery_$account',
        _ => null,
      },
      customerName: session.name,
      customerPhone: session.phone,
      customerEmail: session.email,
      token: session._token,
      request: session.request,
      locate: locateForFoodOrder,
      pickLocation: pickFoodLocation,
      resolvePhotoPath: ruvoPhotoUrl,
      initialDriverId: kIsWeb
          ? int.tryParse(
              Uri.base.queryParameters['driver_id'] ??
                  Uri.base.queryParameters['rider'] ??
                  '',
            )
          : null,
      onSignOut: _signOut,
    ),
  };
}

// =====================================================
// WELCOME SCREEN
// =====================================================

final _dedicatedRole = switch (appFlavor) {
  'customer' => UserRole.customer,
  'driver' => UserRole.driver,
  _ when kIsWeb => switch (Uri.base.path) {
    '/app/order' || '/app/order/' => UserRole.customer,
    '/app/rider' || '/app/rider/' => UserRole.driver,
    _ => null,
  },
  _ => null,
};

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});

  void openRegistration(BuildContext context, UserRole role) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => RegistrationScreen(role: role)),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_dedicatedRole case final role?) {
      if (role == UserRole.customer) {
        final sharedRiderId = kIsWeb
            ? int.tryParse(
                Uri.base.queryParameters['driver_id'] ??
                    Uri.base.queryParameters['rider'] ??
                    '',
              )
            : null;
        return FoodBuyerScreen(
          token: '',
          request: ruvoRequest,
          locate: locateForFoodOrder,
          pickLocation: pickFoodLocation,
          resolvePhotoPath: ruvoPhotoUrl,
          lockedDriverId: sharedRiderId,
          onSignInRequested: () => openRegistration(context, UserRole.customer),
        );
      }
      return RegistrationScreen(role: role);
    }
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              padding: const EdgeInsets.all(18),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: constraints.maxHeight - 36,
                ),
                child: Column(
                  children: [
                    const SizedBox(height: 12),

                    const BrandLogo(),

                    const SizedBox(height: 24),

                    const Text(
                      'Your Everyday\nDelivery Partner',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 32,
                        height: 1.12,
                        fontWeight: FontWeight.w900,
                        fontStyle: FontStyle.italic,
                        color: Colors.black,
                      ),
                    ),

                    const SizedBox(height: 12),

                    const Text(
                      'Food • Parcels • Groceries • More',
                      style: TextStyle(fontSize: 15, color: AppColors.grey),
                    ),

                    const SizedBox(height: 20),

                    const DeliveryArtwork(),

                    const SizedBox(height: 20),

                    const Row(
                      children: [
                        CategoryTile(
                          icon: Icons.restaurant,
                          label: 'Food',
                          color: Color(0xFFFF8500),
                        ),
                        CategoryTile(
                          icon: Icons.inventory_2,
                          label: 'Parcel',
                          color: Color(0xFF20A46B),
                        ),
                        CategoryTile(
                          icon: Icons.shopping_basket,
                          label: 'Groceries',
                          color: Color(0xFFE94C4C),
                        ),
                        CategoryTile(
                          icon: Icons.medical_services,
                          label: 'Pharmacy',
                          color: Color(0xFF9944C7),
                        ),
                      ],
                    ),

                    const SizedBox(height: 22),

                    SizedBox(
                      width: double.infinity,
                      height: 85,
                      child: FilledButton(
                        onPressed: () =>
                            openRegistration(context, UserRole.customer),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.orange,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                        child: const Row(
                          children: [
                            Icon(Icons.shopping_bag, size: 32),
                            SizedBox(width: 15),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Order Now',
                                    style: TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                  Text('Get what you need'),
                                ],
                              ),
                            ),
                            Icon(Icons.arrow_forward, size: 30),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 14),

                    SizedBox(
                      width: double.infinity,
                      height: 82,
                      child: OutlinedButton(
                        onPressed: () =>
                            openRegistration(context, UserRole.driver),
                        style: OutlinedButton.styleFrom(
                          backgroundColor: const Color(0xFFF4FFF8),
                          foregroundColor: AppColors.green,
                          side: const BorderSide(color: Color(0xFFB9EAD1)),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                        child: const Row(
                          children: [
                            Icon(Icons.delivery_dining, size: 42),
                            SizedBox(width: 15),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Become a Rider',
                                    style: TextStyle(
                                      color: Colors.black,
                                      fontSize: 19,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                  Text(
                                    'Deliver & Earn',
                                    style: TextStyle(color: AppColors.grey),
                                  ),
                                ],
                              ),
                            ),
                            Icon(Icons.arrow_forward, size: 30),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: () =>
                            openRegistration(context, UserRole.seller),
                        icon: const Icon(Icons.storefront),
                        label: const Text('Sell on RUVO'),
                      ),
                    ),
                    const SizedBox(height: 25),

                    const Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        FeatureItem(icon: Icons.verified_user, label: 'Secure'),
                        FeatureItem(icon: Icons.bolt, label: 'Fast'),
                        FeatureItem(
                          icon: Icons.headset_mic,
                          label: '24/7 Support',
                        ),
                        FeatureItem(icon: Icons.sell, label: 'Best Prices'),
                      ],
                    ),

                    const SizedBox(height: 20),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

// =====================================================
// DELIVERY ARTWORK
// =====================================================

class DeliveryArtwork extends StatelessWidget {
  const DeliveryArtwork({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 250,
      width: double.infinity,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(23),
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFDDF3FF), Color(0xFFF1FAFF), Color(0xFFDDF0D5)],
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            height: 65,
            child: Container(
              decoration: const BoxDecoration(
                color: Color(0xFF626E76),
                borderRadius: BorderRadius.vertical(top: Radius.circular(70)),
              ),
            ),
          ),

          const Positioned(
            top: 12,
            right: 12,
            child: Icon(Icons.location_on, color: AppColors.orange, size: 30),
          ),

          Positioned(
            bottom: 20,
            left: 0,
            right: 0,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Container(
                  width: 115,
                  height: 85,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFFFF8A20), Color(0xFFE94E00)],
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.flash_on, color: Colors.white, size: 22),
                      Text(
                        'RUVO',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          fontSize: 20,
                        ),
                      ),
                    ],
                  ),
                ),

                const Icon(
                  Icons.delivery_dining,
                  size: 130,
                  color: Color(0xFF263746),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// =====================================================
// CATEGORY
// =====================================================

class CategoryTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;

  const CategoryTile({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          children: [
            Icon(icon, color: color, size: 27),
            const SizedBox(height: 7),
            FittedBox(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// =====================================================
// FEATURES
// =====================================================

class FeatureItem extends StatelessWidget {
  final IconData icon;
  final String label;

  const FeatureItem({super.key, required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Icon(icon, color: AppColors.orange, size: 26),
        const SizedBox(height: 6),
        Text(
          label,
          style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold),
        ),
      ],
    );
  }
}

// =====================================================
// REGISTRATION
// =====================================================

class RegistrationScreen extends StatefulWidget {
  final UserRole role;
  final Future<({int resendAfter, String channel})> Function(
    String name,
    String email,
    String phone,
    UserRole role, {
    String mode,
  })? requestEmailCode;

  const RegistrationScreen({
    super.key,
    required this.role,
    this.requestEmailCode,
  });

  @override
  State<RegistrationScreen> createState() => _RegistrationScreenState();
}

class _RegistrationScreenState extends State<RegistrationScreen> {
  final nameController = TextEditingController();
  final emailController = TextEditingController();
  final phoneController = TextEditingController();

  final formKey = GlobalKey<FormState>();

  bool get isDriver => widget.role == UserRole.driver;
  bool sendingCode = false;
  bool _isLoginMode = false; // false = Sign Up (new), true = Sign In (existing)
  String? _formError;
  Timer? _cooldownTimer;
  int _cooldownSeconds = 0;
  bool _rateLimitLocked = false;
  String _cooldownTarget = '';

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    nameController.dispose();
    emailController.dispose();
    phoneController.dispose();
    super.dispose();
  }

  void _startCooldown(int seconds, {bool locked = false, String target = ''}) {
    _cooldownTimer?.cancel();
    if (seconds <= 0) {
      setState(() {
        _cooldownSeconds = 0;
        _rateLimitLocked = false;
      });
      return;
    }
    setState(() {
      _cooldownSeconds = seconds;
      _rateLimitLocked = locked;
      _cooldownTarget = target;
    });
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_cooldownSeconds <= 1) {
        timer.cancel();
        setState(() {
          _cooldownSeconds = 0;
          _rateLimitLocked = false;
        });
      } else {
        setState(() => _cooldownSeconds -= 1);
      }
    });
  }

  void _handleRecipientEdited() {
    if (_cooldownSeconds > 0 && !_rateLimitLocked) {
      final current =
          '${phoneController.text.trim()}|${emailController.text.trim().toLowerCase()}';
      if (current != _cooldownTarget) {
        _cooldownTimer?.cancel();
        setState(() => _cooldownSeconds = 0);
      }
    }
  }

  String? _normalizeSriLankaPhone(String raw) {
    var p = raw.replaceAll(RegExp(r'[\s\-()]'), '');
    if (p.startsWith('+94')) p = p.substring(1);
    if (p.startsWith('0')) p = '94${p.substring(1)}';
    if (p.length == 9 && p.startsWith('7')) p = '94$p';
    return RegExp(r'^947[0-9]{8}$').hasMatch(p) ? p : null;
  }

  Future<void> continueRegistration() async {
    if (sendingCode || _cooldownSeconds > 0 || !formKey.currentState!.validate()) {
      return;
    }
    final name = _isLoginMode ? '' : nameController.text.trim();
    final email = emailController.text.trim().toLowerCase();
    final phone = _normalizeSriLankaPhone(phoneController.text.trim());
    if (phone == null) return;
    setState(() {
      sendingCode = true;
      _formError = null;
    });
    try {
      final requester = widget.requestEmailCode ?? requestEmailRegistrationCode;
      final challenge = await requester(
        name,
        email,
        phone,
        widget.role,
        mode: _isLoginMode ? 'login' : 'signup',
      );
      if (!mounted) return;
      _startCooldown(
        challenge.resendAfter,
        locked: false,
        target: '${phoneController.text.trim()}|$email',
      );
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => RegistrationCodeScreen(
            name: name,
            email: email,
            phone: phone,
            role: widget.role,
            resendAfter: challenge.resendAfter,
            channel: challenge.channel,
            mode: _isLoginMode ? 'login' : 'signup',
            requestEmailCode: widget.requestEmailCode,
          ),
        ),
      );
    } on RegistrationApiException catch (error) {
      if (!mounted) return;
      if (error.statusCode == 429 || error.retryAfterSeconds != null) {
        _startCooldown(error.retryAfterSeconds ?? 30, locked: true);
      }
      setState(() => _formError = error.message);
    } finally {
      if (mounted) setState(() => sendingCode = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dedicated = _dedicatedRole == widget.role;
    const obsidian = Color(0xFF111115);
    final glassFill = Colors.white.withValues(alpha: 0.07);
    final glassBorder = Colors.white.withValues(alpha: 0.14);

    InputDecoration darkField({
      required String hint,
      Widget? prefix,
      bool highlight = false,
    }) {
      return InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(
          color: Colors.white.withValues(alpha: 0.45),
          fontSize: 14,
          fontWeight: FontWeight.w500,
        ),
        prefixIcon: prefix,
        filled: true,
        fillColor: glassFill,
        counterText: '',
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 16,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide(
            color: highlight
                ? RuvoColors.orange.withValues(alpha: 0.65)
                : glassBorder,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: const BorderSide(color: RuvoColors.orange, width: 1.6),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: const BorderSide(color: Colors.redAccent),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: const BorderSide(color: Colors.redAccent, width: 1.6),
        ),
        errorStyle: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 12),
      );
    }

    final headline = dedicated
        ? (isDriver ? 'Ride smart. Deliver fast.' : 'Food delivered fast.')
        : switch (widget.role) {
            UserRole.driver => 'Become a rider',
            UserRole.seller => 'Open your seller account',
            UserRole.customer => 'Create your account',
          };

    return Scaffold(
      backgroundColor: obsidian,
      resizeToAvoidBottomInset: true,
      appBar: dedicated
          ? null
          : AppBar(
              backgroundColor: obsidian,
              foregroundColor: Colors.white,
              elevation: 0,
              title: const Text(
                'RUVO.',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                ),
              ),
            ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final heroHeight = constraints.maxHeight < 700 ? 184.0 : 232.0;
            final bottomExtra = kIsWeb ? 28.0 : 20.0;
            return SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: Form(
                  key: formKey,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Full-bleed edge-to-edge food / rider photography hero
                          SizedBox(
                            height: heroHeight,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                Image.asset(
                                  isDriver
                                      ? 'assets/ruvo_rider_hero.jpg'
                                      : 'assets/ruvo_order_hero.jpg',
                                  fit: BoxFit.cover,
                                  excludeFromSemantics: true,
                                ),
                                DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      stops: const [0.0, 0.45, 1.0],
                                      colors: [
                                        obsidian.withValues(alpha: 0.48),
                                        obsidian.withValues(alpha: 0.10),
                                        obsidian,
                                      ],
                                    ),
                                  ),
                                ),
                                Positioned(
                                  top: MediaQuery.of(context).padding.top + 14,
                                  left: 20,
                                  right: 20,
                                  child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      const Text.rich(
                                        TextSpan(
                                          children: [
                                            TextSpan(
                                              text: 'RUVO',
                                              style: TextStyle(
                                                fontFamily: ruvoFontFamily,
                                                color: Colors.white,
                                                fontSize: 24,
                                                fontWeight: FontWeight.w900,
                                                letterSpacing: -0.6,
                                              ),
                                            ),
                                            TextSpan(
                                              text: '.',
                                              style: TextStyle(
                                                fontFamily: ruvoFontFamily,
                                                color: RuvoColors.orange,
                                                fontSize: 24,
                                                fontWeight: FontWeight.w900,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 6,
                                        ),
                                        decoration: BoxDecoration(
                                          color:
                                              obsidian.withValues(alpha: 0.68),
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          border: Border.all(
                                            color: Colors.white.withValues(
                                              alpha: 0.16,
                                            ),
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              isDriver
                                                  ? Icons.two_wheeler_rounded
                                                  : Icons.restaurant_rounded,
                                              size: 14,
                                              color: RuvoColors.orange,
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              isDriver ? 'Rider' : 'Order',
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Positioned(
                                  left: 20,
                                  right: 20,
                                  bottom: 12,
                                  child: Text(
                                    headline,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 26,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: -0.6,
                                      height: 1.12,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          // Obsidian dark form inputs
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // Dark glass Sign In / Sign Up segmented pill
                                Container(
                                  padding: const EdgeInsets.all(4),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.05),
                                    borderRadius: BorderRadius.circular(18),
                                    border: Border.all(color: glassBorder),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: GestureDetector(
                                          onTap: sendingCode
                                              ? null
                                              : () => setState(() {
                                                  _isLoginMode = true;
                                                  _formError = null;
                                                }),
                                          child: AnimatedContainer(
                                            duration: const Duration(
                                              milliseconds: 180,
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              vertical: 11,
                                            ),
                                            decoration: BoxDecoration(
                                              color: _isLoginMode
                                                  ? RuvoColors.orange
                                                  : Colors.transparent,
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                            ),
                                            alignment: Alignment.center,
                                            child: Text(
                                              'Sign In',
                                              style: TextStyle(
                                                color: _isLoginMode
                                                    ? Colors.white
                                                    : Colors.white.withValues(
                                                        alpha: 0.6,
                                                      ),
                                                fontWeight: FontWeight.w800,
                                                fontSize: 13,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        child: GestureDetector(
                                          onTap: sendingCode
                                              ? null
                                              : () => setState(() {
                                                  _isLoginMode = false;
                                                  _formError = null;
                                                }),
                                          child: AnimatedContainer(
                                            duration: const Duration(
                                              milliseconds: 180,
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              vertical: 11,
                                            ),
                                            decoration: BoxDecoration(
                                              color: !_isLoginMode
                                                  ? RuvoColors.orange
                                                  : Colors.transparent,
                                              borderRadius:
                                                  BorderRadius.circular(14),
                                            ),
                                            alignment: Alignment.center,
                                            child: Text(
                                              'Sign Up',
                                              style: TextStyle(
                                                color: !_isLoginMode
                                                    ? Colors.white
                                                    : Colors.white.withValues(
                                                        alpha: 0.6,
                                                      ),
                                                fontWeight: FontWeight.w800,
                                                fontSize: 13,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (_formError != null) ...[
                                  const SizedBox(height: 12),
                                  Container(
                                    padding: const EdgeInsets.all(11),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF3F1518),
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: Colors.redAccent.withValues(
                                          alpha: 0.45,
                                        ),
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        const Icon(
                                          Icons.error_outline,
                                          color: Color(0xFFFCA5A5),
                                          size: 18,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            _formError!,
                                            style: const TextStyle(
                                              color: Color(0xFFFECACA),
                                              fontWeight: FontWeight.w700,
                                              fontSize: 12,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                if (!_isLoginMode) ...[
                                  const SizedBox(height: 14),
                                  TextFormField(
                                    controller: nameController,
                                    textCapitalization:
                                        TextCapitalization.words,
                                    autofillHints: const [AutofillHints.name],
                                    textInputAction: TextInputAction.next,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14,
                                    ),
                                    decoration: darkField(hint: 'Full name'),
                                    validator: (value) {
                                      if (!_isLoginMode &&
                                          (value == null ||
                                              value.trim().length < 3)) {
                                        return 'Enter your full name';
                                      }
                                      return null;
                                    },
                                  ),
                                ],
                                const SizedBox(height: 14),
                                TextFormField(
                                  controller: phoneController,
                                  keyboardType: TextInputType.phone,
                                  autofillHints: const [
                                    AutofillHints.telephoneNumber,
                                  ],
                                  textInputAction: TextInputAction.next,
                                  maxLength: 15,
                                  onChanged: (_) => _handleRecipientEdited(),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14,
                                  ),
                                  inputFormatters: [
                                    FilteringTextInputFormatter.allow(
                                      RegExp(r'[0-9+\s\-]'),
                                    ),
                                  ],
                                  decoration: darkField(
                                    hint: '77 123 4567',
                                    prefix: const Padding(
                                      padding: EdgeInsets.only(
                                        left: 16,
                                        right: 10,
                                      ),
                                      child: Center(
                                        widthFactor: 1,
                                        child: Text(
                                          '+94',
                                          style: TextStyle(
                                            color: Color(0xFFFF8A3D),
                                            fontWeight: FontWeight.w900,
                                            fontSize: 14,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  validator: (value) {
                                    if (_normalizeSriLankaPhone(
                                          value?.trim() ?? '',
                                        ) ==
                                        null) {
                                      return 'Enter a valid Sri Lankan mobile number';
                                    }
                                    return null;
                                  },
                                ),
                                const SizedBox(height: 14),
                                TextFormField(
                                  controller: emailController,
                                  keyboardType: TextInputType.emailAddress,
                                  autofillHints: const [AutofillHints.email],
                                  textInputAction: TextInputAction.done,
                                  onChanged: (_) => _handleRecipientEdited(),
                                  onFieldSubmitted: (_) =>
                                      continueRegistration(),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 14,
                                  ),
                                  decoration: darkField(
                                    hint: 'Any Gmail for 6-digit OTP',
                                    highlight: true,
                                  ),
                                  validator: (value) {
                                    final email = value?.trim() ?? '';
                                    if (!email.contains('@') ||
                                        !email.contains('.') ||
                                        email.contains(' ')) {
                                      return 'Enter a valid email address';
                                    }
                                    return null;
                                  },
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      Padding(
                        padding: EdgeInsets.fromLTRB(20, 20, 20, bottomExtra),
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(18),
                            boxShadow: [
                              BoxShadow(
                                color: RuvoColors.orange.withValues(
                                  alpha: 0.36,
                                ),
                                blurRadius: 22,
                                offset: const Offset(0, 8),
                              ),
                            ],
                          ),
                          child: SizedBox(
                            width: double.infinity,
                            height: 54,
                            child: FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: RuvoColors.orange,
                                foregroundColor: Colors.white,
                                disabledBackgroundColor:
                                    RuvoColors.orange.withValues(alpha: 0.42),
                                disabledForegroundColor:
                                    Colors.white.withValues(alpha: 0.78),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(18),
                                ),
                              ),
                              onPressed: (sendingCode || _cooldownSeconds > 0)
                                  ? null
                                  : continueRegistration,
                              child: Text(
                                sendingCode
                                    ? 'Sending OTP…'
                                    : _cooldownSeconds > 0
                                    ? 'Resend OTP in ${_cooldownSeconds}s'
                                    : (_isLoginMode
                                          ? 'Send OTP & Sign In →'
                                          : 'Send OTP & Create Account →'),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w900,
                                  fontSize: 15,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

// =====================================================
// DRIVER AVAILABILITY STATES
// =====================================================

enum DriverStatus { available, unavailable, breakTime, busy }

// =====================================================
// AVAILABILITY CONTROLLER
// =====================================================

class RegistrationApiException implements Exception {
  final String message;
  final int? statusCode;
  final int? retryAfterSeconds;

  const RegistrationApiException(
    this.message, {
    this.statusCode,
    this.retryAfterSeconds,
  });

  @override
  String toString() => message;
}

const _defaultRuvoApiUrl = kRuvoDefaultApiBaseUrl;

String ruvoPhotoUrl(String path) {
  if (kIsWeb && path.startsWith('https://')) {
    final apiOrigin = ruvoUri('/').origin;
    final parsed = Uri.tryParse(path);
    if (parsed != null && parsed.origin != apiOrigin) {
      return ruvoUri('/api/food/photo')
          .replace(queryParameters: {'url': path})
          .toString();
    }
  }
  return ruvoUri(path).toString();
}

Uri ruvoUri(String path) {
  if (path.startsWith('https://') ||
      path.startsWith('http://') ||
      path.startsWith('data:')) {
    return Uri.parse(path);
  }
  const apiBaseUrl = String.fromEnvironment('API_BASE_URL');
  const legacyApiUrl = String.fromEnvironment('RUVO_API_URL');
  final configuredUrl = apiBaseUrl.isNotEmpty ? apiBaseUrl : legacyApiUrl;
  final localWeb =
      kIsWeb && (Uri.base.host == 'localhost' || Uri.base.host == '127.0.0.1');
  final baseUrl = kIsWeb && Uri.base.path.startsWith('/app/')
      ? Uri.base.origin
      : configuredUrl.isNotEmpty
      ? configuredUrl
      : localWeb
      ? 'http://${Uri.base.host}:8000'
      : _defaultRuvoApiUrl;
  return Uri.parse('${baseUrl.replaceFirst(RegExp(r'/+$'), '')}$path');
}

/// Persistent HTTP client — reuses TCP + TLS connections across requests,
/// eliminating 160–500ms TLS handshake overhead on every API call.
final http.Client _ruvoHttpClient = http.Client();

Future<Map<String, dynamic>> ruvoRequest(
  String path, {
  Map<String, Object?>? body,
  String? token,
  String failureMessage =
      'RUVO could not complete the request. Try again shortly.',
}) async {
  final isGet = body == null;
  final maxAttempts = isGet ? 2 : 1;
  for (var attempt = 1; attempt <= maxAttempts; attempt++) {
    try {
      final uri = ruvoUri(path);
      final headers = {
        if (!kIsWeb) 'Accept-Encoding': 'gzip',
        if (body != null) 'Content-Type': 'application/json',
        if (token != null) 'Authorization': 'Bearer $token',
      };
      final request = isGet
          ? _ruvoHttpClient.get(uri, headers: headers)
          : _ruvoHttpClient.post(
              uri,
              headers: headers,
              body: jsonEncode(body),
            );
      final requestTimeout = path == '/api/food/driver/menu/scan'
          ? const Duration(seconds: 60)
          : const Duration(seconds: 20);
      final response = await request.timeout(requestTimeout);
      final rawBody = response.body.trim();
      final looksHtml =
          rawBody.isEmpty ||
          rawBody.startsWith('<!DOCTYPE') ||
          rawBody.startsWith('<!doctype') ||
          rawBody.startsWith('<html');

      if (looksHtml) {
        final transient =
            response.statusCode == 502 ||
            response.statusCode == 503 ||
            response.statusCode == 504;
        if (transient && attempt < maxAttempts) {
          await Future<void>.delayed(const Duration(milliseconds: 700));
          continue;
        }
        final err = RegistrationApiException(
          transient
              ? 'RUVO server is restarting or busy (HTTP ${response.statusCode}). Please try again in a few seconds.'
              : 'RUVO server returned an invalid response (HTTP ${response.statusCode}).',
          statusCode: response.statusCode,
        );
        RuvoFirebase.recordNonFatal(
          err,
          reason: 'Non-JSON HTTP ${response.statusCode} on $path',
        );
        throw err;
      }

      final data = jsonDecode(rawBody);
      if (data is Map<String, dynamic>) {
        if (response.statusCode == 200 && data['success'] == true) return data;
        final rawDetail = data['detail'];
        String message = failureMessage;
        if (rawDetail is String && rawDetail.isNotEmpty) {
          message = rawDetail;
        } else if (rawDetail is List && rawDetail.isNotEmpty) {
          final first = rawDetail.first;
          if (first is Map && first['msg'] is String) {
            message = first['msg'] as String;
          }
        }
        final rawRetry = data['retry_after_seconds'];
        final headerRetry = int.tryParse(response.headers['retry-after'] ?? '');
        final retryAfter = rawRetry is num && rawRetry > 0
            ? rawRetry.ceil()
            : (headerRetry != null && headerRetry > 0 ? headerRetry : null);
        if (response.statusCode == 429 &&
            retryAfter != null &&
            !RegExp(r'\d+\s*s').hasMatch(message)) {
          message = 'Too many requests. Please wait ${retryAfter}s and try again.';
        }
        final transient =
            response.statusCode == 502 ||
            response.statusCode == 503 ||
            response.statusCode == 504;
        if (transient && attempt < maxAttempts) {
          await Future<void>.delayed(const Duration(milliseconds: 700));
          continue;
        }
        final err = RegistrationApiException(
          message,
          statusCode: response.statusCode,
          retryAfterSeconds: retryAfter,
        );
        if (response.statusCode >= 500) {
          RuvoFirebase.recordNonFatal(
            err,
            reason: 'HTTP ${response.statusCode} on $path',
          );
        }
        throw err;
      }
      if (response.statusCode == 401 || response.statusCode < 500) {
        throw RegistrationApiException(
          failureMessage,
          statusCode: response.statusCode,
        );
      }
    } on RegistrationApiException {
      rethrow;
    } on TimeoutException {
      if (attempt < maxAttempts) {
        await Future<void>.delayed(const Duration(milliseconds: 700));
        continue;
      }
      throw const RegistrationApiException(
        'RUVO took too long to respond. Try again.',
      );
    } on http.ClientException {
      if (attempt < maxAttempts) {
        await Future<void>.delayed(const Duration(milliseconds: 700));
        continue;
      }
      throw const RegistrationApiException(
        'Cannot reach the RUVO server. Check your internet and try again.',
      );
    } on FormatException catch (e) {
      RuvoFirebase.recordNonFatal(e, reason: 'JSON FormatException on $path');
      throw const RegistrationApiException(
        'RUVO server is updating or returned invalid data. Try again shortly.',
      );
    }
  }
  throw RegistrationApiException(failureMessage);
}

Future<Map<String, dynamic>> postRegistration(
  String action,
  Map<String, String> body,
) => ruvoRequest(
  '/api/auth/$action',
  body: body,
  failureMessage: 'RUVO could not complete verification. Try again shortly.',
);

Future<({int resendAfter, String channel})> requestEmailRegistrationCode(
  String name,
  String email,
  String phone,
  UserRole role, {
  String mode = 'auto',
}) async {
  final response = await postRegistration('request-email-otp', {
    'full_name': name,
    'email': email,
    'phone': phone,
    'role': role.name,
    'mode': mode,
  });
  final delay = response['resend_after_seconds'];
  final channel = response['channel'];
  return (
    resendAfter: delay is int && delay > 0 ? delay : 90,
    channel: channel is String && channel.isNotEmpty ? channel : 'email',
  );
}

Future<({int resendAfter, String channel})> requestRegistrationCode(
  String name,
  String phone,
  UserRole role,
) async {
  final response = await postRegistration('request-otp', {
    'full_name': name,
    'phone': phone,
    'role': role.name,
  });
  final delay = response['resend_after_seconds'];
  final channel = response['channel'];
  return (
    resendAfter: delay is int && delay > 0 ? delay : 90,
    channel: channel is String && channel.isNotEmpty ? channel : 'whatsapp',
  );
}

class CustomerDashboard extends StatefulWidget {
  const CustomerDashboard({
    super.key,
    required this.name,
    required this.token,
    this.request = ruvoRequest,
  });

  final String name;
  final String token;
  final FoodRequest request;

  @override
  State<CustomerDashboard> createState() => _CustomerDashboardState();
}

class _CustomerDashboardState extends State<CustomerDashboard> {
  late Future<List<Map<String, dynamic>>> deliveries = loadDeliveries();

  Future<List<Map<String, dynamic>>> loadDeliveries() async {
    final response = await widget.request(
      '/api/deliveries/my',
      token: widget.token,
    );
    return (response['requests'] as List).cast<Map<String, dynamic>>();
  }

  void refresh() => setState(() {
    deliveries = loadDeliveries();
  });

  Future<void> startDelivery() async {
    final created = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            DeliveryForm(token: widget.token, request: widget.request),
      ),
    );
    if (mounted && created == true) refresh();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('RUVO'),
        actions: [
          IconButton(
            tooltip: 'Refresh deliveries',
            onPressed: refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            'Welcome, ${widget.name}',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: startDelivery,
            icon: const Icon(Icons.delivery_dining),
            label: const Text('Start a delivery'),
          ),
          const SizedBox(height: 24),
          Text('My deliveries', style: Theme.of(context).textTheme.titleLarge),
          FutureBuilder<List<Map<String, dynamic>>>(
            future: deliveries,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              if (snapshot.hasError) {
                return TextButton(
                  onPressed: refresh,
                  child: const Text('Could not load deliveries. Try again'),
                );
              }
              final requests = snapshot.data ?? [];
              if (requests.isEmpty) return const Text('No deliveries yet.');
              return Column(
                children: [
                  for (final request in requests)
                    Card(
                      child: ListTile(
                        title: Text(
                          '${request['pickup_address']} → ${request['destination_address']}',
                        ),
                        subtitle: Text('Status: ${request['status']}'),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class DeliveryForm extends StatefulWidget {
  const DeliveryForm({
    super.key,
    required this.token,
    this.request = ruvoRequest,
  });

  final String token;
  final FoodRequest request;

  @override
  State<DeliveryForm> createState() => _DeliveryFormState();
}

class _DeliveryFormState extends State<DeliveryForm> {
  final formKey = GlobalKey<FormState>();
  final payload = <String, Object?>{};
  bool submitting = false;

  Widget addressField(String key, String label) => TextFormField(
    decoration: InputDecoration(labelText: label),
    textCapitalization: TextCapitalization.sentences,
    maxLength: 500,
    validator: (value) =>
        (value?.trim().length ?? 0) < 3 ? 'Enter an address.' : null,
    onSaved: (value) => payload[key] = value!.trim(),
  );

  Widget pinField(String key, String label) {
    final latitude = payload['${key}_latitude'] as double?;
    final longitude = payload['${key}_longitude'] as double?;
    return OutlinedButton.icon(
      icon: const Icon(Icons.location_on_outlined),
      label: Text(latitude == null ? 'Set $label pin' : 'Adjust $label pin'),
      onPressed: () async {
        final pin = await pickFoodLocation(context, latitude, longitude);
        if (!mounted || pin == null) return;
        setState(() {
          payload['${key}_latitude'] = pin['latitude'];
          payload['${key}_longitude'] = pin['longitude'];
        });
      },
    );
  }

  Future<void> submit() async {
    if (submitting || !formKey.currentState!.validate()) return;
    if (payload['pickup_latitude'] == null ||
        payload['destination_latitude'] == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(behavior: SnackBarBehavior.floating, duration: Duration(seconds: 2), content: Text('Set a pickup and destination pin.')),
      );
      return;
    }
    formKey.currentState!.save();
    setState(() => submitting = true);
    try {
      await widget.request(
        '/api/deliveries',
        body: payload,
        token: widget.token,
      );
      if (mounted) Navigator.pop(context, true);
    } on RegistrationApiException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text(error.message)));
      }
    } finally {
      if (mounted) setState(() => submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Start a delivery')),
    body: Form(
      key: formKey,
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text('Enter each address and select its location on the map.'),
          addressField('pickup_address', 'Pickup address'),
          pinField('pickup', 'pickup'),
          const SizedBox(height: 16),
          addressField('destination_address', 'Destination address'),
          pinField('destination', 'destination'),
          const SizedBox(height: 16),
          TextFormField(
            decoration: const InputDecoration(
              labelText: 'Delivery instructions (optional)',
            ),
            maxLength: 2000,
            maxLines: 3,
            onSaved: (value) => payload['instructions'] = value?.trim(),
          ),
          FilledButton(
            onPressed: submitting ? null : submit,
            child: Text(submitting ? 'Submitting…' : 'Request delivery'),
          ),
        ],
      ),
    ),
  );
}

class RegistrationCodeScreen extends StatefulWidget {
  final String name;
  final String? email;
  final String phone;
  final UserRole role;
  final int resendAfter;
  final String channel;
  final String mode;
  final Future<({int resendAfter, String channel})> Function(
    String name,
    String email,
    String phone,
    UserRole role, {
    String mode,
  })? requestEmailCode;

  const RegistrationCodeScreen({
    super.key,
    required this.name,
    this.email,
    required this.phone,
    required this.role,
    required this.resendAfter,
    this.channel = 'whatsapp',
    this.mode = 'auto',
    this.requestEmailCode,
  });

  @override
  State<RegistrationCodeScreen> createState() => _RegistrationCodeScreenState();
}

class _RegistrationCodeScreenState extends State<RegistrationCodeScreen> {
  final codeController = TextEditingController();
  Timer? resendTimer;
  int _remainingSeconds = 0;
  bool get canResend => _remainingSeconds <= 0;
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    startResendTimer(widget.resendAfter);
  }

  void startResendTimer(int seconds) {
    resendTimer?.cancel();
    if (seconds <= 0) {
      setState(() => _remainingSeconds = 0);
      return;
    }
    _remainingSeconds = seconds;
    resendTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_remainingSeconds <= 1) {
        timer.cancel();
        setState(() => _remainingSeconds = 0);
      } else {
        setState(() => _remainingSeconds -= 1);
      }
    });
  }

  @override
  void dispose() {
    resendTimer?.cancel();
    codeController.dispose();
    super.dispose();
  }

  Future<void> verify() async {
    final code = codeController.text.trim();
    if (!RegExp(r'^[0-9]{6}$').hasMatch(code)) {
      setState(() => error = 'Enter the 6-digit code.');
      return;
    }
    await submit(() async {
      final email = widget.email;
      final response = email != null && widget.channel == 'email'
          ? await postRegistration('verify-email-otp', {
              'email': email,
              'otp': code,
            })
          : await postRegistration('verify-otp', {
              'phone': widget.phone,
              'otp': code,
            });
      final token = response['access_token'];
      if (response['role'] != widget.role.name ||
          token is! String ||
          token.isEmpty) {
        throw const RegistrationApiException(
          'RUVO returned an incomplete verification.',
        );
      }
      final session = _RuvoSession(
        widget.role,
        response['full_name'] as String? ?? widget.name,
        token,
        phone: (response['phone'] as String?) ?? widget.phone,
        email: (response['email'] as String?) ?? widget.email,
        refreshToken: switch (response['refresh_token']) {
          final String value when value.isNotEmpty => value,
          _ => null,
        },
      );
      try {
        await session.save();
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(behavior: SnackBarBehavior.floating, duration: Duration(seconds: 2), content: Text('RUVO could not save your sign-in on this device.'),
            ),
          );
        }
      }
      if (!mounted) return;
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute<void>(builder: session.home),
        (_) => false,
      );
    });
  }

  Future<void> resend() => submit(() async {
    final email = widget.email;
    final emailRequester =
        widget.requestEmailCode ?? requestEmailRegistrationCode;
    final challenge = email != null && widget.channel == 'email'
        ? await emailRequester(
            widget.name,
            email,
            widget.phone,
            widget.role,
            mode: widget.mode,
          )
        : await requestRegistrationCode(
            widget.name,
            widget.phone,
            widget.role,
          );
    if (!mounted) return;
    codeController.clear();
    startResendTimer(challenge.resendAfter);
    final label = switch (challenge.channel) {
      'email' => 'email',
      'whatsapp' => 'WhatsApp',
      _ => 'SMS',
    };
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text('New code sent via $label. Use the latest code.'),
      ),
    );
  });

  Future<void> submit(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } on RegistrationApiException catch (failure) {
      if (mounted) {
        if (failure.statusCode == 429 || failure.retryAfterSeconds != null) {
          startResendTimer(failure.retryAfterSeconds ?? 30);
        }
        setState(() => error = failure.message);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        widget.channel == 'email' ? 'Verify your email' : 'Verify your phone',
      ),
    ),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(
            widget.channel == 'email' && widget.email != null
                ? 'Enter the 6-digit code sent to ${widget.email}.'
                : widget.channel == 'whatsapp'
                ? 'Enter the 6-digit code sent on WhatsApp to +${widget.phone}.'
                : 'Enter the 6-digit code sent to +${widget.phone}.',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: codeController,
            keyboardType: TextInputType.number,
            autofillHints: const [AutofillHints.oneTimeCode],
            maxLength: 6,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: InputDecoration(
              labelText: 'Verification code',
              errorText: error,
            ),
          ),
          FilledButton(
            onPressed: busy ? null : verify,
            child: const Text('VERIFY'),
          ),
          TextButton(
            onPressed: canResend && !busy ? resend : null,
            child: Text(
              canResend
                  ? 'Resend OTP'
                  : 'Resend OTP in ${_remainingSeconds}s',
            ),
          ),
          TextButton.icon(
            onPressed: busy ? null : () => Navigator.pop(context),
            icon: const Icon(Icons.edit_outlined, size: 16),
            label: const Text('Wrong phone number or email? Edit'),
          ),
        ],
      ),
    ),
  );
}

class AvailabilityController extends ChangeNotifier {
  DriverStatus status = DriverStatus.available;

  DateTime? returnTime;

  Timer? returnTimer;

  final List<bool> workingDays = List.filled(7, true);

  TimeOfDay startTime = const TimeOfDay(hour: 8, minute: 0);

  TimeOfDay endTime = const TimeOfDay(hour: 20, minute: 0);

  String get statusLabel {
    switch (status) {
      case DriverStatus.available:
        return 'Available';
      case DriverStatus.unavailable:
        return 'Unavailable';
      case DriverStatus.breakTime:
        return 'On Break';
      case DriverStatus.busy:
        return 'Busy';
    }
  }

  Color get statusColor {
    switch (status) {
      case DriverStatus.available:
        return AppColors.green;
      case DriverStatus.unavailable:
        return Colors.red;
      case DriverStatus.breakTime:
        return Colors.orange;
      case DriverStatus.busy:
        return Colors.blue;
    }
  }

  void _cancelTimer() {
    returnTimer?.cancel();
    returnTimer = null;
  }

  void _setTemporaryUnavailable(DateTime until, DriverStatus newStatus) {
    _cancelTimer();

    status = newStatus;
    returnTime = until;

    final duration = until.difference(DateTime.now());

    if (duration.isNegative || duration == Duration.zero) {
      status = DriverStatus.available;
      returnTime = null;
    } else {
      returnTimer = Timer(duration, () {
        status = DriverStatus.available;
        returnTime = null;
        notifyListeners();
        unawaited(_syncToServer());
      });
    }

    notifyListeners();
    unawaited(_syncToServer());
  }

  void setAvailable() {
    _cancelTimer();
    status = DriverStatus.available;
    returnTime = null;
    notifyListeners();
    unawaited(_syncToServer());
  }

  void unavailableToday() {
    final now = DateTime.now();

    final until = DateTime(now.year, now.month, now.day + 1);

    _setTemporaryUnavailable(until, DriverStatus.unavailable);
  }

  void unavailableUntil(DateTime until) {
    if (!until.isAfter(DateTime.now())) return;

    _setTemporaryUnavailable(until, DriverStatus.unavailable);
  }

  void emergencyOff() {
    _cancelTimer();

    status = DriverStatus.unavailable;
    returnTime = null;

    notifyListeners();
    unawaited(_syncToServer());
  }

  void takeBreak(int minutes) {
    final until = DateTime.now().add(Duration(minutes: minutes));

    _setTemporaryUnavailable(until, DriverStatus.breakTime);
  }

  void setBusy() {
    _cancelTimer();
    status = DriverStatus.busy;
    returnTime = null;
    notifyListeners();
    unawaited(_syncToServer());
  }

  void toggleDay(int index) {
    workingDays[index] = !workingDays[index];
    notifyListeners();
    unawaited(_syncToServer());
  }

  void setStartTime(TimeOfDay time) {
    startTime = time;
    notifyListeners();
    unawaited(_syncToServer());
  }

  void setEndTime(TimeOfDay time) {
    endTime = time;
    notifyListeners();
    unawaited(_syncToServer());
  }

  FoodRequest? _request;
  String? _token;
  String _driverName = 'Rider';

  void attachBackend(
    FoodRequest request,
    String? token, {
    String? driverName,
  }) {
    _request = request;
    _token = token;
    if (driverName != null && driverName.trim().isNotEmpty) {
      _driverName = driverName.trim();
    }
    if (token != null) unawaited(loadFromServer());
  }

  void _publishLiveStatus(String apiStatus) {
    final driverId = extractJwtUserId(_token);
    if (driverId == null) return;
    unawaited(
      RuvoFirebase.publishRiderAvailability(
        driverId: driverId,
        name: _driverName,
        status: apiStatus,
        returnAt: apiStatus == 'emergency_off'
            ? null
            : returnTime?.toUtc().toIso8601String(),
      ),
    );
  }

  String get _apiStatus => switch (status) {
    DriverStatus.available => 'available',
    DriverStatus.unavailable =>
      returnTime == null ? 'emergency_off' : 'unavailable',
    DriverStatus.breakTime => 'break_time',
    DriverStatus.busy => 'busy',
  };

  String _fmtTime(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  TimeOfDay? _parseTime(Object? raw) {
    if (raw is! String) return null;
    final parts = raw.split(':');
    if (parts.length < 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null) return null;
    return TimeOfDay(hour: h, minute: m);
  }

  Future<void> loadFromServer() async {
    final req = _request;
    final tok = _token;
    if (req == null || tok == null) return;
    try {
      final data = await req('/api/driver/availability', token: tok);
      status = switch (data['status']) {
        'unavailable' || 'emergency_off' => DriverStatus.unavailable,
        'break_time' => DriverStatus.breakTime,
        'busy' => DriverStatus.busy,
        _ => DriverStatus.available,
      };
      final rawReturn = data['return_at'];
      returnTime = rawReturn is String ? DateTime.tryParse(rawReturn)?.toLocal() : null;
      returnTimer?.cancel();
      if ((status == DriverStatus.breakTime ||
              status == DriverStatus.unavailable) &&
          returnTime != null) {
        final remaining = returnTime!.difference(DateTime.now());
        if (remaining > Duration.zero) {
          returnTimer = Timer(remaining, () {
            status = DriverStatus.available;
            returnTime = null;
            notifyListeners();
            unawaited(_syncToServer());
          });
        } else {
          status = DriverStatus.available;
          returnTime = null;
        }
      }
      if (data['working_days'] case final List days when days.length == 7) {
        for (var i = 0; i < 7; i++) {
          workingDays[i] = days[i] == true;
        }
      }
      startTime = _parseTime(data['start_time']) ?? startTime;
      endTime = _parseTime(data['end_time']) ?? endTime;
      notifyListeners();
      _publishLiveStatus(_apiStatus);
    } catch (_) {
      // Keep local state if offline; will sync on next change.
    }
  }

  Future<void> _syncToServer() async {
    final req = _request;
    final tok = _token;
    if (req == null || tok == null) return;
    final apiStatus = _apiStatus;
    _publishLiveStatus(apiStatus);
    final validReturn =
        (apiStatus == 'break_time' || apiStatus == 'unavailable') &&
        returnTime != null &&
        returnTime!.isAfter(DateTime.now());
    final payload = {
      'status': apiStatus,
      'return_at': validReturn ? returnTime!.toUtc().toIso8601String() : null,
      'working_days': workingDays,
      'start_time': _fmtTime(startTime),
      'end_time': _fmtTime(endTime),
    };
    try {
      await req('/api/driver/availability', token: tok, body: payload);
    } catch (_) {
      // Fallback for older staging servers that don't yet recognize 'busy':
      // sync as a 1-hour break so customers immediately see rider isn't free.
      if (apiStatus == 'busy') {
        try {
          await req(
            '/api/driver/availability',
            token: tok,
            body: {
              ...payload,
              'status': 'break_time',
              'return_at': DateTime.now()
                  .toUtc()
                  .add(const Duration(hours: 1))
                  .toIso8601String(),
            },
          );
        } catch (_) {
          // Non-fatal if offline.
        }
      }
    }
  }

  @override
  void dispose() {
    _cancelTimer();
    super.dispose();
  }
}

// =====================================================
// DRIVER DASHBOARD
// =====================================================

class DriverDashboard extends StatefulWidget {
  final String driverName;
  final String? driverPhone;
  final String? driverEmail;
  final String? token;
  final VoidCallback? onSignOut;
  final FoodRequest request;

  const DriverDashboard({
    super.key,
    required this.driverName,
    this.driverPhone,
    this.driverEmail,
    this.token,
    this.onSignOut,
    this.request = ruvoRequest,
  });

  @override
  State<DriverDashboard> createState() => _DriverDashboardState();
}

class _DriverDashboardState extends State<DriverDashboard>
    with WidgetsBindingObserver {
  late final AvailabilityController availability;

  int _tabIndex = 0;
  final Set<int> _visitedTabs = {0};
  bool _onboardingDismissed = false;
  bool _sharedMenuStepDone = false;

  Timer? _orderPoll;
  bool _loadingOrders = false;
  bool _hasLoadedOrders = false;
  bool _refreshFailed = false;
  bool _updatingOrder = false;
  final Set<int> _updatingOrderIds = <int>{};
  bool _bulkUpdating = false;

  List<Map<String, dynamic>> _liveOrders = const [];
  List<Map<String, dynamic>> _guestOrders = const [];
  final Set<String> _updatingGuestIds = {};
  int _guestRevision = 0;

  Future<void> _updateGuestOrder(
    String id,
    String status, {
    int? fee,
    String? eta,
  }) async {
    final token = widget.token;
    if (token == null || _updatingGuestIds.contains(id)) return;
    setState(() => _updatingGuestIds.add(id));
    try {
      final result = await widget.request(
        '/pilot/api/rider/requests/$id/status',
        token: token,
        body: {'status': status, 'fee': ?fee, 'eta': ?eta},
      );
      if (!mounted) return;
      final updated = result['order'] as Map<String, dynamic>;
      _guestRevision++;
      setState(() {
        _guestOrders = [
          for (final order in _guestOrders)
            if (order['id'] == id) updated else order,
        ];
        _orderSubTab = status == 'delivered' ? 2 : 1;
        _userPickedSubTab = true;
      });
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text(error.toString())),
        );
      }
    } finally {
      if (mounted) setState(() => _updatingGuestIds.remove(id));
    }
  }

  Widget _guestCard(Map<String, dynamic> order) {
    final id = order['id'] as String;
    return WhatsAppGuestOrderCard(
      key: ValueKey(id),
      order: order,
      busy: _updatingGuestIds.contains(id),
      onStatus: (status, {fee, eta}) =>
          _updateGuestOrder(id, status, fee: fee, eta: eta),
    );
  }
  List<Map<String, dynamic>> _historyOrders = const [];

  int _orderSubTab = 0; // 0 = New, 1 = Active, 2 = Delivered
  bool _userPickedSubTab = false;
  LatLng? _riderPosition;
  final Set<Object?> _seenPendingIds = <Object?>{};
  final Map<int, String> _seenOrderFingerprints = <int, String>{};
  bool _selectingHistory = false;
  final Set<int> _selectedHistoryIds = <int>{};
  final Set<int> _locallyHiddenIds = <int>{};
  static const _hiddenStorage = FlutterSecureStorage();
  static const _hiddenKey = 'ruvo_hidden_rider_orders_v1';

  Future<void> _refreshRiderPosition() async {
    final pos = await tryQuickDriverPosition();
    if (mounted && pos != null) {
      setState(() => _riderPosition = pos);
    }
  }

  Future<void> _loadLocallyHidden() async {
    try {
      final raw = await _hiddenStorage.read(key: _hiddenKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is List && mounted) {
        setState(() {
          _locallyHiddenIds.addAll(decoded.whereType<int>());
        });
      }
    } catch (_) {
      // Ignore storage read issues.
    }
  }

  Future<void> _saveLocallyHidden(Iterable<int> ids) async {
    _locallyHiddenIds.addAll(ids);
    try {
      await _hiddenStorage.write(
        key: _hiddenKey,
        value: jsonEncode(_locallyHiddenIds.toList()),
      );
    } catch (_) {
      // Non-fatal.
    }
  }

  Future<void> _deleteRiderOrders({
    List<int>? ids,
    bool deleteAll = false,
  }) async {
    final token = widget.token;
    if (token == null || _updatingOrder) return;
    final targetIds = ids ?? const <int>[];
    if (!deleteAll && targetIds.isEmpty) return;
    final count = targetIds.length;
    final title = deleteAll
        ? 'Delete all delivered orders?'
        : count == 1
        ? 'Delete order #${targetIds.first}?'
        : 'Delete $count marked orders?';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: const Text(
          'These orders will be cleared from your list. Your earnings totals stay saved.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || _updatingOrder) return;
    setState(() => _updatingOrder = true);
    try {
      try {
        await widget.request(
          '/api/food/driver/orders/delete',
          token: token,
          body: deleteAll ? {'delete_all': true} : {'order_ids': targetIds},
        );
      } catch (error) {
        final is404 =
            (error is RegistrationApiException && error.statusCode == 404) ||
            '$error'.toLowerCase().contains('not found') ||
            '$error'.contains('404');
        if (!is404) rethrow;
      }
      final idsToHide = deleteAll
          ? [
              for (final o in _historyOrders)
                if (o['id'] is int) o['id'] as int,
            ]
          : targetIds;
      await _saveLocallyHidden(idsToHide);
      if (mounted) {
        setState(() {
          _selectingHistory = false;
          _selectedHistoryIds.clear();
          _historyOrders = _historyOrders
              .where(
                (o) => deleteAll ? false : !targetIds.contains(o['id']),
              )
              .toList();
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text(
              deleteAll
                  ? 'Deleted all delivered orders.'
                  : count == 1
                  ? 'Deleted order #${targetIds.first}.'
                  : 'Deleted $count orders.',
            ),
          ),
        );
        unawaited(_fetchDashboardOrders(includeHistory: true));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text('Could not delete orders. $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _updatingOrder = false);
    }
  }

  List<Map<String, dynamic>> _asOrderList(Object? raw) =>
      raw is List ? raw.whereType<Map<String, dynamic>>().toList() : const [];

  int _ordersFetchSeq = 0;

  Future<void> _fetchDashboardOrders({
    bool includeHistory = false,
    bool force = false,
  }) async {
    final token = widget.token;
    if (token == null || (_loadingOrders && !force)) return;
    final fetchSeq = ++_ordersFetchSeq;
    _loadingOrders = true;
    try {
      final guestRevision = _guestRevision;
      final activeRes = await widget.request(
        '/api/food/driver/orders',
        token: token,
      );
      if (fetchSeq != _ordersFetchSeq) return;
      final live = _asOrderList(activeRes['orders']);
      List<Map<String, dynamic>> history = _historyOrders;
      if (includeHistory || !_hasLoadedOrders) {
        try {
          final historyRes = await widget.request(
            '/api/food/driver/history',
            token: token,
          );
          if (fetchSeq != _ordersFetchSeq) return;
          history = _asOrderList(historyRes['orders']);
        } catch (_) {
          // Keep last loaded history if history endpoint temporarily fails.
        }
      }
      if (!mounted || fetchSeq != _ordersFetchSeq) return;
      final newPendingIds = {
        for (final o in live)
          if (o['status'] == 'pending') o['id'],
      };
      final newFingerprints = <int, String>{};
      for (final o in live) {
        final oid = o['id'];
        if (oid is int) {
          final itemsSig = (o['items'] as List? ?? const [])
              .whereType<Map<String, dynamic>>()
              .map((it) => '${it['id']}:${it['quantity']}')
              .join(',');
          newFingerprints[oid] =
              '${o['status']}|${o['total']}|${o['note'] ?? ''}|$itemsSig';
        }
      }
      if (_hasLoadedOrders) {
        if (newPendingIds.any((id) => !_seenPendingIds.contains(id))) {
          unawaited(HapticFeedback.heavyImpact());
          final fresh = live.firstWhere(
            (o) =>
                o['status'] == 'pending' && !_seenPendingIds.contains(o['id']),
            orElse: () => const <String, dynamic>{},
          );
          final freshId = fresh['id'] is int ? fresh['id'] as int : 9001;
          final freshItems = (fresh['items'] as List? ?? const [])
              .whereType<Map<String, dynamic>>()
              .map((it) => '${it['quantity']}× ${cleanRuvoDishName(it['name'])}')
              .join(', ');
          unawaited(
            RuvoRing.playIfEnabled(
              'driver',
              dedupKey: 'driver_${freshId}_',
            ),
          );
          if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
            unawaited(
              RuvoFirebase.showLocalAlert(
                id: freshId,
                title: 'New RUVO Order #$freshId',
                body: freshItems.isNotEmpty
                    ? '$freshItems · Rs. ${fresh['total']}'
                    : 'Tap to accept your new food delivery.',
              ),
            );
          }
        } else {
          // Detect customer edits on existing live orders
          for (final o in live) {
            final oid = o['id'];
            if (oid is int &&
                _seenOrderFingerprints.containsKey(oid) &&
                _seenOrderFingerprints[oid] != newFingerprints[oid]) {
              final itemsTxt = (o['items'] as List? ?? const [])
                  .whereType<Map<String, dynamic>>()
                  .map(
                    (it) =>
                        '${it['quantity']}× ${cleanRuvoDishName(it['name'])}',
                  )
                  .join(', ');
              unawaited(HapticFeedback.mediumImpact());
              unawaited(
                RuvoFirebase.showLocalAlert(
                  id: oid + 20000,
                  title: 'Order #$oid Updated by Customer',
                  body: itemsTxt.isNotEmpty
                      ? '$itemsTxt · Rs. ${o['total']}'
                      : 'Customer updated Order #$oid.',
                ),
              );
              break;
            }
          }
          // Detect customer cancellations on previously live pending orders
          for (final entry in _seenOrderFingerprints.entries) {
            final prevId = entry.key;
            if (!newFingerprints.containsKey(prevId) &&
                entry.value.startsWith('pending|') &&
                !_updatingOrderIds.contains(prevId)) {
              final inHistory = history.cast<Map<String, dynamic>>().any(
                (o) => o['id'] == prevId && o['status'] == 'delivered',
              );
              if (!inHistory) {
                unawaited(HapticFeedback.mediumImpact());
                unawaited(
                  RuvoFirebase.showLocalAlert(
                    id: prevId + 30000,
                    title: 'Order #$prevId Cancelled by Customer',
                    body: 'Customer cancelled Order #$prevId.',
                  ),
                );
                break;
              }
            }
          }
        }
      }
      _seenOrderFingerprints
        ..clear()
        ..addAll(newFingerprints);
      _seenPendingIds
        ..clear()
        ..addAll(newPendingIds);
      setState(() {
        _liveOrders = live;
        if (_updatingGuestIds.isEmpty && guestRevision == _guestRevision) {
          _guestOrders = _asOrderList(activeRes['guest_requests']);
        }
        _historyOrders = history;
        if (!_userPickedSubTab) {
          final hasNew = live.any((o) => o['status'] == 'pending') ||
              _guestOrders.any((o) => o['status'] == 'pending');
          final hasActive = live.any(
            (o) => const {'accepted', 'ready', 'picked_up'}.contains(o['status']),
          ) || _guestOrders.any((o) => o['status'] == 'accepted' || o['status'] == 'ready');
          if (hasNew) {
            _orderSubTab = 0;
          } else if (hasActive) {
            _orderSubTab = 1;
          }
        }
        _hasLoadedOrders = true;
        _refreshFailed = false;
      });
    } catch (_) {
      if (mounted && _hasLoadedOrders && fetchSeq == _ordersFetchSeq) {
        setState(() => _refreshFailed = true);
      }
    } finally {
      if (fetchSeq == _ordersFetchSeq) {
        _loadingOrders = false;
      }
    }
  }

  Future<void> _updateOrderStatus(int id, String status) async {
    unawaited(RuvoRing.stop());
    final token = widget.token;
    if (token == null || _updatingOrderIds.contains(id)) return;
    final liveStatus = switch (status) {
      'start_delivery' => 'picked_up',
      'deliver' => 'delivered',
      'accept' => 'accepted',
      'ready' => 'ready',
      'cancel' => 'cancelled',
      _ => status,
    };
    // Snapshot state so offline/API failures cleanly roll back optimistic mutations
    final prevLiveOrders = [
      for (final o in _liveOrders) Map<String, dynamic>.of(o),
    ];
    final prevHistoryOrders = [
      for (final o in _historyOrders) Map<String, dynamic>.of(o),
    ];
    final prevFingerprints = Map<int, String>.of(_seenOrderFingerprints);
    // 0ms optimistic UI update (Firestore broadcast runs after backend confirms)
    setState(() {
      _updatingOrderIds.add(id);
      if (liveStatus == 'delivered' || liveStatus == 'cancelled') {
        final idx = _liveOrders.indexWhere((o) => o['id'] == id);
        if (idx >= 0) {
          final moved = Map<String, dynamic>.of(_liveOrders.removeAt(idx));
          moved['status'] = liveStatus;
          _historyOrders = [moved, ..._historyOrders];
        }
        _seenOrderFingerprints.remove(id);
      } else {
        for (final o in _liveOrders) {
          if (o['id'] == id) {
            o['status'] = liveStatus;
            final itemsSig = ((o['items'] as List?) ?? const [])
                .map((it) => '${it['id']}:${it['quantity']}')
                .join(',');
            _seenOrderFingerprints[id] =
                '$liveStatus|${o['total']}|${o['note'] ?? ''}|$itemsSig';
            break;
          }
        }
      }
    });
    try {
      await widget.request(
        '/api/food/driver/orders/$id/status',
        token: token,
        body: {'status': status},
      );
      unawaited(
        RuvoFirebase.publishOrderLive(
          orderId: id,
          status: liveStatus,
          driverId: extractJwtUserId(token),
        ),
      );
      unawaited(_fetchDashboardOrders(includeHistory: true, force: true));
    } catch (error) {
      _seenOrderFingerprints
        ..clear()
        ..addAll(prevFingerprints);
      if (mounted) {
        setState(() {
          _liveOrders = prevLiveOrders;
          _historyOrders = prevHistoryOrders;
        });
      }
      unawaited(_fetchDashboardOrders(includeHistory: true, force: true));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text(
              error is RegistrationApiException
                  ? error.message
                  : 'Could not update delivery. Please try again.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _updatingOrderIds.remove(id));
    }
  }

  Future<void> _bulkUpdateOrders({
    required List<Map<String, dynamic>> orders,
    required String status,
    required String actionLabel,
    bool confirmFirst = false,
  }) async {
    unawaited(RuvoRing.stop());
    final token = widget.token;
    final ids = [
      for (final o in orders)
        if (o['id'] is int) o['id'] as int,
    ];
    if (token == null || ids.isEmpty || _bulkUpdating) return;
    if (confirmFirst) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('$actionLabel (${ids.length})?'),
          content: Text(
            'This will mark all ${ids.length} active orders as delivered.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: RuvoColors.green),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(actionLabel),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() {
      _bulkUpdating = true;
      _updatingOrderIds.addAll(ids);
    });
    var succeeded = 0;
    final driverId = extractJwtUserId(token);
    final liveStatus = status == 'start_delivery' ? 'picked_up' : 'delivered';
    try {
      await Future.wait([
        for (final id in ids)
          widget
              .request(
                '/api/food/driver/orders/$id/status',
                token: token,
                body: {'status': status},
              )
              .then((_) {
                succeeded++;
                unawaited(
                  RuvoFirebase.publishOrderLive(
                    orderId: id,
                    status: liveStatus,
                    driverId: driverId,
                  ),
                );
              })
              .catchError((_) {}),
      ]);
      await _fetchDashboardOrders(includeHistory: true, force: true);
      if (mounted) {
        if (status == 'start_delivery' && succeeded > 0) {
          setState(() {
            _orderSubTab = 1;
            _userPickedSubTab = true;
          });
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text(
              status == 'start_delivery'
                  ? 'Accepted $succeeded of ${ids.length} new orders.'
                  : 'Marked $succeeded of ${ids.length} orders delivered.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _bulkUpdating = false;
          _updatingOrderIds.removeAll(ids);
        });
      }
    }
  }

  Future<void> _reportOrderUnavailable({
    required Map<String, dynamic> order,
    required List<int> removeItemIds,
    required bool cancelOrder,
    required bool markSoldOut,
    String? reason,
  }) async {
    unawaited(RuvoRing.stop());
    final token = widget.token;
    final id = order['id'] as int?;
    if (token == null || id == null || _updatingOrder) return;
    setState(() => _updatingOrder = true);
    try {
      final res = await widget.request(
        '/api/food/driver/orders/$id/unavailable',
        token: token,
        body: {
          'remove_item_ids': removeItemIds,
          'cancel_order': cancelOrder,
          'mark_sold_out': markSoldOut,
          if (reason != null && reason.trim().isNotEmpty)
            'reason': reason.trim(),
        },
      );
      final newStatus = (res['status'] ?? (cancelOrder ? 'cancelled' : order['status']))
          .toString();
      final driverId = extractJwtUserId(token);
      unawaited(
        RuvoFirebase.publishOrderLive(
          orderId: id,
          status: newStatus,
          driverId: driverId,
        ),
      );
      if (markSoldOut && driverId != null) {
        unawaited(RuvoFirebase.pingMenuUpdated(driverId: driverId));
      }
      await _fetchDashboardOrders(includeHistory: true, force: true);
      if (mounted) {
        final msg = res['rider_alert']?.toString() ??
            (cancelOrder
                ? 'Order #$id cancelled & customer notified.'
                : 'Order #$id updated & customer notified.');
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text(msg)));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text(
              error is RegistrationApiException
                  ? error.message
                  : 'Could not update order. Please try again.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _updatingOrder = false);
    }
  }

  Future<void> _showHotelUnavailableSheet(Map<String, dynamic> order) async {
    final items = (order['items'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();
    final customerPhone = order['customer_phone'] as String?;
    final selectedIds = <int>{};
    var markSoldOut = true;
    final reasonCtrl = TextEditingController();

    final action = await showModalBottomSheet<({bool cancel, List<int> ids, bool soldOut, String reason})>(
      context: context,
      isScrollControlled: true,
      backgroundColor: RuvoColors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          final allChecked =
              items.isNotEmpty && selectedIds.length == items.length;
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                20,
                16,
                20,
                MediaQuery.of(sheetCtx).viewInsets.bottom + 16,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Food finished at hotel? · Order #${order['id']}',
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: RuvoColors.text,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Select finished dishes to remove & notify the customer instantly, or cancel the whole order.',
                      style: TextStyle(fontSize: 12, color: RuvoColors.muted),
                    ),
                    if (customerPhone != null && customerPhone.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () =>
                                  callRuvoPhone(sheetCtx, customerPhone),
                              icon: const Icon(Icons.call_rounded, size: 17),
                              label: const Text('Call customer'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () =>
                                  openRuvoWhatsApp(
                                    sheetCtx,
                                    customerPhone,
                                    message:
                                        'Hi, this is your RUVO Rider regarding Order #${order['id']}. One of your items is currently finished at the hotel.',
                                  ),
                              icon: const Icon(Icons.chat_rounded, size: 17),
                              label: const Text('WhatsApp'),
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (items.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      for (final it in items)
                        if (it['id'] is int)
                          CheckboxListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            activeColor: RuvoColors.orange,
                            value: selectedIds.contains(it['id']),
                            title: Text(
                              '${it['quantity']}× ${cleanRuvoDishName(it['name'])}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                              ),
                            ),
                            subtitle: Text('Rs. ${(it['price'] as int? ?? 0) * (it['quantity'] as int? ?? 1)}'),
                            onChanged: (checked) => setSheetState(() {
                              final itemId = it['id'] as int;
                              if (checked == true) {
                                selectedIds.add(itemId);
                              } else {
                                selectedIds.remove(itemId);
                              }
                            }),
                          ),
                    ],
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      activeThumbColor: RuvoColors.orange,
                      value: markSoldOut,
                      title: const Text(
                        'Also mark Sold Out on menu',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                      subtitle: const Text(
                        'Stops other customers from ordering finished food',
                        style: TextStyle(fontSize: 11),
                      ),
                      onChanged: (v) => setSheetState(() => markSoldOut = v),
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      controller: reasonCtrl,
                      maxLength: 140,
                      decoration: const InputDecoration(
                        labelText: 'Short note to customer (optional)',
                        hintText: 'e.g. Finished at hotel',
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (selectedIds.isNotEmpty && !allChecked)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: RuvoColors.orange,
                          ),
                          onPressed: () => Navigator.pop(sheetCtx, (
                            cancel: false,
                            ids: selectedIds.toList(),
                            soldOut: markSoldOut,
                            reason: reasonCtrl.text.trim(),
                          )),
                          icon: const Icon(Icons.remove_shopping_cart_rounded, size: 18),
                          label: Text(
                            'Remove ${selectedIds.length} & deliver rest',
                          ),
                        ),
                      ),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.redAccent,
                      ),
                      onPressed: () => Navigator.pop(sheetCtx, (
                        cancel: true,
                        ids: selectedIds.toList(),
                        soldOut: markSoldOut,
                        reason: reasonCtrl.text.trim(),
                      )),
                      icon: const Icon(Icons.cancel_outlined, size: 18),
                      label: const Text('Cancel order (Food finished)'),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    reasonCtrl.dispose();
    if (!mounted || action == null) return;
    await _reportOrderUnavailable(
      order: order,
      removeItemIds: action.ids,
      cancelOrder: action.cancel,
      markSoldOut: action.soldOut,
      reason: action.reason,
    );
  }

  StreamSubscription<Object?>? _pingSub;
  StreamSubscription<Object?>? _fcmSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadLocallyHidden());
    unawaited(_refreshRiderPosition());
    availability = AvailabilityController()
      ..attachBackend(
        widget.request,
        widget.token,
        driverName: widget.driverName,
      );
    unawaited(
      RuvoFirebase.registerSession(
        role: 'driver',
        authToken: widget.token,
        request: widget.request,
      ),
    );
    final driverId = extractJwtUserId(widget.token);
    if (driverId != null) {
      _pingSub = RuvoFirebase.streamRiderOrderPing(driverId).listen((_) {
        if (mounted) unawaited(_fetchDashboardOrders());
      });
    }
    _fcmSub = RuvoFirebase.incomingMessages.listen((_) {
      if (mounted) unawaited(_fetchDashboardOrders());
    });
    unawaited(_fetchDashboardOrders(includeHistory: true));
    int pollTick = 0;
    _orderPoll = Timer.periodic(const Duration(seconds: 2), (_) {
      pollTick++;
      if (RuvoFirebase.canUseFirestore && pollTick % 6 != 0) return;
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      final foreground =
          lifecycle == null || lifecycle == AppLifecycleState.resumed;
      if (_tabIndex == 0 &&
          foreground &&
          ModalRoute.of(context)?.isCurrent == true) {
        unawaited(_fetchDashboardOrders());
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      unawaited(_fetchDashboardOrders(includeHistory: true, force: true));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _orderPoll?.cancel();
    unawaited(_pingSub?.cancel());
    unawaited(_fcmSub?.cancel());
    availability.dispose();
    super.dispose();
  }

  final GlobalKey<_DriverEarningsScreenState> _earningsKey =
      GlobalKey<_DriverEarningsScreenState>();

  void _selectTab(int index) {
    setState(() {
      _tabIndex = index;
      _visitedTabs.add(index);
    });
    if (index == 0) {
      unawaited(_fetchDashboardOrders(includeHistory: true));
    } else if (index == 2) {
      _earningsKey.currentState?._refresh();
    }
  }

  void _showQuickStatusSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: RuvoColors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Quick rider status',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: RuvoColors.green,
                    ),
                    onPressed: () {
                      availability.setAvailable();
                      Navigator.pop(sheetContext);
                    },
                    icon: const Icon(Icons.check_circle_outline, size: 18),
                    label: const Text('Available'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () {
                      availability.takeBreak(30);
                      Navigator.pop(sheetContext);
                    },
                    icon: const Icon(Icons.coffee_outlined, size: 18),
                    label: const Text('30m Break'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () {
                      availability.setBusy();
                      Navigator.pop(sheetContext);
                    },
                    icon: const Icon(Icons.hourglass_top, size: 18),
                    label: const Text('Busy'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      availability.emergencyOff();
                      Navigator.pop(sheetContext);
                    },
                    icon: const Icon(Icons.power_settings_new, size: 18),
                    label: const Text('Go Offline'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextButton.icon(
                onPressed: () {
                  Navigator.pop(sheetContext);
                  _selectTab(3);
                },
                icon: const Icon(Icons.schedule_rounded, size: 18),
                label: const Text('Full shift & break schedule →'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showProfileDialog() {
    final phone = widget.driverPhone?.trim();
    final email = widget.driverEmail?.trim();
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rider profile'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.person_outline, size: 18, color: RuvoColors.orange),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.driverName,
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
            if (phone != null && phone.isNotEmpty) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  const Icon(Icons.phone_outlined, size: 18, color: RuvoColors.muted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(phone.startsWith('+') ? phone : '+$phone'),
                  ),
                ],
              ),
            ],
            if (email != null && email.isNotEmpty) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  const Icon(Icons.email_outlined, size: 18, color: RuvoColors.muted),
                  const SizedBox(width: 8),
                  Expanded(child: Text(email)),
                ],
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmSignOut() async {
    final signOut = widget.onSignOut;
    if (signOut == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Sign out of RUVO?'),
        content: const Text(
          'You will need a 6-digit email OTP code to sign back in.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );
    if (confirmed == true) signOut();
  }

  Widget _buildOrdersTab() {
    final token = widget.token;
    final newOrders = <Map<String, dynamic>>[];
    final activeOrders = <Map<String, dynamic>>[];
    final deliveredMap = <Object?, Map<String, dynamic>>{};
    final otherOrders = <Map<String, dynamic>>[];

    for (final order in _liveOrders) {
      switch (order['status']) {
        case 'pending':
          newOrders.add(order);
        case 'accepted' || 'ready' || 'picked_up':
          activeOrders.add(order);
        case 'delivered':
          deliveredMap[order['id']] = order;
        default:
          otherOrders.add(order);
      }
    }
    for (final order in _historyOrders) {
      if (order['id'] is int && _locallyHiddenIds.contains(order['id'])) {
        continue;
      }
      if (order['status'] == 'delivered') {
        deliveredMap.putIfAbsent(order['id'], () => order);
      } else {
        otherOrders.add(order);
      }
    }
    final deliveredOrders = deliveredMap.values.toList();
    final orderedActive = sortOrdersByNearestStop(activeOrders, _riderPosition);
    final hasPickedUp = activeOrders.any((o) => o['status'] == 'picked_up');
    final guestNew = _guestOrders.where((o) => o['status'] == 'pending').toList();
    final guestActive = _guestOrders.where(
      (o) => o['status'] == 'accepted' || o['status'] == 'ready',
    ).toList();
    final guestDone = _guestOrders.where((o) => o['status'] == 'delivered').toList();
    final doneTotal = deliveredOrders.length + otherOrders.length + guestDone.length;

    return RefreshIndicator(
      color: RuvoColors.orange,
      onRefresh: () async {
        unawaited(_refreshRiderPosition());
        await _fetchDashboardOrders(includeHistory: true, force: true);
      },
      child: ListView(
        key: const PageStorageKey('rider-orders-cockpit'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          if (!_onboardingDismissed &&
              _hasLoadedOrders &&
              _liveOrders.isEmpty &&
              _guestOrders.isEmpty)
            RuvoOnboardingChecklistCard(
              onDismiss: () => setState(() => _onboardingDismissed = true),
              steps: [
                RuvoOnboardingStep(
                  title: 'Go Available for orders',
                  subtitle: 'Customers only see available riders',
                  completed: availability.status == DriverStatus.available,
                  onTap: () => availability.setAvailable(),
                ),
                RuvoOnboardingStep(
                  title: 'Add or scan your menu',
                  subtitle: 'Snap a price list photo or add dishes',
                  completed: _visitedTabs.contains(1),
                  onTap: () => setState(() {
                    _tabIndex = 1;
                    _visitedTabs.add(1);
                  }),
                ),
                RuvoOnboardingStep(
                  title: 'Share your live menu on WhatsApp',
                  subtitle: 'Get your first orders in 2 minutes',
                  completed: _sharedMenuStepDone,
                  onTap: () => setState(() {
                    _sharedMenuStepDone = true;
                    _tabIndex = 1;
                    _visitedTabs.add(1);
                  }),
                ),
              ],
            ),

          if (orderedActive.isNotEmpty)
            RiderMultiStopRouteCard(
              orderedStops: orderedActive,
              riderPosition: _riderPosition,
            ),

          // Style A: Clean 3 Floating Pill Sub-tabs (New · Active · Delivered)
          Row(
            children: [
              _OrderPillTab(
                label: 'New',
                count: newOrders.length + guestNew.length,
                selected: _orderSubTab == 0,
                onTap: () => setState(() {
                  _orderSubTab = 0;
                  _userPickedSubTab = true;
                  _selectingHistory = false;
                  _selectedHistoryIds.clear();
                }),
              ),
              const SizedBox(width: 8),
              _OrderPillTab(
                label: 'Active',
                count: activeOrders.length + guestActive.length,
                selected: _orderSubTab == 1,
                onTap: () => setState(() {
                  _orderSubTab = 1;
                  _userPickedSubTab = true;
                  _selectingHistory = false;
                  _selectedHistoryIds.clear();
                }),
              ),
              const SizedBox(width: 8),
              _OrderPillTab(
                label: 'Delivered',
                count: doneTotal,
                selected: _orderSubTab == 2,
                onTap: () => setState(() {
                  _orderSubTab = 2;
                  _userPickedSubTab = true;
                }),
              ),
            ],
          ),

          if (_refreshFailed)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: TextButton.icon(
                onPressed: () => _fetchDashboardOrders(includeHistory: true),
                icon: const Icon(Icons.wifi_off_rounded, size: 16),
                label: const Text(
                  'Could not refresh. Showing last loaded orders.',
                ),
              ),
            ),

          const SizedBox(height: 12),

          // TAB 0: NEW ORDERS
          if (_orderSubTab == 0) ...[
            for (final order in guestNew) _guestCard(order),
            if (newOrders.isEmpty && guestNew.isEmpty)
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: RuvoColors.white,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: RuvoColors.cardBorder),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: RuvoColors.orangeSoft,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(
                        Icons.delivery_dining_rounded,
                        color: RuvoColors.orange,
                      ),
                    ),
                    const SizedBox(width: 14),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Ready for new orders',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 15,
                            ),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'New requests appear here automatically.',
                            style: TextStyle(
                              color: RuvoColors.muted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              )
            else ...[
              if (newOrders.length >= 2)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: RuvoColors.green,
                        foregroundColor: Colors.white,
                        minimumSize: const Size(0, 44),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: _bulkUpdating
                          ? null
                          : () => _bulkUpdateOrders(
                              orders: newOrders,
                              status: 'start_delivery',
                              actionLabel: 'Accept all',
                            ),
                      icon: const Icon(Icons.done_all_rounded, size: 18),
                      label: Text(
                        _bulkUpdating
                            ? 'Accepting…'
                            : 'Accept all (${newOrders.length})',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                ),
              for (final order in newOrders)
                _RuvoRiderOrderCard(
                  order: order,
                  history: false,
                  updating: _updatingOrderIds.contains(order['id']),
                  onReportUnavailable: () => _showHotelUnavailableSheet(order),
                  onUpdate: (id, status) async {
                    await _updateOrderStatus(id, status);
                    if (mounted && status == 'start_delivery') {
                      setState(() {
                        _orderSubTab = 1;
                        _userPickedSubTab = true;
                      });
                    }
                  },
                ),
            ],
          ],

          // LIVE GPS CONTROL — kept mounted via Offstage across sub-tabs so
          // switching to New/Delivered never disposes or shuts off live GPS!
          if (token != null && hasPickedUp)
            Offstage(
              offstage: _orderSubTab != 1,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: RuvoColors.white,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: RuvoColors.cardBorder),
                  ),
                  child: DriverLiveLocationControl(
                    key: const ValueKey('driver-live-location'),
                    token: token,
                    request: widget.request,
                    locate: locateDriverCoordinates,
                    activeOrderIds: [
                      for (final o in activeOrders)
                        if (o['status'] == 'picked_up' && o['id'] is int)
                          o['id'] as int,
                    ],
                    onPosition: (pos) {
                      if (mounted) setState(() => _riderPosition = pos);
                    },
                    watchLocation:
                        !kIsWeb &&
                            defaultTargetPlatform == TargetPlatform.android
                        ? watchAndroidDriverLocation
                        : null,
                  ),
                ),
              ),
            ),

          // TAB 1: ACTIVE DELIVERIES
          if (_orderSubTab == 1) ...[
            for (final order in guestActive) _guestCard(order),
            if (orderedActive.isEmpty && guestActive.isEmpty)
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: RuvoColors.white,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: RuvoColors.cardBorder),
                ),
                child: const Text(
                  'No active deliveries right now. Check the New tab for incoming orders.',
                  style: TextStyle(color: RuvoColors.muted),
                ),
              )
            else ...[
              if (orderedActive.length >= 2)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: RuvoColors.green,
                        foregroundColor: Colors.white,
                        minimumSize: const Size(0, 44),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: _bulkUpdating
                          ? null
                          : () => _bulkUpdateOrders(
                              orders: [for (final s in orderedActive) s.order],
                              status: 'delivered',
                              actionLabel: 'Deliver all',
                              confirmFirst: true,
                            ),
                      icon: const Icon(Icons.done_all_rounded, size: 18),
                      label: Text(
                        _bulkUpdating
                            ? 'Updating…'
                            : 'Deliver all (${orderedActive.length})',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                ),
              for (var i = 0; i < orderedActive.length; i++)
                _RuvoRiderOrderCard(
                  order: orderedActive[i].order,
                  history: false,
                  updating: _updatingOrderIds.contains(
                    orderedActive[i].order['id'],
                  ),
                  stopNumber: i + 1,
                  legKm: orderedActive[i].legKm,
                  onReportUnavailable: () =>
                      _showHotelUnavailableSheet(orderedActive[i].order),
                  onUpdate: _updateOrderStatus,
                ),
            ],
          ],

          if (_orderSubTab == 2)
            for (final order in guestDone) _guestCard(order),

          // TAB 2: DELIVERED & OTHER ORDERS (Compact rows + Select / Mark all / Single Delete)
          if (_orderSubTab == 2) ...[
            if (deliveredOrders.isEmpty && otherOrders.isEmpty && guestDone.isEmpty)
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: RuvoColors.white,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: RuvoColors.cardBorder),
                ),
                child: const Text(
                  'No completed deliveries yet.',
                  style: TextStyle(color: RuvoColors.muted),
                ),
              )
            else ...[
              Builder(
                builder: (context) {
                  final allDone = [...deliveredOrders, ...otherOrders];
                  final deletableIds = [
                    for (final o in allDone)
                      if (o['id'] is int) o['id'] as int,
                  ];
                  final allMarked = deletableIds.isNotEmpty &&
                      deletableIds.every(_selectedHistoryIds.contains);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (!_selectingHistory) ...[
                          OutlinedButton.icon(
                            onPressed: _updatingOrder
                                ? null
                                : () => setState(() {
                                    _selectingHistory = true;
                                    _selectedHistoryIds.clear();
                                  }),
                            icon: const Icon(
                              Icons.check_box_outlined,
                              size: 17,
                            ),
                            label: const Text('Select'),
                          ),
                          TextButton.icon(
                            onPressed: _updatingOrder
                                ? null
                                : () => setState(() {
                                    _selectingHistory = true;
                                    _selectedHistoryIds
                                      ..clear()
                                      ..addAll(deletableIds);
                                  }),
                            icon: const Icon(Icons.done_all_rounded, size: 17),
                            label: const Text('Mark all'),
                          ),
                        ] else ...[
                          OutlinedButton.icon(
                            onPressed: _updatingOrder
                                ? null
                                : () => setState(() {
                                    if (allMarked) {
                                      _selectedHistoryIds.clear();
                                    } else {
                                      _selectedHistoryIds
                                        ..clear()
                                        ..addAll(deletableIds);
                                    }
                                  }),
                            icon: Icon(
                              allMarked
                                  ? Icons.remove_done_rounded
                                  : Icons.done_all_rounded,
                              size: 17,
                            ),
                            label: Text(allMarked ? 'Unmark all' : 'Mark all'),
                          ),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: Colors.redAccent,
                            ),
                            onPressed: _updatingOrder ||
                                    _selectedHistoryIds.isEmpty
                                ? null
                                : () => _deleteRiderOrders(
                                    ids: _selectedHistoryIds.toList(),
                                    deleteAll: allMarked,
                                  ),
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              size: 17,
                            ),
                            label: Text(
                              'Delete (${_selectedHistoryIds.length})',
                            ),
                          ),
                          TextButton(
                            onPressed: _updatingOrder
                                ? null
                                : () => setState(() {
                                    _selectingHistory = false;
                                    _selectedHistoryIds.clear();
                                  }),
                            child: const Text('Cancel'),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
              for (final order in [...deliveredOrders, ...otherOrders])
                Builder(
                  builder: (context) {
                    final id = order['id'] as int?;
                    final isMarked =
                        id != null && _selectedHistoryIds.contains(id);
                    final customer = order['customer_name'] as String?;
                    final isDelivered = order['status'] == 'delivered';
                    final statusWord = isDelivered
                        ? 'Delivered'
                        : '${order['status']}';
                    final barColor = isDelivered
                        ? RuvoColors.green
                        : Colors.blueGrey;
                    final items = (order['items'] as List? ?? const [])
                        .whereType<Map<String, dynamic>>()
                        .toList();
                    final foodSummary = items.isEmpty
                        ? 'Food order'
                        : items
                              .map(
                                (it) =>
                                    '${it['quantity']}× ${cleanRuvoDishName(it['name'])}',
                              )
                              .join(', ');
                    // Style 2 Color-Bar Ticket for Delivered & Other (food always visible!)
                    return Card(
                      key: ValueKey('hist-$id'),
                      margin: const EdgeInsets.only(bottom: 10),
                      color: RuvoColors.white,
                      clipBehavior: Clip.antiAlias,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                        side: BorderSide(
                          color: isMarked
                              ? RuvoColors.orange
                              : RuvoColors.cardBorder,
                          width: isMarked ? 1.6 : 1.0,
                        ),
                      ),
                      child: InkWell(
                        onTap: _selectingHistory && id != null
                            ? () => setState(() {
                                if (_selectedHistoryIds.contains(id)) {
                                  _selectedHistoryIds.remove(id);
                                } else {
                                  _selectedHistoryIds.add(id);
                                }
                              })
                            : null,
                        child: IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Container(width: 6, color: barColor),
                              if (_selectingHistory && id != null)
                                Checkbox(
                                  value: isMarked,
                                  activeColor: RuvoColors.orange,
                                  onChanged: _updatingOrder
                                      ? null
                                      : (checked) => setState(() {
                                          if (checked == true) {
                                            _selectedHistoryIds.add(id);
                                          } else {
                                            _selectedHistoryIds.remove(id);
                                          }
                                        }),
                                ),
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    12,
                                    11,
                                    8,
                                    11,
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.center,
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              foodSummary,
                                              style: const TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w800,
                                                color: RuvoColors.text,
                                                height: 1.25,
                                              ),
                                            ),
                                            const SizedBox(height: 3),
                                            Wrap(
                                              spacing: 6,
                                              runSpacing: 2,
                                              crossAxisAlignment:
                                                  WrapCrossAlignment.center,
                                              children: [
                                                Text(
                                                  statusWord,
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w800,
                                                    color: isDelivered
                                                        ? RuvoColors.green
                                                        : RuvoColors.muted,
                                                  ),
                                                ),
                                                Text(
                                                  'Order #${order['id']}',
                                                  style: const TextStyle(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w600,
                                                    color: RuvoColors.muted,
                                                  ),
                                                ),
                                                if (customer != null &&
                                                    customer.isNotEmpty)
                                                  Text(
                                                    '· $customer',
                                                    style: const TextStyle(
                                                      fontSize: 12,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      color: RuvoColors.muted,
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        'Rs. ${order['total']}',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w800,
                                          fontSize: 14,
                                          color: RuvoColors.text,
                                        ),
                                      ),
                                      if (!_selectingHistory && id != null)
                                        IconButton(
                                          tooltip: 'Delete order',
                                          visualDensity: VisualDensity.compact,
                                          color: Colors.redAccent,
                                          icon: const Icon(
                                            Icons.delete_outline_rounded,
                                            size: 20,
                                          ),
                                          onPressed: _updatingOrder
                                              ? null
                                              : () =>
                                                    _deleteRiderOrders(ids: [id]),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildMenuTab() {
    final token = widget.token;
    if (token == null || !_visitedTabs.contains(1)) {
      return const SizedBox.shrink();
    }
    return DriverCatalogScreen(
      token: token,
      request: widget.request,
      pickPhoto: pickDishPhoto,
      capturePhoto: captureDishPhoto,
      resolvePhotoPath: ruvoPhotoUrl,
      driverName: widget.driverName,
      embedded: true,
      scanPriceList: (photo) async {
        final response = await widget.request(
          '/api/food/driver/menu/scan',
          token: token,
          body: {'photo': photo},
        );
        final isOffer = response['is_offer'] == true;
        final offerLabel = (response['offer_label'] as String?) ?? '';
        return [
          for (final item in (response['items'] as List? ?? const []))
            if (item is Map && item['name'] is String && item['price'] is num)
              {
                'category': (item['category'] as String?) ?? 'Specials',
                'dish': (item['dish'] as String?) ?? (item['name'] as String),
                'portion': (item['portion'] as String?) ?? 'Regular',
                'name': item['name'] as String,
                'price': (item['price'] as num).round(),
                'photo': item['photo'],
                'confidence': (item['confidence'] as String?) ?? 'high',
                'is_offer': isOffer,
                'offer_label': offerLabel,
              },
        ];
      },
    );
  }

  Widget _buildEarningsTab() {
    final token = widget.token;
    if (token == null || !_visitedTabs.contains(2)) {
      return const SizedBox.shrink();
    }
    return DriverEarningsScreen(
      key: _earningsKey,
      token: token,
      request: widget.request,
      embedded: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final newCount = _liveOrders.where((o) => o['status'] == 'pending').length;
    return Scaffold(
      backgroundColor: RuvoColors.background,
      appBar: AppBar(
        backgroundColor: RuvoColors.background,
        elevation: 0,
        titleSpacing: 16,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: 'RUVO',
                    style: TextStyle(
                      fontFamily: ruvoFontFamily,
                      fontSize: 17,
                      fontWeight: FontWeight.w900,
                      letterSpacing: -0.5,
                      color: RuvoColors.text,
                    ),
                  ),
                  TextSpan(
                    text: '.',
                    style: TextStyle(
                      fontFamily: ruvoFontFamily,
                      fontSize: 17,
                      fontWeight: FontWeight.w900,
                      color: RuvoColors.orange,
                    ),
                  ),
                  TextSpan(
                    text: ' Rider',
                    style: TextStyle(
                      fontFamily: ruvoFontFamily,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: RuvoColors.muted,
                    ),
                  ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              'Hello, ${widget.driverName}!',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: RuvoColors.muted,
              ),
            ),
          ],
        ),
        actions: [
          AnimatedBuilder(
            animation: availability,
            builder: (context, _) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: _showQuickStatusSheet,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: availability.statusColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: availability.statusColor.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: availability.statusColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        availability.statusLabel,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: availability.statusColor,
                        ),
                      ),
                      const SizedBox(width: 2),
                      Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 16,
                        color: availability.statusColor,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'More options',
            onSelected: (value) {
              if (value == 'profile') _showProfileDialog();
              if (value == 'sign_out') unawaited(_confirmSignOut());
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'profile',
                child: Row(
                  children: [
                    Icon(Icons.person_outline_rounded, size: 18),
                    SizedBox(width: 8),
                    Text('Rider profile'),
                  ],
                ),
              ),
              if (widget.onSignOut != null)
                const PopupMenuItem(
                  value: 'sign_out',
                  child: Row(
                    children: [
                      Icon(
                        Icons.logout_rounded,
                        size: 18,
                        color: Colors.redAccent,
                      ),
                      SizedBox(width: 8),
                      Text(
                        'Sign out',
                        style: TextStyle(color: Colors.redAccent),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: IndexedStack(
          index: _tabIndex,
          children: [
            _buildOrdersTab(),
            _buildMenuTab(),
            _buildEarningsTab(),
            AvailabilityScreen(controller: availability, embedded: true),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            decoration: BoxDecoration(
              color: RuvoColors.darkDock,
              borderRadius: BorderRadius.circular(999),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.22),
                  blurRadius: 18,
                  offset: const Offset(0, 6),
                ),
              ],
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                for (final item in [
                  (
                    index: 0,
                    label: 'Orders',
                    icon: Icons.delivery_dining_rounded,
                    badge: newCount,
                  ),
                  (
                    index: 1,
                    label: 'Menu',
                    icon: Icons.restaurant_menu_rounded,
                    badge: 0,
                  ),
                  (
                    index: 2,
                    label: 'Earnings',
                    icon: Icons.account_balance_wallet_rounded,
                    badge: 0,
                  ),
                  (
                    index: 3,
                    label: 'Shift',
                    icon: Icons.schedule_rounded,
                    badge: 0,
                  ),
                ])
                  Expanded(
                    flex: item.badge > 0
                        ? 13
                        : (item.index == 2 ? 10 : 9),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: () => _selectTab(item.index),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: _tabIndex == item.index
                              ? RuvoColors.orange
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                item.icon,
                                size: 16,
                                color: _tabIndex == item.index
                                    ? Colors.white
                                    : Colors.white70,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                item.label,
                                maxLines: 1,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: _tabIndex == item.index
                                      ? Colors.white
                                      : Colors.white70,
                                ),
                              ),
                              if (item.badge > 0) ...[
                                const SizedBox(width: 4),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _tabIndex == item.index
                                        ? RuvoColors.darkDock
                                        : RuvoColors.orange,
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    '${item.badge}',
                                    style: const TextStyle(
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w900,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OrderPillTab extends StatelessWidget {
  const _OrderPillTab({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: selected ? RuvoColors.orange : RuvoColors.white,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected ? RuvoColors.orange : RuvoColors.cardBorder,
            ),
          ),
          alignment: Alignment.center,
          child: Text(
            '$label ($count)',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: selected ? Colors.white : RuvoColors.text,
            ),
          ),
        ),
      ),
    );
  }
}

class _RuvoRiderOrderCard extends StatelessWidget {
  const _RuvoRiderOrderCard({
    required this.order,
    required this.history,
    required this.updating,
    this.onUpdate,
    this.onReportUnavailable,
    this.stopNumber,
    this.legKm,
  });

  final Map<String, dynamic> order;
  final bool history;
  final bool updating;
  final Future<void> Function(int id, String status)? onUpdate;
  final VoidCallback? onReportUnavailable;
  final int? stopNumber;
  final double? legKm;

  @override
  Widget build(BuildContext context) {
    final status = '${order['status']}';
    final isNextStop = stopNumber == 1;
    final items = (order['items'] as List? ?? const [])
        .whereType<Map<String, dynamic>>()
        .toList();
    final foodSummary = items.isEmpty
        ? 'Food order'
        : items
              .map((it) => '${it['quantity']}× ${cleanRuvoDishName(it['name'])}')
              .join(', ');
    final customerName = order['customer_name'] as String?;
    final customerPhone = order['customer_phone'] as String?;
    final address =
        (order['address'] as String?) ?? (order['pickup_address'] as String?);
    final note = order['note'] as String?;
    final hasPin = order['latitude'] is num && order['longitude'] is num;
    final destination = hasPin
        ? "${order['latitude']},${order['longitude']}"
        : address?.trim();
    final directions = destination == null || destination.isEmpty
        ? null
        : Uri.https('www.google.com', '/maps/dir/', {
            'api': '1',
            'destination': destination,
          });

    // Style A Rider Order Card — crisp border, circular quick actions, cream food box
    return Card(
      key: ValueKey(order['id']),
      margin: const EdgeInsets.only(bottom: 12),
      color: RuvoColors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: (isNextStop || status == 'pending')
              ? RuvoColors.orange
              : RuvoColors.cardBorder,
          width: (isNextStop || status == 'pending') ? 1.8 : 1.0,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Top row: STOP badge + Order # left, bold orange Rs. right
            Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (stopNumber != null)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: isNextStop
                                ? RuvoColors.orange
                                : RuvoColors.darkDock,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            isNextStop
                                ? 'STOP 1 · NEXT DROP'
                                : 'STOP $stopNumber',
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              color: Colors.white,
                              letterSpacing: 0.3,
                            ),
                          ),
                        ),
                      Text(
                        'Order #${order['id']}',
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w900,
                          color: RuvoColors.text,
                        ),
                      ),
                      if (legKm != null)
                        Text(
                          stopNumber == 1
                              ? '· ${legKm!.toStringAsFixed(1)} km'
                              : '· +${legKm!.toStringAsFixed(1)} km',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: RuvoColors.orangeDark,
                          ),
                        ),
                    ],
                  ),
                ),
                Text(
                  'Rs. ${order['total']}',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                    color: RuvoColors.orange,
                  ),
                ),
              ],
            ),

            const SizedBox(height: 8),

            // Customer + Address left, 3 compact circular icons right
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (customerName != null && customerName.isNotEmpty)
                        Text(
                          customerName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: RuvoColors.text,
                          ),
                        ),
                      if (address != null && address.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            address,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: RuvoColors.muted,
                            ),
                          ),
                        ),
                      if (note != null && note.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                            '📝 $note',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: RuvoColors.orangeDark,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (customerPhone != null && customerPhone.isNotEmpty) ...[
                      IconButton.filledTonal(
                        tooltip: 'Call customer',
                        visualDensity: VisualDensity.compact,
                        style: IconButton.styleFrom(
                          backgroundColor: RuvoColors.greenSoft,
                          foregroundColor: RuvoColors.green,
                        ),
                        onPressed: () => callRuvoPhone(context, customerPhone),
                        icon: const Icon(Icons.call_rounded, size: 17),
                      ),
                      const SizedBox(width: 4),
                      IconButton.filledTonal(
                        tooltip: 'WhatsApp customer',
                        visualDensity: VisualDensity.compact,
                        style: IconButton.styleFrom(
                          backgroundColor: RuvoColors.greenSoft,
                          foregroundColor: RuvoColors.green,
                        ),
                        onPressed: () => openRuvoWhatsApp(
                          context,
                          customerPhone,
                          message:
                              'Hi, this is your RUVO Rider regarding Order #${order['id']}.',
                        ),
                        icon: const Icon(Icons.chat_rounded, size: 17),
                      ),
                    ],
                    if (!history && directions != null) ...[
                      const SizedBox(width: 4),
                      IconButton.filledTonal(
                        tooltip: 'Open in Google Maps',
                        visualDensity: VisualDensity.compact,
                        style: IconButton.styleFrom(
                          backgroundColor: RuvoColors.surfaceTint,
                          foregroundColor: RuvoColors.text,
                        ),
                        onPressed: () async {
                          try {
                            if (await launchUrl(
                              directions,
                              mode: LaunchMode.externalApplication,
                            )) {
                              return;
                            }
                          } on PlatformException {
                            // Show the same feedback if the platform rejects the link.
                          }
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(behavior: SnackBarBehavior.floating, duration: Duration(seconds: 2), content: Text('Could not open Google Maps.'),
                              ),
                            );
                          }
                        },
                        icon: const Icon(Icons.pin_drop_rounded, size: 17),
                      ),
                    ] else if (hasPin) ...[
                      const SizedBox(width: 4),
                      IconButton.filledTonal(
                        tooltip: 'View delivery pin',
                        visualDensity: VisualDensity.compact,
                        style: IconButton.styleFrom(
                          backgroundColor: RuvoColors.surfaceTint,
                          foregroundColor: RuvoColors.text,
                        ),
                        onPressed: () => showFoodLocation(
                          context,
                          (order['latitude'] as num).toDouble(),
                          (order['longitude'] as num).toDouble(),
                        ),
                        icon: const Icon(Icons.pin_drop_outlined, size: 17),
                      ),
                    ],
                  ],
                ),
              ],
            ),

            const SizedBox(height: 10),

            // Cream rounded food item box with itemized prices
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: RuvoColors.background,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: RuvoColors.cardBorder),
              ),
              child: items.isEmpty
                  ? Text(
                      foodSummary,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: RuvoColors.text,
                      ),
                    )
                  : Column(
                      children: [
                        for (var i = 0; i < items.length; i++) ...[
                          if (i > 0) const SizedBox(height: 5),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '${items[i]['quantity']}× ${cleanRuvoDishName(items[i]['name'])}',
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w800,
                                    color: RuvoColors.text,
                                  ),
                                ),
                              ),
                              if (items[i]['price'] is num)
                                Text(
                                  'Rs. ${((items[i]['price'] as num) * ((items[i]['quantity'] as num?) ?? 1)).toInt()}',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                    color: RuvoColors.muted,
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
            ),

            if (order['rider_alert'] case final String alert
                when alert.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFFBEB),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFFDE68A)),
                ),
                child: Text(
                  alert,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF92400E),
                  ),
                ),
              ),
            ],

            // Bottom action row: Accept / Next Step + Finished button
            if (!history &&
                (onUpdate != null || onReportUnavailable != null)) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  if (onUpdate != null)
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor:
                              status == 'pending' || status == 'picked_up'
                              ? RuvoColors.green
                              : RuvoColors.orange,
                          foregroundColor: Colors.white,
                          minimumSize: const Size(0, 42),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: updating
                            ? null
                            : () => onUpdate!(
                                order['id'] as int,
                                status == 'picked_up'
                                    ? 'delivered'
                                    : 'start_delivery',
                              ),
                        child: Text(
                          status == 'picked_up'
                              ? 'Delivered ✓'
                              : status == 'pending'
                              ? 'Accept order'
                              : 'Start delivery',
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
                  if (onReportUnavailable != null) ...[
                    const SizedBox(width: 8),
                    Tooltip(
                      message: 'Food finished at hotel',
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          backgroundColor: const Color(0xFFFEF2F2),
                          foregroundColor: const Color(0xFFDC2626),
                          side: const BorderSide(color: Color(0xFFFECACA)),
                          minimumSize: const Size(0, 42),
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: updating ? null : onReportUnavailable,
                        icon: const Icon(
                          Icons.warning_amber_rounded,
                          size: 16,
                        ),
                        label: const Text(
                          'Finished',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class DriverFoodOrders extends StatefulWidget {
  const DriverFoodOrders({
    super.key,
    required this.token,
    this.request = ruvoRequest,
    this.history = false,
  });

  final String token;
  final bool history;
  final FoodRequest request;

  @override
  State<DriverFoodOrders> createState() => _DriverFoodOrdersState();
}

class _DriverFoodOrdersState extends State<DriverFoodOrders> {
  late Future<Map<String, dynamic>> orders = loadOrders();
  bool updating = false;
  Timer? _poll;
  bool _refreshFailed = false;
  Future<void>? _pendingRefresh;
  int _orderRevision = 0;

  @override
  void initState() {
    super.initState();
    if (!widget.history) {
      _poll = Timer.periodic(const Duration(seconds: 3), (_) {
        if (ModalRoute.of(context)?.isCurrent == true &&
            WidgetsBinding.instance.lifecycleState ==
                AppLifecycleState.resumed) {
          refresh();
        }
      });
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<Map<String, dynamic>> loadOrders() => widget.request(
    widget.history ? '/api/food/driver/history' : '/api/food/driver/orders',
    token: widget.token,
  );

  Future<void> refresh() => _pendingRefresh ??= _fetchOrders().whenComplete(
    () => _pendingRefresh = null,
  );

  Future<void> _fetchOrders() async {
    if (updating) return;
    final revision = _orderRevision;
    final previous = orders;
    try {
      final result = await loadOrders();
      if (mounted &&
          orders == previous &&
          revision == _orderRevision &&
          !updating) {
        setState(() {
          _refreshFailed = false;
          orders = Future.value(result);
        });
      }
    } catch (_) {
      if (mounted &&
          orders == previous &&
          revision == _orderRevision &&
          !updating &&
          !_refreshFailed) {
        setState(() => _refreshFailed = true);
      }
    }
  }

  Future<void> updateOrder(int id, String status) async {
    if (updating) return;
    _orderRevision++;
    setState(() => updating = true);
    try {
      await widget.request(
        '/api/food/driver/orders/$id/status',
        token: widget.token,
        body: {'status': status},
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(behavior: SnackBarBehavior.floating, duration: const Duration(seconds: 2), content: Text(
              error is RegistrationApiException
                  ? error.message
                  : 'Could not update delivery. Please try again.',
            ),
          ),
        );
      }
    } finally {
      await _pendingRefresh;
      if (mounted) {
        setState(() => updating = false);
        await refresh();
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.history ? 'Delivery history' : 'Food deliveries'),
      actions: [
        IconButton(
          onPressed: updating ? null : refresh,
          tooltip: 'Refresh orders',
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: FutureBuilder<Map<String, dynamic>>(
      future: orders,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done &&
            !snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(
            child: TextButton(
              onPressed: refresh,
              child: const Text('Try again'),
            ),
          );
        }
        final items = snapshot.data?['orders'] as List? ?? [];
        if (items.isEmpty && !_refreshFailed) {
          return Center(
            child: Text(
              widget.history
                  ? 'No completed deliveries yet.'
                  : 'No food deliveries ready yet.',
            ),
          );
        }
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (_refreshFailed)
              TextButton(
                onPressed: refresh,
                child: const Text(
                  'Could not refresh. Showing last loaded deliveries.',
                ),
              ),
            if (!widget.history &&
                items.any((order) => order['status'] == 'picked_up'))
              DriverLiveLocationControl(
                key: const ValueKey('driver-live-location'),
                token: widget.token,
                request: widget.request,
                locate: locateDriverCoordinates,
                watchLocation:
                    !kIsWeb && defaultTargetPlatform == TargetPlatform.android
                    ? watchAndroidDriverLocation
                    : null,
              ),
            for (final order in items)
              _RuvoRiderOrderCard(
                order: order as Map<String, dynamic>,
                history: widget.history,
                updating: updating,
                onUpdate: widget.history ? null : updateOrder,
              ),
          ],
        );
      },
    ),
  );
}

// =====================================================
// DASHBOARD TILE
// =====================================================

class DashboardTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  const DashboardTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      color: Colors.white,
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        onTap: onTap,
        contentPadding: const EdgeInsets.all(12),
        leading: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFFFFF0E6),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Icon(icon, color: AppColors.orange),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.arrow_forward_ios, size: 16),
      ),
    );
  }
}

// =====================================================
// AVAILABILITY MANAGEMENT SCREEN
// =====================================================

class AvailabilityScreen extends StatelessWidget {
  final AvailabilityController controller;
  final bool embedded;

  const AvailabilityScreen({
    super.key,
    required this.controller,
    this.embedded = false,
  });

  Future<void> chooseUnavailableUntil(BuildContext context) async {
    final now = DateTime.now();

    final date = await showDatePicker(
      context: context,
      initialDate: now.add(const Duration(days: 1)),
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
    );

    if (date == null || !context.mounted) return;

    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(now.add(const Duration(hours: 4))),
    );

    if (time == null || !context.mounted) return;

    final until = DateTime(
      date.year,
      date.month,
      date.day,
      time.hour,
      time.minute,
    );

    if (!until.isAfter(DateTime.now())) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(behavior: SnackBarBehavior.floating, duration: Duration(seconds: 2), content: Text('Choose a future return time.')),
      );
      return;
    }

    controller.unavailableUntil(until);
  }

  Future<void> chooseBreak(BuildContext context) async {
    final duration = await showModalBottomSheet<int>(
      context: context,
      builder: (context) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.all(20),
                child: Text(
                  'Choose your break',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
              ),

              for (final minutes in [15, 30, 60, 120])
                ListTile(
                  leading: const Icon(Icons.coffee, color: AppColors.orange),
                  title: Text('$minutes minutes'),
                  onTap: () {
                    Navigator.pop(context, minutes);
                  },
                ),
            ],
          ),
        );
      },
    );

    if (duration != null) {
      controller.takeBreak(duration);
    }
  }

  Future<void> editTime(BuildContext context, bool isStart) async {
    final selected = await showTimePicker(
      context: context,
      initialTime: isStart ? controller.startTime : controller.endTime,
    );

    if (selected == null) return;

    if (isStart) {
      controller.setStartTime(selected);
    } else {
      controller.setEndTime(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final content = AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        return ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (embedded)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text(
                  'Shift & availability',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: RuvoColors.text,
                  ),
                ),
              ),
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                color: controller.statusColor.withValues(alpha: 0.09),
                borderRadius: BorderRadius.circular(22),
              ),
              child: Column(
                children: [
                  Icon(
                    controller.status == DriverStatus.available
                        ? Icons.check_circle
                        : Icons.pause_circle,
                    size: 48,
                    color: controller.statusColor,
                  ),

                  const SizedBox(height: 12),

                  Text(
                    controller.statusLabel,
                    style: TextStyle(
                      fontSize: 25,
                      fontWeight: FontWeight.w900,
                      color: controller.statusColor,
                    ),
                  ),

                  const SizedBox(height: 8),

                  const Text(
                    'Manage when you receive delivery requests.',
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),

            const SizedBox(height: 25),

            const Text(
              'AVAILABILITY OPTIONS',
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
            ),

            const SizedBox(height: 12),

            AvailabilityOption(
              icon: Icons.check_circle,
              color: AppColors.green,
              title: 'Available',
              subtitle: 'Receive new delivery requests',
              onTap: controller.setAvailable,
            ),

            AvailabilityOption(
              icon: Icons.today,
              color: AppColors.orange,
              title: 'Unavailable Today',
              subtitle: 'Automatically return tomorrow',
              onTap: controller.unavailableToday,
            ),

            AvailabilityOption(
              icon: Icons.calendar_month,
              color: Colors.blue,
              title: 'Unavailable Until',
              subtitle: 'Choose your return date and time',
              onTap: () => chooseUnavailableUntil(context),
            ),

            AvailabilityOption(
              icon: Icons.coffee,
              color: Colors.brown,
              title: 'Take a Break',
              subtitle: 'Choose 15, 30, 60 or 120 minutes',
              onTap: () => chooseBreak(context),
            ),

            AvailabilityOption(
              icon: Icons.warning_amber_rounded,
              color: Colors.red,
              title: 'Emergency Off',
              subtitle: 'Immediately stop new assignments',
              onTap: controller.emergencyOff,
            ),

            AvailabilityOption(
              icon: Icons.hourglass_top,
              color: Colors.blueGrey,
              title: 'Busy Mode',
              subtitle: 'Finish current work before going offline',
              onTap: controller.setBusy,
            ),

            const SizedBox(height: 25),

            const Text(
              'CUSTOM WORK SCHEDULE',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w900),
            ),

            const SizedBox(height: 15),

            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: RuvoColors.cardBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Working Days',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),

                  const SizedBox(height: 15),

                  Wrap(
                    spacing: 7,
                    runSpacing: 7,
                    children: [
                      for (int i = 0; i < 7; i++)
                        ChoiceChip(
                          label: Text(
                            ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][i],
                          ),
                          labelStyle: TextStyle(
                            color: controller.workingDays[i]
                                ? RuvoColors.orangeDark
                                : RuvoColors.text,
                            fontWeight: FontWeight.w700,
                          ),
                          selected: controller.workingDays[i],
                          onSelected: (_) {
                            controller.toggleDay(i);
                          },
                          selectedColor: const Color(0xFFFFE4D1),
                        ),
                    ],
                  ),

                  const Divider(height: 35),

                  const Text(
                    'Working Hours',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),

                  const SizedBox(height: 15),

                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => editTime(context, true),
                          child: Column(
                            children: [
                              const Text('START'),
                              const SizedBox(height: 5),
                              Text(controller.startTime.format(context)),
                            ],
                          ),
                        ),
                      ),

                      const SizedBox(width: 12),

                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => editTime(context, false),
                          child: Column(
                            children: [
                              const Text('END'),
                              const SizedBox(height: 5),
                              Text(controller.endTime.format(context)),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 15),

                  const Text(
                    'Availability and schedule changes sync automatically with RUVO.',
                    style: TextStyle(fontSize: 11, color: AppColors.grey),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 20),
          ],
        );
      },
    );
    if (embedded) return content;
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Rider Availability',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: content,
    );
  }
}

// =====================================================
// AVAILABILITY OPTION
// =====================================================

class AvailabilityOption extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const AvailabilityOption({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      color: Colors.white,
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        onTap: onTap,
        contentPadding: const EdgeInsets.all(12),
        leading: CircleAvatar(
          backgroundColor: color.withValues(alpha: 0.12),
          child: Icon(icon, color: color),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.arrow_forward_ios, size: 15),
      ),
    );
  }
}


// =====================================================
// RIDER EARNINGS COCKPIT
// =====================================================

class DriverEarningsScreen extends StatefulWidget {
  const DriverEarningsScreen({
    super.key,
    required this.token,
    this.request = ruvoRequest,
    this.embedded = false,
  });

  final String token;
  final FoodRequest request;
  final bool embedded;

  @override
  State<DriverEarningsScreen> createState() => _DriverEarningsScreenState();
}

class _DriverEarningsScreenState extends State<DriverEarningsScreen> {
  late Future<Map<String, dynamic>> _earnings = _load();
  int _selectedDayIndex = 6;

  Future<Map<String, dynamic>> _load() =>
      widget.request('/api/food/driver/earnings', token: widget.token);

  void _refresh() => setState(() => _earnings = _load());

  String _rs(Object? amount) {
    final s = (amount ?? 0).toString().replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+(?!\d))'),
      (_) => ',',
    );
    return 'Rs. $s';
  }

  @override
  Widget build(BuildContext context) {
    final content = FutureBuilder<Map<String, dynamic>>(
      future: _earnings,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done &&
            !snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(
            child: TextButton(
              onPressed: _refresh,
              child: const Text('Could not load earnings. Retry'),
            ),
          );
        }
        final data = snapshot.data ?? const <String, dynamic>{};
        final daily = (data['daily'] as List? ?? const [])
            .cast<Map<String, dynamic>>();
        final recent = (data['recent'] as List? ?? const [])
            .cast<Map<String, dynamic>>();
        final maxDay = daily.fold<int>(
          250,
          (m, d) => max(m, (d['earnings'] as num? ?? 0).round()),
        );
        final safeIdx = daily.isEmpty
            ? 0
            : _selectedDayIndex.clamp(0, daily.length - 1);
        final selectedDay = daily.isEmpty ? null : daily[safeIdx];
        final avgRating = data['average_rating'];

        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (widget.embedded)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'My earnings',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: RuvoColors.text,
                      ),
                    ),
                    IconButton(
                      onPressed: _refresh,
                      tooltip: 'Refresh earnings',
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  ],
                ),
              ),
            // Style A Dark-Glass Earnings Hero Card
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: RuvoColors.darkDock,
                  borderRadius: BorderRadius.circular(24),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.18),
                      blurRadius: 16,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      selectedDay == null
                          ? 'TODAY\'S EARNINGS'
                          : '${selectedDay['label'].toString().toUpperCase()} PAYOUT (${selectedDay['date']})',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.0,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _rs(
                        selectedDay != null
                            ? selectedDay['earnings']
                            : data['today_earnings'],
                      ),
                      style: const TextStyle(
                        color: Color(0xFFFF8A3D),
                        fontSize: 32,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.6,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        _statPill(
                          'Trips',
                          '${selectedDay != null ? selectedDay['trips'] : data['today_trips'] ?? 0}',
                        ),
                        _statPill('This Week', _rs(data['week_earnings'])),
                        _statPill(
                          'Rating',
                          avgRating == null ? 'New' : '★ $avgRating',
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              // 7-Day Interactive Bar Chart
              if (daily.isNotEmpty)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Expanded(
                              child: Text(
                                'Last 7 days (tap a bar)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontWeight: FontWeight.w800),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              'All-time: ${_rs(data['total_earnings'])}',
                              style: const TextStyle(
                                color: RuvoColors.orangeDark,
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        SizedBox(
                          height: 126,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              for (var i = 0; i < daily.length; i++)
                                Expanded(
                                  child: GestureDetector(
                                    onTap: () =>
                                        setState(() => _selectedDayIndex = i),
                                    child: Column(
                                      mainAxisAlignment: MainAxisAlignment.end,
                                      children: [
                                        AnimatedContainer(
                                          duration: const Duration(
                                            milliseconds: 220,
                                          ),
                                          height: max(
                                            14.0,
                                            ((daily[i]['earnings'] as num? ??
                                                        0) /
                                                    maxDay) *
                                                78.0,
                                          ),
                                          margin: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: i == safeIdx
                                                ? RuvoColors.orange
                                                : RuvoColors.orangeBorder,
                                            borderRadius:
                                                const BorderRadius.vertical(
                                                  top: Radius.circular(8),
                                                ),
                                          ),
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          '${daily[i]['label']}',
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: i == safeIdx
                                                ? FontWeight.w800
                                                : FontWeight.w500,
                                            color: i == safeIdx
                                                ? RuvoColors.orangeDark
                                                : RuvoColors.muted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 16),
              const Text(
                'Recent completed payouts',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
              ),
              const SizedBox(height: 8),
              if (recent.isEmpty)
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'No completed deliveries yet. Deliver your first order to see payouts here!',
                    ),
                  ),
                )
              else
                for (final row in recent)
                  Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: const CircleAvatar(
                        backgroundColor: RuvoColors.greenSoft,
                        foregroundColor: RuvoColors.green,
                        child: Icon(Icons.check_rounded),
                      ),
                      title: Text(
                        'Order #${row['order_id']}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                        ),
                      ),
                      subtitle: Text(
                        row['rating'] != null
                            ? '${row['seller_name']} · ${row['date']} · ★ ${row['rating']}'
                            : '${row['seller_name']} · ${row['date']}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: RuvoColors.muted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      trailing: Text(
                        '+${_rs(row['payout'])}',
                        style: const TextStyle(
                          color: RuvoColors.green,
                          fontWeight: FontWeight.w800,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  ),
            ],
          );
        },
      );
    if (widget.embedded) return content;
    return Scaffold(
      backgroundColor: RuvoColors.background,
      appBar: AppBar(
        title: const Text('My earnings'),
        actions: [
          IconButton(
            onPressed: _refresh,
            tooltip: 'Refresh earnings',
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: content,
    );
  }

  Widget _statPill(String label, String value) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        style: const TextStyle(color: Color(0xFFFFE4CC), fontSize: 11),
      ),
      const SizedBox(height: 2),
      Text(
        value,
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w800,
          fontSize: 15,
        ),
      ),
    ],
  );
}
