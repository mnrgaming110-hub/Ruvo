import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

import 'ruvo_ring_web_stub.dart'
    if (dart.library.js_interop) 'ruvo_ring_web_impl.dart' as web_ring;
import 'ruvo_theme.dart';

class RuvoRingConfig {
  const RuvoRingConfig({
    required this.enabled,
    required this.style,
    required this.durationSec,
  });

  final bool enabled;
  final String style; // 'classic_ring' | 'kitchen_bell' | 'alarm_siren' | 'door_chime'
  final int durationSec; // 5 | 10 | 15 | 30
}

/// Customizable loud ring alert controller for both RUVO Rider (new orders)
/// and RUVO Order (rider on the way / food arrived).
class RuvoRing {
  RuvoRing._();

  static const _channel = MethodChannel('ruvo/notify');
  static const _storage = FlutterSecureStorage();
  static final Map<String, RuvoRingConfig> _cache = {};
  static final Map<String, DateTime> _recentTriggerKeys = {};

  static const validStyles = {
    'classic_ring',
    'kitchen_bell',
    'alarm_siren',
    'door_chime',
  };

  static String _enabledKey(String role) => 'ruvo_ring_enabled_$role';
  static String _styleKey(String role) => 'ruvo_ring_style_$role';
  static String _durKey(String role) => 'ruvo_ring_dur_$role';

  static String _defaultStyle(String role) =>
      role == 'driver' ? 'classic_ring' : 'door_chime';

  static int _defaultDuration(String role) => role == 'driver' ? 15 : 10;

  static Future<RuvoRingConfig> load(String role) async {
    if (_cache.containsKey(role)) return _cache[role]!;
    try {
      final rawEnabled = await _storage.read(key: _enabledKey(role));
      final rawStyle = await _storage.read(key: _styleKey(role));
      final rawDur = await _storage.read(key: _durKey(role));
      final parsedDur = int.tryParse(rawDur ?? '');
      final cfg = RuvoRingConfig(
        enabled: rawEnabled == null ? true : rawEnabled == 'true',
        style: validStyles.contains(rawStyle) ? rawStyle! : _defaultStyle(role),
        durationSec: (parsedDur != null && const {5, 10, 15, 30}.contains(parsedDur))
            ? parsedDur
            : _defaultDuration(role),
      );
      _cache[role] = cfg;
      unawaited(_syncNativePrefs(role, cfg));
      return cfg;
    } catch (_) {
      return RuvoRingConfig(
        enabled: true,
        style: _defaultStyle(role),
        durationSec: _defaultDuration(role),
      );
    }
  }

  static Future<void> save(String role, RuvoRingConfig config) async {
    _cache[role] = config;
    try {
      await _storage.write(
        key: _enabledKey(role),
        value: config.enabled ? 'true' : 'false',
      );
      await _storage.write(key: _styleKey(role), value: config.style);
      await _storage.write(
        key: _durKey(role),
        value: '${config.durationSec}',
      );
    } catch (_) {}
    await _syncNativePrefs(role, config);
  }

  static Future<void> _syncNativePrefs(String role, RuvoRingConfig config) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>('syncRingPrefs', {
        'role': role,
        'enabled': config.enabled,
        'style': config.style,
        'durationSec': config.durationSec,
      });
    } catch (_) {}
  }

  static Future<void> playIfEnabled(String role, {String? dedupKey}) async {
    if (dedupKey != null && dedupKey.isNotEmpty) {
      final now = DateTime.now();
      _recentTriggerKeys.removeWhere(
        (_, ts) => now.difference(ts) > const Duration(seconds: 25),
      );
      if (_recentTriggerKeys.containsKey(dedupKey)) return;
      _recentTriggerKeys[dedupKey] = now;
    }
    final cfg = await load(role);
    if (!cfg.enabled) return;
    await playStyle(
      cfg.style,
      durationMs: cfg.durationSec * 1000,
      dedupKey: dedupKey,
    );
  }

  static Future<void> playStyle(
    String style, {
    int durationMs = 10000,
    String? dedupKey,
  }) async {
    if (kIsWeb) {
      web_ring.playWebRing(style, durationMs);
      return;
    }
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('playRing', {
        'style': style,
        'durationMs': durationMs,
        'dedupKey': ?dedupKey,
      });
    } catch (_) {}
  }

  static Future<void> stop() async {
    if (kIsWeb) {
      web_ring.stopWebRing();
      return;
    }
    if (defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('stopRing');
    } catch (_) {}
  }
}

