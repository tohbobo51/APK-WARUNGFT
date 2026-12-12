import 'dart:async';
import 'dart:ui';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';

/// Reports release crashes without forwarding exception text, user identifiers,
/// message content, emails, tokens, or other request/application data.
class CrashReporting {
  static Future<void> init() async {
    if (Firebase.apps.isEmpty) return;
    try {
      final crashlytics = FirebaseCrashlytics.instance;
      await crashlytics.setCrashlyticsCollectionEnabled(!kDebugMode);

      FlutterError.onError = (details) {
        // Do not send details.exception: request and chat data can leak into
        // exception strings from third-party libraries.
        unawaited(crashlytics.recordFlutterFatalError(FlutterErrorDetails(
          exception: StateError('Unhandled Flutter framework error'),
          stack: details.stack,
          library: 'Flutter framework',
        )).catchError((_) {}));
        if (kDebugMode) FlutterError.presentError(details);
      };

      PlatformDispatcher.instance.onError = (error, stack) {
        // Keep the stack for diagnosis but replace the raw exception payload.
        unawaited(crashlytics.recordError(
          StateError('Unhandled asynchronous application error'),
          stack,
          fatal: true,
          reason: 'Unhandled asynchronous application error',
        ).catchError((_) {}));
        return true;
      };
    } catch (_) {
      // Crash reporting must never prevent the chat app from starting.
    }
  }
}
