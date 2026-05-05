import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import 'ad_manager.dart';
import 'analytics_service.dart';
import 'att_service.dart';

enum IosPrivacyFlowStage { idle, running, completed, failed }

@immutable
class IosPrivacyFlowState {
  const IosPrivacyFlowState({
    required this.stage,
    required this.adMode,
    required this.canRequestAds,
    required this.privacyOptionsRequirementStatus,
    this.attStatus,
    this.lastError,
  });

  const IosPrivacyFlowState.initial()
    : stage = IosPrivacyFlowStage.idle,
      adMode = AdMode.disabled,
      canRequestAds = false,
      privacyOptionsRequirementStatus = PrivacyOptionsRequirementStatus.unknown,
      attStatus = null,
      lastError = null;

  final IosPrivacyFlowStage stage;
  final AdMode adMode;
  final bool canRequestAds;
  final PrivacyOptionsRequirementStatus privacyOptionsRequirementStatus;
  final AttAuthorizationStatus? attStatus;
  final String? lastError;

  bool get isFlowComplete => stage == IosPrivacyFlowStage.completed;

  bool get canOpenPrivacyOptions =>
      isFlowComplete &&
      privacyOptionsRequirementStatus ==
          PrivacyOptionsRequirementStatus.required;

  IosPrivacyFlowState copyWith({
    IosPrivacyFlowStage? stage,
    AdMode? adMode,
    bool? canRequestAds,
    PrivacyOptionsRequirementStatus? privacyOptionsRequirementStatus,
    AttAuthorizationStatus? attStatus,
    String? lastError,
    bool clearLastError = false,
  }) {
    return IosPrivacyFlowState(
      stage: stage ?? this.stage,
      adMode: adMode ?? this.adMode,
      canRequestAds: canRequestAds ?? this.canRequestAds,
      privacyOptionsRequirementStatus:
          privacyOptionsRequirementStatus ??
          this.privacyOptionsRequirementStatus,
      attStatus: attStatus ?? this.attStatus,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
    );
  }
}

class PrivacyFlowService {
  PrivacyFlowService._();

  static final PrivacyFlowService instance = PrivacyFlowService._();

  static const String privacyPolicyUrl = 'https://sites.google.com/view/tanotore-privacy-policy/';

  final ValueNotifier<IosPrivacyFlowState> stateNotifier =
      ValueNotifier<IosPrivacyFlowState>(const IosPrivacyFlowState.initial());

  Completer<void>? _flowCompleter;

  ValueListenable<IosPrivacyFlowState> get stateListenable => stateNotifier;
  IosPrivacyFlowState get state => stateNotifier.value;
  bool get isPrivacyPolicyConfigured => privacyPolicyUrl.trim().isNotEmpty;

