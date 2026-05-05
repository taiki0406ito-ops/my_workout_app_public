import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum AttAuthorizationStatus {
  notDetermined,
  restricted,
  denied,
  authorized,
  notSupported,
  unknown,
}

class AttService {
  AttService._();

  static final AttService instance = AttService._();
  static const MethodChannel _channel =
      MethodChannel('com.itotaiki.myWorkoutApp/att');

  Future<AttAuthorizationStatus> getTrackingAuthorizationStatus() async {
    if (kIsWeb || !Platform.isIOS) {
      debugPrint('[ATT] Skip status check: platform is not iOS');
      return AttAuthorizationStatus.notSupported;
    }

    final rawStatus = await _invokeStringMethod('getTrackingAuthorizationStatus');
    final status = _parseStatus(rawStatus);
    debugPrint(
      '[ATT] Current trackingAuthorizationStatus: ${status.name} '
      '(raw=${rawStatus ?? "null"})',
    );
    return status;
  }

  Future<AttAuthorizationStatus> requestTrackingAuthorization() async {
    if (kIsWeb || !Platform.isIOS) {
      debugPrint('[ATT] Skip request: platform is not iOS');
      return AttAuthorizationStatus.notSupported;
    }

    debugPrint('[ATT] About to invoke requestTrackingAuthorization.');
    final rawStatus = await _invokeStringMethod('requestTrackingAuthorization');
    final status = _parseStatus(rawStatus);
    debugPrint(
      '[ATT] requestTrackingAuthorization result: ${status.name} '
      '(raw=${rawStatus ?? "null"})',
    );
    return status;
  }

  Future<AttAuthorizationStatus> ensureTrackingAuthorizationIfNeeded() async {
    final currentStatus = await getTrackingAuthorizationStatus();
    debugPrint(
      '[ATTProbe] branch currentStatus=${currentStatus.name} '
      'action=${currentStatus == AttAuthorizationStatus.notDetermined ? "request" : "skip"} '
      'at=${DateTime.now().toIso8601String()}',
    );

    if (currentStatus != AttAuthorizationStatus.notDetermined) {
      debugPrint(
        '[ATT] Request skipped: current status is ${currentStatus.name}',
      );
      return currentStatus;
    }

    debugPrint('[ATT] Status is notDetermined. Requesting authorization...');
    return requestTrackingAuthorization();
  }

  Future<String?> _invokeStringMethod(String method) async {
    try {
      return await _channel.invokeMethod<String>(method);
    } on MissingPluginException catch (e) {
      debugPrint(
        '[ATT] MissingPluginException while calling $method: $e',
      );
      return null;
    } on PlatformException catch (e) {
      debugPrint(
        '[ATT] PlatformException while calling $method: ${e.code} ${e.message}',
      );
      return null;
    } catch (e) {
      debugPrint('[ATT] Unexpected error while calling $method: $e');
      return null;
    }
  }

  AttAuthorizationStatus _parseStatus(String? rawStatus) {
    switch (rawStatus) {
      case 'notDetermined':
        return AttAuthorizationStatus.notDetermined;
      case 'restricted':
        return AttAuthorizationStatus.restricted;
      case 'denied':
        return AttAuthorizationStatus.denied;
      case 'authorized':
        return AttAuthorizationStatus.authorized;
      case 'notSupported':
        return AttAuthorizationStatus.notSupported;
      default:
        return AttAuthorizationStatus.unknown;
    }
  }
}
