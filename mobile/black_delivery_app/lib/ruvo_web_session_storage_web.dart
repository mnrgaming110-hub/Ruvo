import 'dart:js_interop';

@JS('window.localStorage.getItem')
external JSString? _lsGet(JSString key);

@JS('window.localStorage.setItem')
external void _lsSet(JSString key, JSString value);

@JS('window.localStorage.removeItem')
external void _lsRemove(JSString key);

String? webSessionRead(String key) {
  try {
    return _lsGet(key.toJS)?.toDart;
  } catch (_) {
    return null;
  }
}

void webSessionWrite(String key, String value) {
  try {
    _lsSet(key.toJS, value.toJS);
  } catch (_) {
    // Ignore storage quota or private-mode errors.
  }
}

void webSessionDelete(String key) {
  try {
    _lsRemove(key.toJS);
  } catch (_) {
    // Ignore private-mode errors.
  }
}