class RuvoRingSettingsCard extends StatefulWidget {
  const RuvoRingSettingsCard({super.key, required this.role});

  final String role; // 'driver' | 'customer'

  @override
  State<RuvoRingSettingsCard> createState() => _RuvoRingSettingsCardState();
}

class _RuvoRingSettingsCardState extends State<RuvoRingSettingsCard> {
  bool _enabled = true;
  late String _style = widget.role == 'driver' ? 'classic_ring' : 'door_chime';
  late int _durationSec = widget.role == 'driver' ? 15 : 10;
  bool _testing = false;
  Timer? _previewTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _previewTimer?.cancel();
    if (_testing) unawaited(RuvoRing.stop());
    super.dispose();
  }

  Future<void> _load() async {
    final cfg = await RuvoRing.load(widget.role);
    if (!mounted) return;
    setState(() {
      _enabled = cfg.enabled;
      _style = cfg.style;
      _durationSec = cfg.durationSec;
    });
  }

  Future<void> _update({bool? enabled, String? style, int? durationSec}) async {
    final next = RuvoRingConfig(
      enabled: enabled ?? _enabled,
      style: style ?? _style,
      durationSec: durationSec ?? _durationSec,
    );
    setState(() {
      _enabled = next.enabled;
      _style = next.style;
      _durationSec = next.durationSec;
    });
    await RuvoRing.save(widget.role, next);
  }

  void _preview(String style) {
    _previewTimer?.cancel();
    setState(() => _testing = true);
    unawaited(RuvoRing.playStyle(style, durationMs: 3500));
    _previewTimer = Timer(const Duration(milliseconds: 3600), () {
      if (mounted) setState(() => _testing = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final isRider = widget.role == 'driver';
    final title = isRider ? 'New Order Loud Ring' : 'Delivery Arrival Ring';
    final subtitle = isRider
        ? 'Customize your loud ring when a new order arrives'
        : 'Customize your ring when food is on the way or arrives';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: RuvoColors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: RuvoColors.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.notifications_active,
                color: RuvoColors.orange,
                size: 22,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                        color: RuvoColors.text,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 12,
                        color: RuvoColors.muted,
                      ),
                    ),
                  ],
                ),
              ),
              Switch.adaptive(
                value: _enabled,
                onChanged: (v) {
                  if (!v && _testing) {
                    setState(() => _testing = false);
                    unawaited(RuvoRing.stop());
                  }
                  unawaited(_update(enabled: v));
                },
              ),
            ],
          ),
          if (_enabled) ...[
            const SizedBox(height: 12),
            const Text(
              'Ring Sound',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: RuvoColors.muted,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final opt in [
                  (id: 'classic_ring', label: 'Classic Ring'),
                  (id: 'kitchen_bell', label: 'Order Bell'),
                  (id: 'alarm_siren', label: 'Alarm Pulse'),
                  (id: 'door_chime', label: 'Arrival Chime'),
                ])
                  ChoiceChip(
                    label: Text(opt.label),
                    selected: _style == opt.id,
                    onSelected: (_) {
                      unawaited(_update(style: opt.id));
                      _preview(opt.id);
                    },
                  ),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              'Ring Duration',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: RuvoColors.muted,
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final sec in const [5, 10, 15, 30])
                  ChoiceChip(
                    label: Text('${sec}s'),
                    selected: _durationSec == sec,
                    onSelected: (_) => unawaited(_update(durationSec: sec)),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: () {
                    if (_testing) {
                      _previewTimer?.cancel();
                      setState(() => _testing = false);
                      unawaited(RuvoRing.stop());
                    } else {
                      _preview(_style);
                    }
                  },
                  icon: Icon(
                    _testing ? Icons.stop : Icons.volume_up,
                    size: 18,
                  ),
                  label: Text(_testing ? 'Stop ring' : 'Test ring'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
