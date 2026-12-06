import 'dart:js_interop';

@JS('ruvoPlayRing')
external void _ruvoPlayRing(JSString style, JSNumber durationMs);

@JS('ruvoStopRing')
external void _ruvoStopRing();

void playWebRing(String style, int durationMs) {
  try {
    _ruvoPlayRing(style.toJS, durationMs.toJS);
  } catch (_) {}
}

void stopWebRing() {
  try {
    _ruvoStopRing();
  } catch (_) {}
}
