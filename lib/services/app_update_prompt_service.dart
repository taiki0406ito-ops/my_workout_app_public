import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

class IosSoftUpdatePrompt {
  const IosSoftUpdatePrompt({
    required this.currentVersion,
    required this.latestVersion,
    required this.storeUrl,
    required this.promptIntervalDays,
  });

  final String currentVersion;
  final String latestVersion;
  final String storeUrl;
  final int promptIntervalDays;
}

class AppUpdatePromptService {
  static const String firestoreCollection = 'settings';
  static const String firestoreDocument = 'app_update';
  static const String dismissedVersionPrefsKey =
      'soft_update_prompt.dismissed_version';
  static const String nextPromptAtPrefsKey =
      'soft_update_prompt.next_prompt_at_ms';

  Future<IosSoftUpdatePrompt?> loadPendingIosPrompt() async {
    if (kIsWeb || !Platform.isIOS) {
      return null;
    }

    try {
      final packageInfo = await PackageInfo.fromPlatform();
      final installerStore = packageInfo.installerStore?.trim();
      final currentVersion = packageInfo.version.trim();

      if (kDebugMode) {
        debugPrint(
          '[SoftUpdate] loadPendingIosPrompt start '
          'currentVersion=$currentVersion '
          'installerStore=${installerStore ?? "(null)"} '
          'debug=$kDebugMode',
        );
      }

      // Keep production App Store-only behavior, but allow debug builds to
      // exercise the dialog on real devices and simulators.
      if (!kDebugMode && installerStore != 'com.apple') {
        return null;
      }

      final snapshot = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection(firestoreCollection).doc(firestoreDocument).get();
      final data = snapshot.data();

      if (kDebugMode) {
        debugPrint(
          '[SoftUpdate] firestore snapshot '
          'exists=${snapshot.exists} data=$data',
        );
      }

      if (!snapshot.exists) {
        return null;
      }

      if (data == null) {
        return null;
      }

      final enabled = data['enabled'] == true;
      final latestVersion = _trimmedString(data['iosLatestVersion']);
      final storeUrl = _trimmedString(data['iosStoreUrl']);
      final promptIntervalDays = _positiveInt(data['promptIntervalDays']) ?? 3;

      if (kDebugMode) {
        debugPrint(
          '[SoftUpdate] parsed settings '
          'enabled=$enabled '
          'latestVersion=$latestVersion '
          'storeUrl=$storeUrl '
          'promptIntervalDays=$promptIntervalDays',
        );
      }

      if (!enabled || latestVersion.isEmpty || storeUrl.isEmpty) {
        return null;
      }

      final storeUri = Uri.tryParse(storeUrl);
      if (storeUri == null || !storeUri.hasScheme) {
        return null;
      }

      if (currentVersion.isEmpty) {
        return null;
      }

      final comparison = compareVersions(currentVersion, latestVersion);
      if (kDebugMode) {
        debugPrint(
          '[SoftUpdate] version comparison '
          'currentVersion=$currentVersion '
          'latestVersion=$latestVersion '
          'result=$comparison',
        );
      }
      if (comparison >= 0) {
        return null;
      }

      final prefs = await SharedPreferences.getInstance();
      if (_isPromptDeferred(prefs: prefs, latestVersion: latestVersion)) {
        return null;
      }

      return IosSoftUpdatePrompt(
        currentVersion: currentVersion,
        latestVersion: latestVersion,
        storeUrl: storeUrl,
        promptIntervalDays: promptIntervalDays,
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
          '❌ soft update prompt check failed: '
          'type=${e.runtimeType} error=$e',
        );
      }
      return null;
    }
  }

  Future<void> deferPrompt(IosSoftUpdatePrompt prompt) async {
    final prefs = await SharedPreferences.getInstance();
    final effectiveDays = prompt.promptIntervalDays < 1
        ? 1
        : prompt.promptIntervalDays;
    final nextPromptAt = DateTime.now().add(Duration(days: effectiveDays));

    await prefs.setString(dismissedVersionPrefsKey, prompt.latestVersion);
    await prefs.setInt(
      nextPromptAtPrefsKey,
      nextPromptAt.millisecondsSinceEpoch,
    );
  }

  Future<bool> openStore(IosSoftUpdatePrompt prompt) async {
    final uri = Uri.tryParse(prompt.storeUrl);
    if (uri == null || !uri.hasScheme) {
      return false;
    }

    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  static int compareVersions(String currentVersion, String latestVersion) {
    final currentParts = _extractVersionParts(currentVersion);
    final latestParts = _extractVersionParts(latestVersion);

    if (currentParts.isEmpty || latestParts.isEmpty) {
      return 0;
    }

    final maxLength = currentParts.length > latestParts.length
        ? currentParts.length
        : latestParts.length;

    for (int i = 0; i < maxLength; i++) {
      final currentPart = i < currentParts.length ? currentParts[i] : 0;
      final latestPart = i < latestParts.length ? latestParts[i] : 0;

      if (currentPart != latestPart) {
        return currentPart.compareTo(latestPart);
      }
    }

    return 0;
  }

  static List<int> _extractVersionParts(String version) {
    final matches = RegExp(r'\d+').allMatches(version);
    return matches
        .map((match) => int.tryParse(match.group(0) ?? ''))
        .whereType<int>()
        .toList();
  }

  bool _isPromptDeferred({
    required SharedPreferences prefs,
    required String latestVersion,
  }) {
    final dismissedVersion = prefs.getString(dismissedVersionPrefsKey);
    final nextPromptAtMs = prefs.getInt(nextPromptAtPrefsKey);
    final isDeferred =
        dismissedVersion == latestVersion &&
        nextPromptAtMs != null &&
        DateTime.now().millisecondsSinceEpoch < nextPromptAtMs;

    if (kDebugMode) {
      debugPrint(
        '[SoftUpdate] defer check '
        'dismissedVersion=${dismissedVersion ?? "(null)"} '
        'nextPromptAtMs=${nextPromptAtMs ?? "(null)"} '
        'latestVersion=$latestVersion '
        'isDeferred=$isDeferred',
      );
    }

    return isDeferred;
  }

  static String _trimmedString(Object? value) {
    if (value is! String) {
      return '';
    }
    return value.trim();
  }

  static int? _positiveInt(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    return null;
  }
}
