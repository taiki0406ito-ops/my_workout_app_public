import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

enum AdMode { standard, nonPersonalized, disabled }

@immutable
class AdRuntimeState {
  const AdRuntimeState({
    required this.mode,
    required this.isPrivacyFlowResolved,
    required this.isInitialized,
  });

  const AdRuntimeState.initial()
    : mode = AdMode.disabled,
      isPrivacyFlowResolved = false,
      isInitialized = false;

  final AdMode mode;
  final bool isPrivacyFlowResolved;
  final bool isInitialized;

  bool get canLoadAds => isInitialized && mode != AdMode.disabled;

  AdRuntimeState copyWith({
    AdMode? mode,
    bool? isPrivacyFlowResolved,
    bool? isInitialized,
  }) {
    return AdRuntimeState(
      mode: mode ?? this.mode,
      isPrivacyFlowResolved:
          isPrivacyFlowResolved ?? this.isPrivacyFlowResolved,
      isInitialized: isInitialized ?? this.isInitialized,
    );
  }
}

class AdManager {
  AdManager._();

  static const double bannerAdHeight = 50;

  // ===== テスト用広告ユニットID =====
  static const String _androidTestBannerAdUnitId =
      'YOUR_ADMOB_TEST_BANNER_ANDROID';
  static const String _iosTestBannerAdUnitId =
      'YOUR_ADMOB_TEST_BANNER_IOS';

  // ===== 本番用広告ユニットID =====
  // ソースコードに直書きせず --dart-define-from-file で注入する
  static const String _androidProdBannerAdUnitId = String.fromEnvironment(
    'ADMOB_BANNER_ANDROID',
    defaultValue: '',
  );
  static const String _iosProdBannerAdUnitId = String.fromEnvironment(
    'ADMOB_BANNER_IOS',
    defaultValue: '',
  );

  static bool get supportsBannerAds {
    if (kIsWeb) return false;
    return Platform.isAndroid || Platform.isIOS;
  }

  static final ValueNotifier<AdRuntimeState> stateNotifier =
      ValueNotifier<AdRuntimeState>(const AdRuntimeState.initial());

  static AdRuntimeState get state => stateNotifier.value;
  static ValueListenable<AdRuntimeState> get stateListenable => stateNotifier;

  static bool get isBannerLoadingAllowed =>
      supportsBannerAds && state.canLoadAds;

  static Future<InitializationStatus?>? _initializationFuture;

  static String _adUnitDebugLabel(String adUnitId) {
    if (adUnitId.isEmpty) {
      return 'empty';
    }

    final parts = adUnitId.split('/');
    final unitPart = parts.length >= 2 ? parts.last : adUnitId;
    final suffix = unitPart.length <= 4
        ? unitPart
        : unitPart.substring(unitPart.length - 4);
    return '...$suffix';
  }

  static bool get _isRuntimeIos => !kIsWeb && Platform.isIOS;
  static bool get _isRuntimeAndroid => !kIsWeb && Platform.isAndroid;

  static String get _platformLabel {
    if (kIsWeb) return 'web';
    if (Platform.isIOS) return 'ios';
    if (Platform.isAndroid) return 'android';
    return Platform.operatingSystem;
  }

  static String get _bannerSelectionContext {
    return 'defaultTargetPlatform=$defaultTargetPlatform, '
        'kReleaseMode=$kReleaseMode, '
        'isRuntimeIos=$_isRuntimeIos, '
        'isRuntimeAndroid=$_isRuntimeAndroid, '
        'iosProdAdUnit=${_adUnitDebugLabel(_iosProdBannerAdUnitId)}, '
        'iosProdAdUnitEmpty=${_iosProdBannerAdUnitId.isEmpty}, '
        'iosTestAdUnit=${_adUnitDebugLabel(_iosTestBannerAdUnitId)}, '
        'bannerAdUnitKind=$bannerAdUnitKind';
  }

  static String get bannerAdUnitKind {
    if (kIsWeb) return 'unsupported';

    if (Platform.isAndroid) {
      if (kReleaseMode) {
        return _androidProdBannerAdUnitId.isEmpty ? 'empty' : 'prod';
      }
      return 'test';
    }

    if (Platform.isIOS) {
      if (kReleaseMode) {
        return _iosProdBannerAdUnitId.isEmpty ? 'empty' : 'prod';
      }
      return 'test';
    }

    return 'unsupported';
  }

  static Future<InitializationStatus?> initialize() async {
    debugPrint(
      '[Ads] initialize() called. '
      'platform=$_platformLabel, supportsBannerAds=$supportsBannerAds, '
      '$_bannerSelectionContext',
    );

    if (!supportsBannerAds) {
      _setState(
        const AdRuntimeState(
          mode: AdMode.disabled,
          isPrivacyFlowResolved: true,
          isInitialized: false,
        ),
      );
      debugPrint('[Ads] initialize() returning early: banner ads unsupported.');
      return null;
    }

    if (Platform.isIOS) {
      _setState(const AdRuntimeState.initial());
      debugPrint(
        '[Ads] iOS startup: waiting for privacy flow before initialization.',
      );
      return null;
    }

    return _initializeSdk(mode: AdMode.standard, isPrivacyFlowResolved: true);
  }

