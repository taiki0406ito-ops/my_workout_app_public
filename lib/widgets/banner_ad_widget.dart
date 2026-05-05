import 'package:flutter/material.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import '../services/ad_manager.dart';

class BannerAdWidget extends StatefulWidget {
  const BannerAdWidget({super.key});

  @override
  State<BannerAdWidget> createState() => _BannerAdWidgetState();
}

class _BannerAdWidgetState extends State<BannerAdWidget> {
  BannerAd? _bannerAd;
  Orientation? _currentOrientation;
  bool _isLoaded = false;
  bool _hasStartedLoadAttempt = false;
  String _lastPlaceholderReason = 'not_requested_yet';
  String? _lastBuildLogSignature;

  String _adStateSummary() {
    final state = AdManager.state;
    return 'mode=${state.mode}, '
        'isPrivacyFlowResolved=${state.isPrivacyFlowResolved}, '
        'isInitialized=${state.isInitialized}, '
        'canLoadAds=${state.canLoadAds}, '
        'isBannerLoadingAllowed=${AdManager.isBannerLoadingAllowed}, '
        'bannerAdUnitKind=${AdManager.bannerAdUnitKind}';
  }

  String _adUnitDebugLabel(String adUnitId) {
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

  String _responseInfoSummary(ResponseInfo? responseInfo) {
    if (responseInfo == null) {
      return 'null';
    }

    return 'responseId=${responseInfo.responseId ?? "null"}, '
        'mediationAdapterClassName='
        '${responseInfo.mediationAdapterClassName ?? "null"}, '
        'loadedAdapter='
        '${responseInfo.loadedAdapterResponseInfo?.adapterClassName ?? "null"}';
  }

  void _logBuildState(String outcome, String reason, {double? height}) {
    final signature =
        'outcome=$outcome|reason=$reason|height=${height?.toStringAsFixed(1) ?? "null"}|'
        '${_adStateSummary()}';
    if (_lastBuildLogSignature == signature) {
      return;
    }
    _lastBuildLogSignature = signature;
    debugPrint(
      '[Banner] build: outcome=$outcome, reason=$reason, '
      'height=${height?.toStringAsFixed(1) ?? "null"}, ${_adStateSummary()}',
    );
  }

  @override
  void initState() {
    super.initState();
    AdManager.stateListenable.addListener(_handleAdStateChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    if (!AdManager.isBannerLoadingAllowed) {
      debugPrint(
        '[Banner] didChangeDependencies: skip load because '
        'isBannerLoadingAllowed=false. ${_adStateSummary()}',
      );
      return;
    }

    final orientation = MediaQuery.orientationOf(context);
    if (_currentOrientation != orientation || _bannerAd == null) {
      _currentOrientation = orientation;
      _loadBannerAd();
    }
  }

  void _handleAdStateChanged() {
    if (!mounted) {
      return;
    }

    debugPrint('[Banner] _handleAdStateChanged: ${_adStateSummary()}');

    if (!AdManager.isBannerLoadingAllowed) {
      debugPrint(
        '[Banner] _handleAdStateChanged: disposing current banner because '
        'isBannerLoadingAllowed=false. ${_adStateSummary()}',
      );
      _disposeBannerAd();
      return;
    }

    final orientation = MediaQuery.orientationOf(context);
    if (_currentOrientation != orientation || _bannerAd == null) {
      _currentOrientation = orientation;
      _loadBannerAd();
    }
  }

  Future<void> _loadBannerAd() async {
    _hasStartedLoadAttempt = true;
    _lastPlaceholderReason = 'loading_start';
    debugPrint('[Banner] _loadBannerAd start. ${_adStateSummary()}');

    if (!AdManager.isBannerLoadingAllowed) {
      _lastPlaceholderReason = 'load_blocked_before_start';
      debugPrint(
        '[Banner] _loadBannerAd aborted: isBannerLoadingAllowed=false. '
        '${_adStateSummary()}',
      );
      _disposeBannerAd();
      return;
    }

    _disposeBannerAd();

    final size = await AdManager.getAnchoredAdaptiveBannerAdSize(context);
    debugPrint(
      '[Banner] Adaptive banner size result: '
      '${size == null ? "null" : "${size.width}x${size.height}"}.',
    );
    if (!mounted) {
      _lastPlaceholderReason = 'widget_unmounted_after_size_lookup';
      debugPrint(
        '[Banner] _loadBannerAd aborted after size lookup: widget unmounted.',
      );
      return;
    }
    if (!AdManager.isBannerLoadingAllowed) {
      _lastPlaceholderReason = 'load_blocked_after_size_lookup';
      debugPrint(
        '[Banner] _loadBannerAd aborted after size lookup: '
        'isBannerLoadingAllowed=false. ${_adStateSummary()}',
      );
      return;
    }
    if (size == null) {
      _lastPlaceholderReason = 'size_null';
      debugPrint('[Banner] _loadBannerAd aborted: adaptive size is null.');
      return;
    }

    final adUnitId = AdManager.bannerAdUnitId;
    final adUnitDebugLabel = _adUnitDebugLabel(adUnitId);
    debugPrint(
      '[Banner] Creating BannerAd. '
      'adUnit=$adUnitDebugLabel, '
      'adUnitEmpty=${adUnitId.isEmpty}, '
      'bannerAdUnitKind=${AdManager.bannerAdUnitKind}, '
      'size=${size.width}x${size.height}, '
      '${_adStateSummary()}',
    );
    final bannerAd = BannerAd(
      adUnitId: adUnitId,
      size: size,
      request: AdManager.createBannerRequest(),
      listener: BannerAdListener(
        onAdLoaded: (ad) {
          _lastPlaceholderReason = 'loaded';
          debugPrint(
            '[Banner] onAdLoaded. '
            'adUnit=$adUnitDebugLabel, '
            'responseInfo=${_responseInfoSummary(ad.responseInfo)}, '
            '${_adStateSummary()}',
          );
          if (!mounted) {
            ad.dispose();
            return;
          }

          if (_bannerAd != ad) {
            ad.dispose();
            return;
          }

          setState(() {
            _isLoaded = true;
          });
        },
        onAdFailedToLoad: (ad, error) {
          _lastPlaceholderReason = 'failed(code=${error.code})';
          debugPrint(
            '[Banner] onAdFailedToLoad: '
            'adUnit=$adUnitDebugLabel, '
            'code=${error.code}, domain=${error.domain}, message=${error.message}, '
            'responseInfo=${_responseInfoSummary(error.responseInfo)}, '
            '${_adStateSummary()}',
          );
          if (!mounted) {
            ad.dispose();
            return;
          }

          if (_bannerAd == ad) {
            setState(() {
              _bannerAd = null;
              _isLoaded = false;
            });
          }
          ad.dispose();
        },
      ),
    );

    _bannerAd = bannerAd;
    debugPrint('[Banner] Calling BannerAd.load().');
    bannerAd.load();
  }

  void _disposeBannerAd() {
    final previousAd = _bannerAd;
    _bannerAd = null;
    _isLoaded = false;
    previousAd?.dispose();

    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    AdManager.stateListenable.removeListener(_handleAdStateChanged);
    _bannerAd?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!AdManager.supportsBannerAds) {
      return const SizedBox.shrink();
    }

    if (!AdManager.isBannerLoadingAllowed && _bannerAd == null) {
      _logBuildState('hidden', 'loading_not_allowed');
      return const SizedBox.shrink();
    }

    final bannerAd = _bannerAd;
    final height = _isLoaded && bannerAd != null
        ? bannerAd.size.height.toDouble()
        : AdManager.bannerAdHeight;

    if (!_isLoaded || bannerAd == null) {
      final reason = !_hasStartedLoadAttempt
          ? 'not_requested_yet'
          : (bannerAd == null ? _lastPlaceholderReason : 'loading_in_progress');
      _logBuildState('white_placeholder', reason, height: height);
    } else {
      _logBuildState('ad_widget', 'loaded', height: height);
    }

    return ColoredBox(
      color: Colors.white,
      child: SizedBox(
        width: double.infinity,
        height: height,
        child: !_isLoaded || bannerAd == null
            ? const SizedBox.shrink()
            : Center(
                child: SizedBox(
                  width: bannerAd.size.width.toDouble(),
                  height: bannerAd.size.height.toDouble(),
                  child: AdWidget(ad: bannerAd),
                ),
              ),
      ),
    );
  }
}
