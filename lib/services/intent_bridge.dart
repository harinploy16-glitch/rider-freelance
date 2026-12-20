import 'package:flutter/services.dart';

/// Receives incoming shared text / Google Maps / geo: links from Android MainActivity.
class IntentBridge {
  static const _channel = MethodChannel('delivery_navigator/intent');

  static void listen(void Function(String incomingText) onIncoming) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onIncomingLink') {
        final text = (call.arguments as String? ?? '').trim();
        if (text.isNotEmpty) {
          onIncoming(text);
        }
      }
    });

    // Fetch initial intent that launched the app (if any)
    _channel.invokeMethod<String>('getInitialLink').then((text) {
      final cleaned = (text ?? '').trim();
      if (cleaned.isNotEmpty) {
        onIncoming(cleaned);
      }
    }).catchError((_) {});
  }

  static Future<void> shareText(String text) async {
    try {
      await _channel.invokeMethod('shareText', {'text': text});
    } catch (_) {}
  }
}