  Future<void> ensureIosPrivacyFlowCompleted() async {
    if (kIsWeb || !Platform.isIOS) {
      debugPrint('[Privacy] ensureIosPrivacyFlowCompleted skipped: platform is not iOS.');
      return;
    }

    if (state.isFlowComplete) {
      debugPrint(
        '[Privacy] ensureIosPrivacyFlowCompleted skipped: already completed. '
        'stage=${state.stage}, canRequestAds=${state.canRequestAds}, '
        'att=${state.attStatus?.name}, adMode=${state.adMode}',
      );
      return;
    }

    final existingCompleter = _flowCompleter;
    if (existingCompleter != null) {
      debugPrint(
        '[Privacy] ensureIosPrivacyFlowCompleted waiting for existing flow. '
        'stage=${state.stage}',
      );
      await existingCompleter.future;
      return;
    }

    final completer = Completer<void>();
    _flowCompleter = completer;
    _setState(
      state.copyWith(stage: IosPrivacyFlowStage.running, clearLastError: true),
    );
    debugPrint('[Privacy] iOS privacy flow start.');

    try {
      final consentResult = await _runConsentFlow();
      debugPrint(
        '[Privacy] ATT phase start. canRequestAds=${consentResult.canRequestAds}, '
        'privacyOptionsRequirementStatus='
        '${consentResult.privacyOptionsRequirementStatus.name}',
      );
      final attStatus = await AttService.instance
          .ensureTrackingAuthorizationIfNeeded();
      debugPrint('[Privacy] ATT result: ${attStatus.name}');
      final adMode = _determineAdMode(
        attStatus: attStatus,
        canRequestAds: consentResult.canRequestAds,
      );
      debugPrint('[Privacy] Ad mode determined: $adMode');

      debugPrint(
        '[Privacy] Calling AdManager.configureAfterIosPrivacyFlow('
        'canRequestAds=${consentResult.canRequestAds}, mode=$adMode)',
      );
      await AdManager.configureAfterIosPrivacyFlow(
        canRequestAds: consentResult.canRequestAds,
        mode: adMode,
      );
      debugPrint('[Privacy] AdManager.configureAfterIosPrivacyFlow completed.');
      await AnalyticsService().configureAfterIosPrivacyFlow(adMode: adMode);

      _setState(
        state.copyWith(
          stage: IosPrivacyFlowStage.completed,
          adMode: adMode,
          canRequestAds: consentResult.canRequestAds,
          privacyOptionsRequirementStatus:
              consentResult.privacyOptionsRequirementStatus,
          attStatus: attStatus,
          clearLastError: true,
        ),
      );

      debugPrint(
        '[Privacy] iOS flow completed. '
        'canRequestAds=${consentResult.canRequestAds}, '
        'privacyOptionsRequirementStatus='
        '${consentResult.privacyOptionsRequirementStatus.name}, '
        'att=${attStatus.name}, '
        'adMode=$adMode',
      );
    } catch (e) {
      AdManager.completeIosPrivacyFlowWithoutAds();
      _setState(
        state.copyWith(
          stage: IosPrivacyFlowStage.failed,
          adMode: AdMode.disabled,
          canRequestAds: false,
          privacyOptionsRequirementStatus:
              PrivacyOptionsRequirementStatus.unknown,
          lastError: '$e',
        ),
      );
      debugPrint('[Privacy] iOS flow failed: $e');
    } finally {
      completer.complete();
    }
  }

  Future<bool> showPrivacyOptionsFormIfRequired() async {
    if (kIsWeb || !Platform.isIOS) {
      return false;
    }

    if (!state.canOpenPrivacyOptions) {
      return false;
    }

    final formError = await _showPrivacyOptionsForm();
    if (formError != null) {
      _setState(state.copyWith(lastError: formError.message));
      if (kDebugMode) {
        debugPrint(
          '[Privacy] Privacy options form failed: '
          '${formError.errorCode} ${formError.message}',
        );
      }
      return false;
    }

    final canRequestAds = await ConsentInformation.instance.canRequestAds();
    final attStatus =
        state.attStatus ??
        await AttService.instance.getTrackingAuthorizationStatus();
    final adMode = _determineAdMode(
      attStatus: attStatus,
      canRequestAds: canRequestAds,
    );

    await AdManager.configureAfterIosPrivacyFlow(
      canRequestAds: canRequestAds,
      mode: adMode,
    );
    await AnalyticsService().configureAfterIosPrivacyFlow(adMode: adMode);

    _setState(
      state.copyWith(
        stage: IosPrivacyFlowStage.completed,
        adMode: adMode,
        canRequestAds: canRequestAds,
        attStatus: attStatus,
        clearLastError: true,
      ),
    );

    if (kDebugMode) {
      debugPrint(
        '[Privacy] Privacy options updated. '
        'canRequestAds=$canRequestAds, adMode=$adMode',
      );
    }

    return true;
  }