  static Future<InitializationStatus?> configureAfterIosPrivacyFlow({
    required bool canRequestAds,
    required AdMode mode,
  }) async {
    debugPrint(
      '[Ads] configureAfterIosPrivacyFlow called. '
      'platform=$_platformLabel, supportsBannerAds=$supportsBannerAds, '
      'canRequestAds=$canRequestAds, mode=$mode, bannerAdUnitKind=$bannerAdUnitKind',
    );

    if (!supportsBannerAds || !Platform.isIOS) {
      debugPrint(
        '[Ads] configureAfterIosPrivacyFlow skipped: platform/support mismatch.',
      );
      return null;
    }

    if (!canRequestAds || mode == AdMode.disabled) {
      debugPrint(
        '[Ads] configureAfterIosPrivacyFlow resolved without ads: '
        'canRequestAds=$canRequestAds, mode=$mode',
      );
      completeIosPrivacyFlowWithoutAds();
      return null;
    }

    final status = await _initializeSdk(
      mode: mode,
      isPrivacyFlowResolved: true,
    );
    debugPrint(
      '[Ads] configureAfterIosPrivacyFlow completed. '
      'isInitialized=${state.isInitialized}, canLoadAds=${state.canLoadAds}',
    );
    return status;
  }

  static void completeIosPrivacyFlowWithoutAds() {
    if (!supportsBannerAds || !Platform.isIOS) {
      debugPrint(
        '[Ads] completeIosPrivacyFlowWithoutAds skipped: platform/support mismatch.',
      );
      return;
    }

    _setState(
      const AdRuntimeState(
        mode: AdMode.disabled,
        isPrivacyFlowResolved: true,
        isInitialized: false,
      ),
    );

    debugPrint('[Ads] iOS privacy flow resolved without ad loading.');
  }

  static String get bannerAdUnitId {
    debugPrint(
      '[Ads] bannerAdUnitId requested. '
      'platform=$_platformLabel, $_bannerSelectionContext',
    );

    if (Platform.isAndroid) {
      if (kReleaseMode) {
        debugPrint(
          '[Ads] bannerAdUnitId resolved. '
          'branch=android_release, '
          'adUnitSource=${_androidProdBannerAdUnitId.isEmpty ? "empty" : "prod"}, '
          'adUnit=${_adUnitDebugLabel(_androidProdBannerAdUnitId)}',
        );
        // 本番IDが注入されていない場合はアサートで検知
        assert(
          _androidProdBannerAdUnitId.isNotEmpty,
          '本番ビルドに ADMOB_BANNER_ANDROID が未設定です。'
          '--dart-define-from-file=dart_defines/prod.json を指定してください。',
        );
        return _androidProdBannerAdUnitId;
      }
      debugPrint(
        '[Ads] bannerAdUnitId resolved. '
        'branch=android_non_release, adUnitSource=test, '
        'adUnit=${_adUnitDebugLabel(_androidTestBannerAdUnitId)}',
      );
      return _androidTestBannerAdUnitId;
    }

    if (Platform.isIOS) {
      if (kReleaseMode) {
        debugPrint(
          '[Ads] bannerAdUnitId resolved. '
          'branch=ios_release, '
          'adUnitSource=${_iosProdBannerAdUnitId.isEmpty ? "empty" : "prod"}, '
          'adUnit=${_adUnitDebugLabel(_iosProdBannerAdUnitId)}',
        );
        assert(
          _iosProdBannerAdUnitId.isNotEmpty,
          '本番ビルドに ADMOB_BANNER_IOS が未設定です。'
          '--dart-define-from-file=dart_defines/prod.json を指定してください。',
        );
        return _iosProdBannerAdUnitId;
      }
      debugPrint(
        '[Ads] bannerAdUnitId resolved. '
        'branch=ios_non_release, adUnitSource=test, '
        'adUnit=${_adUnitDebugLabel(_iosTestBannerAdUnitId)}',
      );
      return _iosTestBannerAdUnitId;
    }

    throw UnsupportedError('Banner ads are only supported on Android and iOS.');
  }

  static AdRequest createBannerRequest() {
    debugPrint(
      '[Ads] createBannerRequest() called. '
      'mode=${state.mode}, bannerAdUnitKind=$bannerAdUnitKind',
    );
    switch (state.mode) {
      case AdMode.standard:
        return const AdRequest();
      case AdMode.nonPersonalized:
        return const AdRequest(nonPersonalizedAds: true);
      case AdMode.disabled:
        throw StateError(
          'Ads are disabled. Banner requests must not be created.',
        );
    }
  }

  static Future<AnchoredAdaptiveBannerAdSize?> getAnchoredAdaptiveBannerAdSize(
    BuildContext context,
  ) {
    final width = MediaQuery.sizeOf(context).width.truncate();
    if (width <= 0) {
      return Future.value(null);
    }

    return AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(width);
  }

  static Future<InitializationStatus?> _initializeSdk({
    required AdMode mode,
    required bool isPrivacyFlowResolved,
  }) async {
    debugPrint(
      '[Ads] _initializeSdk start. '
      'mode=$mode, isPrivacyFlowResolved=$isPrivacyFlowResolved, '
      'bannerAdUnitKind=$bannerAdUnitKind',
    );
    _setState(
      state.copyWith(mode: mode, isPrivacyFlowResolved: isPrivacyFlowResolved),
    );

    final future = _initializationFuture ??= MobileAds.instance.initialize();
    final status = await future;

    _setState(
      state.copyWith(
        mode: mode,
        isPrivacyFlowResolved: isPrivacyFlowResolved,
        isInitialized: true,
      ),
    );

    debugPrint(
      '[Ads] _initializeSdk completed. '
      'isInitialized=${state.isInitialized}, canLoadAds=${state.canLoadAds}, '
      'adapterCount=${status?.adapterStatuses.length ?? 0}',
    );
    return status;
  }

  static void _setState(AdRuntimeState nextState) {
    stateNotifier.value = nextState;
    debugPrint(
      '[Ads] state updated: '
      'mode=${nextState.mode}, '
      'isPrivacyFlowResolved=${nextState.isPrivacyFlowResolved}, '
      'isInitialized=${nextState.isInitialized}, '
      'canLoadAds=${nextState.canLoadAds}',
    );
  }
}
