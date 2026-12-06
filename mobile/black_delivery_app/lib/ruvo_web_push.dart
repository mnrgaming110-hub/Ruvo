import 'dart:js_interop';

@JS('ruvoEnableWebPush')
external JSPromise<JSString> _enable();

@JS('ruvoCurrentWebPush')
external JSPromise<JSString> _current();

@JS('ruvoDisableWebPush')
external JSPromise<JSString> _disable();

Future<String> enableWebPush() async => (await _enable().toDart).toDart;
Future<String> disableWebPush() async => (await _disable().toDart).toDart;
Future<String> currentWebPush() async => (await _current().toDart).toDart;