  Future<_ConsentFlowResult> _runConsentFlow() async {
    final params = ConsentRequestParameters(tagForUnderAgeOfConsent: false);

    debugPrint('[Privacy] requestConsentInfoUpdate start.');
    await _requestConsentInfoUpdate(params);

    debugPrint('[Privacy] loadAndShowConsentFormIfRequired start.');
    final formError = await _loadAndShowConsentFormIfRequired();
    if (formError == null) {
      debugPrint('[Privacy] loadAndShowConsentFormIfRequired result: no error.');
    } else {
      debugPrint(
        '[Privacy] loadAndShowConsentFormIfRequired result: '
        'errorCode=${formError.errorCode}, message=${formError.message}',
      );
    }
    if (formError != null) {
      throw StateError(
        'Consent form failed: ${formError.errorCode} ${formError.message}',
      );
    }

    final canRequestAds = await ConsentInformation.instance.canRequestAds();
    final privacyOptionsRequirementStatus = await ConsentInformation.instance
        .getPrivacyOptionsRequirementStatus();
    debugPrint(
      '[Privacy] Consent state resolved. '
      'canRequestAds=$canRequestAds, '
      'privacyOptionsRequirementStatus=${privacyOptionsRequirementStatus.name}',
    );

    return _ConsentFlowResult(
      canRequestAds: canRequestAds,
      privacyOptionsRequirementStatus: privacyOptionsRequirementStatus,
    );
  }

  Future<void> _requestConsentInfoUpdate(
    ConsentRequestParameters params,
  ) async {
    final completer = Completer<void>();

    ConsentInformation.instance.requestConsentInfoUpdate(
      params,
      () {
        debugPrint('[Privacy] requestConsentInfoUpdate success.');
        completer.complete();
      },
      (formError) {
        debugPrint(
          '[Privacy] requestConsentInfoUpdate failed: '
          'errorCode=${formError.errorCode}, message=${formError.message}',
        );
        completer.completeError(
          StateError(
            'Consent info update failed: '
            '${formError.errorCode} ${formError.message}',
          ),
        );
      },
    );

    await completer.future;
  }

  Future<FormError?> _loadAndShowConsentFormIfRequired() {
    final completer = Completer<FormError?>();

    debugPrint(
      '[UMPProbe] present_start at=${DateTime.now().toIso8601String()}',
    );

    ConsentForm.loadAndShowConsentFormIfRequired((formError) {
      debugPrint(
        '[UMPProbe] present_end error=${formError?.message ?? "none"} '
        'at=${DateTime.now().toIso8601String()}',
      );
      if (formError == null) {
        debugPrint(
          '[Privacy] Consent form completed or not required without error.',
        );
      } else {
        debugPrint(
          '[Privacy] Consent form callback error: '
          'errorCode=${formError.errorCode}, message=${formError.message}',
        );
      }
      completer.complete(formError);
    });

    return completer.future;
  }

  Future<FormError?> _showPrivacyOptionsForm() {
    final completer = Completer<FormError?>();

    ConsentForm.showPrivacyOptionsForm((formError) {
      completer.complete(formError);
    });

    return completer.future;
  }

  AdMode _determineAdMode({
    required AttAuthorizationStatus attStatus,
    required bool canRequestAds,
  }) {
    late final AdMode resolvedMode;
    if (!canRequestAds) {
      resolvedMode = AdMode.disabled;
    } else if (attStatus == AttAuthorizationStatus.authorized) {
      resolvedMode = AdMode.standard;
    } else {
      resolvedMode = AdMode.nonPersonalized;
    }

    debugPrint(
      '[Privacy] determineAdMode: '
      'canRequestAds=$canRequestAds, att=${attStatus.name}, result=$resolvedMode',
    );
    return resolvedMode;
  }

  void _setState(IosPrivacyFlowState nextState) {
    stateNotifier.value = nextState;
  }
}

class _ConsentFlowResult {
  const _ConsentFlowResult({
    required this.canRequestAds,
    required this.privacyOptionsRequirementStatus,
  });

  final bool canRequestAds;
  final PrivacyOptionsRequirementStatus privacyOptionsRequirementStatus;
}
