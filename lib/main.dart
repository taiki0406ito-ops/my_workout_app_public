import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'dart:io';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:table_calendar/table_calendar.dart';
import 'dart:ui';
import 'package:flutter/services.dart';
import 'dart:math' as math;
import 'package:provider/provider.dart';
import 'providers/RankingProvider.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../../models/RankingUserModel.dart';
import 'dart:convert';
import 'dart:math';
import '../../models/FriendApplication.dart';
import '../../models/FriendApplicationed.dart';
import '../../models/FriendCount.dart';
import '../../models/userDetail.dart';
import 'widgets/speech_bubble.dart';
import '../../services/CalorieUpdater.dart';
import 'package:intl/date_symbol_data_local.dart';
import '../../widgets/calorie_charts_widget.dart';
import '../../models/game_over_overlay.dart';
import 'package:flutter/foundation.dart'; // kDebugModeを使用（開発中に限り）
import '../../models/quest_clear.dart';
import 'widgets/clear_stamp_animation.dart';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'widgets/Debug.dart';
import 'widgets/final_unlock_popup.dart';
import '../../models/how_to_page.dart';
import 'config/environment.dart';
import 'firebase/firebase_options_dev.dart' as dev;
import 'firebase/firebase_options_prod.dart' as prod;
import 'services/api_client.dart';
import 'config/app_config.dart';
import 'services/secure_storage_service.dart';
import 'services/auth_service.dart';
import 'services/account_deletion_service.dart';
import '../../services/analytics_service.dart';
import 'package:firebase_app_check/firebase_app_check.dart';
import 'services/ad_manager.dart';
import 'services/app_update_prompt_service.dart';
import 'services/privacy_flow_service.dart';
import 'widgets/banner_ad_widget.dart';
import 'services/user_safety_service.dart';
import 'widgets/user_safety_actions.dart';

// ============================================================
// Firebase サービスのグローバルアクセサ
// 名前付きアプリ 'app' から取得することで正しい環境に繋がる
// ============================================================
FirebaseApp get firebaseApp => Firebase.app('app');
FirebaseAuth get firebaseAuth => FirebaseAuth.instanceFor(app: firebaseApp);
FirebaseFirestore get firebaseFirestore =>
    FirebaseFirestore.instanceFor(app: firebaseApp);
FirebaseFunctions get firebaseFunctions =>
    FirebaseFunctions.instanceFor(app: firebaseApp);

// 開発モードかどうかを判定
bool get isDevelopmentMode => kDebugMode; /*開発中に限り*/
const String kUnknownAccountDeletionState = '__unknown__';

String? _pendingLoginPageNotice;
bool _pendingDeletionFlowActive = false;

void _queueLoginPageNotice(String message) {
  _pendingLoginPageNotice = message;
}

String? _consumeLoginPageNotice() {
  final message = _pendingLoginPageNotice;
  _pendingLoginPageNotice = null;
  return message;
}

void _markPendingDeletionFlowActive() {
  _pendingDeletionFlowActive = true;
}

bool _consumePendingDeletionFlowActive() {
  final isActive = _pendingDeletionFlowActive;
  _pendingDeletionFlowActive = false;
  return isActive;
}

DateTime? _firestoreValueToDateTime(Object? value) {
  if (value is Timestamp) {
    return value.toDate();
  }
  return null;
}

class _AccountDeletionJobDetails {
  final String? state;
  final DateTime? requestedAt;
  final DateTime? updatedAt;
  final DateTime? nextRetryAt;
  final DateTime? cleanupCompletedAt;
  final String? lastErrorCode;

  const _AccountDeletionJobDetails({
    required this.state,
    required this.requestedAt,
    required this.updatedAt,
    required this.nextRetryAt,
    required this.cleanupCompletedAt,
    required this.lastErrorCode,
  });

  bool get isRetrying => state == 'auth_pending' && lastErrorCode != null;

  bool get isDelayed {
    final baseTime = requestedAt ?? cleanupCompletedAt ?? updatedAt;
    if (baseTime == null) {
      return false;
    }
    return DateTime.now().difference(baseTime) >= const Duration(minutes: 5);
  }
}

bool _isAccountDeletionBlockedState(String? state) {
  return state == 'cleanup_in_progress' || state == 'auth_pending';
}

bool _isAccountDeletionCompletedState(String? state) {
  return state == 'completed';
}

Future<void> _signOutCompletedDeletionUser() async {
  try {
    await AccountDeletionService().signOutDeletedUser();
  } catch (e) {
    if (kDebugMode) {
      debugPrint('❌ completed deletion sign-out failed: $e');
    }

    try {
      await firebaseAuth.signOut();
      await AuthService().clearLocalAccountData();
    } catch (fallbackError) {
      if (kDebugMode) {
        debugPrint(
          '❌ completed deletion fallback sign-out failed: $fallbackError',
        );
      }
    }
  }
}

Stream<String?> _watchAccountDeletionStateStream(String uid) {
  return firebaseFirestore
      .collection('accountDeletionJobs')
      .doc(uid)
      .snapshots()
      .map((doc) {
        if (!doc.exists) {
          return null;
        }

        final state = doc.data()?['state'] as String?;
        if (kDebugMode && state != null) {
          debugPrint('📋 accountDeletionJobs live state: $state');
        }
        return state;
      })
      .distinct();
}

Future<String?> _fetchAccountDeletionState(String uid) async {
  try {
    final doc = await firebaseFirestore
        .collection('accountDeletionJobs')
        .doc(uid)
        .get();

    if (!doc.exists) {
      return null;
    }

    final state = doc.data()?['state'] as String?;
    if (kDebugMode && state != null) {
      debugPrint('📋 accountDeletionJobs state: $state');
    }
    return state;
  } catch (e) {
    if (kDebugMode) {
      debugPrint('❌ accountDeletionJobs 確認エラー: $e');
    }
    return kUnknownAccountDeletionState;
  }
}

Future<_AccountDeletionJobDetails?> _fetchAccountDeletionJobDetails(
  String uid,
) async {
  try {
    final doc = await firebaseFirestore
        .collection('accountDeletionJobs')
        .doc(uid)
        .get();

    if (!doc.exists) {
      return null;
    }

    final data = doc.data() ?? const <String, dynamic>{};
    return _AccountDeletionJobDetails(
      state: data['state'] as String?,
      requestedAt: _firestoreValueToDateTime(data['requestedAt']),
      updatedAt: _firestoreValueToDateTime(data['updatedAt']),
      nextRetryAt: _firestoreValueToDateTime(data['nextRetryAt']),
      cleanupCompletedAt: _firestoreValueToDateTime(data['cleanupCompletedAt']),
      lastErrorCode: data['lastErrorCode']?.toString(),
    );
  } catch (e) {
    if (kDebugMode) {
      debugPrint('❌ accountDeletionJobs 詳細確認エラー: $e');
    }
    return const _AccountDeletionJobDetails(
      state: kUnknownAccountDeletionState,
      requestedAt: null,
      updatedAt: null,
      nextRetryAt: null,
      cleanupCompletedAt: null,
      lastErrorCode: null,
    );
  }
}

typedef TopPopupCallback =
    void Function(BuildContext context, String message, {Duration duration});

Future<void> runDeleteAccountFlow({
  required BuildContext context,
  required TopPopupCallback showTopPopup,
}) async {
  final screenContext = context;
  late OverlayEntry overlayEntry;
  final accountDeletionService = AccountDeletionService();

  overlayEntry = OverlayEntry(
    builder: (_) => _AnimatedDeleteAccountDialog(
      onClose: () {
        overlayEntry.remove();
      },
      onConfirm: (password) async {
        showDialog(
          context: screenContext,
          barrierDismissible: false,
          builder: (_) => const Center(
            child: Card(
              child: Padding(
                padding: EdgeInsets.all(24.0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 16),
                    Text('アカウントを削除しています...'),
                  ],
                ),
              ),
            ),
          ),
        );

        try {
          final deletionStatus = await accountDeletionService
              .deleteCurrentAccount(password: password);

          if (!screenContext.mounted) return;

          if (deletionStatus == AccountDeletionStatus.completed) {
            _queueLoginPageNotice('アカウント削除が完了しました');
          } else {
            _markPendingDeletionFlowActive();
          }

          Navigator.of(screenContext).pop();

          final destinationPage =
              deletionStatus == AccountDeletionStatus.completed
              ? const LoginPage()
              : InitialFlowGate(
                  initialLoginState: firebaseAuth.currentUser != null,
                );

          Navigator.of(screenContext).pushAndRemoveUntil(
            NoAnimPageRoute(page: destinationPage),
            (route) => false,
          );
        } on AccountDeletionException catch (e) {
          if (!screenContext.mounted) return;
          Navigator.of(screenContext).pop();
          showTopPopup(screenContext, e.message);
        } catch (e, stackTrace) {
          debugPrint('❌ アカウント削除エラー: $e');
          debugPrint('$stackTrace');

          if (!screenContext.mounted) return;
          Navigator.of(screenContext).pop();
          showTopPopup(screenContext, 'アカウント削除に失敗しました');
        }
      },
    ),
  );

  Overlay.of(screenContext).insert(overlayEntry);
}

class AccountDeletionPendingPage extends StatefulWidget {
  const AccountDeletionPendingPage({super.key});

  @override
  State<AccountDeletionPendingPage> createState() =>
      _AccountDeletionPendingPageState();
}

class _AccountDeletionPendingPageState
    extends State<AccountDeletionPendingPage> {
  static const Duration _pollInterval = Duration(seconds: 8);

  final AccountDeletionService _accountDeletionService =
      AccountDeletionService();

  Timer? _pollTimer;
  bool _isChecking = false;
  bool _didResolvePending = false;

  bool _statusCheckFailed = false;
  bool _hadPendingDeletionContext = false;
  _AccountDeletionJobDetails? _jobDetails;

  String _statusTitle() {
    if (_jobDetails?.isRetrying ?? false) {
      return '削除の最終処理を再試行しています';
    }
    if (_jobDetails?.state == 'cleanup_in_progress') {
      return 'アカウント削除を処理しています';
    }
    return 'アカウント削除を仕上げています';
  }

  String _statusDescription() {
    if (_jobDetails?.isRetrying ?? false) {
      return 'サーバー側で削除の最終処理を自動で再試行しています。アプリを閉じても処理は継続します。';
    }
    if (_jobDetails?.state == 'cleanup_in_progress') {
      return 'プロフィール、トレーニング記録、集計、フレンド関係、通知などの削除を進めています。';
    }
    return '削除の最終処理中です。完了すると自動的にログイン画面へ戻ります。';
  }

  String? _statusNotice() {
    if (_statusCheckFailed) {
      return '現在の状態を一時的に確認できませんでした。「状態を再確認」をお試しください。';
    }
    if (_jobDetails?.isDelayed ?? false) {
      return '通常より時間がかかっていますが、サーバー側で自動的に再試行されます。時間をおいても表示が変わらない場合は、アプリを開き直して状態を再確認してください。';
    }
    if (_jobDetails?.isRetrying ?? false) {
      return '再試行が発生しているため、完了まで少し時間がかかる場合があります。';
    }
    if (_jobDetails?.state == 'auth_pending' &&
        (_jobDetails?.nextRetryAt?.isAfter(DateTime.now()) ?? false)) {
      return '最終処理の待機中です。このまましばらくお待ちください。';
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    // unawaited(_checkPendingDeletionState());
    _hadPendingDeletionContext = _consumePendingDeletionFlowActive();
    unawaited(_primePendingDeletionContext());
    _pollTimer = Timer.periodic(_pollInterval, (_) {
      unawaited(_checkPendingDeletionState());
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  Future<void> _primePendingDeletionContext() async {
    try {
      final hasMarker = await _accountDeletionService
          .hasPendingDeletionMarker();
      if (mounted && hasMarker && !_hadPendingDeletionContext) {
        setState(() {
          _hadPendingDeletionContext = true;
        });
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ pending deletion marker check failed: $e');
      }
    }

    await _checkPendingDeletionState();
  }

  Future<void> _checkPendingDeletionState() async {
    if (_isChecking || _didResolvePending) {
      return;
    }

    _isChecking = true;
    try {
      final user = firebaseAuth.currentUser;

      if (user == null) {
        _didResolvePending = true;
        _pollTimer?.cancel();
        var shouldShowCompletionNotice = false;
        try {
          final hasMarker = await _accountDeletionService
              .hasPendingDeletionMarker();
          shouldShowCompletionNotice = _hadPendingDeletionContext && !hasMarker;
        } catch (e) {
          if (kDebugMode) {
            debugPrint('❌ pending deletion marker recheck failed: $e');
          }
        }

        if (shouldShowCompletionNotice) {
          _queueLoginPageNotice('アカウント削除が完了しました');
        }
        if (!mounted) {
          return;
        }
        Navigator.of(context).pushAndRemoveUntil(
          NoAnimPageRoute(page: const LoginPage()),
          (route) => false,
        );
        return;
      }

      final jobDetails = await _fetchAccountDeletionJobDetails(user.uid);
      final deletionState = jobDetails?.state;

      if (mounted) {
        setState(() {
          _jobDetails = jobDetails;
          _statusCheckFailed = deletionState == kUnknownAccountDeletionState;
        });
      }

      if (!mounted || _didResolvePending) {
        return;
      }

      if (deletionState == kUnknownAccountDeletionState ||
          _isAccountDeletionBlockedState(deletionState)) {
        return;
      }

      _didResolvePending = true;
      _pollTimer?.cancel();

      if (_isAccountDeletionCompletedState(deletionState)) {
        _queueLoginPageNotice('アカウント削除が完了しました');
        await _signOutCompletedDeletionUser();
        if (!mounted) {
          return;
        }
      }

      Navigator.of(context).pushAndRemoveUntil(
        NoAnimPageRoute(page: const LoginPage()),
        (route) => false,
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ pending deletion poll failed: $e');
      }
      if (mounted) {
        setState(() {
          _statusCheckFailed = true;
        });
      }
    } finally {
      _isChecking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final statusNotice = _statusNotice();
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 24),
              Text(
                _statusTitle(),
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              Text(_statusDescription(), textAlign: TextAlign.center),
              if (statusNotice != null) ...[
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF4E5),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFFFD8A8)),
                  ),
                  child: Text(
                    statusNotice,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Color(0xFF8A5200)),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              const Text('この状態では通常のログインはできません。', textAlign: TextAlign.center),
              const SizedBox(height: 20),
              OutlinedButton.icon(
                onPressed: _isChecking
                    ? null
                    : () {
                        unawaited(_checkPendingDeletionState());
                      },
                icon: const Icon(Icons.refresh),
                label: Text(_isChecking ? '確認中...' : '状態を再確認'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class NavIndex extends ChangeNotifier {
  int _index = 0;
  int get index => _index;

  void setIndex(int i) {
    if (i == _index) return;
    _index = i;
    notifyListeners();
  }
}

class LevelUpAnimation {
  static OverlayEntry? _overlayEntry;
  static OverlayEntry? _toastEntry;
  static bool _isShowing = false;
  static Timer? _autoHideTimer;
  static final List<Timer> _stepTimers = [];
  static AudioPlayer? _audioPlayer;

  static final Map<String, String> _soundMap = {
    '1-2': 'sounds/level1→2.mp3',
    '2-3': 'sounds/level2→3.mp3',
    '3-4': 'sounds/level3→4.mp3',
    '4-5': 'sounds/level4→5.mp3',
    '5-6': 'sounds/level5→6.mp3',
    '6-7': 'sounds/level6→7.mp3',
    '7-8': 'sounds/level7→8.mp3',
    '8-9': 'sounds/level8→9.mp3',
    '9-10': 'sounds/level9→10.mp3',
  };

  static void show(
    BuildContext context, {
    required int oldLevel,
    required int newLevel,
    Duration duration = const Duration(milliseconds: 4000),
  }) {
    if (_isShowing) {
      hide(force: true);
    }

    final overlay = Overlay.of(context);
    _isShowing = true;

    // 音声再生
    _playLevelUpSound(oldLevel, newLevel);

    // オーバーレイ（背景）を作成
    _overlayEntry = OverlayEntry(
      builder: (context) => _LevelUpOverlay(onTap: () => hide(force: true)),
    );

    // トーストを作成
    _toastEntry = OverlayEntry(
      builder: (context) => _LevelUpToast(
        oldLevel: oldLevel,
        newLevel: newLevel,
        onDismiss: () => hide(force: false),
      ),
    );

    overlay.insert(_overlayEntry!);
    overlay.insert(_toastEntry!);

    // 自動非表示タイマー
    _autoHideTimer = Timer(duration, () {
      hide(force: false);
    });
  }

  static void hide({required bool force}) {
    if (!_isShowing) return;

    // タイマークリア
    _autoHideTimer?.cancel();
    _autoHideTimer = null;

    for (var timer in _stepTimers) {
      timer.cancel();
    }
    _stepTimers.clear();

    // 音声停止
    _audioPlayer?.stop();
    _audioPlayer?.dispose();
    _audioPlayer = null;

    if (force) {
      // 即座に削除
      _overlayEntry?.remove();
      _toastEntry?.remove();
      _overlayEntry = null;
      _toastEntry = null;
      _isShowing = false;
    } else {
      // アニメーション付きで削除
      _overlayEntry?.remove();
      _toastEntry?.remove();
      _overlayEntry = null;
      _toastEntry = null;
      _isShowing = false;
    }
  }

  static Future<void> _playLevelUpSound(int oldLevel, int newLevel) async {
    final soundKey = '$oldLevel-$newLevel';
    final soundPath = _soundMap[soundKey];

    if (soundPath == null) return;

    try {
      _audioPlayer?.stop();
      _audioPlayer?.dispose();

      _audioPlayer = AudioPlayer();
      await _audioPlayer!.play(AssetSource(soundPath));
    } catch (e) {
      debugPrint('レベルアップ音声再生エラー: $e');
    }
  }
}

// オーバーレイ（背景）
class _LevelUpOverlay extends StatefulWidget {
  final VoidCallback onTap;

  const _LevelUpOverlay({required this.onTap});

  @override
  State<_LevelUpOverlay> createState() => _LevelUpOverlayState();
}

class _LevelUpOverlayState extends State<_LevelUpOverlay>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _opacity;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260), // HTMLと同じ
    );
    _opacity = Tween<double>(begin: 0.0, end: 1.0).animate(_controller);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _controller.forward();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: widget.onTap,
      child: AnimatedBuilder(
        animation: _opacity,
        builder: (context, child) {
          return Container(
            color: Colors.black.withValues(
              alpha: 0.4 * _opacity.value,
            ), // HTMLと同じ
          );
        },
      ),
    );
  }
}

// トースト本体
class _LevelUpToast extends StatefulWidget {
  final int oldLevel;
  final int newLevel;
  final VoidCallback onDismiss;

  const _LevelUpToast({
    required this.oldLevel,
    required this.newLevel,
    required this.onDismiss,
  });

  @override
  State<_LevelUpToast> createState() => _LevelUpToastState();
}

class _LevelUpToastState extends State<_LevelUpToast>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _opacity;
  late Animation<Offset> _position;

  bool _showPrevLevel = false;
  bool _showArrow = false;
  bool _showNewLevel = false;

  @override
  void initState() {
    super.initState();

    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420), // HTMLと同じ
    );

    _opacity = CurvedAnimation(parent: _controller, curve: Curves.easeOut);

    // HTMLの transform: translate(-50%, -70%) → translateY(-60%)
    _position = Tween<Offset>(
      begin: const Offset(0, -0.1), // -70% から -60% への移動を再現
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic));

    // 段階的に表示（HTMLと同じ400ms間隔）
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _controller.forward();

      // 400msずつ段階表示
      await Future.delayed(const Duration(milliseconds: 400));
      if (mounted) setState(() => _showPrevLevel = true);

      await Future.delayed(const Duration(milliseconds: 400));
      if (mounted) setState(() => _showArrow = true);

      await Future.delayed(const Duration(milliseconds: 400));
      if (mounted) setState(() => _showNewLevel = true);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final width = size.width;
    final height = size.height;

    // HTMLのCSS変数に対応したレスポンシブ計算
    // --level-toast-min-width: 56.41vw (220px基準)
    final minWidth = width * 0.5641;
    // --level-toast-padding-v: 1.42vh (12px基準)
    final paddingV = height * 0.0142;
    // --level-toast-padding-h: 4.62vw (18px基準)
    final paddingH = width * 0.0462;
    // --level-toast-radius: 3.08vw (12px基準)
    final radius = width * 0.0308;

    // --level-toast-prev-font-size: 4.10vw (16px基準)
    final prevFontSize = width * 0.041;
    // --level-toast-new-font-size: 5.64vw (22px基準)
    final newFontSize = width * 0.0564;

    return SlideTransition(
      position: _position,
      child: FadeTransition(
        opacity: _opacity,
        child: Center(
          child: GestureDetector(
            onTap: () {}, // トースト内タップは無視
            child: Container(
              constraints: BoxConstraints(minWidth: minWidth),
              padding: EdgeInsets.symmetric(
                vertical: paddingV,
                horizontal: paddingH,
              ),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.98), // HTMLと同じ
                borderRadius: BorderRadius.circular(radius),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.12),
                    blurRadius: 30,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 前のレベル
                  AnimatedOpacity(
                    opacity: _showPrevLevel ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    child: Text(
                      'Lv.${widget.oldLevel}',
                      style: TextStyle(
                        fontSize: prevFontSize,
                        color: const Color(0xFF666666),
                      ),
                    ),
                  ),

                  SizedBox(height: height * 0.01),

                  // 矢印（バウンスアニメーション付き）
                  AnimatedOpacity(
                    opacity: _showArrow ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    child: SizedBox(
                      width: width * 0.1026, // 40px基準
                      height: height * 0.0718, // 60px基準（少し高めに）
                      child: _BouncingArrow(),
                    ),
                  ),

                  SizedBox(height: height * 0.01),

                  // 新しいレベル（点滅）
                  AnimatedOpacity(
                    opacity: _showNewLevel ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    child: _BlinkingText(
                      text: 'Lv.${widget.newLevel}',
                      fontSize: newFontSize,
                      shouldBlink: _showNewLevel,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// バウンスする矢印
class _BouncingArrow extends StatefulWidget {
  @override
  State<_BouncingArrow> createState() => _BouncingArrowState();
}

class _BouncingArrowState extends State<_BouncingArrow>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900), // HTMLと同じ
    )..repeat();

    // HTMLの arrow-bounce: -2px → 6px → -2px
    _animation = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: -2.0, end: 6.0), weight: 50),
      TweenSequenceItem(tween: Tween(begin: 6.0, end: -2.0), weight: 50),
    ]).animate(_controller);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) {
        return Transform.translate(
          offset: Offset(0, _animation.value),
          child: child,
        );
      },
      child: CustomPaint(painter: _DownArrowPainter()),
    );
  }
}

// 下向き矢印のペインター
class _DownArrowPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFF333333)
      ..style = PaintingStyle.fill;

    final path = Path()
      ..moveTo(size.width * 0.3, 0)
      ..lineTo(size.width * 0.7, 0)
      ..lineTo(size.width * 0.7, size.height * 0.6)
      ..lineTo(size.width, size.height * 0.6)
      ..lineTo(size.width * 0.5, size.height)
      ..lineTo(0, size.height * 0.6)
      ..lineTo(size.width * 0.3, size.height * 0.6)
      ..close();

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// 点滅するテキスト
class _BlinkingText extends StatefulWidget {
  final String text;
  final double fontSize;
  final bool shouldBlink;

  const _BlinkingText({
    required this.text,
    required this.fontSize,
    required this.shouldBlink,
  });

  @override
  State<_BlinkingText> createState() => _BlinkingTextState();
}

class _BlinkingTextState extends State<_BlinkingText>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500), // HTMLと同じ
    );

    if (widget.shouldBlink) {
      _controller.repeat();
    }

    // HTMLの blink: 1 → 0 → 0(hold) → 1
    _animation = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 1.0, end: 0.0), weight: 45),
      TweenSequenceItem(tween: ConstantTween(0.0), weight: 10),
      TweenSequenceItem(tween: Tween(begin: 0.0, end: 1.0), weight: 45),
    ]).animate(_controller);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) {
        return Opacity(opacity: _animation.value, child: child);
      },
      child: Text(
        widget.text,
        style: TextStyle(
          fontSize: widget.fontSize,
          fontWeight: FontWeight.w700,
          color: const Color(0xFF111111),
        ),
      ),
    );
  }
}

// カスタムスライドトランジション
class SlidePageRoute extends PageRouteBuilder {
  final Widget page;
  final bool slideFromRight; // true=右から左、false=左から右

  SlidePageRoute({required this.page, required this.slideFromRight})
    : super(
        pageBuilder: (context, animation, secondaryAnimation) => page,
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          // スライド方向の決定
          final begin = slideFromRight
              ? const Offset(1.0, 0.0) // 右から
              : const Offset(-1.0, 0.0); // 左から
          const end = Offset.zero;
          const curve = Curves.easeInOut;

          var tween = Tween(
            begin: begin,
            end: end,
          ).chain(CurveTween(curve: curve));

          return SlideTransition(
            position: animation.drive(tween),
            child: child,
          );
        },
        transitionDuration: const Duration(milliseconds: 300),
      );
}

class TopPopup {
  static OverlayEntry? _entry;
  static bool _isShowing = false;
  static Timer? _hideTimer;

  // ★追加：強制的にポップアップを閉じる静的メソッド
  static void hide() {
    _hideTimer?.cancel();
    _hideTimer = null;

    _entry?.remove();
    _entry = null;
    _isShowing = false;
  }

  static void show(
    BuildContext context,
    String message, {
    Duration duration = const Duration(milliseconds: 5000),
    double? width,
    EdgeInsets margin = const EdgeInsets.symmetric(horizontal: 0),
  }) {
    // ★修正：既存のhide呼び出しをシンプル化
    hide();

    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;

    _entry = OverlayEntry(
      builder: (ctx) => _TopPopupWidget(
        message: message,
        duration: duration,
        width: width,
        margin: margin,
        onDismissed: () {
          hide(); // ★修正：こちらもシンプル化
        },
      ),
    );

    _isShowing = true;
    overlay.insert(_entry!);
  }
}

class _TopPopupWidget extends StatefulWidget {
  const _TopPopupWidget({
    required this.message,
    required this.duration,
    required this.onDismissed,
    required this.width,
    required this.margin,
  });

  final String message;
  final Duration duration;
  final VoidCallback onDismissed;
  final double? width;
  final EdgeInsets margin;

  @override
  State<_TopPopupWidget> createState() => _TopPopupWidgetState();
}

class _TopPopupWidgetState extends State<_TopPopupWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;

  Timer? _timer;

  @override
  void initState() {
    super.initState();

    // HTML: transform translate(-50%, -100%) → show で translate(-50%, topOffset)
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 400),
      reverseDuration: const Duration(milliseconds: 400),
    );

    _opacity = CurvedAnimation(parent: _controller, curve: Curves.easeOut);
    _slide = Tween<Offset>(
      begin: const Offset(0, -1.0), // 上から登場
      end: const Offset(0, 0), // 所定位置
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await _controller.forward();

      // 表示時間
      _timer = Timer(widget.duration, () async {
        if (!mounted) return;
        await _controller.reverse();
        if (!mounted) return;
        widget.onDismissed();
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final topPadding = MediaQuery.of(context).padding.top;
    // login.html の --popup-top-offset: 2.37vh 相当 → ここは固定 px でもOK
    const topOffset = 20.0;

    return IgnorePointer(
      ignoring: true, // HTML: pointer-events:none に寄せる
      child: Material(
        color: Colors.transparent,
        child: SafeArea(
          child: AnimatedBuilder(
            animation: _controller,
            builder: (_, _) {
              return Align(
                alignment: Alignment.topCenter,
                child: Container(
                  margin: EdgeInsets.only(
                    top: topPadding > 0 ? topOffset : topOffset,
                  ).add(widget.margin),
                  child: SlideTransition(
                    position: _slide,
                    child: FadeTransition(
                      opacity: _opacity,
                      child: _Bubble(
                        message: widget.message,
                        width: widget.width,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 吹き出し本体（角丸＋しっぽ＋文字を1行で収める）
class _Bubble extends StatelessWidget {
  const _Bubble({required this.message, required this.width});

  final String message;
  final double? width;

  @override
  Widget build(BuildContext context) {
    // HTMLの見た目に寄せてダーク背景・白文字
    final bubble = Container(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 24),
      decoration: BoxDecoration(
        color: const Color(0xFF333333),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Center(
        // HTMLの adjustPopupFontSize() 相当：長文は縮小して1行で収める
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            message,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.visible,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 16, // ここを基準に、はみ出す時だけ縮む
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );

    final bubbleWithArrow = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // しっぽ（上に三角形）
        CustomPaint(
          size: const Size(18, 10),
          painter: _ArrowPainter(color: const Color(0xFF333333)),
        ),
        bubble,
      ],
    );

    // 「横幅はそのまま」→ ここで今の幅を固定
    // width が null の時は “包む” 動作（必要なら SizedBox で固定）
    if (width == null) return bubbleWithArrow;

    return SizedBox(width: width, child: bubbleWithArrow);
  }
}

Future<void> connectToEmulators() async {
  if (kReleaseMode) {
    debugPrint('🚀 ReleaseMode: use emulators = false');
    return;
  }

  final host = Platform.isAndroid ? '10.0.2.2' : 'localhost';

  // ★ 名前付きアプリから取得する
  final app = Firebase.app('app');
  final auth = FirebaseAuth.instanceFor(app: app);
  final store = FirebaseFirestore.instanceFor(app: app);
  final functions = FirebaseFunctions.instanceFor(
    app: app,
    region: 'us-central1',
  );

  store.settings = const Settings(persistenceEnabled: false);
  await auth.useAuthEmulator(host, 9099);
  store.useFirestoreEmulator(host, 8080);
  functions.useFunctionsEmulator(host, 5001);

  debugPrint('✅ Emulators configured: host=$host');
}

class _ArrowPainter extends CustomPainter {
  _ArrowPainter({required this.color});
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    final path = Path()
      ..moveTo(size.width / 2, 0)
      ..lineTo(0, size.height)
      ..lineTo(size.width, size.height)
      ..close();
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _ArrowPainter oldDelegate) =>
      oldDelegate.color != color;
}

// ===== グローバルヘルパー関数 =====
/// TopPopupを表示する共通関数
void showTopPopup(
  BuildContext context,
  String message, {
  Duration duration = const Duration(milliseconds: 5000),
}) {
  final w = MediaQuery.of(context).size.width;
  final popupWidth = w - 48;

  TopPopup.show(
    context,
    message,
    duration: duration,
    width: popupWidth,
    margin: const EdgeInsets.symmetric(horizontal: 24),
  );
}

// 環境に応じたFirebase Optionsを取得
FirebaseOptions getFirebaseOptions() {
  if (Environment.isProduction) {
    return prod.DefaultFirebaseOptions.currentPlatform;
  } else {
    return dev.DefaultFirebaseOptions.currentPlatform;
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);

  // ============================================================
  // Firebase初期化（名前付きアプリ方式で確実に切り替える）
  // ============================================================
  await _setupFirebase();

  // ② App Check 初期化 ← ここに追加（Firebase の直後が必須）
  await _setupAppCheck();

  // ============================================================
  // Analytics の設定
  // ============================================================
  await AnalyticsService().configureStartupCollection();

  // 接続確認ログ
  if (kDebugMode) {
    final app = Firebase.app('app');
    if (kDebugMode) debugPrint('');
    if (kDebugMode) debugPrint('╔══════════════════════════════════════════╗');
    if (kDebugMode) debugPrint('║ 🔥 Firebase 接続確認                     ║');
    if (kDebugMode) debugPrint('╠══════════════════════════════════════════╣');
    if (kDebugMode) debugPrint('║ 目的: ${getFirebaseOptions().projectId}');
    if (kDebugMode) debugPrint('║ 実際: ${app.options.projectId}');
    if (kDebugMode) debugPrint('╚══════════════════════════════════════════╝');
    if (kDebugMode) debugPrint('');
  }
  // ============================================================

  const useEmulatorString = String.fromEnvironment(
    'USE_EMULATOR',
    defaultValue: 'true',
  );
  final useEmulator = useEmulatorString.toLowerCase() == 'true';

  if (kDebugMode) {
    if (kDebugMode)
      debugPrint('🔧 USE_EMULATOR: $useEmulatorString → $useEmulator');
  }

  if (!kReleaseMode && Environment.isDevelopment && useEmulator) {
    if (kDebugMode) debugPrint('🔌 エミュレーターに接続します');
    await connectToEmulators();
  } else {
    if (kDebugMode) debugPrint('🌐 本番Firebaseに接続します');
  }

  const forceSignOut = bool.fromEnvironment(
    'FORCE_SIGN_OUT',
    defaultValue: false,
  );
  if (!kReleaseMode && forceSignOut) {
    await FirebaseAuth.instanceFor(app: Firebase.app('app')).signOut();
  }

  if (kDebugMode) {
    debugPrint('');
    if (kDebugMode) debugPrint('🚀 アプリケーション起動');
    AppConfig.printEnvironmentInfo();
    if (kDebugMode) debugPrint('');
  }

  SecureStorageService().initialize();
  ApiClient().initialize();
  await AdManager.initialize();

  final authService = AuthService();
  final accountDeletionService = AccountDeletionService();
  final restoredSession = await authService.restoreSession();

  try {
    await accountDeletionService.resolvePendingDeletionMarkerOnColdStart(
      isLoggedIn: restoredSession,
    );
  } catch (e) {
    if (kDebugMode) {
      debugPrint('❌ account deletion cold start recovery failed: $e');
    }
  }

  final isLoggedIn = firebaseAuth.currentUser != null;

  if (kDebugMode) {
    if (kDebugMode)
      debugPrint('📱 セッション復元結果: ${isLoggedIn ? "ログイン済み" : "未ログイン"}');
  }

  runApp(MyApp(initialLoginState: isLoggedIn));
}

/// Firebase初期化（名前付きアプリ 'app' として初期化）
/// ネイティブの [DEFAULT] アプリとは別に管理することで
/// duplicate-app エラーと削除不可エラーを両方回避する
Future<void> _setupFirebase() async {
  final targetOptions = getFirebaseOptions();

  if (kDebugMode) {
    debugPrint('🎯 接続先プロジェクト: ${targetOptions.projectId}');
  }

  // ============================================================
  // [DEFAULT] アプリの初期化
  // FirebaseAnalytics.instance が内部で [DEFAULT] を必要とするため
  // ============================================================
  FirebaseApp? existingDefaultApp;
  try {
    existingDefaultApp = Firebase.app(); // [DEFAULT] を確認
    if (kDebugMode) {
      if (kDebugMode)
        debugPrint(
          '🔥 既存の [DEFAULT] アプリ検出: ${existingDefaultApp.options.projectId}',
        );
    }
  } catch (_) {
    existingDefaultApp = null;
    if (kDebugMode) {
      debugPrint('🔥 [DEFAULT] アプリなし → 新規初期化');
    }
  }

  if (existingDefaultApp != null &&
      existingDefaultApp.options.projectId != targetOptions.projectId) {
    // 異なるプロジェクトの場合は削除して再初期化
    await existingDefaultApp.delete();
    existingDefaultApp = null;
  }

  if (existingDefaultApp == null) {
    try {
      await Firebase.initializeApp(options: targetOptions);
      if (kDebugMode) {
        debugPrint('🔥 [DEFAULT] アプリの初期化完了');
      }
    } catch (e) {
      // すでに初期化済みの場合は無視する
      if (kDebugMode) {
        debugPrint('🔥 [DEFAULT] すでに初期化済み（無視）: $e');
      }
    }
  }

  // ============================================================
  // 名前付きアプリ 'app' の初期化（既存ロジックをそのまま維持）
  // Auth・Firestore・Functions はこちらを使う
  // ============================================================
  FirebaseApp? existingNamedApp;
  try {
    existingNamedApp = Firebase.app('app');
    if (kDebugMode) {
      if (kDebugMode)
        debugPrint('🔥 既存の名前付きアプリ検出: ${existingNamedApp.options.projectId}');
    }
  } catch (_) {
    existingNamedApp = null;
    if (kDebugMode) {
      debugPrint('🔥 名前付きアプリなし → 新規初期化');
    }
  }

  if (existingNamedApp != null) {
    if (existingNamedApp.options.projectId == targetOptions.projectId) {
      if (kDebugMode) {
        debugPrint('✅ 同一プロジェクトのため既存アプリを使用');
      }
      return;
    } else {
      if (kDebugMode) {
        debugPrint('🔄 プロジェクトが異なるため再初期化');
      }
      await existingNamedApp.delete();
    }
  }

  await Firebase.initializeApp(name: 'app', options: targetOptions);

  if (kDebugMode) {
    debugPrint('🔥 名前付きアプリ "app" の初期化完了');
  }
}

/// App Check の初期化
/// [DEFAULT] アプリと名前付き 'app' の両方に対して有効化する
/// appAttestWithDeviceCheckFallback を使用することで
/// iOS 14未満の端末でも DeviceCheck にフォールバックする
Future<void> _setupAppCheck() async {
  await FirebaseAppCheck.instance.activate(
    providerAndroid: kDebugMode
        ? const AndroidDebugProvider()
        : const AndroidPlayIntegrityProvider(),
    providerApple: kDebugMode
        ? const AppleDebugProvider()
        : const AppleAppAttestWithDeviceCheckFallbackProvider(),
  );

  if (kDebugMode) {
    debugPrint('🛡️ App Check: [DEFAULT] アプリへの設定完了');
  }

  final namedApp = Firebase.app('app');
  await FirebaseAppCheck.instanceFor(app: namedApp).activate(
    providerAndroid: kDebugMode
        ? const AndroidDebugProvider()
        : const AndroidPlayIntegrityProvider(),
    providerApple: kDebugMode
        ? const AppleDebugProvider()
        : const AppleAppAttestWithDeviceCheckFallbackProvider(),
  );

  if (kDebugMode) {
    debugPrint('🛡️ App Check: 名前付きアプリ "app" への設定完了');
  }

  // デバッグ確認コード（例外をキャッチして致命的エラーにしない）
  if (kDebugMode) {
    try {
      await FirebaseAppCheck.instance.getToken(true);
      if (kDebugMode) debugPrint('🔑 App Check [DEFAULT] トークン取得成功');
    } catch (e) {
      if (kDebugMode) debugPrint('⚠️ App Check [DEFAULT] トークン取得失敗（無視）: $e');
      // 致命的エラーにしない ✅
    }

    try {
      await FirebaseAppCheck.instanceFor(app: namedApp).getToken(true);
      if (kDebugMode) debugPrint('🔑 App Check [app] トークン取得成功');
    } catch (e) {
      if (kDebugMode) debugPrint('⚠️ App Check [app] トークン取得失敗（無視）: $e');
      // 致命的エラーにしない ✅
    }
  }
}

class MyApp extends StatelessWidget {
  final bool initialLoginState;

  const MyApp({super.key, required this.initialLoginState});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => RankingProvider()),
        ChangeNotifierProvider(create: (_) => NavIndex()),
      ],
      child: MaterialApp(
        title: '筋トレ記録アプリ',
        debugShowCheckedModeBanner: AppConfig.isDevelopment,
        theme: ThemeData(primarySwatch: Colors.blue),
        // 認証状態を監視して画面を切り替え
        home: InitialFlowGate(initialLoginState: initialLoginState),
      ),
    );
  }
}

class InitialFlowGate extends StatefulWidget {
  final bool initialLoginState;

  const InitialFlowGate({super.key, required this.initialLoginState});

  @override
  State<InitialFlowGate> createState() => _InitialFlowGateState();
}

class _InitialFlowGateState extends State<InitialFlowGate> {
  bool _iosPrivacyFlowStarted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _iosPrivacyFlowStarted) return;
      _iosPrivacyFlowStarted = true;
      unawaited(_runInitialIosPrivacyFlow());
    });
  }

  Future<void> _runInitialIosPrivacyFlow() async {
    debugPrint('[Privacy] InitialFlowGate: iOS privacy flow scheduled.');

    try {
      // The UMP and ATT dialogs are more reliable after the first frame is visible.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (!mounted) {
        debugPrint(
          '[Privacy] InitialFlowGate: iOS privacy flow aborted because widget is unmounted.',
        );
        return;
      }

      debugPrint('[Privacy] InitialFlowGate: iOS privacy flow start.');
      await PrivacyFlowService.instance.ensureIosPrivacyFlowCompleted();
      debugPrint('[Privacy] InitialFlowGate: iOS privacy flow end.');
    } catch (e, stackTrace) {
      debugPrint('[Privacy] InitialFlowGate: iOS privacy flow exception: $e');
      debugPrint('[Privacy] InitialFlowGate: stackTrace: $stackTrace');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AuthStateWrapper(initialLoginState: widget.initialLoginState);
  }
}

/// 認証状態を監視して適切な画面を表示するウィジェット
class AuthStateWrapper extends StatelessWidget {
  final bool initialLoginState;

  const AuthStateWrapper({super.key, required this.initialLoginState});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: FirebaseAuth.instanceFor(
        app: Firebase.app('app'),
      ).authStateChanges(),
      initialData: initialLoginState
          ? FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser
          : null,
      builder: (context, snapshot) {
        // ローディング中（初回のみ表示）
        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return const Scaffold(
            body: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircularProgressIndicator(),
                  SizedBox(height: 16),
                  Text('読み込み中...'),
                ],
              ),
            ),
          );
        }

        // エラー発生
        if (snapshot.hasError) {
          if (kDebugMode) {
            debugPrint('❌ Auth State Error: ${snapshot.error}');
          }
          return Scaffold(
            body: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.error_outline, size: 64, color: Colors.red),
                  const SizedBox(height: 16),
                  Text(
                    'エラーが発生しました',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${snapshot.error}',
                    style: TextStyle(fontSize: 14, color: Colors.grey),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 24),
                  ElevatedButton(
                    onPressed: () {
                      // アプリを再起動
                      // 実際には、この画面をリビルドするか、ログアウトさせる
                      FirebaseAuth.instanceFor(
                        app: Firebase.app('app'),
                      ).signOut();
                    },
                    child: const Text('ログイン画面に戻る'),
                  ),
                ],
              ),
            ),
          );
        }

        return _buildRouteForResolvedAuthState(snapshot.data);
      },
    );
  }

  Widget _buildRouteForResolvedAuthState(User? user) {
    if (user != null) {
      if (kDebugMode) {
        debugPrint('✅ User logged in: ${user.uid}');
      }

      return StreamBuilder<String?>(
        stream: _watchAccountDeletionStateStream(user.uid),
        builder: (context, deletionSnapshot) {
          if (deletionSnapshot.connectionState == ConnectionState.waiting &&
              !deletionSnapshot.hasData) {
            return const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            );
          }

          final deletionState = deletionSnapshot.data;
          if (_isAccountDeletionBlockedState(deletionState)) {
            if (kDebugMode) {
              debugPrint(
                '⚠️ account deletion live state=$deletionState '
                '-> AccountDeletionPendingPageへ遷移',
              );
            }
            return const AccountDeletionPendingPage();
          }

          return FutureBuilder<_AuthenticatedRoute>(
            future: _resolveAuthenticatedRoute(user.uid),
            builder: (context, routeSnapshot) {
              if (routeSnapshot.connectionState == ConnectionState.waiting) {
                return const Scaffold(
                  body: Center(child: CircularProgressIndicator()),
                );
              }

              switch (routeSnapshot.data ?? _AuthenticatedRoute.nickname) {
                case _AuthenticatedRoute.pending:
                  if (kDebugMode) {
                    debugPrint(
                      '⚠️ account deletion pending -> AccountDeletionPendingPageへ遷移',
                    );
                    debugPrint(
                      '[UIProbe] route=AccountDeletionPendingPage uid=${user.uid} '
                      'at=${DateTime.now().toIso8601String()}',
                    );
                  }
                  return const AccountDeletionPendingPage();
                case _AuthenticatedRoute.completed:
                  if (kDebugMode) {
                    debugPrint(
                      '[UIProbe] route=LoginPage reason=accountDeletionCompleted '
                      'at=${DateTime.now().toIso8601String()}',
                    );
                  }
                  return const LoginPage();
                case _AuthenticatedRoute.main:
                  if (kDebugMode) {
                    debugPrint(
                      '[UIProbe] route=MainNavigationPage uid=${user.uid} '
                      'at=${DateTime.now().toIso8601String()}',
                    );
                  }
                  return const MainNavigationPage(initialIndex: 0);
                case _AuthenticatedRoute.nickname:
                  if (kDebugMode) {
                    if (kDebugMode)
                      debugPrint('⚠️ ニックネーム未設定 → NicknamePageへ遷移');
                    debugPrint(
                      '[UIProbe] route=NicknamePage uid=${user.uid} '
                      'at=${DateTime.now().toIso8601String()}',
                    );
                  }
                  return const NicknamePage();
              }
            },
          );
        },
      );
    }

    if (kDebugMode) {
      debugPrint('⚠️ User not logged in → LoginPageを表示');
      debugPrint(
        '[UIProbe] route=LoginPage reason=noUser '
        'at=${DateTime.now().toIso8601String()}',
      );
    }
    return const LoginPage();
  }

  Future<_AuthenticatedRoute> _resolveAuthenticatedRoute(String uid) async {
    final accountDeletionState = await _fetchAccountDeletionState(uid);
    if (_isAccountDeletionBlockedState(accountDeletionState)) {
      return _AuthenticatedRoute.pending;
    }
    if (_isAccountDeletionCompletedState(accountDeletionState)) {
      _queueLoginPageNotice('アカウント削除が完了しました');
      await _signOutCompletedDeletionUser();
      return _AuthenticatedRoute.completed;
    }

    final hasNickname = await _checkNicknameSet(uid);
    return hasNickname
        ? _AuthenticatedRoute.main
        : _AuthenticatedRoute.nickname;
  }

  /// ニックネームが設定されているかチェック
  Future<bool> _checkNicknameSet(String uid) async {
    try {
      final doc = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(uid).get();
      if (!doc.exists) {
        if (kDebugMode) {
          debugPrint('⚠️ ユーザードキュメントが存在しません: $uid');
        }
        return false;
      }

      final data = doc.data();
      final nickname = data?['nickname'] as String?;
      final hasNickname = nickname != null && nickname.isNotEmpty;

      if (kDebugMode) {
        if (kDebugMode)
          debugPrint(
            '📋 ニックネーム確認: ${hasNickname ? "設定済み ($nickname)" : "未設定"}',
          );
      }

      return hasNickname;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ ニックネーム確認エラー: $e');
      }
      return false;
    }
  }
}

enum _AuthenticatedRoute { pending, completed, main, nickname }

enum _SoftUpdatePromptAction { later, update }

class MainNavigationPage extends StatefulWidget {
  final int initialIndex;

  const MainNavigationPage({super.key, this.initialIndex = 0});

  @override
  State<MainNavigationPage> createState() => _MainNavigationPageState();
}

class _MainNavigationPageState extends State<MainNavigationPage> {
  bool _isCheckingMessage = false;
  bool _softUpdateCheckStarted = false;
  final FirebaseFirestore _firestore = FirebaseFirestore.instanceFor(
    app: Firebase.app('app'),
  );
  final AppUpdatePromptService _appUpdatePromptService =
      AppUpdatePromptService();

  // 通知監視用
  StreamSubscription<QuerySnapshot>? _notificationSubscription;

  // このセッションで処理済みの通知ID
  final Set<String> _handledNotifIds = {};

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _loadHandledNotifications();

      if (mounted) {
        context.read<NavIndex>().setIndex(widget.initialIndex);
        if (kDebugMode) {
          debugPrint(
            '[UIProbe] main initialIndex=${widget.initialIndex} '
            'firstPage=${_pages[widget.initialIndex].runtimeType} '
            'at=${DateTime.now().toIso8601String()}',
          );
        }
        _checkTimerSaveMessage();
        _startNotificationListener();
        unawaited(_maybeShowSoftUpdatePrompt());
      }
    });
  }

  @override
  void dispose() {
    _notificationSubscription?.cancel();
    super.dispose();
  }

  Future<void> _maybeShowSoftUpdatePrompt() async {
    if (kDebugMode) {
      debugPrint(
        '[SoftUpdate] _maybeShowSoftUpdatePrompt start '
        'started=$_softUpdateCheckStarted mounted=$mounted',
      );
    }
    if (_softUpdateCheckStarted) {
      return;
    }
    _softUpdateCheckStarted = true;

    try {
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      if (!mounted) {
        return;
      }

      await PrivacyFlowService.instance.ensureIosPrivacyFlowCompleted();
      if (!mounted) {
        return;
      }

      final currentRoute = ModalRoute.of(context);
      if (currentRoute != null && !currentRoute.isCurrent) {
        return;
      }

      final prompt = await _appUpdatePromptService.loadPendingIosPrompt();
      if (!mounted || prompt == null) {
        return;
      }

      final action = await showDialog<_SoftUpdatePromptAction>(
        context: context,
        barrierDismissible: true,
        builder: (dialogContext) {
          return AlertDialog(
            backgroundColor: Colors.white,
            surfaceTintColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: const BorderSide(color: Colors.black, width: 2),
            ),
            titleTextStyle: const TextStyle(
              color: Colors.black,
              fontSize: 24,
              fontWeight: FontWeight.w600,
            ),
            contentTextStyle: const TextStyle(
              color: Colors.black,
              fontSize: 16,
            ),
            title: const Text('アップデートがあります'),
            content: Text(
              '新しいバージョン ${prompt.latestVersion} が利用できます。\n'
              '現在のバージョン: ${prompt.currentVersion}',
            ),
            actions: [
              Row(
                children: [
                  Expanded(
                    child: TextButton(
                      style: TextButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                        side: const BorderSide(color: Colors.black, width: 2),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                      onPressed: () {
                        Navigator.of(
                          dialogContext,
                        ).pop(_SoftUpdatePromptAction.later);
                      },
                      child: const Text('あとで'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                        side: const BorderSide(color: Colors.black, width: 2),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                      onPressed: () {
                        Navigator.of(
                          dialogContext,
                        ).pop(_SoftUpdatePromptAction.update);
                      },
                      child: const Text('更新する'),
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      );

      if (!mounted) {
        return;
      }

      if (action == _SoftUpdatePromptAction.update) {
        final launched = await _appUpdatePromptService.openStore(prompt);
        if (!mounted || launched) {
          return;
        }

        showTopPopup(context, 'App Store を開けませんでした');
        return;
      }

      await _appUpdatePromptService.deferPrompt(prompt);
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
          '❌ soft update dialog flow failed: '
          'type=${e.runtimeType} error=$e',
        );
      }
    }
  }

  // 処理済み通知を読み込み
  Future<void> _loadHandledNotifications() async {
    final prefs = await SharedPreferences.getInstance();
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    final handled = prefs.getStringList('handledNotifs_${user.uid}') ?? [];
    _handledNotifIds.addAll(handled);

    if (kDebugMode) {
      debugPrint('📝 処理済み通知読み込み: ${handled.length}件');
    }
  }

  // 処理済み通知を保存
  Future<void> _saveHandledNotification(String notifId) async {
    final prefs = await SharedPreferences.getInstance();
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    final key = 'handledNotifs_${user.uid}';
    final handled = prefs.getStringList(key) ?? [];

    if (!handled.contains(notifId)) {
      handled.add(notifId);
      if (handled.length > 100) {
        handled.removeRange(0, handled.length - 100);
      }
      await prefs.setStringList(key, handled);
    }
  }

  // 通知監視の開始
  void _startNotificationListener() {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    _notificationSubscription?.cancel();
    _notificationSubscription = null;

    bool isFirstSnapshot = true;

    _notificationSubscription =
        FirebaseFirestore.instanceFor(app: Firebase.app('app'))
            .collection('notifications')
            .where('toUid', isEqualTo: user.uid)
            .where('active', isEqualTo: true)
            .snapshots()
            .listen(
              (snapshot) async {
                if (isFirstSnapshot) {
                  isFirstSnapshot = false;
                  for (final doc in snapshot.docs) {
                    final notifKey =
                        (doc.data()['notifId'] as String?) ?? doc.id;
                    _handledNotifIds.add(notifKey);
                  }
                  if (kDebugMode) {
                    if (kDebugMode)
                      debugPrint(
                        '🔔 初回スナップショット: ${snapshot.docs.length}件をスキップ',
                      );
                  }
                  return;
                }

                for (final change in snapshot.docChanges) {
                  if (change.type != DocumentChangeType.added) continue;

                  final doc = change.doc;
                  final data = doc.data();
                  if (data == null) continue;

                  final notifKey = (data['notifId'] as String?) ?? doc.id;

                  if (_handledNotifIds.contains(notifKey)) {
                    if (kDebugMode) {
                      debugPrint('⏭️ 既に処理済みの通知: $notifKey');
                    }
                    continue;
                  }

                  _handledNotifIds.add(notifKey);
                  await _saveHandledNotification(notifKey);

                  final type = data['type'] as String?;
                  final iconName = data['iconName'] as String?;

                  // アイコン解放通知
                  if (type == 'icon_unlocked' && iconName != null) {
                    await _handleIconUnlockNotification(
                      user.uid,
                      iconName,
                      doc.id,
                    );
                    continue;
                  }

                  // フレンド申請通知
                  if (type == 'friend_request') {
                    await _handleFriendRequestNotification(data, doc.id);
                    continue;
                  }

                  // フレンド承認通知
                  if (type == 'friend_accepted') {
                    await _handleFriendAcceptedNotification(data, doc.id);
                    continue;
                  }

                  // 一般的なメッセージ通知
                  final message = data['message'] as String?;
                  if (message != null && message.isNotEmpty) {
                    _showNotificationPopup(message);
                    await markNotificationAsRead(doc.id);
                  }
                }
              },
              onError: (e) {
                if (kDebugMode) {
                  debugPrint('❌ 通知監視エラー: $e');
                }
              },
            );
  }

  // アイコン解放通知のハンドラー
  Future<void> _handleIconUnlockNotification(
    String userId,
    String iconName,
    String notifId,
  ) async {
    if (!mounted) return;

    if (kDebugMode) {
      debugPrint('🎉 アイコン解放通知を受信: $iconName');
    }

    try {
      final prefs = await SharedPreferences.getInstance();

      final alreadyShown =
          prefs.getBool('iconUnlockShown:$userId:$iconName') ?? false;
      if (alreadyShown) {
        if (kDebugMode) {
          debugPrint('$iconName は既に演出済みのため通知を無視');
        }
        await markNotificationAsRead(notifId);
        return;
      }

      final meetsCondition = await _checkIconAvailability(iconName);

      if (!meetsCondition) {
        if (kDebugMode) {
          debugPrint('$iconName は現在条件を満たしていないため演出をスキップ');
        }
        await markNotificationAsRead(notifId);
        return;
      }

      await prefs.setString('pendingIconUnlock_$userId', iconName);
      await prefs.setInt(
        'iconUnlockTimestamp_$userId',
        DateTime.now().millisecondsSinceEpoch,
      );

      await markNotificationAsRead(notifId);

      if (mounted) {
        Navigator.of(context).pushReplacement(
          NoAnimPageRoute(
            page: ProfileSettingsPage(pendingIconUnlock: iconName),
          ),
        );
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ アイコン解放通知処理エラー: $e');
      }
    }
  }

  // フレンド申請通知のハンドラー
  Future<void> _handleFriendRequestNotification(
    Map<String, dynamic> notifData,
    String notifId,
  ) async {
    if (!mounted) return;

    final fromUid = notifData['fromUid'] as String?;
    if (fromUid == null || fromUid.isEmpty) {
      if (kDebugMode) {
        debugPrint('❌ fromUidが見つかりません');
      }
      return;
    }

    try {
      final userDoc = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(fromUid).get();

      if (!userDoc.exists) {
        if (kDebugMode) {
          debugPrint('❌ 申請者のユーザー情報が見つかりません: $fromUid');
        }
        return;
      }

      final userData = userDoc.data();
      final nickname = userData?['nickname'] as String? ?? '名無し';

      final message = '$nicknameさんから承認依頼が届いています';
      _showNotificationPopup(message);

      await markNotificationAsRead(notifId);

      if (kDebugMode) {
        debugPrint('✅ フレンド申請通知を表示: $message');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ フレンド申請通知処理エラー: $e');
      }
    }
  }

  // フレンド承認通知のハンドラー
  Future<void> _handleFriendAcceptedNotification(
    Map<String, dynamic> notifData,
    String notifId,
  ) async {
    if (!mounted) return;

    final fromUid = notifData['fromUid'] as String?;
    if (fromUid == null || fromUid.isEmpty) {
      if (kDebugMode) {
        debugPrint('❌ fromUid（承認者）が見つかりません');
      }
      return;
    }

    try {
      final userDoc = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(fromUid).get();

      if (!userDoc.exists) {
        if (kDebugMode) {
          debugPrint('❌ 承認者のユーザー情報が見つかりません: $fromUid');
        }
        return;
      }

      final userData = userDoc.data();
      final nickname = userData?['nickname'] as String? ?? '名無し';

      final message = '$nicknameさんとフレンドになりました';
      _showNotificationPopup(message);

      await markNotificationAsRead(notifId);

      if (kDebugMode) {
        debugPrint('✅ フレンド承認通知を表示: $message');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('❌ フレンド承認通知処理エラー: $e');
      }
    }
  }

  // アイコンの解放条件をチェック
  Future<bool> _checkIconAvailability(String iconName) async {
    final prefs = await SharedPreferences.getInstance();
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return false;

    // フレンド数依存アイコン
    if (['icon3', 'icon6', 'icon7', 'icon8'].contains(iconName)) {
      try {
        final doc = await FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(user.uid).get();

        final data = doc.data();
        if (data == null) return false;

        final friends = (data['friends'] as List<dynamic>?) ?? [];

        int actualFriendCount = 0;
        for (final friendUid in friends) {
          try {
            final friendDoc = await FirebaseFirestore.instanceFor(
              app: Firebase.app('app'),
            ).collection('users').doc(friendUid).get();
            if (friendDoc.exists) {
              actualFriendCount++;
            }
          } catch (e) {
            if (kDebugMode) {
              debugPrint('Friend existence check error: $e');
            }
          }
        }

        final requiredCount =
            {'icon3': 1, 'icon6': 20, 'icon7': 40, 'icon8': 60}[iconName] ?? 0;

        return actualFriendCount >= requiredCount;
      } catch (e) {
        if (kDebugMode) {
          if (kDebugMode)
            debugPrint('Friend count check error for $iconName: $e');
        }
        return false;
      }
    }

    // レベル依存のアイコン
    if (iconName == 'icon4' || iconName == 'icon9') {
      try {
        final doc = await FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(user.uid).get();

        final data = doc.data();
        if (data == null) return false;

        final level = data['level'] as int? ?? 1;
        final totalCalories = (data['totalCalories'] ?? 0).toDouble();
        final actualLevel = level > 0 ? level : _calculateLevel(totalCalories);

        final requiredLevel = iconName == 'icon4' ? 4 : 10;
        return actualLevel >= requiredLevel;
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Level check error for $iconName: $e');
        }
        return false;
      }
    }

    // クエスト依存のアイコン
    if (iconName == 'icon5') {
      try {
        final quest4Cleared = prefs.getBool('quest4Cleared') ?? false;
        if (quest4Cleared) return true;

        final doc = await FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(user.uid).get();

        final quest4ClearedFirestore = doc.data()?['quest4Cleared'] ?? false;
        if (quest4ClearedFirestore) {
          await prefs.setBool('quest4Cleared', true);
          return true;
        }

        return false;
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Quest check error: $e');
        }
        return false;
      }
    }

    // 全クエストクリア依存のアイコン
    if (iconName == 'icon13') {
      try {
        final doc = await FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(user.uid).get();

        final data = doc.data();
        if (data == null) return false;

        for (int i = 1; i <= 6; i++) {
          final cleared = data['quest${i}Cleared'] ?? false;
          if (!cleared) return false;
        }

        return true;
      } catch (e) {
        if (kDebugMode) {
          debugPrint('Quest check error: $e');
        }
        return false;
      }
    }

    // デフォルトアイコン
    if (iconName == 'icon1' || iconName == 'icon2') {
      return true;
    }

    return false;
  }

  // レベル計算
  int _calculateLevel(double totalCalories) {
    final effectiveCalories = totalCalories < 0 ? 0.0 : totalCalories;

    const levelThresholds = [
      0,
      500,
      1500,
      3000,
      5000,
      7500,
      10000,
      15000,
      20000,
      30000,
    ];

    int level = 1;
    for (int i = 0; i < levelThresholds.length; i++) {
      if (effectiveCalories >= levelThresholds[i]) {
        level = i + 1;
      } else {
        break;
      }
    }

    return level;
  }

  // 通知ポップアップの表示
  void _showNotificationPopup(String message) {
    if (!mounted) return;
    showTopPopup(context, message);
  }

  // 通知を既読にする
  Future<void> markNotificationAsRead(String notifId) async {
    try {
      await _firestore.collection('notifications').doc(notifId).update({
        'active': false,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      if (kDebugMode) {
        debugPrint('通知既読化エラー: $e');
      }
    }
  }

  // タブタップ処理
  void _onTap(int index) async {
    final nav = context.read<NavIndex>();
    final currentIndex = nav.index;

    if (index == currentIndex) return;

    // タイマー離脱保存ロジック
    if (currentIndex == 3 && index != 3) {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final savedTime = prefs.getString('exerciseTime');
      if (savedTime != null && savedTime != '00:00:00') {
        await prefs.setBool('shouldShowTimerSaveMessage', true);
        if (!mounted) return;
      }
    }

    // タブ更新
    nav.setIndex(index);

    // ランキング更新
    if (index == 4) {
      Future.delayed(Duration.zero, () {
        if (!mounted) return;
        final provider = context.read<RankingProvider>();
        provider.onPageResumed();
      });
    }

    // トースト表示
    if (index != 3) {
      await Future.delayed(const Duration(milliseconds: 100));
      if (!mounted) return;
      await _checkTimerSaveMessage();
    }
  }

  // タイマー保存メッセージチェック
  Future<void> _checkTimerSaveMessage() async {
    if (_isCheckingMessage) return;
    _isCheckingMessage = true;

    try {
      final prefs = await SharedPreferences.getInstance();
      final shouldShow = prefs.getBool('shouldShowTimerSaveMessage') ?? false;

      if (shouldShow && mounted) {
        await prefs.remove('shouldShowTimerSaveMessage');
        await Future.delayed(const Duration(milliseconds: 300));

        if (mounted) {
          showTopPopup(
            context,
            'トレーニング時間を保存しました',
            duration: const Duration(milliseconds: 3000),
          );
        }
      }
    } finally {
      _isCheckingMessage = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final currentIndex = context.watch<NavIndex>().index;
    final currentPage = _pages[currentIndex];

    return Scaffold(
      body: _pages[currentIndex],
      bottomNavigationBar: AppBottomBarArea(
        currentIndex: currentIndex,
        onTap: _onTap,
        showBanner: AppBannerVisibility.shouldShowForPageType(
          currentPage.runtimeType,
        ),
      ),
    );
  }

  final List<Widget> _pages = [
    const IndexPage(),
    const QuestSelectPage(),
    const FriendsPage(),
    const TimerPage(),
    const RankingPage(),
  ];
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _UnderlinedText extends StatelessWidget {
  const _UnderlinedText({
    required this.text,
    required this.fontSize,
    required this.fontWeight,
    required this.underlineOffset,
    required this.lineHeight,
  });

  final String text;
  final double fontSize;
  final FontWeight fontWeight;
  final double underlineOffset;
  final double lineHeight;

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.visible,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.black,
            fontSize: fontSize,
            fontWeight: fontWeight,
            height: lineHeight,
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: -underlineOffset,
          child: Container(height: 1, color: Colors.black),
        ),
      ],
    );
  }
}

class _TitleProbeText extends StatelessWidget {
  const _TitleProbeText({
    required this.screenName,
    required this.titleName,
    required this.text,
    required this.style,
  });

  final String screenName;
  final String titleName;
  final String text;
  final TextStyle style;

  static final Map<String, String> _lastLogSignatureByKey = <String, String>{};

  static String _formatDouble(double value) => value.toStringAsFixed(2);

  void _logProbe({
    required BuildContext context,
    required BoxConstraints constraints,
  }) {
    if (!kDebugMode) return;

    final mediaQuery = MediaQuery.of(context);
    final textScaler = mediaQuery.textScaler;
    final baseFontSize =
        style.fontSize ?? DefaultTextStyle.of(context).style.fontSize ?? 14.0;
    final effectiveScale = textScaler.scale(baseFontSize) / baseFontSize;
    final availableWidth = constraints.hasBoundedWidth
        ? constraints.maxWidth
        : double.infinity;

    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: textScaler,
      maxLines: 1,
    )..layout(minWidth: 0, maxWidth: double.infinity);

    final requiredWidth = painter.size.width;
    final fitsInOneLine = availableWidth >= requiredWidth;
    final logKey = '$screenName::$titleName';
    final signature = [
      _formatDouble(mediaQuery.size.width),
      _formatDouble(mediaQuery.padding.left),
      _formatDouble(mediaQuery.padding.right),
      _formatDouble(baseFontSize),
      _formatDouble(effectiveScale),
      constraints.hasBoundedWidth ? _formatDouble(availableWidth) : 'unbounded',
      _formatDouble(requiredWidth),
      fitsInOneLine.toString(),
    ].join('|');

    if (_lastLogSignatureByKey[logKey] == signature) return;
    _lastLogSignatureByKey[logKey] = signature;

    debugPrint(
      '[TitleProbe] screen=$screenName title=$titleName '
      'mqWidth=${_formatDouble(mediaQuery.size.width)} '
      'safeLeft=${_formatDouble(mediaQuery.padding.left)} '
      'safeRight=${_formatDouble(mediaQuery.padding.right)} '
      'textScaler=$textScaler '
      'effectiveScale@${_formatDouble(baseFontSize)}='
      '${_formatDouble(effectiveScale)} '
      'maxWidth='
      '${constraints.hasBoundedWidth ? _formatDouble(availableWidth) : 'unbounded'} '
      'requiredWidth=${_formatDouble(requiredWidth)} '
      'fits=${fitsInOneLine ? 'yes' : 'no'} '
      'text="$text"',
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _logProbe(context: context, constraints: constraints);
        return Text(text, style: style);
      },
    );
  }
}

const int _kNicknameMaxLength = 11;
const int _kCommentMaxLength = 12;

const List<String> _kProfileBlockedTerms = ['死ね', '殺す', 'レイプ', 'ちんこ', 'まんこ'];

bool _containsUrlLikeText(String value) {
  final lower = value.toLowerCase();
  return lower.contains('http://') ||
      lower.contains('https://') ||
      lower.contains('www.');
}

bool _containsAngleBrackets(String value) {
  return value.contains('<') || value.contains('>');
}

bool _containsLineBreak(String value) {
  return value.contains('\n') || value.contains('\r');
}

bool _containsBlockedTerm(String value) {
  final normalized = value.trim().toLowerCase();
  return _kProfileBlockedTerms.any(
    (term) => normalized.contains(term.toLowerCase()),
  );
}

String? _validateNicknameForSave(String value) {
  final trimmed = value.trim();

  if (trimmed.isEmpty) {
    return 'ニックネームを入力してください';
  }

  if (trimmed.length > _kNicknameMaxLength) {
    return 'ニックネームは11文字以内で入力してください';
  }

  if (_containsLineBreak(trimmed)) {
    return 'ニックネームに改行は使用できません';
  }

  if (_containsAngleBrackets(trimmed)) {
    return 'ニックネームに使用できない文字が含まれています';
  }

  if (_containsUrlLikeText(trimmed)) {
    return 'ニックネームにURLは使用できません';
  }

  if (_containsBlockedTerm(trimmed)) {
    return 'ニックネームに使用できない表現が含まれています';
  }

  return null;
}

String? _validateCommentForSave(String value) {
  final trimmed = value.trim();

  if (trimmed.length > _kCommentMaxLength) {
    return 'コメントは12文字以内で入力してください';
  }

  if (_containsLineBreak(trimmed)) {
    return 'コメントに改行は使用できません';
  }

  if (_containsAngleBrackets(trimmed)) {
    return 'コメントに使用できない文字が含まれています';
  }

  if (_containsUrlLikeText(trimmed)) {
    return 'コメントにURLは使用できません';
  }

  if (_containsBlockedTerm(trimmed)) {
    return 'コメントに使用できない表現が含まれています';
  }

  return null;
}

class NicknamePage extends StatefulWidget {
  const NicknamePage({super.key});

  @override
  State<NicknamePage> createState() => _NicknamePageState();
}

class _NicknamePageState extends State<NicknamePage> {
  bool _isWeightSheetOpen = false;
  bool _nicknameErrorActive = false; // ★枠だけ赤にする用

  final _nicknameController = TextEditingController();
  final _nicknameFocus = FocusNode();

  String _nicknameError = '';
  int? _weight; // 30〜200
  bool _saving = false;

  bool _showHintOverlay = false;

  bool _validateNickname(String value) {
    if (value.length > _kNicknameMaxLength) {
      setState(() {
        _nicknameController.text = value.substring(0, _kNicknameMaxLength);
        _nicknameController.selection = TextSelection.fromPosition(
          TextPosition(offset: _nicknameController.text.length),
        );
      });
      return true;
    }

    setState(() {
      _nicknameErrorActive = false;
      _nicknameError = '';
    });
    return true;
  }

  /// ニックネームが他のユーザーに使用されているかチェック
  Future<bool> _isNicknameTaken(String nickname) async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return false;

    // ★★★ 追加：空文字列はチェックしない ★★★
    if (nickname.isEmpty) {
      debugPrint('⚠️ 空のニックネームは重複チェックをスキップ');
      return false;
    }

    try {
      debugPrint('🔍 ニックネーム重複チェック開始: "$nickname"');

      // Firestoreで同じニックネームを持つユーザーを検索
      final querySnapshot = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').where('nickname', isEqualTo: nickname).get();

      debugPrint('📊 検索結果: ${querySnapshot.docs.length}件');

      // 検索結果を確認
      for (final doc in querySnapshot.docs) {
        debugPrint(
          '  - doc.id: ${doc.id}, nickname: ${doc.data()['nickname']}',
        );

        // 自分以外のユーザーが同じニックネームを使用している場合
        if (doc.id != user.uid) {
          debugPrint('❌ 重複検出: ${doc.id} が既に "$nickname" を使用中');
          return true; // 重複あり
        }
      }

      debugPrint('✅ 重複なし: "$nickname" は使用可能');
      return false; // 重複なし
    } catch (e, st) {
      debugPrint('❌ ニックネーム重複チェックエラー: $e');
      debugPrint('$st');
      // ★★★ 修正：エラー時は重複なしとして扱う（保存を試みる） ★★★
      return false;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _showHintOverlayOnOpen();
    });
  }

  Future<void> _showHintOverlayOnOpen() async {
    if (!mounted) return;

    setState(() => _showHintOverlay = true);

    await Future.delayed(const Duration(seconds: 3));
    if (!mounted) return;

    setState(() => _showHintOverlay = false);
  }

  @override
  void dispose() {
    _nicknameController.dispose();
    _nicknameFocus.dispose();
    super.dispose();
  }

  Future<void> _openWeightPicker() async {
    final initial = _weight ?? 30;

    setState(() => _isWeightSheetOpen = true);

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFFE0E0E0),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      isDismissible: true,
      enableDrag: true,
      builder: (_) {
        return _WeightPickerSheet(
          initial: initial,
          onChanged: (v) => setState(() => _weight = v),
        );
      },
    );

    if (!mounted) return;
    setState(() => _isWeightSheetOpen = false);
  }

  Future<void> _save() async {
    final nickname = _nicknameController.text.trim();

    setState(() {
      _nicknameError = '';
      _nicknameErrorActive = false;
    });

    final nicknameError = _validateNicknameForSave(nickname);
    if (nicknameError != null) {
      setState(() {
        _nicknameErrorActive = true;
        _nicknameError = nicknameError;
      });
      _nicknameFocus.requestFocus();
      return;
    }

    if (_weight == null || _weight == 0) {
      showTopPopup(context, '体重を設定してください');
      return;
    }

    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) {
      showTopPopup(context, 'ログインが必要です。');
      return;
    }

    setState(() => _saving = true);

    try {
      debugPrint(
        '🟦 Nickname save start: nickname=$nickname, weight=$_weight, uid=${user.uid}',
      );

      final isTaken = await _isNicknameTaken(nickname);
      if (!mounted) return;

      if (isTaken) {
        debugPrint('❌ Nickname already taken: $nickname');
        setState(() {
          _saving = false;
          _nicknameErrorActive = true;
          _nicknameError = 'このニックネームは設定できません';
        });
        _nicknameFocus.requestFocus();
        return;
      }

      debugPrint('🟦 Firestore update start: /users/${user.uid}');

      await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).set({
        'nickname': nickname,
        'weight': _weight,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      if (!mounted) return;

      debugPrint('🟩 Firestore update success');

      showTopPopup(context, 'ニックネームと体重を保存しました！');

      if (!mounted) return;

      Navigator.pushReplacement(
        context,
        NoAnimPageRoute(page: const IconSettingsPage()),
      );
    } on FirebaseException catch (e, st) {
      debugPrint(
        '❌ Nickname save FirebaseException: code=${e.code}, message=${e.message}',
      );
      debugPrint('$st');
      if (!mounted) return;
      showTopPopup(context, '保存に失敗しました: ${e.code}');
    } catch (e, st) {
      debugPrint('❌ Nickname save error: $e');
      debugPrint('$st');
      if (!mounted) return;
      showTopPopup(context, '保存に失敗しました');
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.of(context).size.width;

    return Stack(
      children: [
        Scaffold(
          // ★ここに背景色を追加します
          backgroundColor: Colors.white,
          body: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () => FocusScope.of(context).unfocus(),
            child: SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(height: 16),

                      // ===== タイトル（HTMLの title + 下線2本）=====
                      Stack(
                        children: [
                          Center(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                'ニックネームを決めよう！',
                                style: TextStyle(
                                  fontSize: 28,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.black87,
                                ),
                                maxLines: 1,
                              ),
                            ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 32),

                      // ===== ニックネーム =====
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Text(
                            'ニックネーム:',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            _nicknameController.text.trim(),
                            style: const TextStyle(
                              color: Color(0xFF555555),
                              fontStyle: FontStyle.italic,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),

                      SizedBox(
                        height: 48,
                        child: TextField(
                          focusNode: _nicknameFocus,
                          controller: _nicknameController,
                          maxLength: _kNicknameMaxLength,
                          decoration: InputDecoration(
                            counterText: '',
                            hintText: '例: マッスル中村',

                            // ★errorTextは使わない（レイアウトを変えない）
                            errorText: null,

                            // ★枠を条件で切り替える（通常/フォーカス時の両方）
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(25),
                              borderSide: BorderSide(
                                color: _nicknameErrorActive
                                    ? Colors.red
                                    : const Color(0xFFE0E0E0),
                                width: 2,
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(25),
                              borderSide: BorderSide(
                                color: _nicknameErrorActive
                                    ? Colors.red
                                    : const Color(0xFF4CAF50),
                                width: 2,
                              ),
                            ),

                            suffixIcon: _nicknameController.text.isEmpty
                                ? null
                                : IconButton(
                                    icon: const Icon(
                                      Icons.clear,
                                      color: Color(0xFF999999),
                                    ),
                                    onPressed: () => setState(() {
                                      _nicknameController.clear();
                                      _nicknameErrorActive =
                                          false; // 任意：クリアで赤解除
                                      _nicknameError = '';
                                    }),
                                  ),
                          ),
                          textAlign: TextAlign.center,
                          onChanged: (value) {
                            _validateNickname(value); // ← 11文字超えたら強制切り詰め
                            setState(() {});
                          },
                        ),
                      ),
                      // TextField の直下に追加（エラー表示）
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 150),
                        child: _nicknameError.isEmpty
                            ? const SizedBox(
                                key: ValueKey('no_error'),
                                height: 0,
                              )
                            : Padding(
                                key: const ValueKey('has_error'),
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  _nicknameError,
                                  style: const TextStyle(
                                    color: Colors.red,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                      ),
                      const SizedBox(height: 24),

                      // ===== 体重 =====
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Text(
                            '体重:',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 18,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            _weight == null ? '未設定' : '${_weight}kg',
                            style: const TextStyle(fontSize: 18),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),

                      SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: OutlinedButton(
                          onPressed: _openWeightPicker,
                          style: ButtonStyle(
                            backgroundColor: WidgetStateProperty.all(
                              const Color(0xFFF9F9F9),
                            ),
                            foregroundColor: WidgetStateProperty.all(
                              Colors.black,
                            ),

                            // ★枠線：通常はグレー、押下中/フォーカス中は TextField と同じ緑
                            side: WidgetStateProperty.resolveWith<BorderSide>((
                              states,
                            ) {
                              const normal = BorderSide(
                                color: Color(0xFFCCCCCC),
                                width: 2,
                              );
                              const focused = BorderSide(
                                color: Color(0xFF4CAF50),
                                width: 2,
                              );

                              // ★シートが開いている間は常に緑
                              if (_isWeightSheetOpen) return focused;

                              if (states.contains(WidgetState.pressed) ||
                                  states.contains(WidgetState.focused)) {
                                return focused;
                              }
                              return normal;
                            }),

                            shape: WidgetStateProperty.all(
                              RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  6,
                                ), // 角丸は現状維持（必要なら25に）
                              ),
                            ),
                          ),
                          child: Text(
                            _weight == null
                                ? '体重を設定してください'
                                : '現在の体重:　${_weight}kg',
                            style: TextStyle(
                              fontSize: w * 0.041,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 32),

                      // ===== 保存ボタン =====
                      SizedBox(
                        width: 220,
                        height: 48,
                        child: ElevatedButton(
                          onPressed: _saving ? null : _save,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.black,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          child: _saving
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    valueColor: AlwaysStoppedAnimation<Color>(
                                      Colors.white,
                                    ),
                                  ),
                                )
                              : const Text(
                                  '保存',
                                  style: TextStyle(fontWeight: FontWeight.bold),
                                ),
                        ),
                      ),

                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),

        // ===== ヒントオーバーレイ（nickname.htmlの overlay 相当）=====
        if (_showHintOverlay)
          Positioned.fill(
            child: GestureDetector(
              onTap: () => setState(() => _showHintOverlay = false),
              child: Container(
                color: Colors.black.withValues(alpha: 0.8),
                alignment: Alignment.center,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    vertical: 18,
                    horizontal: 22,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    color: Colors.transparent,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: const [
                      Text(
                        'ニックネームと体重を入力してね！',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          decoration: TextDecoration.none, // 念のため
                        ),
                      ),
                      SizedBox(height: 12),
                      Text(
                        'ニックネームと体重は後から変更できます',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 15,
                          decoration: TextDecoration.none, // 念のため
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

typedef OnIndexChanged = void Function(int index, bool userAction);

class HtmlLikeWheel extends StatefulWidget {
  const HtmlLikeWheel({
    super.key,
    required this.itemCount,
    required this.initialIndex,
    required this.itemExtent,
    required this.isMuted,
    required this.textStyle,
    required this.onIndexChanged,
  });

  final int itemCount;
  final int initialIndex;
  final double itemExtent;
  final bool isMuted;
  final TextStyle textStyle;
  final void Function(int index, bool userAction) onIndexChanged;

  @override
  State<HtmlLikeWheel> createState() => _HtmlLikeWheelState();
}

class _HtmlLikeWheelState extends State<HtmlLikeWheel> {
  late FixedExtentScrollController _controller;
  int _currentIndex = 0;

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _controller = FixedExtentScrollController(initialItem: widget.initialIndex);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  // ★追加：透明度計算メソッド（RepPickerRowと同じロジック）
  double _calculateOpacity(int itemIndex, int centerIndex) {
    final distance = (itemIndex - centerIndex).abs();
    if (distance == 0) return 1.0; // 選択中は完全に表示
    if (distance == 1) return 0.6; // 隣は60%
    if (distance == 2) return 0.3; // 2つ離れたら30%
    return 0.15; // それ以上は15%
  }

  @override
  Widget build(BuildContext context) {
    return ListWheelScrollView.useDelegate(
      controller: _controller,
      physics: const FixedExtentScrollPhysics(),
      itemExtent: widget.itemExtent,
      diameterRatio: 1.5, // ★追加：RepPickerRowと同じ値
      perspective: 0.003, // ★追加：RepPickerRowと同じ値
      onSelectedItemChanged: (index) {
        setState(() {
          _currentIndex = index; // ★更新：現在のインデックスを追跡
        });
        widget.onIndexChanged(index, true);
      },
      childDelegate: ListWheelChildBuilderDelegate(
        childCount: widget.itemCount,
        builder: (context, index) {
          final opacity = _calculateOpacity(index, _currentIndex); // ★追加：透明度計算

          return Center(
            child: AnimatedOpacity(
              // ★追加：透明度アニメーション
              opacity: opacity,
              duration: const Duration(milliseconds: 150),
              child: Text(
                '$index',
                style: widget.textStyle.copyWith(
                  // ★追加：選択中は太字
                  fontWeight: index == _currentIndex
                      ? FontWeight.bold
                      : FontWeight.normal,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _WeightPickerSheet extends StatefulWidget {
  const _WeightPickerSheet({required this.initial, required this.onChanged});

  final int initial;
  final ValueChanged<int> onChanged;

  @override
  State<_WeightPickerSheet> createState() => _WeightPickerSheetState();
}

class _WeightPickerSheetState extends State<_WeightPickerSheet> {
  late int _current;
  late FixedExtentScrollController _controller;

  AudioPool? _cursorPool;

  @override
  void initState() {
    super.initState();
    _current = widget.initial.clamp(30, 200);
    _controller = FixedExtentScrollController(initialItem: _current - 30);

    _initPool();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.onChanged(_current);
    });
  }

  Future<void> _initPool() async {
    _cursorPool = await AudioPool.createFromAsset(
      path: 'sounds/cursor12.mp3',
      maxPlayers: 4, // 高速スクロール時の取りこぼし/重なりに強くする
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    _cursorPool?.dispose();
    super.dispose();
  }

  void _playCursorSound() {
    // awaitしない（スクロールUIを詰まらせない）
    _cursorPool?.start();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 320,
      child: ListWheelScrollView.useDelegate(
        itemExtent: 50,
        physics: const FixedExtentScrollPhysics(),
        controller: _controller,
        onSelectedItemChanged: (idx) {
          final v = 30 + idx;
          setState(() => _current = v);
          widget.onChanged(v);
          _playCursorSound();
        },
        childDelegate: ListWheelChildBuilderDelegate(
          childCount: 171,
          builder: (_, idx) {
            final v = 30 + idx;
            final selected = v == _current;

            return Center(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic, // ベースライン揃え
                children: [
                  Text(
                    '$v',
                    style: TextStyle(
                      fontSize: selected ? 24 : 18,
                      fontWeight: selected
                          ? FontWeight.bold
                          : FontWeight.normal,
                      color: selected ? Colors.black : Colors.black54,
                    ),
                  ),

                  // ★選択中だけ kg を表示
                  if (selected) ...[
                    const SizedBox(width: 6),
                    Text(
                      'kg',
                      style: TextStyle(
                        fontSize: 16, // 数字より少し小さめにするならここ
                        fontWeight: FontWeight.w600,
                        color: Colors.black,
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class HomePage extends StatelessWidget {
  const HomePage({super.key});
  @override
  Widget build(BuildContext context) {
    return const Scaffold(body: Center(child: Text('HomePage')));
  }
}

Future<void> _handleLogout(BuildContext context) async {
  try {
    TopPopup.hide();

    if (kDebugMode) {
      debugPrint('🔓 ログアウト開始');
    }

    // AuthServiceを使用してログアウト（自動的にSecureStorageもクリア）
    final authService = AuthService();
    await authService.signOut();

    if (kDebugMode) {
      debugPrint('✅ AuthService ログアウト完了');
    }

    // SharedPreferencesのクエスト関連データは保持
    final prefs = await SharedPreferences.getInstance();

    const keysToKeep = [
      'iconLockedState:',
      'iconUnlockShown:',
      'unlockedIcons',
      'devIconLocked:',
      'devLockPanelCollapsed',
      'questPlayerCalories_',
      'currentEnemyIndex_',
      'enemyHp_',
      'quest',
      'enemy_entrance_',
      'bombMessageShown_',
      'questStamps_',
      'lastPlayedQuestId_',
      'skipAutoRecovery_',
      'shuffledNumbers_',
      'shuffledLocked_',
    ];

    final allKeys = prefs.getKeys();
    final dataToKeep = <String, dynamic>{};

    // 保持するデータを退避
    for (final key in allKeys) {
      if (keysToKeep.any(
        (pattern) => key.startsWith(pattern) || key == pattern,
      )) {
        final value = prefs.get(key);
        if (value != null) {
          dataToKeep[key] = value;
        }
      }
    }

    await prefs.clear();

    // データを復元
    for (final entry in dataToKeep.entries) {
      if (entry.value is String) {
        await prefs.setString(entry.key, entry.value as String);
      } else if (entry.value is bool) {
        await prefs.setBool(entry.key, entry.value as bool);
      } else if (entry.value is int) {
        await prefs.setInt(entry.key, entry.value as int);
      } else if (entry.value is double) {
        await prefs.setDouble(entry.key, entry.value as double);
      } else if (entry.value is List<String>) {
        await prefs.setStringList(entry.key, entry.value as List<String>);
      }
    }

    if (kDebugMode) {
      debugPrint('✅ SharedPreferences クリーン完了');
      if (kDebugMode) debugPrint('📱 ログイン画面に遷移');
    }

    if (!context.mounted) return;

    Navigator.of(context).pushAndRemoveUntil(
      NoAnimPageRoute(page: const LoginPage()),
      (route) => false,
    );
  } catch (e, st) {
    if (kDebugMode) {
      debugPrint('❌ ログアウトエラー: $e');
      if (kDebugMode) debugPrint('$st');
    }

    if (!context.mounted) return;

    showTopPopup(
      context,
      'ログアウトに失敗しました',
      duration: const Duration(milliseconds: 3000),
    );
  }
}

class _LoginPageState extends State<LoginPage> {
  // サービスのインスタンス
  final _authService = AuthService(); // ← 追加
  final _secureStorage = SecureStorageService(); // ← 追加

  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();

  final FocusNode _emailFocus = FocusNode();
  final FocusNode _pwFocus = FocusNode();

  bool _obscurePassword = true;
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();

    final deletionNotice = _consumeLoginPageNotice();
    if (deletionNotice == null) {
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      showTopPopup(
        context,
        deletionNotice,
        duration: const Duration(milliseconds: 3500),
      );
    });
  }

  @override
  void dispose() {
    _emailFocus.dispose();
    _pwFocus.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  /// ログイン処理（SecureStorage統合版）
  Future<void> _onLoginPressed() async {
    final email = _emailController.text.trim();
    final password = _passwordController.text;

    // バリデーション
    if (email.isEmpty && password.isEmpty) {
      showTopPopup(context, 'メールアドレスとパスワードを入力してください');
      return;
    } else if (email.isEmpty) {
      showTopPopup(context, 'メールアドレスが入力されていません');
      return;
    } else if (password.isEmpty) {
      showTopPopup(context, 'パスワードが入力されていません');
      return;
    }

    setState(() => _isLoading = true);

    try {
      if (kDebugMode) {
        debugPrint('🔐 ログイン開始: $email');
      }

      // AuthServiceを使用してログイン
      final user = await _authService.signInWithEmailAndPassword(
        email: email,
        password: password,
      );
      if (!mounted) return;

      if (user == null) {
        showTopPopup(context, 'ログインに失敗しました（ユーザー情報を取得できませんでした）');
        return;
      }

      if (kDebugMode) {
        debugPrint('✅ Firebase認証成功: ${user.uid}');
      }

      final accountDeletionState = await _fetchAccountDeletionState(user.uid);
      if (!mounted) return;

      if (_isAccountDeletionBlockedState(accountDeletionState)) {
        Navigator.pushReplacement(
          context,
          NoAnimPageRoute(page: const AccountDeletionPendingPage()),
        );
        return;
      }

      // Firestoreからユーザー情報を取得
      final userDoc = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).get();

      final data = userDoc.data();
      final hasNickname =
          userDoc.exists &&
          data != null &&
          data['nickname'] != null &&
          data['nickname'].toString().isNotEmpty;

      if (kDebugMode) {
        debugPrint('📋 ニックネーム設定状態: $hasNickname');
      }

      if (!mounted) return;

      if (hasNickname) {
        await AnalyticsService().logLogin();
        if (!mounted) return;
        // ニックネーム設定済み → ホーム画面へ
        showTopPopup(context, 'ログイン成功!');
        await Future.delayed(const Duration(milliseconds: 500));

        if (!mounted) return;

        Navigator.pushReplacement(
          context,
          NoAnimPageRoute(page: const MainNavigationPage(initialIndex: 0)),
        );
      } else {
        // ニックネーム未設定 → ニックネーム設定画面へ
        if (!mounted) return;

        showTopPopup(context, 'ログイン成功! ニックネームを設定してください');
        await Future.delayed(const Duration(milliseconds: 500));

        if (!mounted) return;

        Navigator.pushReplacement(
          context,
          NoAnimPageRoute(page: const NicknamePage()),
        );
      }
    } on FirebaseAuthException catch (e) {
      if (kDebugMode) {
        debugPrint('❌ Firebase認証エラー: ${e.code}');
      }

      if (!mounted) return;

      switch (e.code) {
        case 'user-not-found':
        case 'wrong-password':
        case 'invalid-credential':
          showTopPopup(context, 'メールアドレスまたはパスワードに誤りがあります');
          break;
        case 'invalid-email':
          showTopPopup(context, 'メールアドレスの形式が正しくありません');
          break;
        case 'too-many-requests':
          showTopPopup(context, '試行回数が多すぎます。しばらく待ってから再度お試しください');
          break;
        default:
          showTopPopup(context, 'ログインに失敗しました');
      }
    } on FirebaseException catch (e) {
      if (kDebugMode) {
        if (kDebugMode)
          debugPrint('❌ FirebaseException: ${e.code} ${e.message}');
      }

      if (!mounted) return;
      showTopPopup(context, 'ログイン後の取得に失敗しました');
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint('❌ ログインエラー: $e');
        if (kDebugMode) debugPrint('$st');
      }

      if (!mounted) return;
      showTopPopup(context, 'ログイン処理中にエラーが発生しました');
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _onSignUpPressed() {
    Navigator.push(context, NoAnimPageRoute(page: const SignUpPage()));
  }

  Widget signUpLinkButton(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    final buttonFontSize = w * 0.041;
    final paddingV = w * 0.0256;
    final underlineOffset = w * 0.0051;

    return TextButton(
      onPressed: _onSignUpPressed,
      style: TextButton.styleFrom(
        foregroundColor: Colors.black,
        padding: EdgeInsets.symmetric(vertical: paddingV, horizontal: 0),
        minimumSize: const Size(0, 0),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        alignment: Alignment.center,
      ),
      child: _UnderlinedText(
        text: 'アカウント作成がまだの方はこちら',
        fontSize: buttonFontSize,
        fontWeight: FontWeight.w700,
        underlineOffset: underlineOffset,
        lineHeight: 1.4,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      resizeToAvoidBottomInset: true,
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () {
          if (FocusScope.of(context).hasFocus) {
            FocusScope.of(context).unfocus();
          }
        },
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24.0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // タイトル部分
                  Column(
                    children: [
                      const SizedBox(height: 16),
                      Stack(
                        children: [
                          const Center(
                            child: Text(
                              'ログイン',
                              style: TextStyle(
                                fontSize: 28,
                                fontWeight: FontWeight.bold,
                                color: Colors.black87,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 32),
                    ],
                  ),

                  // メールアドレス
                  Align(
                    alignment: Alignment.center,
                    child: Text(
                      'メールアドレス',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Colors.grey[800],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 48,
                    child: TextField(
                      focusNode: _emailFocus,
                      controller: _emailController,
                      keyboardType: TextInputType.emailAddress,
                      onTap: () => _emailFocus.requestFocus(),
                      decoration: InputDecoration(
                        hintText: 'メールアドレスを入力してください',
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(25),
                          borderSide: const BorderSide(
                            color: Color(0xFFE0E0E0),
                            width: 2,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(25),
                          borderSide: const BorderSide(
                            color: Color(0xFF4CAF50),
                            width: 2,
                          ),
                        ),
                        suffixIcon: _emailController.text.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(
                                  Icons.clear,
                                  color: Color(0xFF999999),
                                ),
                                onPressed: () =>
                                    setState(() => _emailController.clear()),
                              ),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(height: 24),

                  // パスワード
                  Align(
                    alignment: Alignment.center,
                    child: Text(
                      'パスワード',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: Colors.grey[800],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 48,
                    child: TextField(
                      focusNode: _pwFocus,
                      controller: _passwordController,
                      obscureText: _obscurePassword,
                      onTap: () => _pwFocus.requestFocus(),
                      decoration: InputDecoration(
                        hintText: 'パスワードを入力してください',
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(25),
                          borderSide: const BorderSide(
                            color: Color(0xFFE0E0E0),
                            width: 2,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(25),
                          borderSide: const BorderSide(
                            color: Color(0xFF4CAF50),
                            width: 2,
                          ),
                        ),
                        suffixIcon: ConstrainedBox(
                          constraints: const BoxConstraints(minWidth: 0),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: Icon(
                                  _obscurePassword
                                      ? Icons.visibility
                                      : Icons.visibility_off,
                                  color: const Color(0xFF999999),
                                ),
                                onPressed: () => setState(
                                  () => _obscurePassword = !_obscurePassword,
                                ),
                              ),
                              if (_passwordController.text.isNotEmpty)
                                IconButton(
                                  icon: const Icon(
                                    Icons.clear,
                                    color: Color(0xFF999999),
                                  ),
                                  onPressed: () => setState(
                                    () => _passwordController.clear(),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(height: 32),

                  // ボタン
                  Column(
                    children: [
                      SizedBox(
                        width: 220,
                        height: 48,
                        child: ElevatedButton(
                          onPressed: _isLoading ? null : _onLoginPressed,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.black,
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          child: _isLoading
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    valueColor: AlwaysStoppedAnimation<Color>(
                                      Colors.white,
                                    ),
                                  ),
                                )
                              : const Text(
                                  'ログイン',
                                  style: TextStyle(fontWeight: FontWeight.bold),
                                ),
                        ),
                      ),
                      const SizedBox(height: 24),
                      signUpLinkButton(context),
                      const SizedBox(height: 16), // ★追加
                      // ★追加: ゲストプレビューボタン
                      TextButton(
                        onPressed: () {
                          Navigator.push(
                            context,
                            NoAnimPageRoute(
                              page: const HowToPage(isGuestPreview: true),
                            ),
                          );
                        },
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.grey[600],
                        ),
                        child: const Text(
                          'ログインしないまま使い方を見る',
                          style: TextStyle(
                            fontSize: 13,
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ),
                      // ★追加: タイマープレビューボタン
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: () {
                          Navigator.push(
                            context,
                            NoAnimPageRoute(
                              page: const TimerPage(isGuestPreview: true),
                            ),
                          );
                        },
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.grey[600],
                        ),
                        child: const Text(
                          'ログインしないままタイマーを試す',
                          style: TextStyle(
                            fontSize: 13,
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class SignUpPage extends StatefulWidget {
  const SignUpPage({super.key});

  @override
  State<SignUpPage> createState() => _SignUpPageState();
}

class _SignUpPageState extends State<SignUpPage> {
  // サービスのインスタンス
  final _authService = AuthService(); // ← 追加
  final _secureStorage = SecureStorageService(); // ← 追加

  final _emailController = TextEditingController();
  final _pwController = TextEditingController();

  final _emailFocus = FocusNode();
  final _pwFocus = FocusNode();

  bool _obscure = true;
  bool _isLoading = false;

  String _passwordError = "";
  bool _passwordErrorActive = false;

  @override
  void dispose() {
    _emailController.dispose();
    _pwController.dispose();
    _emailFocus.dispose();
    _pwFocus.dispose();
    super.dispose();
  }

  ({bool lengthOk, List<String> missing, bool isValid}) _validatePassword(
    String pw,
  ) {
    final lengthOk = pw.length >= 8 && pw.length <= 20;
    final hasUpper = RegExp(r'[A-Z]').hasMatch(pw);
    final hasLower = RegExp(r'[a-z]').hasMatch(pw);
    final hasDigit = RegExp(r'[0-9]').hasMatch(pw);

    final missing = <String>[];
    if (!hasUpper) missing.add("英大文字");
    if (!hasLower) missing.add("英小文字");
    if (!hasDigit) missing.add("数字");

    return (
      lengthOk: lengthOk,
      missing: missing,
      isValid: lengthOk && missing.isEmpty,
    );
  }

  void _clearPasswordErrors({bool blur = false}) {
    setState(() {
      _passwordError = "";
      _passwordErrorActive = false;
    });
    if (blur) FocusScope.of(context).unfocus();
  }

  bool _showPasswordErrorMessages(String pw) {
    final res = _validatePassword(pw);
    final messages = <String>[];

    if (!res.lengthOk) messages.add("パスワードは８〜２０文字で設定してください");
    if (res.missing.isNotEmpty) {
      messages.add("${res.missing.join("、")}をパスワードに入れてください");
    }

    setState(() {
      _passwordError = messages.join("。");
      _passwordErrorActive = messages.isNotEmpty;
    });

    return res.isValid;
  }

  /// ユーザー初期データ作成
  Future<void> _createUserDocRuleCompliant({
    required String uid,
    required String friendId,
  }) async {
    final fs = FirebaseFirestore.instanceFor(app: Firebase.app('app'));

    final data = <String, dynamic>{
      "uid": uid,
      "friendId": friendId,
      "level": 1,
      "trainingDays": 0,
      "questProgress": "",
      "currentEnemy": "",
      "totalCalories": 0,
      "exp": 0,
      "nickname": "",
      "weight": 0,
      "createdAt": FieldValue.serverTimestamp(),
      "updatedAt": FieldValue.serverTimestamp(),
    };

    await fs.collection("users").doc(uid).set(data);
  }

  /// アカウント作成処理（SecureStorage統合版）
  Future<void> _onCreateAccount() async {
    final email = _emailController.text.trim();
    final password = _pwController.text;

    // バリデーション
    if (email.isEmpty && password.isEmpty) {
      showTopPopup(context, "メールアドレスとパスワードを入力してください");
      return;
    }
    if (email.isEmpty) {
      showTopPopup(context, "メールアドレスが入力されていません");
      return;
    }
    if (password.isEmpty) {
      showTopPopup(context, "パスワードが入力されていません");
      return;
    }

    final pwValid = _showPasswordErrorMessages(password);
    if (!pwValid) {
      _pwFocus.requestFocus();
      return;
    }

    setState(() => _isLoading = true);

    try {
      if (kDebugMode) {
        debugPrint("🔐 新規登録開始: $email");
      }

      // AuthServiceを使用して新規登録
      final user = await _authService.signUpWithEmailAndPassword(
        email: email,
        password: password,
      );
      if (!mounted) return;

      if (user == null) {
        showTopPopup(context, "アカウント作成に失敗しました");
        return;
      }

      final uid = user.uid;

      if (kDebugMode) {
        debugPrint("✅ Firebase認証成功: $uid");
      }

      // FriendID生成
      final friendId = DateTime.now().microsecondsSinceEpoch
          .toRadixString(36)
          .toUpperCase()
          .padLeft(8, '0')
          .substring(0, 8);

      if (kDebugMode) {
        debugPrint("🔐 Firestore書き込み開始: /users/$uid");
      }

      // Firestoreにユーザードキュメント作成
      await _createUserDocRuleCompliant(uid: uid, friendId: friendId);

      await AnalyticsService().logSignUp();

      if (kDebugMode) {
        debugPrint("✅ Firestore書き込み成功");
      }

      if (!mounted) return;

      showTopPopup(context, 'アカウント作成成功! ニックネームを設定してください');
      await Future.delayed(const Duration(milliseconds: 500));

      if (!mounted) return;

      // ニックネーム設定画面に遷移
      Navigator.of(context).pushAndRemoveUntil(
        NoAnimPageRoute(page: const NicknamePage()),
        (route) => false,
      );
    } on FirebaseAuthException catch (e, st) {
      if (kDebugMode) {
        debugPrint("❌ Firebase認証エラー: ${e.code}");
        if (kDebugMode) debugPrint("$st");
      }

      final code = e.code.toLowerCase();
      if (code == "email-already-in-use") {
        showTopPopup(context, "登録できませんでした");
      } else if (code == "invalid-email") {
        showTopPopup(context, "メールアドレスの形式が不正です");
      } else if (code == "weak-password") {
        showTopPopup(context, "パスワードが弱すぎます");
      } else {
        showTopPopup(context, "アカウント作成中にエラー");
      }
    } on FirebaseException catch (e, st) {
      if (kDebugMode) {
        debugPrint("❌ FirebaseException: ${e.code}");
        if (kDebugMode) debugPrint("$st");
      }
      showTopPopup(context, "アカウント作成中にエラー");
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint("❌ アカウント作成エラー: $e");
        if (kDebugMode) debugPrint("$st");
      }
      showTopPopup(context, "アカウント作成中にエラーが発生しました");
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.of(context).size.width;

    return Scaffold(
      backgroundColor: Colors.white,
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () => FocusScope.of(context).unfocus(),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(height: 16),
                  Stack(
                    children: [
                      const Center(
                        child: Text(
                          "アカウント作成",
                          style: TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 32),

                  Text(
                    "メールアドレス",
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Colors.grey[800],
                    ),
                  ),
                  const SizedBox(height: 8),

                  SizedBox(
                    height: 48,
                    child: TextField(
                      focusNode: _emailFocus,
                      controller: _emailController,
                      keyboardType: TextInputType.emailAddress,
                      decoration: InputDecoration(
                        hintText: "メールアドレスを入力してください",
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(25),
                          borderSide: const BorderSide(
                            color: Color(0xFFE0E0E0),
                            width: 2,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(25),
                          borderSide: const BorderSide(
                            color: Color(0xFF4CAF50),
                            width: 2,
                          ),
                        ),
                        suffixIcon: _emailController.text.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(
                                  Icons.clear,
                                  color: Color(0xFF999999),
                                ),
                                onPressed: () =>
                                    setState(() => _emailController.clear()),
                              ),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),

                  const SizedBox(height: 24),

                  Text(
                    "パスワード",
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: Colors.grey[800],
                    ),
                  ),
                  const SizedBox(height: 8),

                  SizedBox(
                    height: 48,
                    child: TextField(
                      focusNode: _pwFocus,
                      controller: _pwController,
                      obscureText: _obscure,
                      decoration: InputDecoration(
                        hintText: "パスワードを入力してください",
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(25),
                          borderSide: BorderSide(
                            color: (_passwordErrorActive
                                ? Colors.red
                                : const Color(0xFFE0E0E0)),
                            width: 2,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(25),
                          borderSide: BorderSide(
                            color: (_passwordErrorActive
                                ? Colors.red
                                : const Color(0xFF4CAF50)),
                            width: 2,
                          ),
                        ),
                        suffixIcon: ConstrainedBox(
                          constraints: const BoxConstraints(minWidth: 0),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: Icon(
                                  _obscure
                                      ? Icons.visibility
                                      : Icons.visibility_off,
                                  color: const Color(0xFF999999),
                                ),
                                onPressed: () =>
                                    setState(() => _obscure = !_obscure),
                              ),
                              if (_pwController.text.isNotEmpty)
                                IconButton(
                                  icon: const Icon(
                                    Icons.clear,
                                    color: Color(0xFF999999),
                                  ),
                                  onPressed: () {
                                    setState(() => _pwController.clear());
                                    _clearPasswordErrors(blur: true);
                                  },
                                ),
                            ],
                          ),
                        ),
                      ),
                      onChanged: (v) {
                        setState(() {});
                        if (v.isEmpty) {
                          _clearPasswordErrors();
                          return;
                        }
                        if (!_passwordErrorActive) return;
                        _showPasswordErrorMessages(v);
                      },
                    ),
                  ),

                  Align(
                    alignment: Alignment.center,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        _passwordError,
                        style: TextStyle(
                          color: Colors.red,
                          fontSize: w * 0.0359,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ),

                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      "＊パスワードは８〜２０文字で設定し、英大文字、英小文字、数字を必ず使用してください",
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: w * 0.0359),
                    ),
                  ),

                  const SizedBox(height: 32),

                  SizedBox(
                    width: 220,
                    height: 48,
                    child: ElevatedButton(
                      onPressed: _isLoading ? null : _onCreateAccount,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.black,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      child: _isLoading
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  Colors.white,
                                ),
                              ),
                            )
                          : const Text(
                              "アカウント作成",
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                    ),
                  ),

                  const SizedBox(height: 24),

                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text(
                      "ログインはこちらから",
                      style: TextStyle(
                        color: Colors.black,
                        decoration: TextDecoration.underline,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class IconSettingsPage extends StatefulWidget {
  const IconSettingsPage({super.key});

  @override
  State<IconSettingsPage> createState() => _IconSettingsPageState();
}

class _IconSettingsPageState extends State<IconSettingsPage> {
  // HTML: const iconList = ["images/icon1.png", "images/icon2.png"];
  // Flutterでは assets/images/ 配下に置く前提で管理（Firestoreもこの文字列を保存）
  final List<String> _iconList = const [
    'assets/images/icon1.png',
    'assets/images/icon2.png',
  ];

  String? _selectedIconUrl; // Firestoreに保存する値（例: images/icon1.png）
  bool _saving = false;

  // overlay（HTMLの nickname-hint-overlay と同じ用途）
  bool _showHintOverlay = false;

  @override
  void initState() {
    super.initState();
    _loadSavedIcon();
    _loadHintFlagAndMaybeShow();
  }

  Future<void> _loadSavedIcon() async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    final doc = await FirebaseFirestore.instanceFor(
      app: Firebase.app('app'),
    ).collection('users').doc(user.uid).get();
    final data = doc.data();
    final iconUrl = (data == null) ? null : data['iconURL'] as String?;
    if (!mounted) return;

    setState(() {
      // 保存済みがあればそれを初期選択
      _selectedIconUrl = iconUrl;
    });
  }

  Future<void> _loadHintFlagAndMaybeShow() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('showIconHint', true);
    final shouldShow = prefs.getBool('showIconHint') ?? false;
    if (!shouldShow) return;

    // 1回だけ表示
    await prefs.remove('showIconHint');
    if (!mounted) return;

    Future.delayed(const Duration(seconds: 1), () {
      if (!mounted) return;
      setState(() => _showHintOverlay = true);

      Future.delayed(const Duration(seconds: 3), () {
        if (!mounted) return;
        setState(() => _showHintOverlay = false);
      });
    });
  }

  // HTMLの setPreviewImage + selected 状態更新相当
  void _selectIcon(String url) {
    setState(() {
      _selectedIconUrl = url;
    });
  }

  Future<void> _saveIcon() async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) {
      showTopPopup(context, 'ログインしてください。');
      return;
    }
    if (_selectedIconUrl == null) {
      showTopPopup(context, 'アイコンを選択してください。');
      return;
    }

    setState(() => _saving = true);
    try {
      await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).set({
        'iconURL': _selectedIconUrl,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      if (!mounted) return;

      showTopPopup(context, 'アイコンを保存しました！');

      if (!mounted) return;

      // ★★★ 修正：IndexPageではなくMainNavigationPageに遷移 ★★★
      Navigator.pushReplacement(
        context,
        NoAnimPageRoute(page: const MainNavigationPage(initialIndex: 0)),
      );
    } catch (e) {
      showTopPopup(context, '保存に失敗しました。もう一度お試しください。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _iconPreview(String? iconUrl, {required double size}) {
    if (iconUrl == null || iconUrl.isEmpty) {
      return const SizedBox.shrink();
    }

    // ✅ 修正: そのまま使用(既にassetsプレフィックスがあるため)
    return Image.asset(
      iconUrl, // 'assets/' を追加しない
      width: size,
      height: size,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    final buttonFontSize = w * 0.041;

    return Stack(
      children: [
        Scaffold(
          backgroundColor: Colors.white,
          body: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () => FocusScope.of(context).unfocus(),
            child: SafeArea(
              // 【修正1】ここに Center を追加して全体を中央寄せにする
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Column(
                    // 【修正2】中身を最小サイズにして中央寄せの効果を確実にする
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(height: 16),

                      // ===== タイトル（HTMLのタイトル＋下線2本）=====
                      Stack(
                        children: [
                          Center(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                'アイコンを選択してください',
                                style: TextStyle(
                                  fontSize: 27,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.black87,
                                ),
                                maxLines: 1,
                              ),
                            ),
                          ),
                          Positioned.fill(
                            top: 40,
                            child: Column(
                              children: const [
                                Divider(height: 1, thickness: 1),
                                SizedBox(height: 2),
                                Divider(height: 1, thickness: 1),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 32), // ← LoginPage と同じ余白
                      // ===== アイコン一覧（Wrap）=====
                      Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 600),
                          child: Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 40, // HTML gap:40px
                            runSpacing: 40,
                            children: _iconList.map((url) {
                              final selected = _selectedIconUrl == url;

                              return GestureDetector(
                                onTap: () => _selectIcon(url),
                                child: Container(
                                  width: w * 0.2051, // HTML 20.51vw
                                  height: w * 0.2051, // HTML 20.51vw
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(
                                      w * 0.0205,
                                    ),
                                    border: Border.all(
                                      color: selected
                                          ? Colors.blue
                                          : Colors.transparent,
                                      width: w * 0.00513, // HTML 0.513vw
                                    ),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: Image.asset(
                                    url,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) => const Center(
                                      child: Icon(Icons.broken_image),
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ),

                      const SizedBox(height: 24),

                      // ===== プレビュー =====
                      Column(
                        children: [
                          Text(
                            '選択中のアイコン',
                            style: TextStyle(
                              fontSize: w * 0.041,
                              fontWeight: FontWeight.w600,
                              color: const Color(0xFF333333),
                            ),
                          ),
                          SizedBox(height: w * 0.03077),

                          // ゴールドフレームっぽい見た目（HTMLの frame を簡略再現）
                          Container(
                            padding: EdgeInsets.all(w * 0.03077),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(w * 0.04103),
                              gradient: const LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [Color(0xFFFDF6E3), Color(0xFFF1D79B)],
                              ),
                              boxShadow: const [
                                BoxShadow(
                                  blurRadius: 30,
                                  offset: Offset(0, 12),
                                  color: Color(0x2E000000),
                                ),
                              ],
                            ),
                            child: Container(
                              padding: EdgeInsets.all(w * 0.01538),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(
                                  w * 0.03077,
                                ),
                                gradient: const LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Color(0xE6FFFFFF),
                                    Color(0x0A000000),
                                  ],
                                ),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(
                                  w * 0.03077,
                                ),
                                child: SizedBox(
                                  width: w * 0.2564,
                                  height: w * 0.2564,
                                  child: _iconPreview(
                                    _selectedIconUrl,
                                    size: w * 0.2564,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 24),

                      // ===== 保存ボタン =====
                      SizedBox(
                        width: 220,
                        height: 48,
                        child: ElevatedButton(
                          onPressed: (_selectedIconUrl == null || _saving)
                              ? null
                              : _saveIcon,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.black,
                            foregroundColor: Colors.white,
                            disabledBackgroundColor: Colors.black.withValues(
                              alpha: 0.5,
                            ),
                            disabledForegroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          child: _saving
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    valueColor: AlwaysStoppedAnimation<Color>(
                                      Colors.white,
                                    ),
                                  ),
                                )
                              : Text(
                                  '保存',
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: buttonFontSize,
                                  ),
                                ),
                        ),
                      ),

                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),

        // ===== ヒントオーバーレイ（HTMLの nicknameHintOverlay 相当）=====
        if (_showHintOverlay)
          Positioned.fill(
            child: GestureDetector(
              onTap: () => setState(() => _showHintOverlay = false),
              child: Container(
                color: Colors.black.withValues(alpha: 0.8),
                alignment: Alignment.center,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    vertical: 18,
                    horizontal: 22,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'アイコンを設定してね！',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 32,
                          fontWeight: FontWeight.w700,
                          decoration: TextDecoration.none,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'アイコンは後から変更できます',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: w * 0.0508, // HTMLの 3.08vw 相当
                          decoration: TextDecoration.none,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

// ==========================================
// アニメーション付き削除確認ダイアログ
// ==========================================

class _AnimatedDeleteAccountDialog extends StatefulWidget {
  final VoidCallback onClose;
  final Future<void> Function(String password) onConfirm;

  const _AnimatedDeleteAccountDialog({
    required this.onClose,
    required this.onConfirm,
  });

  @override
  State<_AnimatedDeleteAccountDialog> createState() =>
      _AnimatedDeleteAccountDialogState();
}

class _AnimatedDeleteAccountDialogState
    extends State<_AnimatedDeleteAccountDialog>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scaleAnimation;
  late Animation<double> _fadeAnimation;
  late Animation<Rect?> _rectAnimation;

  bool _showPasswordDialog = false;
  final TextEditingController _passwordController = TextEditingController();
  bool _obscurePassword = true;

  @override
  void initState() {
    super.initState();

    _controller = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    );

    _scaleAnimation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.5, curve: Curves.easeOut),
      ),
    );

    _controller.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    final screenSize = MediaQuery.of(context).size;
    final targetWidth = screenSize.width * 0.85;
    final targetHeight = _showPasswordDialog ? 280.0 : 200.0;

    final targetRect = Rect.fromCenter(
      center: Offset(screenSize.width / 2, screenSize.height / 2),
      width: targetWidth,
      height: targetHeight,
    );

    // 画面下部からスライドインする開始位置
    final startRect = Rect.fromCenter(
      center: Offset(screenSize.width / 2, screenSize.height + targetHeight),
      width: targetWidth,
      height: targetHeight,
    );

    _rectAnimation = RectTween(
      begin: startRect,
      end: targetRect,
    ).animate(_scaleAnimation);
  }

  @override
  void dispose() {
    _passwordController.dispose();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _closeWithAnimation() async {
    await _controller.reverse();
    widget.onClose();
  }

  Future<void> _handleConfirm() async {
    if (!_showPasswordDialog) {
      setState(() {
        _showPasswordDialog = true;
      });
      return;
    }

    final password = _passwordController.text.trim();
    if (password.isEmpty) {
      return;
    }

    await widget.onConfirm(password);
    await _closeWithAnimation();
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.of(context).size;
    final targetWidth = screenSize.width * 0.85;

    return Stack(
      children: [
        // 背景の暗転
        Positioned.fill(
          child: FadeTransition(
            opacity: _fadeAnimation,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _closeWithAnimation,
              child: Container(color: Colors.black54),
            ),
          ),
        ),

        // ダイアログ本体 - AnimatedContainerを使用
        Center(
          child: FadeTransition(
            opacity: _scaleAnimation,
            child: AnimatedContainer(
              // ★重要：状態に応じて高さを自動調整
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
              width: targetWidth,
              // ★内容に応じて適切な高さを設定
              constraints: BoxConstraints(
                maxHeight: screenSize.height * 0.8,
                minHeight: _showPasswordDialog ? 280.0 : 200.0,
              ),
              child: GestureDetector(
                onTap: () {},
                behavior: HitTestBehavior.opaque,
                child: Material(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  elevation: 4,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: _showPasswordDialog
                        ? _buildPasswordDialog()
                        : _buildConfirmDialog(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildConfirmDialog() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          'アカウント削除',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        const Text(
          'アカウントを削除すると、プロフィール、トレーニング記録、集計、フレンド関係、通知などのデータが削除されます。\n\nこの操作は取り消せません。完了まで時間がかかる場合があり、その間はアカウントを利用できません。',
          style: TextStyle(fontSize: 14),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            Expanded(
              child: ElevatedButton(
                onPressed: _handleConfirm,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  foregroundColor: Colors.white,
                ),
                child: const Text('次へ'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildPasswordDialog() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Center(
          child: const Text(
            'パスワード確認',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
        ),
        const SizedBox(height: 12),
        const Text('削除を確定するため、パスワードを入力してください', style: TextStyle(fontSize: 14)),
        const SizedBox(height: 16),
        // ★ ログインページと全く同じスタイルに変更
        SizedBox(
          height: 48,
          child: TextField(
            controller: _passwordController,
            obscureText: _obscurePassword,
            decoration: InputDecoration(
              hintText: 'パスワードを入力してください',
              // ★ enabledBorderを明示的に設定
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(25),
                borderSide: const BorderSide(
                  color: Color(0xFFE0E0E0),
                  width: 2,
                ),
              ),
              // ★ focusedBorderを明示的に設定
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(25),
                borderSide: const BorderSide(
                  color: Color(0xFF4CAF50),
                  width: 2,
                ),
              ),
              // ★ suffixIconを2つのアイコンを含む構造に変更
              suffixIcon: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: Icon(
                        _obscurePassword
                            ? Icons.visibility
                            : Icons.visibility_off,
                        color: const Color(0xFF999999),
                      ),
                      onPressed: () {
                        setState(() {
                          _obscurePassword = !_obscurePassword;
                        });
                      },
                    ),
                    if (_passwordController.text.isNotEmpty)
                      IconButton(
                        icon: const Icon(Icons.clear, color: Color(0xFF999999)),
                        onPressed: () {
                          setState(() {
                            _passwordController.clear();
                          });
                        },
                      ),
                  ],
                ),
              ),
            ),
            // ★ onChangedを追加してclearボタンの表示制御
            onChanged: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: 20),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            Expanded(
              child: ElevatedButton(
                onPressed: () {
                  setState(() {
                    _showPasswordDialog = false;
                    _passwordController.clear();
                  });
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.grey[300],
                  foregroundColor: Colors.black,
                ),
                child: const Text('戻る'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: ElevatedButton(
                onPressed: _handleConfirm,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  foregroundColor: Colors.white,
                ),
                child: const Text('削除する'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class IndexPage extends StatefulWidget {
  const IndexPage({super.key});

  @override
  State<IndexPage> createState() => _IndexPageState();
}

class _IndexPageState extends State<IndexPage> {
  bool _timeFromTimer = false; // いまの_selectedTimeはタイマー引き継ぎか？
  bool _userEditedTime = false; // ユーザーがTimePickerを触って編集したか？

  bool get _allPickersHidden =>
      !_showSettingsMenu &&
      !_isExerciseDropdownOpen &&
      !_isTimePickerOpen &&
      !_isRepPickerOpen &&
      !_isWeightPickerOpen;

  late final PageController _weightPageCtrl;

  bool _isWeightPickerOpen = false;
  // ★追加：レコード詳細表示用の状態変数
  bool _showRecordDetail = false;
  bool _showDeleteConfirm = false;
  String? _selectedExerciseForDetail;
  double? _selectedWeightForDetail;
  List<Map<String, dynamic>>? _selectedHistoryForDetail;
  String? _selectedDateStrForDetail;
  Rect? _selectedRecordItemRect;
  String? _selectedDocumentIdForDetail;
  // ★追加：ピッカーが外側タップで閉じられたかのフラグ
  bool _pickerClosedByOutsideTap = false;

  // ★追加：重量ピッカー用のAudioPool
  AudioPool? _weightPickerAudioPool;
  int _lastSelectedWeight = -1; // 最後に選択された重量を記録

  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _dailySummariesSubscription;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>?
  _userDataSubscription;

  // ==========================================
  // アカウント削除関連のメソッド
  // ==========================================

  Future<void> _handleDeleteAccount(BuildContext context) async {
    await runDeleteAccountFlow(context: context, showTopPopup: showTopPopup);
  }

  // ★ 追加：現在のアイコンが解放条件を満たしているかチェック
  Future<void> _checkAndResetIconIfNeeded() async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    try {
      // 現在のアイコンURLを取得
      final currentIconUrl = _userIconUrl;

      // icon1または空の場合はチェック不要
      if (currentIconUrl == 'assets/images/icon1.png' ||
          currentIconUrl == 'images/icon1.png' ||
          currentIconUrl.isEmpty) {
        return;
      }

      // アイコン名を抽出（例：'assets/images/icon4.png' → 'icon4'）
      final iconMatch = RegExp(r'icon(\d+)\.png').firstMatch(currentIconUrl);
      if (iconMatch == null) return;

      final iconName = 'icon${iconMatch.group(1)}';

      // 解放条件をチェック
      final isAvailable = await _checkIconAvailability(iconName);

      if (!isAvailable) {
        debugPrint('⚠️ アイコン $iconName の条件を満たさなくなったため、icon1にリセットします');

        // icon1にリセット
        await FirebaseFirestore.instanceFor(app: Firebase.app('app'))
            .collection('users')
            .doc(user.uid)
            .update({'iconURL': 'assets/images/icon1.png'});

        if (mounted) {
          setState(() {
            _userIconUrl = 'assets/images/icon1.png';
          });

          showTopPopup(context, 'アイコンの条件を満たさなくなったため、デフォルトに戻しました');
        }
      }
    } catch (e) {
      debugPrint('❌ アイコンチェックエラー: $e');
    }
  }

  // ★ 追加：アイコンの解放条件をチェック（ProfileSettingsPageと同じロジック）
  Future<bool> _checkIconAvailability(String iconName) async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return false;

    // レベル依存のアイコン
    if (iconName == 'icon4' || iconName == 'icon9') {
      try {
        final doc = await FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(user.uid).get();

        final data = doc.data();
        if (data == null) return false;

        final level = data['level'] as int? ?? 1;
        final totalCalories = (data['totalCalories'] ?? 0).toDouble();
        final actualLevel = level > 0 ? level : _calculateLevel(totalCalories);

        // icon4はレベル4以上、icon9はレベル10以上
        final requiredLevel = iconName == 'icon4' ? 4 : 10;
        return actualLevel >= requiredLevel;
      } catch (e) {
        debugPrint('Level check error for $iconName: $e');
        return false;
      }
    }

    // 既存の条件チェック
    switch (iconName) {
      case 'icon1':
      case 'icon2':
        return true;

      case 'icon3':
        return await _checkFriendCount(1);

      case 'icon5':
        try {
          final doc = await FirebaseFirestore.instanceFor(
            app: Firebase.app('app'),
          ).collection('users').doc(user.uid).get();
          return doc.data()?['quest4Cleared'] ?? false;
        } catch (e) {
          return false;
        }

      case 'icon6':
        return await _checkFriendCount(20);

      case 'icon7':
        return await _checkFriendCount(40);

      case 'icon8':
        return await _checkFriendCount(60);

      case 'icon13':
        try {
          final doc = await FirebaseFirestore.instanceFor(
            app: Firebase.app('app'),
          ).collection('users').doc(user.uid).get();

          final data = doc.data();
          if (data == null) return false;

          for (int i = 1; i <= 6; i++) {
            final cleared = data['quest${i}Cleared'] ?? false;
            if (!cleared) return false;
          }
          return true;
        } catch (e) {
          return false;
        }

      default:
        return false;
    }
  }

  // ★ 追加：フレンド数をチェック
  Future<bool> _checkFriendCount(int requiredCount) async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return false;

    try {
      final doc = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).get();

      final friends = (doc.data()?['friends'] as List<dynamic>?) ?? [];
      return friends.length >= requiredCount;
    } catch (e) {
      debugPrint('Friend count check error: $e');
      return false;
    }
  }

  Future<void> _scrollToShowWholePanel(
    GlobalKey panelKey, {
    Duration duration = const Duration(milliseconds: 380),
    Curve curve = Curves.easeOutCubic,
    double topMargin = 12,
    double bottomMargin = 12,
  }) async {
    // ★最大3回リトライ（レイアウトが確定するまで待つ）
    for (int i = 0; i < 3; i++) {
      if (!_pageScrollCtrl.hasClients) {
        await Future.delayed(const Duration(milliseconds: 50));
        if (!mounted) return;
        continue;
      }

      final ctx = panelKey.currentContext;
      if (ctx == null) {
        await Future.delayed(const Duration(milliseconds: 50));
        if (!mounted) return;
        continue;
      }
      if (!ctx.mounted) {
        await Future.delayed(const Duration(milliseconds: 50));
        if (!mounted) return;
        continue;
      }

      final box = ctx.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) {
        await Future.delayed(const Duration(milliseconds: 50));
        if (!mounted) return;
        continue;
      }

      // ★レイアウトが確定したのでスクロール実行
      final panelTopGlobal = box.localToGlobal(Offset.zero).dy;
      final panelHeight = box.size.height;
      final panelBottomGlobal = panelTopGlobal + panelHeight;

      final viewTopGlobal = 0.0;
      if (!mounted) return;
      final viewBottomGlobal = MediaQuery.of(this.context).size.height;

      final currentOffset = _pageScrollCtrl.offset;

      final isFullyVisible =
          panelTopGlobal >= viewTopGlobal + topMargin &&
          panelBottomGlobal <= viewBottomGlobal - bottomMargin;
      if (isFullyVisible) return;

      final viewportH = _pageScrollCtrl.position.viewportDimension;
      if (panelHeight + topMargin + bottomMargin > viewportH) {
        final delta = panelTopGlobal - (viewTopGlobal + topMargin);
        final target = (currentOffset + delta).clamp(
          _pageScrollCtrl.position.minScrollExtent,
          _pageScrollCtrl.position.maxScrollExtent,
        );

        await _pageScrollCtrl.animateTo(
          target,
          duration: duration,
          curve: curve,
        );
        return;
      }

      double delta = 0;

      if (panelBottomGlobal > viewBottomGlobal - bottomMargin) {
        delta = panelBottomGlobal - (viewBottomGlobal - bottomMargin);
      }

      if (panelTopGlobal < viewTopGlobal + topMargin) {
        delta = panelTopGlobal - (viewTopGlobal + topMargin);
      }

      final target = (currentOffset + delta).clamp(
        _pageScrollCtrl.position.minScrollExtent,
        _pageScrollCtrl.position.maxScrollExtent,
      );

      await _pageScrollCtrl.animateTo(target, duration: duration, curve: curve);
      return;
    }

    // ★3回試してもダメなら諦める（通常はここには来ない）
    debugPrint('⚠️ スクロール失敗: レイアウトが確定しませんでした');
  }

  // index.html の「外側クリックで閉じる」＝ まず閉じる
  void _closeAllOverlays() {
    if (_showSettingsMenu) _showSettingsMenu = false;
    if (_isExerciseDropdownOpen) _isExerciseDropdownOpen = false;
    if (_isTimePickerOpen) _isTimePickerOpen = false;
    if (_isRepPickerOpen) _isRepPickerOpen = false;
    if (_isWeightPickerOpen) _isWeightPickerOpen = false;
  }

  Future<void> _requestSave({required bool immediate}) async {
    _autoSaveTimer?.cancel();

    if (!_canSave()) return;

    if (immediate) {
      await _saveRecord(); // ← awaitを追加
    } else {
      _autoSaveTimer = Timer(const Duration(seconds: 5), () {
        if (!mounted) return;
        if (_canSave() && _allPickersHidden) {
          _saveRecord();
        }
      });
    }
  }

  final ScrollController _pageScrollCtrl = ScrollController();

  final GlobalKey _timePickerAnchorKey = GlobalKey();
  final GlobalKey _repPickerAnchorKey = GlobalKey();
  // ★追加：重量ピッカー用のキー
  final GlobalKey _weightPickerAnchorKey = GlobalKey();

  // 「種目アイテムを押した後にスクロールしたい先」
  final GlobalKey _afterExerciseAnchorKey = GlobalKey(); // 重量 or 時間/回数の先頭など
  final GlobalKey _exerciseSelectorKey = GlobalKey();
  final GlobalKey _recordPanelAnchorKey = GlobalKey();
  bool _didAutoScrollToRecordPanel = false;

  Future<void> _scrollToKey(GlobalKey key) async {
    final ctx = key.currentContext;
    if (ctx == null) return;

    await Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
      alignment: 0.15, // 画面上部に少し余裕を作る（好みで）
    );
  }

  bool _showSettingsMenu = false;

  void _handleDaySelected(DateTime selected, DateTime focused) {
    final isSameDayValue =
        (_selectedDay != null && isSameDay(_selectedDay!, selected)) ||
        (_currentlyDisplayedDate != null &&
            isSameDay(_currentlyDisplayedDate!, selected));

    if (!_allPickersHidden) {
      setState(() {
        _closeAllOverlays();
      });
      if (isSameDayValue) {
        setState(() {
          _selectedDay = null;
          _currentlyDisplayedDate = null;
          _selectedDailyCalories = 0;
          _didAutoScrollToRecordPanel = false;
          _focusedDay = focused;
        });
      }
      if (_canSave()) {
        _requestSave(immediate: true);
      }
      return;
    }

    if (isSameDayValue) {
      setState(() {
        _selectedDay = null;
        _currentlyDisplayedDate = null;
        _selectedDailyCalories = 0;
        _didAutoScrollToRecordPanel = false;
        _focusedDay = focused;
      });
      return;
    }

    // 異なる日をタップ → 開く
    setState(() {
      final ymd = _keyYmd(selected);
      _selectedDay = selected;
      _currentlyDisplayedDate = selected;
      _selectedDailyCalories = _dailyCaloriesMap[ymd] ?? 0;
      _didAutoScrollToRecordPanel = false;
      _focusedDay = focused;
    });

    // ★削除：3フレーム待ちのコードを削除
    // スクロールはonLayoutCompleteで実行する
  }

  void _closeRecordPanel() {
    // ★デバッグログ追加
    debugPrint('🔴 _closeRecordPanel が呼ばれました');

    if (_currentlyDisplayedDate == null && _selectedDay == null) {
      debugPrint('⚠️ すでに閉じられています');
      return;
    }

    setState(() {
      _selectedDay = null;
      _currentlyDisplayedDate = null;
      _selectedDailyCalories = 0;
      _didAutoScrollToRecordPanel = false;
    });

    debugPrint('✅ パネルを閉じました');
  }

  // ★ レベル計算関数を追加
  int _calculateLevel(double totalCalories) {
    // ★マイナスの場合は0として扱う
    final effectiveCalories = totalCalories < 0 ? 0.0 : totalCalories;

    const levelThresholds = [
      0,
      500,
      1500,
      3000,
      5000,
      7500,
      10000,
      15000,
      20000,
      30000,
    ];

    int level = 1;
    for (int i = 0; i < levelThresholds.length; i++) {
      if (effectiveCalories >= levelThresholds[i]) {
        level = i + 1;
      } else {
        break;
      }
    }

    return level;
  }

  void _handleOutsideTap() async {
    debugPrint('🔵 _handleOutsideTap 呼び出し');

    if (_showRecordDetail) {
      debugPrint('  → レコード詳細表示中のためスキップ');
      return;
    }

    if (!_allPickersHidden || _pickerClosedByOutsideTap) {
      debugPrint('  → ピッカーを閉じる');
      setState(() {
        _closeAllOverlays();
        _pickerClosedByOutsideTap = false;
      });

      if (_canSave()) {
        debugPrint('  → 自動保存タイマー開始');
        _checkInputsAndAutoSave();
      }
      return;
    }

    // ★追加：既に保存中または直近500ms以内に保存済みならスキップ
    if (_isSaving || _isRecentlySaved()) {
      debugPrint('  → 保存処理が実行中またはスキップ');
      return;
    }

    if (_canSave()) {
      debugPrint('  → 入力が揃っているので即時保存実行');

      await _executeSaveSafely(); // ★統合メソッドを呼ぶ
    } else {
      debugPrint('  → 保存条件を満たしていない');
    }

    if (_currentlyDisplayedDate != null) {
      debugPrint('  → RecordPanelを閉じる');
      _closeRecordPanel();
      return;
    }
  }

  // ★新規追加：直近に保存済みかチェック
  bool _isRecentlySaved() {
    if (_lastSaveTime == null) return false;
    final diff = DateTime.now().difference(_lastSaveTime!);
    return diff.inMilliseconds < 500; // 500ms以内なら重複とみなす
  }

  // ★新規追加：安全に保存を実行
  Future<void> _executeSaveSafely() async {
    if (_isSaving) {
      debugPrint('⚠️ 既に保存処理が実行中のためスキップ');
      return;
    }

    _isSaving = true;
    _lastSaveTime = DateTime.now(); // ★保存時刻を記録

    try {
      final savedExercise = _selectedExercise;
      final savedTime = _selectedTime;
      final savedReps = _selectedReps;
      final savedWeight = _selectedWeight;

      // UIを先にリセット
      setState(() {
        _selectedExercise = '';
        _selectedTime = '00:00:00';
        _selectedReps = 0;
        _selectedWeight = 0.0;
      });

      showTopPopup(context, '保存中...');

      // 保存処理を実行
      await _saveRecordCore(
        exercise: savedExercise,
        time: savedTime,
        reps: savedReps,
        weight: savedWeight,
      );
    } finally {
      _isSaving = false;
    }
  }

  // ==========================================
  // バックグラウンド保存処理
  // ==========================================

  Future<void> _saveRecordCore({
    required String exercise,
    required String time,
    required int reps,
    required double weight,
  }) async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) {
      showTopPopup(context, 'ログインしていません');
      return;
    }

    final uid = user.uid;

    final now = DateTime.now();
    final dateStr = _keyYmd(now);
    final timestamp = TimeOfDay.now().format(context);

    double calories = 0;
    String? timeValue;
    int? repsValue;
    int timeInSeconds = 0;

    // 累計カロリーのチェックとリセット
    final userDoc = await FirebaseFirestore.instanceFor(
      app: Firebase.app('app'),
    ).collection('users').doc(user.uid).get();
    if (!mounted) return;

    // カロリー計算
    if (_timeBasedExercises.contains(exercise)) {
      final parts = time.split(':');
      final hours = int.parse(parts[0]);
      final minutes = int.parse(parts[1]);
      final seconds = int.parse(parts[2]);

      timeInSeconds = hours * 3600 + minutes * 60 + seconds;

      if (timeInSeconds == 0) {
        showTopPopup(context, '１秒以上の時間の入力でお願いします');
        return;
      }

      timeValue = _formatSecondsToHMS(timeInSeconds);
      final timeInHours = timeInSeconds / 3600;
      final userWeight = _cachedUserWeight ?? 60.0;
      final mets = _metsTable[exercise] ?? 1.0;
      calories = (mets - 1) * userWeight * timeInHours * 1.05;
    } else if (_repBasedExercises.contains(exercise)) {
      repsValue = reps;

      if (repsValue < 1) {
        showTopPopup(context, '有効な回数を入力してください');
        return;
      }

      final userWeight = _cachedUserWeight ?? 60.0;

      if (exercise == 'ベンチプレス') {
        calories = _calculateBenchPressCalories(repsValue, weight, userWeight);
        timeInSeconds = _calculateBenchPressTime(repsValue, weight);
      } else if (exercise == 'バーベルスクワット') {
        calories = _calculateSquatCalories(repsValue, weight, userWeight);
        timeInSeconds = _calculateSquatTime(repsValue, weight);
      } else if (exercise == 'デッドリフト') {
        calories = _calculateDeadliftCalories(repsValue, weight, userWeight);
        timeInSeconds = _calculateDeadliftTime(repsValue, weight);
      } else if (exercise == '懸垂') {
        calories = _calculatePullUpCalories(repsValue, userWeight);
        timeInSeconds = repsValue * 3;
      } else {
        calories = _calculateRepBasedCalories(exercise, repsValue, userWeight);
        timeInSeconds = 60;
      }

      timeValue = _formatSecondsToHMS(timeInSeconds);
    }

    debugPrint('💾 保存開始 - 日付: $dateStr, カロリー: ${calories}kcal');

    final currentTotal =
        (userDoc.data()?['totalCalories'] as num?)?.toDouble() ?? 0.0;

    if (currentTotal < 0) {
      // マイナスの場合はリセットして新しいカロリーをセット
      debugPrint('⚠️ 累計カロリーがマイナス($currentTotal)のためリセットします');

      await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).update({
        'totalCalories': calories,
        'level': _calculateLevel(calories),
      });

      debugPrint('✅ 累計カロリーを${calories}kcalにリセットしました');
    } else {
      // ★重要：CalorieUpdater は await で同期的に実行
      final updater = CalorieUpdater();
      final levelInfo = await updater.completeTraining(calories);

      if (levelInfo != null && mounted) {
        final oldLevel = levelInfo['oldLevel']!;
        final newLevel = levelInfo['newLevel']!;

        debugPrint('🎉 レベルアップ: Lv.$oldLevel → Lv.$newLevel');

        // icon4の解放チェック (Lv.3→4)
        if (newLevel >= 4) {
          debugPrint('🎯 [icon4] レベル4到達を検出');
          final prefs = await SharedPreferences.getInstance();
          if (!mounted) return;
          final alreadyShown =
              prefs.getBool('iconUnlockShown:$uid:icon4') ?? false;

          debugPrint('🎯 [icon4] alreadyShown: $alreadyShown');
          debugPrint('🎯 [icon4] uid: $uid');
          debugPrint('🎯 [icon4] mounted: $mounted');

          if (!alreadyShown) {
            debugPrint('🎯 [icon4] 新規解放を開始');
            await _setPendingIconUnlock('icon4');
            if (!mounted) return;

            debugPrint('🎯 [icon4] レベルアップアニメーション表示');

            await AnalyticsService().logLevelUp(
              oldLevel: oldLevel,
              newLevel: newLevel,
            );
            if (!mounted) return;

            LevelUpAnimation.show(
              context,
              oldLevel: oldLevel,
              newLevel: newLevel,
              duration: const Duration(milliseconds: 4000),
            );

            debugPrint('🎯 [icon4] 4.2秒待機開始');

            await Future.delayed(const Duration(milliseconds: 4200));

            debugPrint('🎯 [icon4] 待機完了 - mounted: $mounted');

            if (mounted) {
              debugPrint('🎯 [icon4] ProfileSettingsPageへ遷移開始');
              try {
                await Navigator.of(context).push(
                  NoAnimPageRoute(
                    page: const ProfileSettingsPage(pendingIconUnlock: 'icon4'),
                  ),
                );

                debugPrint('🎯 [icon4] 遷移完了');

                await prefs.remove('pendingIconUnlock');
                final user = FirebaseAuth.instanceFor(
                  app: Firebase.app('app'),
                ).currentUser;
                if (user != null) {
                  await prefs.remove('pendingIconUnlock_${user.uid}');
                }
                debugPrint('🎯 [icon4] pending削除完了');
              } catch (e, stackTrace) {
                debugPrint('❌ [icon4] 遷移エラー: $e');
                debugPrint('❌ [icon4] スタックトレース: $stackTrace');
              }
            } else {
              debugPrint('⚠️ [icon4] mountedがfalseのため遷移スキップ');
            }
          } else {
            LevelUpAnimation.show(
              context,
              oldLevel: oldLevel,
              newLevel: newLevel,
              duration: const Duration(milliseconds: 4000),
            );
          }

          // ★重要：早期return（この後の処理をスキップ）
          await _saveWorkoutRecords(
            user: user,
            dateStr: dateStr,
            exercise: exercise,
            timestamp: timestamp,
            timeValue: timeValue,
            calories: calories,
            repsValue: repsValue,
            timeInSeconds: timeInSeconds,
            weight: weight,
          );
          if (!mounted) return;

          showTopPopup(context, '保存しました');
          await _loadDailyCalories();
          await _loadUserData();
          return;
        }

        // icon9の解放チェック (Lv.9→10)
        if (newLevel == 10) {
          final prefs = await SharedPreferences.getInstance();
          if (!mounted) return;
          final alreadyShown =
              prefs.getBool('iconUnlockShown:$uid:icon9') ?? false;

          if (!alreadyShown) {
            await _setPendingIconUnlock('icon9');
            if (!mounted) return;

            LevelUpAnimation.show(
              context,
              oldLevel: oldLevel,
              newLevel: newLevel,
              duration: const Duration(milliseconds: 4000),
            );

            await Future.delayed(const Duration(milliseconds: 4200));

            if (mounted) {
              await Navigator.of(context).push(
                NoAnimPageRoute(
                  page: const ProfileSettingsPage(pendingIconUnlock: 'icon9'),
                ),
              );
            }
          } else {
            LevelUpAnimation.show(
              context,
              oldLevel: oldLevel,
              newLevel: newLevel,
              duration: const Duration(milliseconds: 4000),
            );
          }

          // ★重要：早期return
          await _saveWorkoutRecords(
            user: user,
            dateStr: dateStr,
            exercise: exercise,
            timestamp: timestamp,
            timeValue: timeValue,
            calories: calories,
            repsValue: repsValue,
            timeInSeconds: timeInSeconds,
            weight: weight,
          );
          if (!mounted) return;

          showTopPopup(context, '保存しました');
          await _loadDailyCalories();
          await _loadUserData();
          return;
        }

        // 通常のレベルアップ
        LevelUpAnimation.show(
          context,
          oldLevel: oldLevel,
          newLevel: newLevel,
          duration: const Duration(milliseconds: 4000),
        );
      }
    }

    // workoutRecords と dailySummaries を保存
    await _saveWorkoutRecords(
      user: user,
      dateStr: dateStr,
      exercise: exercise,
      timestamp: timestamp,
      timeValue: timeValue,
      calories: calories,
      repsValue: repsValue,
      timeInSeconds: timeInSeconds,
      weight: weight,
    );
    if (!mounted) return;

    debugPrint('✅ 保存完了');
    showTopPopup(context, '保存しました');

    // ★保存成功後にSharedPreferencesから削除
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('exerciseTime');
    debugPrint('✅ タイマーの保存時間をクリアしました');

    await AnalyticsService().logWorkoutSaved(
      exerciseName: exercise,
      calories: calories,
    );

    // データの再読み込み
    await _loadDailyCalories();
    await _loadUserData();
  }

  // ★新規追加：workoutRecords保存処理を分離
  Future<void> _saveWorkoutRecords({
    required User user,
    required String dateStr,
    required String exercise,
    required String timestamp,
    required String? timeValue,
    required double calories,
    required int? repsValue,
    required int timeInSeconds,
    required double weight,
  }) async {
    final batch = FirebaseFirestore.instanceFor(
      app: Firebase.app('app'),
    ).batch();

    // dailySummaries の更新
    final summaryRef = FirebaseFirestore.instanceFor(app: Firebase.app('app'))
        .collection('users')
        .doc(user.uid)
        .collection('dailySummaries')
        .doc(dateStr);

    batch.set(summaryRef, {
      'date': dateStr,
      'totalCalories': FieldValue.increment(calories),
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    // workoutRecordsの保存
    final recordsSnapshot =
        await FirebaseFirestore.instanceFor(app: Firebase.app('app'))
            .collection('users')
            .doc(user.uid)
            .collection('workoutRecords')
            .where('date', isEqualTo: dateStr)
            .where('exercise', isEqualTo: exercise)
            .limit(1)
            .get();

    final docs = recordsSnapshot.docs;
    QueryDocumentSnapshot<Map<String, dynamic>>? existingDoc;

    if (_weightExercises.contains(exercise)) {
      for (final d in docs) {
        final data = d.data();
        final w = (data['weight'] as num?)?.toDouble();
        if (w == weight) {
          existingDoc = d;
          break;
        }
      }
    } else {
      if (docs.isNotEmpty) existingDoc = docs.first;
    }

    if (existingDoc != null) {
      final data = existingDoc.data();
      final history = List<Map<String, dynamic>>.from(data['history'] ?? []);

      final historyItem = <String, dynamic>{
        'timestamp': timestamp,
        'time': timeValue,
        'calories': calories,
        if (_repBasedExercises.contains(exercise)) 'reps': repsValue,
      };

      history.add(historyItem);

      final existingCalories = (data['calories'] as num?)?.toDouble() ?? 0.0;
      final existingSeconds = _parseTimeToSeconds(
        (data['time'] as String?) ?? '0秒',
      );

      batch.update(existingDoc.reference, {
        'history': history,
        'calories': existingCalories + calories,
        'time': _formatSecondsToHMS(existingSeconds + timeInSeconds),
        'timestamp': timestamp,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } else {
      final recordData = <String, dynamic>{
        'date': dateStr,
        'exercise': exercise,
        'timestamp': timestamp,
        'calories': calories,
        'time': timeValue,
        'history': [
          {
            'timestamp': timestamp,
            'time': timeValue,
            'calories': calories,
            if (_repBasedExercises.contains(exercise)) 'reps': repsValue,
          },
        ],
      };

      if (_weightExercises.contains(exercise)) {
        recordData['weight'] = weight;
      }
      if (_repBasedExercises.contains(exercise)) {
        recordData['totalReps'] = repsValue;
      }

      final newDocRef = FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).collection('workoutRecords').doc();

      batch.set(newDocRef, recordData);
    }

    // バッチコミット
    await batch.commit();
  }

  // ✅ 修正3: 保存中フラグを追加して二重保存を防ぐ
  bool _isSaving = false;
  DateTime? _lastSaveTime; // ★追加：最後の保存時刻を記録

  void _toggleSettingsMenu() {
    setState(() => _showSettingsMenu = !_showSettingsMenu);
  }

  void _closeSettingsMenu() {
    if (_showSettingsMenu) {
      setState(() => _showSettingsMenu = false);
    }
  }

  // ★ 1. _clampメソッドを追加
  double _clamp(double value, double min, double max) {
    if (value < min) return min;
    if (value > max) return max;
    return value;
  }

  // ベンチプレス用：重量→1レップあたり時間のマップ（1RM=100kg基準）
  static const Map<int, double> _benchTimePerRep1RM100 = {
    20: 0.767,
    30: 0.850,
    40: 0.956,
    50: 1.096,
    60: 1.292,
    70: 1.583,
    80: 2.063,
    90: 3.003,
    100: 5.668,
    110: 5.668,
    120: 5.668,
    130: 5.668,
    140: 5.668,
    150: 5.668,
    160: 5.668,
    170: 5.668,
    180: 5.668,
    190: 5.668,
    200: 5.668,
  };

  // 重量からMETs値を線形補間で取得（20kg→3.0、200kg→6.0）
  double _getBenchMetsByWeight(double weight) {
    const minW = 20.0;
    const maxW = 200.0;
    const minMets = 3.0;
    const maxMets = 6.0;

    double w = weight.clamp(minW, maxW);
    double ratio = (w - minW) / (maxW - minW);
    double mets = minMets + ratio * (maxMets - minMets);

    return double.parse(mets.toStringAsFixed(2));
  }

  // 重量から1レップあたりの時間を線形補間で取得
  double _getBenchTimePerRep(double weight) {
    if (weight <= 20) return _benchTimePerRep1RM100[20]!;
    if (weight >= 200) return _benchTimePerRep1RM100[200]!;

    // 線形補間
    final keys = _benchTimePerRep1RM100.keys.toList()..sort();
    for (int i = 0; i < keys.length - 1; i++) {
      final a = keys[i];
      final b = keys[i + 1];

      if (weight >= a && weight <= b) {
        final va = _benchTimePerRep1RM100[a]!;
        final vb = _benchTimePerRep1RM100[b]!;
        final t = (weight - a) / (b - a);
        return va + t * (vb - va);
      }
    }

    return _benchTimePerRep1RM100[20]!;
  }

  // ベンチプレスのカロリー計算
  double _calculateBenchPressCalories(
    int reps,
    double weight,
    double userWeight,
  ) {
    final perRepSec = _getBenchTimePerRep(weight);
    final timeInSeconds = perRepSec * reps;
    final timeInHours = timeInSeconds / 3600;
    final mets = _getBenchMetsByWeight(weight);

    // 公式：(METs - 1) × 体重(kg) × 時間(h) × 1.05
    return (mets - 1) * userWeight * timeInHours * 1.05;
  }

  int _calculateBenchPressTime(int reps, double weight) {
    final perRepSec = _getBenchTimePerRep(weight);
    return (perRepSec * reps).round();
  }

  // スクワット用：重量→1レップあたり時間のマップ（1RM=70kg基準）
  static const Map<int, double> _squatTimePerRep1RM70 = {
    30: 0.825,
    40: 0.994,
    50: 1.265,
    60: 1.774,
    70: 3.069,
    80: 3.069,
    90: 3.069,
    100: 3.069,
    110: 3.069,
    120: 3.069,
    130: 3.069,
    140: 3.069,
    150: 3.069,
    160: 3.069,
    170: 3.069,
    180: 3.069,
    190: 3.069,
    200: 3.069,
    210: 3.069,
    220: 3.069,
    230: 3.069,
    240: 3.069,
    250: 3.069,
  };

  // 重量からMETs値を線形補間（30kg→6.0、250kg→12.0）
  double _getSquatMetsByWeight(double weight) {
    const minW = 30.0;
    const maxW = 250.0;
    const minMets = 6.0;
    const maxMets = 12.0;

    double w = weight.clamp(minW, maxW);
    double ratio = (w - minW) / (maxW - minW);
    double mets = minMets + ratio * (maxMets - minMets);

    return double.parse(mets.toStringAsFixed(2));
  }

  // 重量から1レップあたりの時間を取得
  double _getSquatTimePerRep(double weight) {
    if (weight <= 30) return _squatTimePerRep1RM70[30]!;
    if (weight >= 250) return _squatTimePerRep1RM70[70]!; // 1RM超えはクランプ

    // 線形補間
    final keys = _squatTimePerRep1RM70.keys.where((k) => k <= 70).toList()
      ..sort();
    for (int i = 0; i < keys.length - 1; i++) {
      final a = keys[i];
      final b = keys[i + 1];

      if (weight >= a && weight <= b) {
        final va = _squatTimePerRep1RM70[a]!;
        final vb = _squatTimePerRep1RM70[b]!;
        final t = (weight - a) / (b - a);
        return va + t * (vb - va);
      }
    }

    return _squatTimePerRep1RM70[30]!;
  }

  // スクワットのカロリー計算
  double _calculateSquatCalories(int reps, double weight, double userWeight) {
    final perRepSec = _getSquatTimePerRep(weight);
    final timeInSeconds = perRepSec * reps;
    final timeInHours = timeInSeconds / 3600;
    final mets = _getSquatMetsByWeight(weight);

    return (mets - 1) * userWeight * timeInHours * 1.05;
  }

  int _calculateSquatTime(int reps, double weight) {
    final perRepSec = _getSquatTimePerRep(weight);
    return (perRepSec * reps).round();
  }

  // デッドリフト用：重量→1レップあたり時間のマップ（1RM=115kg基準）
  static const Map<int, double> _deadliftTimePerRep1RM115 = {
    30: 0.960,
    35: 1.001,
    40: 1.046,
    45: 1.097,
    50: 1.153,
    55: 1.215,
    60: 1.285,
    65: 1.365,
    70: 1.456,
    75: 1.562,
    80: 1.685,
    85: 1.831,
    90: 2.007,
    95: 2.222,
    100: 2.492,
    105: 2.841,
    110: 3.309,
    115: 3.970,
  };

  // 重量からMETs値を線形補間（30kg→6.0、300kg→12.0）
  double _getDeadliftMetsByWeight(double weight) {
    const minW = 30.0;
    const maxW = 300.0;
    const minMets = 6.0;
    const maxMets = 12.0;

    double w = weight.clamp(minW, maxW);
    double ratio = (w - minW) / (maxW - minW);
    double mets = minMets + ratio * (maxMets - minMets);

    return double.parse(mets.toStringAsFixed(2));
  }

  // 重量から1レップあたりの時間を取得
  double _getDeadliftTimePerRep(double weight) {
    if (weight <= 30) return _deadliftTimePerRep1RM115[30]!;
    if (weight >= 115) {
      debugPrint('選択重量 ${weight}kg は 1RM=115kg を超えています。115kgの値でクランプします。');
      return _deadliftTimePerRep1RM115[115]!;
    }

    // 線形補間
    final keys = _deadliftTimePerRep1RM115.keys.toList()..sort();
    for (int i = 0; i < keys.length - 1; i++) {
      final a = keys[i];
      final b = keys[i + 1];

      if (weight >= a && weight <= b) {
        final va = _deadliftTimePerRep1RM115[a]!;
        final vb = _deadliftTimePerRep1RM115[b]!;
        final t = (weight - a) / (b - a);
        return va + t * (vb - va);
      }
    }

    return _deadliftTimePerRep1RM115[30]!;
  }

  // デッドリフトのカロリー計算
  double _calculateDeadliftCalories(
    int reps,
    double weight,
    double userWeight,
  ) {
    final perRepSec = _getDeadliftTimePerRep(weight);
    final timeInSeconds = perRepSec * reps;
    final timeInHours = timeInSeconds / 3600;
    final mets = _getDeadliftMetsByWeight(weight);

    return (mets - 1) * userWeight * timeInHours * 1.05;
  }

  int _calculateDeadliftTime(int reps, double weight) {
    final perRepSec = _getDeadliftTimePerRep(weight);
    return (perRepSec * reps).round();
  }

  // 懸垂のカロリー計算（1レップ=3秒固定、METs=8.0）
  double _calculatePullUpCalories(int reps, double userWeight) {
    const perRepSec = 3.0; // 固定値
    final timeInSeconds = perRepSec * reps;
    final timeInHours = timeInSeconds / 3600;
    const mets = 8.0; // 固定値

    return (mets - 1) * userWeight * timeInHours * 1.05;
  }

  // その他の回数ベース種目
  double _calculateRepBasedCalories(
    String exercise,
    int reps,
    double userWeight,
  ) {
    // 1回あたりのカロリー（kcal）
    const caloriesPerRep = {
      '腕立て伏せ': 0.5,
      'スクワット': 0.6,
      '腹筋': 0.4,
      '背筋': 0.5,
      'ジャンプスクワット': 0.8,
    };

    final calPerRep = caloriesPerRep[exercise] ?? 0.5;
    return reps * calPerRep;
  }

  // 秒数を「時間分秒」形式に変換
  String _formatSecondsToHMS(int seconds) {
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final secs = seconds % 60;

    final parts = <String>[];
    if (hours > 0) parts.add('$hours時間');
    if (minutes > 0) parts.add('$minutes分');
    if (secs > 0) parts.add('$secs秒');

    return parts.isEmpty ? '0秒' : parts.join('');
  }

  // 「時間分秒」形式を秒数に変換
  int _parseTimeToSeconds(String time) {
    int total = 0;
    final hourMatch = RegExp(r'(\d+)時間').firstMatch(time);
    final minMatch = RegExp(r'(\d+)分').firstMatch(time);
    final secMatch = RegExp(r'(\d+)秒').firstMatch(time);

    if (hourMatch != null) total += int.parse(hourMatch.group(1)!) * 3600;
    if (minMatch != null) total += int.parse(minMatch.group(1)!) * 60;
    if (secMatch != null) total += int.parse(secMatch.group(1)!);

    return total;
  }

  static const Map<String, double> _metsTable = {
    "ウォーキング": 3.0,
    "速いウォーキング": 5.0,
    "軽いジョギング": 7.0,
    "ランニング(約8km/h)": 8.3,
    "ランニング(約11km/h)": 10.5,
    "腕立て伏せ": 3.8,
    "スクワット": 5.0,
    "腹筋": 2.8,
    "背筋": 3.5,
    "プランク(体幹)": 2.8,
    "ジャンプスクワット": 6.0,
    "ベンチプレス": 6.0,
    "バーベルスクワット": 5.0,
    "デッドリフト": 6.0,
    "懸垂": 8.0,
    "サイクリング": 8.0,
    "水泳(クロール)": 8.3,
    "水泳(平泳ぎ)": 5.3,
    "水泳(背泳ぎ)": 4.8,
    "水泳(バタフライ)": 13.8,
    "水中ウォーキング": 4.5,
    "水中ランニング": 9.8,
  };

  // ★ 修正：継続日数を計算する関数
  int _calculateTrainingStreak(Set<String> recordedDates) {
    if (recordedDates.isEmpty) return 0;

    final now = DateTime.now();
    final today = _keyYmd(now);
    final yesterday = _keyYmd(now.subtract(const Duration(days: 1)));

    // 今日の記録があるかチェック
    final hasTodayRecord = recordedDates.contains(today);
    final hasYesterdayRecord = recordedDates.contains(yesterday);

    debugPrint('[継続日数計算] 今日: $today, 昨日: $yesterday');
    debugPrint('[継続日数計算] 今日の記録: $hasTodayRecord, 昨日の記録: $hasYesterdayRecord');

    // ★重要：今日も昨日も記録がない場合は継続が途切れている
    if (!hasTodayRecord && !hasYesterdayRecord) {
      debugPrint('[継続日数計算] 継続途切れ - 0日を返す');
      return 0;
    }

    int streak = 0;
    DateTime currentDate = now;

    // 今日の記録がない場合、昨日から開始
    if (!hasTodayRecord) {
      currentDate = currentDate.subtract(const Duration(days: 1));
      debugPrint('[継続日数計算] 今日の記録なし - 昨日から計算開始');
    }

    // 連続している日数をカウント
    while (true) {
      final dateStr = _keyYmd(currentDate);

      debugPrint(
        '[継続日数計算] チェック中: $dateStr, 存在: ${recordedDates.contains(dateStr)}',
      );

      if (recordedDates.contains(dateStr)) {
        streak++;
        currentDate = currentDate.subtract(const Duration(days: 1));
      } else {
        break;
      }

      // 無限ループ防止（最大1000日）
      if (streak > 1000) {
        debugPrint('[継続日数計算] 1000日を超えたため計算中断');
        break;
      }
    }

    debugPrint('[継続日数計算] 計算結果: $streak日');
    return streak;
  }

  Future<void> _deleteHistoryItem({
    required String documentId,
    required String dateStr,
    required int historyIndex,
    required String exercise,
    required double? weight,
  }) async {
    debugPrint('🔍 削除処理開始');
    debugPrint('  - documentId: $documentId');
    debugPrint('  - dateStr: $dateStr');
    debugPrint('  - historyIndex: $historyIndex');
    debugPrint('  - exercise: $exercise');

    if (documentId.isEmpty) {
      debugPrint('❌ documentIdが空です！');
      showTopPopup(context, 'ドキュメントIDが取得できませんでした');
      return;
    }

    try {
      final user = FirebaseAuth.instanceFor(
        app: Firebase.app('app'),
      ).currentUser;
      if (user == null) return;

      final docRef = FirebaseFirestore.instanceFor(app: Firebase.app('app'))
          .collection('users')
          .doc(user.uid)
          .collection('workoutRecords')
          .doc(documentId);

      final summaryRef = FirebaseFirestore.instanceFor(app: Firebase.app('app'))
          .collection('users')
          .doc(user.uid)
          .collection('dailySummaries')
          .doc(dateStr);

      double deletedCalories = 0.0;

      await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).runTransaction((transaction) async {
        // ★★★ 修正: すべての読み込みを最初にまとめる ★★★
        final docSnap = await transaction.get(docRef);
        final summarySnap = await transaction.get(summaryRef);

        if (!docSnap.exists) return;

        final data = docSnap.data()!;
        final history = List<Map<String, dynamic>>.from(data['history'] ?? []);

        if (historyIndex < 0 || historyIndex >= history.length) return;

        final deletedItem = history[historyIndex];
        deletedCalories = (deletedItem['calories'] as num?)?.toDouble() ?? 0.0;

        history.removeAt(historyIndex);

        // ★★★ ここから書き込み処理 ★★★
        // workoutRecordsの更新
        if (history.isEmpty) {
          transaction.delete(docRef);
        } else {
          final newTotalCalories = history.fold<double>(
            0.0,
            (sum, item) =>
                sum + ((item['calories'] as num?)?.toDouble() ?? 0.0),
          );

          final newTotalSeconds = history.fold<int>(0, (sum, item) {
            final timeStr = item['time'] as String? ?? '0秒';
            return sum + _parseTimeToSeconds(timeStr);
          });

          transaction.update(docRef, {
            'history': history,
            'calories': newTotalCalories,
            'time': _formatSecondsToHMS(newTotalSeconds),
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }

        // dailySummariesの更新
        if (summarySnap.exists) {
          final currentTotal =
              (summarySnap.data()?['totalCalories'] as num?)?.toDouble() ?? 0.0;
          final newTotal = currentTotal - deletedCalories;

          if (newTotal <= 0) {
            transaction.delete(summaryRef);
          } else {
            transaction.update(summaryRef, {
              'totalCalories': newTotal,
              'updatedAt': FieldValue.serverTimestamp(),
            });
          }
        }
      });

      // ★★★ CalorieUpdaterを使用して確実に更新 ★★★
      if (deletedCalories > 0) {
        final updater = CalorieUpdater();
        await updater.removeTrainingRecord(deletedCalories, dateStr);
        // ★★★ 重要：継続日数を必ず再計算 ★★★
        await updater.recalculateTrainingDays();
        debugPrint('✅ CalorieUpdater実行完了: -${deletedCalories}kcal');
      }

      debugPrint('✅ 削除処理完了: -${deletedCalories}kcal');
      debugPrint('  - 日付: $dateStr');

      await Future.delayed(const Duration(milliseconds: 300));

      await Future.delayed(const Duration(milliseconds: 300));
      if (!mounted) return;

      showTopPopup(context, '履歴を削除しました');

      setState(() {
        _showRecordDetail = false;
        _selectedExerciseForDetail = null;
        _selectedWeightForDetail = null;
        _selectedHistoryForDetail = null;
        _selectedDateStrForDetail = null;
        _selectedRecordItemRect = null;
      });

      // ランキングページの強制リフレッシュ
      if (mounted) {
        try {
          final rankingProvider = Provider.of<RankingProvider>(
            context,
            listen: false,
          );
          await rankingProvider.forceRefreshCurrentRanking();
          debugPrint('✅ ランキングページを強制更新しました');
        } catch (e) {
          debugPrint('ランキング更新スキップ: $e');
        }
      }
    } catch (e) {
      debugPrint('❌ 履歴削除エラー: $e');
      if (!mounted) return;
      showTopPopup(context, '削除に失敗しました');
    }
  }

  // ★★★ 追加: _setPendingIconUnlockをクラスメソッドとして定義 ★★★
  Future<void> _setPendingIconUnlock(String iconName) async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;
    final uid = user.uid;

    try {
      final prefs = await SharedPreferences.getInstance();

      // 既に表示済みかチェック
      final alreadyShown =
          prefs.getBool('iconUnlockShown:$uid:$iconName') ?? false;
      if (alreadyShown) {
        debugPrint('$iconName は既に表示済みのためスキップ');
        return;
      }

      // pendingフラグを設定
      await prefs.setString('pendingIconUnlock', iconName);
      await prefs.setString('pendingIconUnlock_${user.uid}', iconName);
      await prefs.setInt(
        'iconUnlockTimestamp_${user.uid}',
        DateTime.now().millisecondsSinceEpoch,
      );

      debugPrint('✅ pending設定完了: $iconName');
    } catch (e) {
      debugPrint('❌ pending設定エラー: $e');
    }
  }

  // ★ 2. _saveRecordメソッドを追加
  Future<void> _saveRecord() async {
    if (_isSaving || _isRecentlySaved()) {
      debugPrint('⚠️ 保存処理スキップ（重複防止）');
      return;
    }

    await _executeSaveSafely();
  }

  // 追加: 入力関連の状態
  String _selectedExercise = "";
  String _selectedTime = "00:00:00";
  int _selectedReps = 0;
  double _selectedWeight = 0.0;
  bool _isExerciseDropdownOpen = false;
  bool _isTimePickerOpen = false;
  bool _isRepPickerOpen = false;

  // 種目リスト
  // 種目リスト（index.html の item-label と完全一致させる）
  final List<Map<String, String>> _exercises = [
    {'name': 'ウォーキング', 'icon': 'assets/images/pikuto1.png'},
    {'name': '速いウォーキング', 'icon': 'assets/images/pikuto2.png'},
    {'name': '軽いジョギング', 'icon': 'assets/images/pikuto3.png'},
    {'name': 'ランニング(約8km/h)', 'icon': 'assets/images/pikuto4.png'},
    {'name': 'ランニング(約11km/h)', 'icon': 'assets/images/pikuto5.png'},
    {'name': 'サイクリング', 'icon': 'assets/images/pikuto16.png'},
    {'name': '水泳(クロール)', 'icon': 'assets/images/pikuto17.png'},
    {'name': '水泳(平泳ぎ)', 'icon': 'assets/images/pikuto18.png'},
    {'name': '水泳(背泳ぎ)', 'icon': 'assets/images/pikuto19.png'},
    {'name': '水泳(バタフライ)', 'icon': 'assets/images/pikuto20.png'},
    {'name': '水中ウォーキング', 'icon': 'assets/images/pikuto21.png'},
    {'name': '水中ランニング', 'icon': 'assets/images/pikuto22.png'},

    {'name': '懸垂', 'icon': 'assets/images/pikuto15.png'},
    {'name': '腕立て伏せ', 'icon': 'assets/images/pikuto6.png'},
    {'name': 'スクワット', 'icon': 'assets/images/pikuto7.png'},
    {'name': '腹筋', 'icon': 'assets/images/pikuto8.png'},
    {'name': '背筋', 'icon': 'assets/images/pikuto9.png'},
    {'name': 'プランク(体幹)', 'icon': 'assets/images/pikuto10.png'},
    {'name': 'ジャンプスクワット', 'icon': 'assets/images/pikuto11.png'},

    {'name': 'ベンチプレス', 'icon': 'assets/images/pikuto12.png'},
    {'name': 'バーベルスクワット', 'icon': 'assets/images/pikuto13.png'},
    {'name': 'デッドリフト', 'icon': 'assets/images/pikuto14.png'},
  ];

  final List<String> _repBasedExercises = [
    '腕立て伏せ',
    'スクワット',
    '腹筋',
    '背筋',
    'ジャンプスクワット',
    'ベンチプレス',
    'バーベルスクワット',
    'デッドリフト',
    '懸垂',
  ];

  final List<String> _timeBasedExercises = [
    'ウォーキング',
    '速いウォーキング',
    '軽いジョギング',
    'ランニング(約8km/h)',
    'ランニング(約11km/h)',
    'プランク(体幹)',
    'サイクリング',
    '水泳(クロール)',
    '水泳(平泳ぎ)',
    '水泳(背泳ぎ)',
    '水泳(バタフライ)',
    '水中ウォーキング',
    '水中ランニング',
  ];

  final List<String> _weightExercises = ['ベンチプレス', 'バーベルスクワット', 'デッドリフト'];

  // 追加：重量スクロール用の状態
  final ScrollController _weightCtrl = ScrollController();
  bool _weightCtrlReady = false;

  static const double _wMin = 20.0;
  static const double _wMax = 200.0;
  static const double _wStep = 0.1;

  final ValueNotifier<double> _weightN = ValueNotifier<double>(_wMin);

  // 20.0〜200.0 を 0.1刻み → 1801個
  int get _cycleCount => ((_wMax - _wMin) / _wStep).round() + 1;

  // ループ用：十分大きく（おすすめ: 60周）
  int get _loopItemCount => _cycleCount * 60;

  // ループの真ん中付近（cycle境界に揃える）
  int get _middleBaseIndex {
    final mid = _loopItemCount ~/ 2;
    return mid - (mid % _cycleCount);
  }

  // weight → “cycle内”index
  int _weightToCycleIndex(double weight) {
    final clamped = weight.clamp(_wMin, _wMax);
    return ((clamped - _wMin) / _wStep).round();
  }

  int _updateCounter = 0; // ★追加：更新頻度を制限
  Timer? _scrollResetTimer;
  DateTime? _currentlyDisplayedDate; // index.html の currentlyDisplayedDate 相当
  DateTime _focusedDay = DateTime.now(); // 表示中の月（カーソル）
  DateTime? _selectedDay; // 選択中の日

  // 例：日別カロリー（stamp表示やカロリー画像に使う）
  final Map<String, double> _dailyCaloriesMap = {};

  // 例：選択中日の合計カロリー（カロリー画像に使う）
  double _selectedDailyCalories = 0;

  @override
  void initState() {
    super.initState();
    _setupDailyCaloriesStream();
    _setupUserDataStream();
    _loadDailyCalories();
    _loadUserData();
    _loadSavedExerciseTime();

    _initTimePickerAudio();

    // ★追加：AudioPoolの初期化
    _initWeightPickerAudio();

    // ★ 重量コントローラーの初期化
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _weightExercises.contains(_selectedExercise)) {
        _initializeWeightPicker();
      }
    });
    // 重量PageControllerの初期化
    final initialIndex = (_selectedWeight - _wMin).round().clamp(
      0,
      (_wMax - _wMin).round(),
    );
    _weightPageCtrl = PageController(
      initialPage: initialIndex,
      viewportFraction: 0.2, // 1画面に5つの数字を表示
    );
  }

  // ★追加：AudioPool初期化メソッド
  Future<void> _initWeightPickerAudio() async {
    try {
      debugPrint('🎵 WeightPicker Audio 初期化開始');

      _weightPickerAudioPool = await AudioPool.createFromAsset(
        path: 'sounds/cursor12.mp3',
        maxPlayers: 4,
      );

      debugPrint('✅ WeightPicker Audio 初期化成功');
    } catch (e) {
      debugPrint('❌ WeightPicker Audio 初期化エラー: $e');
    }
  }

  void _setupUserDataStream() {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    _userDataSubscription =
        FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(user.uid).snapshots().listen((doc) async {
          if (!doc.exists || !mounted) return;

          final data = doc.data()!;
          final totalCalories = (data['totalCalories'] ?? 0).toDouble();
          final calculatedLevel = _calculateLevel(totalCalories);

          debugPrint('📊 実際のtotalCalories: $totalCalories');
          debugPrint('📊 表示用のカロリー: ${totalCalories < 0 ? 0.0 : totalCalories}');

          // ★★★ ここから追加 ★★★
          // 実際に存在するフレンドの数をカウント
          final friendUids = List<String>.from(data['friends'] ?? []);
          int actualFriendCount = 0;
          for (final friendUid in friendUids) {
            try {
              final friendDoc = await FirebaseFirestore.instanceFor(
                app: Firebase.app('app'),
              ).collection('users').doc(friendUid).get();
              if (friendDoc.exists) {
                actualFriendCount++;
              }
            } catch (e) {
              debugPrint('フレンド確認エラー: $e');
            }
          }

          // 実際に存在する申請中ユーザーの数をカウント
          final requestsSentUids = List<String>.from(
            data['friendRequestsSent'] ?? [],
          );
          int actualRequestsSentCount = 0;
          for (final sentUid in requestsSentUids) {
            try {
              final sentDoc = await FirebaseFirestore.instanceFor(
                app: Firebase.app('app'),
              ).collection('users').doc(sentUid).get();
              if (sentDoc.exists) {
                actualRequestsSentCount++;
              }
            } catch (e) {
              debugPrint('申請中ユーザー確認エラー: $e');
            }
          }

          // 実際に存在する依頼中ユーザーの数をカウント
          final requestUids = List<String>.from(data['friendRequests'] ?? []);
          int actualRequestsCount = 0;
          for (final reqUid in requestUids) {
            try {
              final reqDoc = await FirebaseFirestore.instanceFor(
                app: Firebase.app('app'),
              ).collection('users').doc(reqUid).get();
              if (reqDoc.exists) {
                actualRequestsCount++;
              }
            } catch (e) {
              debugPrint('依頼中ユーザー確認エラー: $e');
            }
          }
          // ★★★ ここまで追加 ★★★

          setState(() {
            _userIconUrl = data['iconURL'] ?? 'images/icon1.png';
            _nickname = data['nickname'] ?? '名無し';
            _totalCalories = totalCalories;
            _userLevel = calculatedLevel;
            _friendId = data['friendId'] ?? '';
            _trainingDays = data['trainingDays'] ?? 0;

            // ★★★ 実際の数をセット ★★★
            _friendCount = actualFriendCount;
            _friendRequestsSent = actualRequestsSentCount;
            _friendRequests = actualRequestsCount;

            _badgeImage = _getBadgeImage(_trainingDays);
          });

          debugPrint('📊 ユーザーデータ更新: ${totalCalories}kcal, Lv.$calculatedLevel');
          debugPrint(
            '👥 フレンド数: $actualFriendCount, 申請中: $actualRequestsSentCount, 依頼中: $actualRequestsCount',
          );

          await _checkAndResetIconIfNeeded();
        });
  }

  // ★新規追加：リアルタイム監視
  void _setupDailyCaloriesStream() {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    _dailySummariesSubscription =
        FirebaseFirestore.instanceFor(app: Firebase.app('app'))
            .collection('users')
            .doc(user.uid)
            .collection('dailySummaries')
            .snapshots()
            .listen((snap) async {
              // ★asyncを追加
              final map = <String, double>{};
              final recordedDates = <String>{};

              for (final doc in snap.docs) {
                final data = doc.data();
                final date = (data['date'] as String?) ?? doc.id;
                final total =
                    (data['totalCalories'] as num?)?.toDouble() ?? 0.0;

                if (total > 0) {
                  map[date] = total;
                  recordedDates.add(date);
                }
              }

              if (mounted) {
                final newStreak = _calculateTrainingStreak(recordedDates);

                // ★継続が途切れた場合、Firestoreも更新
                if (newStreak == 0 && _trainingDays > 0) {
                  await FirebaseFirestore.instanceFor(app: Firebase.app('app'))
                      .collection('users')
                      .doc(user.uid)
                      .update({'trainingDays': 0});
                  debugPrint('🔄 継続途切れのためFirestoreを更新: 0日');
                }

                setState(() {
                  _dailyCaloriesMap
                    ..clear()
                    ..addAll(map);

                  _trainingDays = newStreak;
                  _badgeImage = _getBadgeImage(_trainingDays); // ★バッジも更新
                  debugPrint('🔥 継続日数更新: $_trainingDays日');
                });

                // 選択日のチェック
                if (_selectedDay != null) {
                  final ymd = _keyYmd(_selectedDay!);
                  if (!map.containsKey(ymd) || (map[ymd] ?? 0) <= 0) {
                    setState(() {
                      _selectedDay = null;
                      _currentlyDisplayedDate = null;
                      _selectedDailyCalories = 0;
                      _didAutoScrollToRecordPanel = false;
                    });
                  } else {
                    setState(() {
                      _selectedDailyCalories = map[ymd] ?? 0;
                    });
                  }
                }
              }
            });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // ページが表示される度に保存時間をチェック
    _loadSavedExerciseTime();
  }

  // ★ 保存された運動時間を読み込む
  Future<void> _loadSavedExerciseTime() async {
    final prefs = await SharedPreferences.getInstance();
    final savedTime = prefs.getString('exerciseTime');

    if (savedTime != null && savedTime != '00:00:00') {
      if (mounted) {
        setState(() {
          _selectedTime = savedTime;
          _timeFromTimer = true; // ★追加：タイマー由来
          _userEditedTime = false; // ★追加：まだ編集されてない
        });
      }
    }
  }

  // 新しいメソッドを追加
  void _initializeWeightPicker() {
    if (!_weightCtrl.hasClients || _weightInitialized) return;

    _weightInitialized = true;
    _programmaticScroll = true;

    if (_selectedWeight < _wMin) {
      _selectedWeight = _wMin;
    }

    final itemW = 18.0;
    final pad = 5.0;
    final cycleIndex = _weightToCycleIndex(_selectedWeight);
    final targetIndex = _middleBaseIndex + cycleIndex;
    final targetOffset = (targetIndex * itemW) - (300 / 2) + (itemW / 2) + pad;

    _weightCtrl.jumpTo(targetOffset);

    // ★フラグ解除を遅延実行
    Future.delayed(const Duration(milliseconds: 300), () {
      if (mounted) {
        _programmaticScroll = false;
      }
    });
  }

  Future<void> _loadDailyCalories() async {
    final user = FirebaseAuth.instanceFor(
      app: Firebase.app('app'),
    ).currentUser; // ← 修正
    if (user == null) return;

    try {
      final snap = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).collection('dailySummaries').get();

      final map = <String, double>{};
      final recordedDates = <String>{}; // ★追加

      for (final d in snap.docs) {
        final data = d.data();
        final date = (data['date'] as String?) ?? d.id;
        final total = (data['totalCalories'] as num?)?.toDouble() ?? 0.0;

        if (total > 0) {
          map[date] = total;
          recordedDates.add(date); // ★追加
          debugPrint('📅 日付: $date, カロリー: ${total}kcal');
        }
      }

      setState(() {
        _dailyCaloriesMap
          ..clear()
          ..addAll(map);

        // ★ 継続日数を計算
        _trainingDays = _calculateTrainingStreak(recordedDates);
        debugPrint('🔥 継続日数: $_trainingDays日');
      });

      debugPrint('✅ dailyCaloriesMap更新完了: ${_dailyCaloriesMap.length}件');

      // 選択日があれば、選択日の合計も更新してバッジが即反映
      if (_selectedDay != null) {
        final ymd = _keyYmd(_selectedDay!);
        setState(() {
          _selectedDailyCalories = _dailyCaloriesMap[ymd] ?? 0;
        });
      }
    } catch (e) {
      debugPrint('❌ カロリー読み込みエラー: $e');
    }
  }

  String _keyYmd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  // ★追加：_showPopupメソッドを定義
  void _showPopup(String message) {
    showTopPopup(context, message);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: Stack(
        children: [
          // ① 画面最上部まで確実に白を敷く
          const Positioned.fill(child: ColoredBox(color: Colors.white)),
          // ② コンテンツだけ SafeArea の内側へ
          SafeArea(
            child: Stack(
              children: [
                // ★最背面：何もない場所のタップを拾う
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTap: () async {
                      // ← asyncを追加
                      _handleOutsideTap(); // ← awaitを追加
                    },
                    child: const SizedBox.expand(),
                  ),
                ),
                Stack(
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque, // ★opaqueに変更
                      onTap: () async {
                        _handleOutsideTap();
                      },
                      child: SingleChildScrollView(
                        controller: _pageScrollCtrl,
                        padding: EdgeInsets.only(
                          top: AppNameHeader.calculateHeight(context),
                          bottom: AppPageInsets.scrollBottomPadding(
                            context,
                            showBanner:
                                AppBannerVisibility.shouldShowForPageType(
                                  IndexPage,
                                ),
                          ),
                        ),
                        child: Column(
                          children: [
                            _UserInfoSection(
                              iconUrl: _userIconUrl,
                              nickname: _nickname,
                              totalCalories: _totalCalories,
                              level: _userLevel,
                              friendId: _friendId,
                              trainingDays: _trainingDays,
                              badgeImage: _badgeImage,
                              friendCount: _friendCount,
                              friendRequestsSent: _friendRequestsSent,
                              friendRequests: _friendRequests,
                            ),
                            // ★修正：カレンダーをTapRegionで囲む
                            TapRegion(
                              onTapOutside: (_) {
                                // カレンダー内のタップは無視
                              },
                              child: _CalendarWidget(
                                focusedDay: _focusedDay,
                                selectedDay: _selectedDay,
                                dailyCaloriesMap: _dailyCaloriesMap,
                                onDaySelected: _handleDaySelected,
                                onPageChanged: (focused) {
                                  setState(() {
                                    _focusedDay = focused;
                                    _currentlyDisplayedDate = null;
                                    _selectedDay = null;
                                    _selectedDailyCalories = 0;
                                  });
                                },
                              ),
                            ),
                            const SizedBox(height: 12),
                            _buildInputSection(),
                            const SizedBox(height: 12),
                            // ★ここにグラフを追加★
                            const CalorieChartsWidget(),
                            if (_currentlyDisplayedDate != null)
                              TapRegion(
                                onTapOutside: (_) {
                                  // ★修正：レコード詳細表示中または削除確認中は何もしない
                                  if (_showRecordDetail || _showDeleteConfirm) {
                                    return;
                                  }

                                  if (!_allPickersHidden) {
                                    setState(_closeAllOverlays);
                                    _requestSave(immediate: false);
                                    return;
                                  }
                                  _closeRecordPanel();
                                },
                                child: _RecordListPanel(
                                  key: ValueKey(_currentlyDisplayedDate),
                                  date: _currentlyDisplayedDate!,
                                  anchorKey: _recordPanelAnchorKey,
                                  onShowPopup: _showPopup,
                                  onShowRecordDetail:
                                      ({
                                        required String exercise,
                                        required double? weight,
                                        required List<Map<String, dynamic>>
                                        history,
                                        required String dateStr,
                                        required Rect? itemRect,
                                        required String documentId, // ★追加
                                      }) {
                                        setState(() {
                                          _showRecordDetail = true;
                                          _selectedExerciseForDetail = exercise;
                                          _selectedWeightForDetail = weight;
                                          _selectedHistoryForDetail = history;
                                          _selectedDateStrForDetail = dateStr;
                                          _selectedRecordItemRect = itemRect;
                                          _selectedDocumentIdForDetail =
                                              documentId; // ★追加
                                        });
                                      },
                                  onLayoutComplete: () {
                                    if (!_didAutoScrollToRecordPanel &&
                                        mounted) {
                                      setState(() {
                                        _didAutoScrollToRecordPanel = true;
                                      });

                                      // 2フレーム待ってから実行
                                      WidgetsBinding.instance
                                          .addPostFrameCallback((_) {
                                            WidgetsBinding.instance
                                                .addPostFrameCallback((_) {
                                                  if (mounted) {
                                                    _scrollToShowWholePanel(
                                                      _recordPanelAnchorKey,
                                                      duration: const Duration(
                                                        milliseconds: 400,
                                                      ),
                                                      curve:
                                                          Curves.easeOutCubic,
                                                      topMargin: 20,
                                                      bottomMargin: 20,
                                                    );
                                                  }
                                                });
                                          });
                                    }
                                  },
                                ),
                              ),
                            const SizedBox(height: 24),
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: AppNameHeader(
                        title: 'ホーム',
                        showMenu: false,
                        onTapSettings: _toggleSettingsMenu,
                        onTapHowTo: () {
                          _closeSettingsMenu();
                          Navigator.of(
                            context,
                          ).push(NoAnimPageRoute(page: const HowToPage()));
                        },
                        onTapProfile: () {
                          Navigator.of(context).push(
                            NoAnimPageRoute(page: const ProfileSettingsPage()),
                          );
                        },
                        onTapLogout: () async {
                          _closeSettingsMenu();
                          await _handleLogout(context);
                        },
                        onTapDeleteAccount: () async {
                          // ★修正
                          _closeSettingsMenu();
                          await _handleDeleteAccount(context); // ★追加
                        },
                      ),
                    ),
                  ],
                ),

                if (_showSettingsMenu) ...[
                  // ① 画面全面の“外側タップ検知”レイヤー（透明）
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: _closeSettingsMenu, // ★外側タップで閉じる
                      child: const SizedBox.expand(),
                    ),
                  ),

                  // ② メニュー本体（ここをタップしても閉じないよう吸収）
                  Positioned(
                    top: _calculateMenuTop(context),
                    left: _calculateMenuLeft(context),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {}, // ★メニュー内タップを吸収（外側レイヤーに届かせない）
                      child: _HtmlLikeSettingsMenu(
                        onTapHowTo: () {
                          _closeSettingsMenu();
                          Navigator.of(
                            context,
                          ).push(NoAnimPageRoute(page: const HowToPage()));
                        },
                        onTapProfile: () {
                          Navigator.of(context).push(
                            NoAnimPageRoute(page: const ProfileSettingsPage()),
                          );
                        },
                        onTapLogout: () async {
                          _closeSettingsMenu();
                          await _handleLogout(context);
                        },
                        onTapDeleteAccount: () async {
                          // ★修正
                          _closeSettingsMenu();
                          await _handleDeleteAccount(context); // ★追加
                        },
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),

          // ★追加：レコード詳細のオーバーレイ（SafeAreaの外側、画面全体に表示）
          if (_showRecordDetail &&
              _selectedExerciseForDetail != null &&
              _selectedHistoryForDetail != null)
            Positioned.fill(
              child: _AnimatedRecordDetailOverlay(
                exercise: _selectedExerciseForDetail!,
                weight: _selectedWeightForDetail,
                history: _selectedHistoryForDetail!,
                dateStr: _selectedDateStrForDetail ?? '',
                startRect: _selectedRecordItemRect,
                documentId: _selectedDocumentIdForDetail ?? '',
                onClose: () {
                  setState(() {
                    _showRecordDetail = false;
                    _selectedExerciseForDetail = null;
                    _selectedWeightForDetail = null;
                    _selectedHistoryForDetail = null;
                    _selectedDateStrForDetail = null;
                    _selectedRecordItemRect = null;
                    _selectedDocumentIdForDetail = null;
                  });
                },
                onDeleteHistoryItem: (index) async {
                  // ★asyncを追加
                  await _deleteHistoryItem(
                    documentId: _selectedDocumentIdForDetail ?? '',
                    dateStr: _selectedDateStrForDetail ?? '',
                    historyIndex: index,
                    exercise: _selectedExerciseForDetail ?? '',
                    weight: _selectedWeightForDetail,
                  );
                },
                onShowPopup: _showPopup,
              ),
            ),
        ],
      ),
    );
  }

  // ヘルパーメソッド追加
  double _calculateMenuTop(BuildContext context) {
    final h = MediaQuery.of(context).size.height;
    return h * 0.0592 < 40 ? 40 : (h * 0.0592 > 80 ? 80 : h * 0.0592);
  }

  double _calculateMenuLeft(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    return w * 0.0256 < 8 ? 8 : (w * 0.0256 > 40 ? 40 : w * 0.0256);
  }

  // 新規追加：ユーザー情報
  String _userIconUrl = 'images/icon1.png';
  String _nickname = '名無し';
  double _totalCalories = 0;
  int _userLevel = 1;
  String _friendId = '';
  int _trainingDays = 0;
  String _badgeImage = '';
  int _friendCount = 0;
  int _friendRequestsSent = 0;
  int _friendRequests = 0;
  double? _cachedUserWeight;

  // ユーザーデータの読み込み
  Future<void> _loadUserData() async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    try {
      final doc = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).get();

      if (!doc.exists) return;
      final data = doc.data()!;

      // ★体重をキャッシュ
      _cachedUserWeight = (data['weight'] as num?)?.toDouble() ?? 60.0;

      final totalCalories = (data['totalCalories'] ?? 0).toDouble();
      final calculatedLevel = _calculateLevel(totalCalories);

      // ★★★ ここから変更 ★★★
      // 実際に存在するフレンドの数をカウント
      final friendUids = List<String>.from(data['friends'] ?? []);
      int actualFriendCount = 0;
      for (final friendUid in friendUids) {
        try {
          final friendDoc = await FirebaseFirestore.instanceFor(
            app: Firebase.app('app'),
          ).collection('users').doc(friendUid).get();
          if (friendDoc.exists) {
            actualFriendCount++;
          }
        } catch (e) {
          debugPrint('フレンド確認エラー: $e');
        }
      }

      // 実際に存在する申請中ユーザーの数をカウント
      final requestsSentUids = List<String>.from(
        data['friendRequestsSent'] ?? [],
      );
      int actualRequestsSentCount = 0;
      for (final sentUid in requestsSentUids) {
        try {
          final sentDoc = await FirebaseFirestore.instanceFor(
            app: Firebase.app('app'),
          ).collection('users').doc(sentUid).get();
          if (sentDoc.exists) {
            actualRequestsSentCount++;
          }
        } catch (e) {
          debugPrint('申請中ユーザー確認エラー: $e');
        }
      }

      // 実際に存在する依頼中ユーザーの数をカウント
      final requestUids = List<String>.from(data['friendRequests'] ?? []);
      int actualRequestsCount = 0;
      for (final reqUid in requestUids) {
        try {
          final reqDoc = await FirebaseFirestore.instanceFor(
            app: Firebase.app('app'),
          ).collection('users').doc(reqUid).get();
          if (reqDoc.exists) {
            actualRequestsCount++;
          }
        } catch (e) {
          debugPrint('依頼中ユーザー確認エラー: $e');
        }
      }
      // ★★★ ここまで変更 ★★★

      setState(() {
        _userIconUrl = data['iconURL'] ?? 'images/icon1.png';
        _nickname = data['nickname'] ?? '名無し';
        _totalCalories = totalCalories;
        _userLevel = calculatedLevel;
        _friendId = data['friendId'] ?? '';
        _trainingDays = data['trainingDays'] ?? 0;

        // ★★★ 実際の数をセット ★★★
        _friendCount = actualFriendCount;
        _friendRequestsSent = actualRequestsSentCount;
        _friendRequests = actualRequestsCount;

        _badgeImage = _getBadgeImage(_trainingDays);
      });

      if (data['level'] != calculatedLevel) {
        await FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(user.uid).update({'level': calculatedLevel});
        debugPrint('レベルを更新: $calculatedLevel');
      }

      await _checkAndResetIconIfNeeded();
    } catch (e) {
      debugPrint('ユーザーデータ読み込みエラー: $e');
    }
  }

  String _getBadgeImage(int days) {
    if (days >= 500) return 'images/redDiamondBadge.png';
    if (days >= 400) return 'images/blueDiamondBadge.png';
    if (days >= 300) return 'images/diamondBadge.png';
    if (days >= 200) return 'images/emeraldBadge.png';
    if (days >= 100) return 'images/rainbowBadge.png';
    if (days >= 50) return 'images/goldBadge.png';
    if (days >= 10) return 'images/silverBadge.png';
    if (days >= 1) return 'images/bronzeBadge.png';
    return '';
  }

  // カレンダーの下に追加するWidget
  Widget _buildInputSection() {
    return Column(
      children: [
        _buildExerciseSelector(),
        const SizedBox(height: 12),

        // ★ここを「次の入力の先頭」として目印にする
        if (_selectedExercise.isNotEmpty)
          Container(key: _afterExerciseAnchorKey),

        if (_weightExercises.contains(_selectedExercise))
          _buildWeightSelector(),

        // ★修正箇所：種目選択済み OR 保存された時間がある場合に表示
        if (_selectedExercise.isNotEmpty || _selectedTime != "00:00:00") ...[
          // 種目未選択の場合は常にTimePicker、選択済みの場合は種目に応じて分岐
          if (_selectedExercise.isEmpty ||
              _timeBasedExercises.contains(_selectedExercise))
            _buildTimePicker()
          else if (_repBasedExercises.contains(_selectedExercise))
            _buildRepPicker(),
        ],
      ],
    );
  }

  Timer? _autoSaveTimer;

  final bool _dirty = false; // 変更があるか（未保存か）
  Completer<void>? _savingCompleter; // 保存中ならこれが生きる（全員これをawaitする）

  // 入力変更を検知して自動保存タイマーを開始
  void _checkInputsAndAutoSave() {
    _autoSaveTimer?.cancel();

    // 入力が揃っていないなら保存しない
    if (!_canSave()) return;

    // ★ ピッカーが開いている間は「予約」しない（または予約しても発火時に弾く）
    if (!_allPickersHidden) return;

    _autoSaveTimer = Timer(const Duration(seconds: 5), () {
      // ★ 発火時にも必ず確認（途中で開かれたケースを防ぐ）
      if (!mounted) return;
      if (_canSave() && _allPickersHidden) {
        _saveRecord();
      }
    });
  }

  // ピッカーが閉じたときに呼び出す
  void _onPickerClosed() {
    _checkInputsAndAutoSave();
  }

  void _cancelPendingSave() {
    _autoSaveTimer?.cancel();
  }

  // 種目選択Widget
  Widget _buildExerciseSelector() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: TapRegion(
        // ★全体を囲む
        onTapOutside: (_) {
          if (_isExerciseDropdownOpen) {
            _pickerClosedByOutsideTap = true; // ★フラグを立てる
          }
        },
        child: Column(
          children: [
            // 選択表示部分
            GestureDetector(
              key: _exerciseSelectorKey, // ★スクロール用のキーを追加
              onTap: () {
                setState(() {
                  _isExerciseDropdownOpen = !_isExerciseDropdownOpen;
                });

                // ★ドロップダウンが開いたときにスクロール
                if (_isExerciseDropdownOpen) {
                  _cancelPendingSave();
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    _scrollToKey(_exerciseSelectorKey);
                  });
                }
              },
              child: Container(
                padding: EdgeInsets.symmetric(
                  vertical: _clamp(
                    8,
                    MediaQuery.of(context).size.width * 0.0256,
                    34,
                  ),
                  horizontal: _clamp(
                    10,
                    MediaQuery.of(context).size.width * 0.0359,
                    38,
                  ),
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF9F9F9),
                  border: Border.all(color: Colors.grey.shade400),
                  borderRadius: BorderRadius.circular(
                    _clamp(4, MediaQuery.of(context).size.width * 0.0154, 8),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        _selectedExercise.isEmpty
                            ? '種目選択してください'
                            : _selectedExercise,
                        style: TextStyle(
                          fontSize: _clamp(
                            13,
                            MediaQuery.of(context).size.width * 0.0359,
                            50,
                          ),
                        ),
                      ),
                    ),
                    Icon(
                      _isExerciseDropdownOpen
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down,
                    ),
                  ],
                ),
              ),
            ),

            // ドロップダウン部分
            if (_isExerciseDropdownOpen)
              Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: Border.all(color: Colors.grey.shade400),
                  borderRadius: BorderRadius.circular(10),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.2),
                      blurRadius: 8,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                constraints: BoxConstraints(
                  maxHeight: _clamp(
                    240,
                    MediaQuery.of(context).size.height * 0.3318,
                    2000,
                  ),
                ),
                child: GridView.builder(
                  shrinkWrap: true,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                    childAspectRatio: 0.8,
                  ),
                  itemCount: _exercises.length + 1,
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      return _buildExerciseItem(
                        name: 'リセット',
                        icon: null,
                        onTap: () async {
                          setState(() {
                            _selectedExercise = "";
                            _selectedTime = "00:00:00";
                            _selectedReps = 0;
                            _selectedWeight = 0.0;
                            _isExerciseDropdownOpen = false;
                          });
                          // ★リセット時にもSharedPreferencesをクリア
                          final prefs = await SharedPreferences.getInstance();
                          await prefs.remove('exerciseTime');
                        },
                      );
                    }

                    final exercise = _exercises[index - 1];
                    return _buildExerciseItem(
                      name: exercise['name']!,
                      icon: exercise['icon'],
                      onTap: () {
                        final newExercise = exercise['name']!;

                        setState(() {
                          _selectedExercise = newExercise;
                          _isExerciseDropdownOpen = false;

                          // 回数は毎回リセットでOK（時間種目を選ぶなら回数UI出ない）
                          _selectedReps = 0;

                          final isTimeExercise = _timeBasedExercises.contains(
                            newExercise,
                          );

                          if (isTimeExercise) {
                            // ★時間種目なら、タイマー由来 or 既に入力済みの時間を維持
                            // ただし、時間が未入力（00:00:00）ならそのまま
                            // 何もせず維持する（= リセットしない）
                          } else {
                            // ★回数種目など、時間を使わない場合は時間をリセット
                            _selectedTime = "00:00:00";
                            _timeFromTimer = false;
                            _userEditedTime = false;
                          }

                          // 重量系の処理は今のまま
                          if (_weightExercises.contains(_selectedExercise)) {
                            if (_selectedWeight < _wMin) {
                              _selectedWeight = _wMin;
                            }
                            _weightCtrlReady = false;
                          } else {
                            _selectedWeight = 0.0;
                          }
                        });

                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          _scrollToKey(_afterExerciseAnchorKey);
                        });
                      },
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildExerciseItem({
    required String name,
    String? icon,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: _clamp(56, MediaQuery.of(context).size.width * 0.1641, 500),
            height: _clamp(
              56,
              MediaQuery.of(context).size.height * 0.0758,
              500,
            ),
            decoration: BoxDecoration(
              color: const Color(0xFFF0F0F0),
              borderRadius: BorderRadius.circular(8),
            ),
            child: icon != null
                ? Image.asset(icon, fit: BoxFit.contain)
                : const Icon(Icons.refresh, size: 32),
          ),
          const SizedBox(height: 4),
          Text(
            name,
            style: TextStyle(
              fontSize: _clamp(
                9,
                MediaQuery.of(context).size.width * 0.0231,
                50,
              ),
            ),
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  bool _weightInitialized = false;
  bool _programmaticScroll = false;

  // 重量選択Widget
  Widget _buildWeightSelector() {
    final screenHeight = MediaQuery.of(context).size.height;
    final screenWidth = MediaQuery.of(context).size.width;

    return Container(
      margin: EdgeInsets.symmetric(
        vertical: _clamp(5, screenHeight * 0.006, 20),
      ),
      child: TapRegion(
        // ★TapRegionで囲む
        onTapOutside: (_) {
          if (_isWeightPickerOpen) {
            _pickerClosedByOutsideTap = true; // ★フラグを立てる
          }
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // ★タイトル部分をGestureDetectorで囲む
            GestureDetector(
              onTap: () {
                setState(() {
                  _isWeightPickerOpen = !_isWeightPickerOpen;
                });

                if (_isWeightPickerOpen) {
                  _cancelPendingSave();
                  // 必要に応じてスクロール
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    _scrollToKey(_weightPickerAnchorKey);
                  });
                } else {
                  _onPickerClosed();
                }
              },
              child: Container(
                width: double.infinity,
                alignment: Alignment.center,
                padding: EdgeInsets.only(
                  bottom: _clamp(10, screenHeight * 0.012, 30),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      '$_selectedExerciseの重量: ${_selectedWeight.toStringAsFixed(0)}kg',
                      style: TextStyle(
                        fontSize: _clamp(14, screenWidth * 0.041, 50),
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    // ★アイコンを追加（オプション）
                    const SizedBox(width: 8),
                  ],
                ),
              ),
            ),

            // ★ピッカーを条件付きで表示
            if (_isWeightPickerOpen)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (_) {}, // ★ピッカー内のタップを吸収
                child: Container(
                  key: _weightPickerAnchorKey, // ★ここにキーを設定
                  width: _clamp(250, screenWidth * 0.7692, 2000),
                  height: _clamp(120, screenHeight * 0.1777, 300),
                  padding: EdgeInsets.symmetric(
                    horizontal: _clamp(10, screenWidth * 0.0256, 100),
                    vertical: _clamp(8, screenHeight * 0.0118, 100),
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE0E0E0),
                    border: Border.all(
                      color: const Color(0xFFCCCCCC),
                      width: 1,
                    ),
                    borderRadius: BorderRadius.circular(
                      _clamp(6, screenWidth * 0.0205, 100),
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Stack(
                          children: [
                            Center(
                              child: Container(
                                width: _clamp(60, screenWidth * 0.15, 100),
                                height: double.infinity,
                                color: Colors.white.withValues(alpha: 0.3),
                              ),
                            ),

                            RotatedBox(
                              quarterTurns: 3,
                              child: SizedBox(
                                height: _clamp(250, screenWidth * 0.7692, 2000),
                                width: _clamp(120, screenHeight * 0.1777, 300),
                                child: ListWheelScrollView.useDelegate(
                                  controller: FixedExtentScrollController(
                                    initialItem: (_selectedWeight - _wMin)
                                        .round()
                                        .clamp(0, (_wMax - _wMin).round()),
                                  ),
                                  itemExtent: _clamp(
                                    60,
                                    screenWidth * 0.15,
                                    100,
                                  ),
                                  perspective: 0.003,
                                  diameterRatio: 1.5,
                                  physics: const FixedExtentScrollPhysics(),
                                  onSelectedItemChanged: (index) {
                                    final newWeight = (_wMin + index.toDouble())
                                        .round();

                                    // ★追加：値が変わった場合のみ音を再生
                                    if (_lastSelectedWeight != newWeight) {
                                      _playWeightPickerSound();
                                      _lastSelectedWeight = newWeight;
                                      debugPrint(
                                        '📊 重量変更: $_lastSelectedWeight → $newWeight',
                                      );
                                    }

                                    setState(() {
                                      _selectedWeight =
                                          _wMin + index.toDouble();
                                    });
                                  },
                                  childDelegate: ListWheelChildBuilderDelegate(
                                    builder: (context, index) {
                                      final weight = _wMin + index.toDouble();
                                      final isSelected =
                                          (_selectedWeight - weight).abs() <
                                          0.01;

                                      return RotatedBox(
                                        quarterTurns: 1,
                                        child: Center(
                                          child: Container(
                                            constraints: BoxConstraints(
                                              minWidth: _clamp(
                                                80,
                                                screenWidth * 0.2,
                                                150,
                                              ),
                                            ),
                                            child: Text(
                                              weight.toStringAsFixed(0),
                                              textAlign: TextAlign.center,
                                              maxLines: 1,
                                              softWrap: false,
                                              overflow: TextOverflow.visible,
                                              style: TextStyle(
                                                fontSize: isSelected
                                                    ? _clamp(
                                                        28,
                                                        screenWidth * 0.08,
                                                        100,
                                                      )
                                                    : _clamp(
                                                        18,
                                                        screenWidth * 0.05,
                                                        80,
                                                      ),
                                                fontWeight: isSelected
                                                    ? FontWeight.bold
                                                    : FontWeight.normal,
                                                color: isSelected
                                                    ? const Color(0xFF333333)
                                                    : const Color(0xFF999999),
                                              ),
                                            ),
                                          ),
                                        ),
                                      );
                                    },
                                    childCount: (_wMax - _wMin).round() + 1,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                      SizedBox(width: _clamp(6, screenWidth * 0.0205, 100)),
                      Text(
                        'kg',
                        style: TextStyle(
                          fontSize: _clamp(18, screenWidth * 0.0564, 100),
                          fontWeight: FontWeight.bold,
                          color: const Color(0xFF333333),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Timer? _snapDebounceTimer;

  @override
  void dispose() {
    _userDataSubscription?.cancel();
    _dailySummariesSubscription?.cancel();
    _scrollResetTimer?.cancel();
    _snapDebounceTimer?.cancel(); // ★追加: タイマーのクリーンアップ
    _weightCtrl.dispose();
    _pageScrollCtrl.dispose();
    _weightN.dispose();
    _autoSaveTimer?.cancel();
    _updateCounter = 0;
    _weightPageCtrl.dispose();
    // ★追加：AudioPoolの破棄
    _weightPickerAudioPool?.dispose();
    _timePickerAudioPool?.dispose();
    super.dispose();
  }

  // ★追加：重量ピッカー用の音声再生メソッド
  void _playWeightPickerSound() {
    // ミュート状態の確認（必要に応じて追加）
    // if (_isMuted) return;

    _weightPickerAudioPool?.start();
    debugPrint('🔊 重量ピッカー音声再生');
  }

  AudioPool? _timePickerAudioPool;
  int _lastTimeH = -1, _lastTimeM = -1, _lastTimeS = -1;

  Future<void> _initTimePickerAudio() async {
    _timePickerAudioPool = await AudioPool.createFromAsset(
      path: 'sounds/cursor12.mp3',
      maxPlayers: 4,
    );
  }

  // 時間ピッカーWidget
  Widget _buildTimePicker() {
    // 現在の時間を解析
    final parts = _selectedTime.split(':');
    final initialH = int.parse(parts[0]);
    final initialM = int.parse(parts[1]);
    final initialS = int.parse(parts[2]);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: TapRegion(
        onTapOutside: (_) {
          if (_isTimePickerOpen) {
            _pickerClosedByOutsideTap = true; // ★フラグを立てる
          }
        },
        child: Column(
          children: [
            GestureDetector(
              onTap: () {
                setState(() {
                  _isTimePickerOpen = !_isTimePickerOpen;
                });
                if (_isTimePickerOpen) {
                  _cancelPendingSave();
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    _scrollToKey(_timePickerAnchorKey);
                  });
                } else {
                  _onPickerClosed();
                }
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  vertical: 12,
                  horizontal: 16,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF9F9F9),
                  border: Border.all(color: Colors.grey.shade400),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _selectedTime == "00:00:00"
                          ? 'トレーニング時間を入力してください'
                          : _formatTime(_selectedTime),
                      style: const TextStyle(fontSize: 14),
                    ),
                    Icon(
                      _isTimePickerOpen
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down,
                    ),
                  ],
                ),
              ),
            ),
            if (_isTimePickerOpen)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (_) {},
                child: Container(
                  key: _timePickerAnchorKey,
                  margin: const EdgeInsets.only(top: 8),
                  height: 150,
                  child: _pickerBg(
                    child: Row(
                      children: [
                        _buildTimeColumnWithWheel(
                          '時間',
                          300,
                          initialH,
                          (value) {
                            final parts = _selectedTime.split(':');
                            setState(() {
                              _selectedTime =
                                  '${value.toString().padLeft(2, '0')}:${parts[1]}:${parts[2]}';
                              _userEditedTime = true; // ★追加：ユーザーが編集した
                              _timeFromTimer = false; // ★追加：もう「タイマー由来」とは扱わない
                            });
                          },
                          getLast: () => _lastTimeH,
                          setLast: (v) => _lastTimeH = v,
                        ),
                        _buildTimeColumnWithWheel(
                          '分',
                          59,
                          initialM,
                          (value) {
                            final parts = _selectedTime.split(':');
                            setState(() {
                              _selectedTime =
                                  '${parts[0]}:${value.toString().padLeft(2, '0')}:${parts[2]}';
                              _userEditedTime = true; // ★追加：ユーザーが編集した
                              _timeFromTimer = false; // ★追加：もう「タイマー由来」とは扱わない
                            });
                          },
                          getLast: () => _lastTimeM,
                          setLast: (v) => _lastTimeM = v,
                        ),
                        _buildTimeColumnWithWheel(
                          '秒',
                          59,
                          initialS,
                          (value) {
                            final parts = _selectedTime.split(':');
                            setState(() {
                              _selectedTime =
                                  '${parts[0]}:${parts[1]}:${value.toString().padLeft(2, '0')}';
                              _userEditedTime = true; // ★追加：ユーザーが編集した
                              _timeFromTimer = false; // ★追加：もう「タイマー由来」とは扱わない
                            });
                          },
                          getLast: () => _lastTimeS,
                          setLast: (v) => _lastTimeS = v,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTimeColumnWithWheel(
    String label,
    int maxValue,
    int initialValue,
    Function(int) onChanged, {
    required int Function() getLast,
    required void Function(int) setLast,
  }) {
    final vh = MediaQuery.of(context).size.height;
    final itemExtent = (vh * 0.0592).clamp(30.0, 70.0);

    final textStyle = TextStyle(
      fontSize: (MediaQuery.of(context).size.width * 0.056).clamp(18.0, 40.0),
      color: const Color(0xFF333333),
    );

    return Expanded(
      child: Stack(
        children: [
          HtmlLikeWheel(
            itemCount: maxValue + 1,
            initialIndex: initialValue,
            itemExtent: itemExtent,
            isMuted: false,
            textStyle: textStyle,
            onIndexChanged: (index, userAction) {
              // ★ユーザー操作で値が変わった時だけ鳴らす
              if (userAction && getLast() != index) {
                _timePickerAudioPool?.start();
                setLast(index);
              }
              onChanged(index);
            },
          ),
          Positioned(
            right: 8,
            top: 0,
            bottom: 0,
            child: Center(
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // 回数ピッカーWidget
  Widget _buildRepPicker() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: TapRegion(
        // ← 全体を囲む
        onTapOutside: (_) {
          if (_isRepPickerOpen) {
            _pickerClosedByOutsideTap = true; // ★フラグを立てる
          }
        },
        child: Column(
          children: [
            GestureDetector(
              onTap: () {
                setState(() {
                  _isRepPickerOpen = !_isRepPickerOpen;
                });
                if (_isRepPickerOpen) {
                  _cancelPendingSave();
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    _scrollToKey(_repPickerAnchorKey);
                  });
                } else {
                  _onPickerClosed();
                }
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  vertical: 12,
                  horizontal: 16,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF9F9F9),
                  border: Border.all(color: Colors.grey.shade400),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _selectedReps == 0
                          ? 'トレーニング回数を入力してください'
                          : '$_selectedReps回',
                      style: const TextStyle(fontSize: 14),
                    ),
                    Icon(
                      _isRepPickerOpen
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down,
                    ),
                  ],
                ),
              ),
            ),

            if (_isRepPickerOpen)
              Column(
                key: _repPickerAnchorKey, // ★目印
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: 150,
                    child: _pickerBg(
                      child: RepPickerRow(
                        repMin: 1,
                        repMax: 1000,
                        initialRep: _selectedReps == 0 ? 1 : _selectedReps,
                        isMuted: false, // ここはあなたのミュート状態変数に置換
                        playTick: () {
                          // tick音再生（あなたのAudioPlayer等）
                        },
                        onChanged: (rep, label) {
                          setState(() => _selectedReps = rep);
                          // 必要ならここで _checkInputsAndAutoSave(); など
                        },
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  // ヘルパーメソッド
  bool _canSave() {
    // 種目が選択されていない場合は保存不可
    if (_selectedExercise.isEmpty) return false;

    // 時間ベースの種目の場合
    if (_timeBasedExercises.contains(_selectedExercise)) {
      return _selectedTime != "00:00:00";
    }
    // 回数ベースの種目の場合
    else if (_repBasedExercises.contains(_selectedExercise)) {
      // 回数が入力されているかチェック
      if (_selectedReps <= 0) return false;

      // 重量が必要な種目の場合は重量もチェック
      if (_weightExercises.contains(_selectedExercise)) {
        return _selectedWeight >= _wMin && _selectedWeight <= _wMax;
      }

      return true;
    }

    return false;
  }

  String _formatTime(String time) {
    final parts = time.split(':');
    final hours = int.parse(parts[0]);
    final minutes = int.parse(parts[1]);
    final seconds = int.parse(parts[2]);

    final result = <String>[];
    if (hours > 0) result.add('$hours時間');
    if (minutes > 0) result.add('$minutes分');
    if (seconds > 0) result.add('$seconds秒');

    return result.isEmpty ? '0秒' : result.join('');
  }
}

// ドロップダウンの背景用
Widget _pickerBg({required Widget child}) {
  return Container(
    decoration: BoxDecoration(
      color: const Color(0xFFEDEDED), // ← 好きな灰色に変更可
      borderRadius: BorderRadius.circular(10),
      border: Border.all(color: Colors.grey.shade400),
    ),
    clipBehavior: Clip.antiAlias, // 角丸で中身をクリップ
    child: child,
  );
}

String buildTimeLabel(int h, int m, int s) {
  if (h == 0 && m == 0 && s == 0) return "トレーニング時間を入力してください";
  final parts = <String>[];
  if (h != 0) parts.add("$h時間");
  if (m != 0) parts.add("$m分");
  if (s != 0) parts.add("$s秒");
  return parts.join();
}

class TimePickerRow extends StatefulWidget {
  const TimePickerRow({
    super.key,
    required this.initialH,
    required this.initialM,
    required this.initialS,
    required this.isMuted,
    required this.onChanged,
    required this.playTick,
  });

  final int initialH;
  final int initialM;
  final int initialS;
  final bool isMuted;
  final void Function(int h, int m, int s, String label) onChanged;
  final VoidCallback playTick;

  @override
  State<TimePickerRow> createState() => _TimePickerRowState();
}

class _TimePickerRowState extends State<TimePickerRow> {
  int h = 0, m = 0, s = 0;
  int _lastH = 0, _lastM = 0, _lastS = 0;
  Timer? _saveDebounce;

  // ★修正: AudioPlayer → AudioPool に変更
  AudioPool? _cursorPool;

  @override
  void initState() {
    super.initState();
    h = widget.initialH;
    m = widget.initialM;
    s = widget.initialS;
    _lastH = h;
    _lastM = m;
    _lastS = s;

    // ★追加: AudioPool初期化
    _initAudio();
  }

  // ★追加: AudioPool初期化メソッド
  Future<void> _initAudio() async {
    try {
      debugPrint('🎵 Audio 初期化開始 (TimePicker)');

      _cursorPool = await AudioPool.createFromAsset(
        path: 'sounds/cursor12.mp3',
        maxPlayers: 4,
      );

      debugPrint('✅ Audio 初期化成功 (TimePicker)');
    } catch (e) {
      debugPrint('❌ Audio 初期化エラー (TimePicker): $e');
    }
  }

  // ★修正: 音声再生をシンプルに
  void _playCursorSound() {
    if (widget.isMuted) {
      return;
    }

    _cursorPool?.start();
    debugPrint('🔊 音声再生実行 (TimePicker)');
  }

  void _emit({required bool userAction}) {
    final label = buildTimeLabel(h, m, s);

    // ★修正: 値が変化した時に音を再生
    if (h != _lastH || m != _lastM || s != _lastS) {
      _playCursorSound();

      _lastH = h;
      _lastM = m;
      _lastS = s;
    }

    widget.onChanged(h, m, s, label);
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    _cursorPool?.dispose(); // ★修正: AudioPool を破棄
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final vh = MediaQuery.of(context).size.height;
    final itemExtent = (vh * 0.0592).clamp(30.0, 70.0);
    final textStyle = TextStyle(
      fontSize: (MediaQuery.of(context).size.width * 0.056).clamp(18.0, 40.0),
      color: const Color(0xFF333333),
    );

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceAround,
      children: [
        _col(
          wheel: HtmlLikeWheel(
            itemCount: 301,
            initialIndex: widget.initialH,
            itemExtent: itemExtent,
            isMuted: widget.isMuted,
            textStyle: textStyle,
            onIndexChanged: (idx, userAction) {
              h = idx;
              _emit(userAction: userAction);
            },
          ),
          label: "時間",
        ),
        _col(
          wheel: HtmlLikeWheel(
            itemCount: 60,
            initialIndex: widget.initialM,
            itemExtent: itemExtent,
            isMuted: widget.isMuted,
            textStyle: textStyle,
            onIndexChanged: (idx, userAction) {
              m = idx;
              _emit(userAction: userAction);
            },
          ),
          label: "分",
        ),
        _col(
          wheel: HtmlLikeWheel(
            itemCount: 60,
            initialIndex: widget.initialS,
            itemExtent: itemExtent,
            isMuted: widget.isMuted,
            textStyle: textStyle,
            onIndexChanged: (idx, userAction) {
              s = idx;
              _emit(userAction: userAction);
            },
          ),
          label: "秒",
        ),
      ],
    );
  }

  Widget _col({required Widget wheel, required String label}) {
    return Stack(
      alignment: Alignment.center,
      children: [
        wheel,
        Positioned(
          right: -18,
          child: Text(label, style: const TextStyle(color: Color(0xFF333333))),
        ),
      ],
    );
  }
}

class RepPickerRow extends StatefulWidget {
  const RepPickerRow({
    super.key,
    required this.repMin,
    required this.repMax,
    required this.initialRep,
    required this.isMuted,
    required this.onChanged,
    required this.playTick,
  });

  final int repMin;
  final int repMax;
  final int initialRep;
  final bool isMuted;
  final void Function(int rep, String label) onChanged;
  final VoidCallback playTick;

  @override
  State<RepPickerRow> createState() => _RepPickerRowState();
}

class _RepPickerRowState extends State<RepPickerRow> {
  late int rep;
  late final FixedExtentScrollController _ctrl;
  int _lastRep = -1; // ★修正7：初期値を-1に（必ず変更を検出するため）
  int _currentIndex = 0;

  // ✅ 修正：AudioPool を使用
  AudioPool? _cursorPool;

  @override
  void initState() {
    super.initState();
    rep = widget.initialRep.clamp(widget.repMin, widget.repMax);
    _lastRep = rep;

    final initialIndex = (rep - widget.repMin).clamp(
      0,
      widget.repMax - widget.repMin,
    );
    _currentIndex = initialIndex;
    _ctrl = FixedExtentScrollController(initialItem: initialIndex);

    _initAudio();
  }

  Future<void> _initAudio() async {
    try {
      debugPrint('🎵 Audio 初期化開始 (RepPicker)');

      _cursorPool = await AudioPool.createFromAsset(
        path: 'sounds/cursor12.mp3',
        maxPlayers: 4,
      );

      debugPrint('✅ Audio 初期化成功 (RepPicker)');
    } catch (e) {
      debugPrint('❌ Audio 初期化エラー (RepPicker): $e');
    }
  }

  // ✅ 修正：シンプルに再生
  void _playCursorSound() {
    if (widget.isMuted) {
      debugPrint('🔇 ミュート中のためスキップ');
      return;
    }

    _cursorPool?.start();
    debugPrint('🔊 音声再生実行 (RepPicker)');
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _cursorPool?.dispose(); // ✅ 修正：AudioPool を破棄
    super.dispose();
  }

  String _label(int r) => '$r回';

  double _calculateOpacity(int itemIndex, int centerIndex) {
    final distance = (itemIndex - centerIndex).abs();
    if (distance == 0) return 1.0;
    if (distance == 1) return 0.6;
    if (distance == 2) return 0.3;
    return 0.15;
  }

  @override
  Widget build(BuildContext context) {
    final vh = MediaQuery.of(context).size.height;
    final itemExtent = (vh * 0.0592).clamp(30.0, 70.0);
    final count = widget.repMax - widget.repMin + 1;

    return Stack(
      alignment: Alignment.center,
      children: [
        ListWheelScrollView.useDelegate(
          controller: _ctrl,
          physics: const FixedExtentScrollPhysics(),
          itemExtent: itemExtent,
          diameterRatio: 1.5,
          perspective: 0.003,
          onSelectedItemChanged: (idx) {
            final newValue = idx + widget.repMin;
            final hasChanged = newValue != _lastRep;

            debugPrint(
              '📊 RepPicker変更 - idx: $idx, value: $newValue, last: $_lastRep, changed: $hasChanged',
            );

            if (hasChanged) {
              _playCursorSound(); // ✅ これで音が鳴る
              _lastRep = newValue;
            }

            setState(() {
              _currentIndex = idx;
              rep = newValue;
            });

            widget.onChanged(newValue, _label(newValue));
          },
          childDelegate: ListWheelChildBuilderDelegate(
            childCount: count,
            builder: (context, idx) {
              final value = idx + widget.repMin;
              final opacity = _calculateOpacity(idx, _currentIndex);

              return Center(
                child: AnimatedOpacity(
                  opacity: opacity,
                  duration: const Duration(milliseconds: 150),
                  child: Text(
                    '$value',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: idx == _currentIndex
                          ? FontWeight.bold
                          : FontWeight.normal,
                    ),
                  ),
                ),
              );
            },
          ),
        ),

        Positioned(
          right: 60,
          child: Text(
            '回',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: const Color(0xFF333333),
            ),
          ),
        ),
      ],
    );
  }
}

class _CalendarWidget extends StatefulWidget {
  const _CalendarWidget({
    required this.focusedDay,
    required this.selectedDay,
    required this.dailyCaloriesMap,
    required this.onDaySelected,
    required this.onPageChanged,
  });

  final DateTime focusedDay;
  final DateTime? selectedDay;
  final Map<String, double> dailyCaloriesMap;
  final void Function(DateTime selectedDay, DateTime focusedDay) onDaySelected;
  final void Function(DateTime focusedDay) onPageChanged;

  @override
  State<_CalendarWidget> createState() => _CalendarWidgetState();
}

class _CalendarWidgetState extends State<_CalendarWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _blinkCtrl;
  late final Animation<double> _blink;

  @override
  void initState() {
    super.initState();

    // 日本語ロケールの初期化
    initializeDateFormatting('ja_JP', null);

    _blinkCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2000),
    )..repeat();

    _blink = TweenSequence<double>([
      // フェードアウト(1.0 → 0.0)
      TweenSequenceItem(
        tween: Tween(
          begin: 1.0,
          end: 0.0,
        ).chain(CurveTween(curve: Curves.linear)),
        weight: 45, // 全体の45%の時間
      ),
      // 完全に消えた状態を維持
      TweenSequenceItem(
        tween: ConstantTween<double>(0.0),
        weight: 10, // ← 0から10に変更(全体の10%の時間)
      ),
      // フェードイン(0.0 → 1.0)
      TweenSequenceItem(
        tween: Tween(
          begin: 0.0,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.linear)),
        weight: 45, // 全体の45%の時間
      ),
    ]).animate(_blinkCtrl);
  }

  @override
  void dispose() {
    _blinkCtrl.dispose();
    super.dispose();
  }

  String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  // index.html の updateCalendarStamp(dateStr, calories) と同じ「判定部分」だけを関数化
  String? _stampAssetForCalories(double cal) {
    // ここは index.html の閾値と完全一致にする
    if (cal <= 0) return null;
    if (cal < 1000) return 'assets/images/stamp_1.png';
    if (cal < 4000) return 'assets/images/stamp_2.png';
    return 'assets/images/stamp_3.png';
  }

  @override
  Widget build(BuildContext context) {
    final baseDowFontSize = DefaultTextStyle.of(context).style.fontSize ?? 14.0;
    const dowLineHeight = 1.2;
    final scaledDowFontSize = MediaQuery.textScalerOf(
      context,
    ).scale(baseDowFontSize);
    final daysOfWeekHeight = (scaledDowFontSize * dowLineHeight + 4)
        .clamp(20.0, 24.0)
        .toDouble();

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: TableCalendar(
        locale: 'ja_JP',
        firstDay: DateTime(2000, 1, 1),
        lastDay: DateTime(2100, 12, 31),
        daysOfWeekHeight: daysOfWeekHeight,

        focusedDay: widget.focusedDay,

        selectedDayPredicate: (day) {
          // ★修正：widget経由でアクセス
          if (widget.selectedDay != null &&
              isSameDay(widget.selectedDay, day)) {
            return true;
          }
          return false;
        },
        daysOfWeekStyle: DaysOfWeekStyle(
          weekdayStyle: TextStyle(
            color: Colors.black,
            fontWeight: FontWeight.w700,
            fontSize: baseDowFontSize,
            height: dowLineHeight,
          ),
          weekendStyle: TextStyle(
            color: Colors.black,
            fontWeight: FontWeight.w700,
            fontSize: baseDowFontSize,
            height: dowLineHeight,
          ),
        ),

        // ★ todayDecoration は使わない（todayBuilderで描く）
        calendarStyle: CalendarStyle(
          defaultTextStyle: const TextStyle(fontWeight: FontWeight.bold),
          weekendTextStyle: const TextStyle(fontWeight: FontWeight.bold),
          selectedTextStyle: const TextStyle(fontWeight: FontWeight.bold),
          outsideDecoration: const BoxDecoration(color: Colors.transparent),
          cellMargin: const EdgeInsets.all(2),

          // 選択日は黒丸（今まで通り）
          selectedDecoration: const BoxDecoration(
            color: Colors.black,
            shape: BoxShape.circle,
          ),

          defaultDecoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(6),
          ),
          weekendDecoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(6),
          ),
        ),

        headerStyle: const HeaderStyle(
          titleCentered: true,
          formatButtonVisible: false,
        ),

        onDaySelected: widget.onDaySelected,
        onPageChanged: widget.onPageChanged,

        calendarBuilders: CalendarBuilders(
          defaultBuilder: (context, day, focusedDay) {
            return _buildDayCell(day, isToday: false, isSelected: false);
          },

          // ★ 今日セルは点滅
          todayBuilder: (context, day, focusedDay) {
            final isSelected =
                widget.selectedDay != null &&
                isSameDay(widget.selectedDay, day);
            return _buildDayCell(day, isToday: true, isSelected: isSelected);
          },

          selectedBuilder: (context, day, focusedDay) {
            return _buildDayCell(day, isToday: false, isSelected: true);
          },
        ),
      ),
    );
  }

  Widget _buildDayCell(
    DateTime day, {
    required bool isToday,
    required bool isSelected,
  }) {
    final key = _ymd(day);
    final cal = widget.dailyCaloriesMap[key] ?? 0.0;

    // ★★★ 厳格な判定：マップに存在し、かつ0より大きい場合のみスタンプ表示 ★★★
    String? stampAsset;
    if (widget.dailyCaloriesMap.containsKey(key) && cal > 0) {
      stampAsset = _stampAssetForCalories(cal);
      debugPrint('🎯 スタンプ表示: $key, ${cal}kcal, $stampAsset');
    } else {
      // デバッグ：なぜスタンプが表示されないのか
      if (widget.dailyCaloriesMap.containsKey(key)) {
        debugPrint('⚠️ カロリー0以下のためスタンプ非表示: $key, ${cal}kcal');
      }
    }
    // デバッグログ
    if (stampAsset != null) {
      debugPrint('🎯 スタンプ表示: $key, ${cal}kcal, $stampAsset');
    } else if (widget.dailyCaloriesMap.containsKey(key)) {
      debugPrint('⚠️ カロリー0以下のためスタンプ非表示: $key, ${cal}kcal');
    }
    return Container(
      margin: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(6),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // ① スタンプ(最背面)
          if (stampAsset != null)
            Positioned.fill(
              child: Opacity(
                opacity: 0.30,
                child: Image.asset(
                  stampAsset,
                  fit: BoxFit.cover,
                  // ★ エラー時のフォールバック
                  errorBuilder: (context, error, stackTrace) {
                    debugPrint('❌ スタンプ画像読み込みエラー: $stampAsset');
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ),

          // ② 中央の丸(選択 or 今日点滅)
          Center(
            child: SizedBox(
              width: 32,
              height: 32,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  if (isSelected)
                    Container(
                      width: 32,
                      height: 32,
                      decoration: const BoxDecoration(
                        color: Colors.black,
                        shape: BoxShape.circle,
                      ),
                    )
                  else if (isToday)
                    FadeTransition(
                      opacity: _blink,
                      child: Container(
                        width: 32,
                        height: 32,
                        decoration: const BoxDecoration(
                          color: Color(0xFFFFEB3B),
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),

                  // ③ 日付数字(最前面)
                  Text(
                    '${day.day}',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: isSelected ? Colors.white : Colors.black,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BlinkTodayOverlay extends StatefulWidget {
  const _BlinkTodayOverlay(this.dayNum);
  final int dayNum;

  @override
  State<_BlinkTodayOverlay> createState() => _BlinkTodayOverlayState();
}

class _BlinkTodayOverlayState extends State<_BlinkTodayOverlay> {
  bool _yellow = true;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _yellow = !_yellow);
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: _yellow ? const Color(0xFFFFEB3B) : Colors.white,
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: Text(
        '${widget.dayNum}',
        style: const TextStyle(fontWeight: FontWeight.bold),
      ),
    );
  }
}

class _RecordDetailModal extends StatelessWidget {
  const _RecordDetailModal({
    required this.exercise,
    required this.weight,
    required this.history,
    required this.dateStr,
    required this.documentId,
    required this.onDeleteHistoryItem,
    required this.onShowPopup,
  });

  final String exercise;
  final double? weight;
  final List<Map<String, dynamic>> history;
  final String dateStr;
  final String documentId;
  final void Function(int index, String documentId) onDeleteHistoryItem;
  final void Function(String message) onShowPopup;

  // ★追加: _RecordListPanel と同じレスポンシブ計算ロジック
  double _calculateResponsiveSize(
    double basePx,
    double baseViewport,
    bool isWidth,
    double min,
    double max,
    BuildContext context,
  ) {
    final viewport = isWidth
        ? MediaQuery.of(context).size.width
        : MediaQuery.of(context).size.height;
    final ratio = viewport / baseViewport;
    final calculated = basePx * ratio;
    return _clamp(calculated, min, max);
  }

  double _clamp(double value, double min, double max) {
    if (value < min) return min;
    if (value > max) return max;
    return value;
  }

  String _formatToHourMinJp(String raw) {
    if (raw.isEmpty) return '';
    final s = raw.trim();
    final isPm = s.contains('午後') || s.toLowerCase().contains('pm');
    final isAm = s.contains('午前') || s.toLowerCase().contains('am');
    final cleaned = s.replaceAll(RegExp(r'[^0-9:]'), '');
    if (!cleaned.contains(':')) return s;
    final parts = cleaned.split(':');
    if (parts.length < 2) return s;
    int h = int.tryParse(parts[0]) ?? 0;
    final m = int.tryParse(parts[1]) ?? 0;
    if (isPm && h >= 1 && h <= 11) h += 12;
    if (isAm && h == 12) h = 0;
    return '$h時$m分';
  }

  String _formatTimeToJapanese(String time) {
    if (time.isEmpty) return '';
    if (time.contains('時間') || time.contains('分') || time.contains('秒')) {
      return time;
    }
    final parts = time.split(':');
    if (parts.length < 3) return time;

    final hours = int.tryParse(parts[0]) ?? 0;
    final minutes = int.tryParse(parts[1]) ?? 0;
    final seconds = int.tryParse(parts[2]) ?? 0;

    final result = <String>[];
    if (hours > 0) result.add('$hours時間');
    if (minutes > 0) result.add('$minutes分');
    if (seconds > 0) result.add('$seconds秒');

    return result.isEmpty ? '0秒' : result.join();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;

    // ★修正: _RecordListPanel と同じ変数定義・計算式を使用
    final liPaddingV = _calculateResponsiveSize(
      30,
      844,
      false,
      20,
      60,
      context,
    );
    final liPaddingH = _calculateResponsiveSize(22, 390, true, 15, 60, context);
    final liRadius = _calculateResponsiveSize(10, 390, true, 8, 56, context);
    final liGap = _calculateResponsiveSize(20, 844, false, 15, 60, context);

    // フォントサイズも統一
    final titleFontSize = _clamp(size.width * 0.0615, 20, 50);
    final borderWidth = _clamp(size.width * 0.00713, 2, 5); // モーダル枠用
    final itemBorderWidth = _clamp(size.width * 0.00713, 2, 5); // リストアイテム用

    // フォントサイズ定義（RecordListPanelと同じ計算）
    final timeFontSize = _clamp(size.width * 0.0513, 14, 50);
    final detailFontSize = _clamp(size.width * 0.0359, 14, 24);

    String weightInfo = '';
    if (weight != null &&
        ['ベンチプレス', 'バーベルスクワット', 'デッドリフト'].contains(exercise)) {
      weightInfo = '（${weight!.toStringAsFixed(0)}kg）';
    }

    return Container(
      constraints: BoxConstraints(maxHeight: size.height * 0.8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.black, width: borderWidth),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // ヘッダー部分
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFFF5F5F5),
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(10),
                topRight: Radius.circular(10),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Expanded(
                  child: Text(
                    '$exercise$weightInfo',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: titleFontSize,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ),

          // 履歴リスト
          Flexible(
            child: history.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(20),
                      child: Text('履歴がありません'),
                    ),
                  )
                : ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.all(12),
                    itemCount: history.length,
                    itemBuilder: (context, index) {
                      final item = history[index];
                      final timestamp = item['timestamp'] ?? '';
                      final time = item['time'] ?? '';
                      final calories =
                          (item['calories'] as num?)?.toDouble() ?? 0.0;
                      final reps = item['reps'] as int?;

                      final formattedTime = _formatToHourMinJp(timestamp);

                      String displayMeasure;
                      if (reps != null) {
                        displayMeasure = '$reps回';
                      } else {
                        displayMeasure = _formatTimeToJapanese(time);
                      }

                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF0F0F0),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: const Color(0xFFAAAAAA),
                            width: 2,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Flexible(
                                  child: Text(
                                    formattedTime,
                                    style: TextStyle(
                                      // ここはリスト内の表示なので少し小さめでもOKですが
                                      // 統一感を持たせるなら timeFontSize に近づけても良いです
                                      fontSize: timeFontSize * 0.8,
                                      fontWeight: FontWeight.bold,
                                      color: const Color(0xFF222222),
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 8),

                                Builder(
                                  builder: (btnContext) {
                                    return GestureDetector(
                                      onTap: () {
                                        final RenderBox box =
                                            btnContext.findRenderObject()
                                                as RenderBox;
                                        final position = box.localToGlobal(
                                          Offset.zero,
                                        );
                                        final startRect = Rect.fromLTWH(
                                          position.dx,
                                          position.dy,
                                          box.size.width,
                                          box.size.height,
                                        );

                                        // ★★★ itemPreviewの作成開始 ★★★
                                        // _RecordListPanelと完全に同じ構造・padding・styleを使用
                                        final previewWidget = Container(
                                          padding: EdgeInsets.symmetric(
                                            vertical: liPaddingV,
                                            horizontal: liPaddingH,
                                          ),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFFF0F0F0),
                                            borderRadius: BorderRadius.circular(
                                              liRadius,
                                            ),
                                            border: Border.all(
                                              color: const Color(0xFFAAAAAA),
                                              width: itemBorderWidth,
                                            ),
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              // 上段：時間のみ
                                              Row(
                                                mainAxisAlignment:
                                                    MainAxisAlignment
                                                        .spaceBetween,
                                                children: [
                                                  Flexible(
                                                    child: Text(
                                                      formattedTime,
                                                      style: TextStyle(
                                                        fontSize:
                                                            timeFontSize, // 統一されたフォントサイズ
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        color: const Color(
                                                          0xFF222222,
                                                        ),
                                                      ),
                                                      maxLines: 1,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              SizedBox(height: liGap),

                                              // 下段：内容とカロリー (FittedBoxを使ってレイアウトを統一)
                                              Row(
                                                mainAxisAlignment:
                                                    MainAxisAlignment.center,
                                                children: [
                                                  Expanded(
                                                    child: FittedBox(
                                                      fit: BoxFit.scaleDown,
                                                      alignment:
                                                          Alignment.centerLeft,
                                                      child: Row(
                                                        mainAxisSize:
                                                            MainAxisSize.min,
                                                        children: [
                                                          // この履歴アイテムの運動量
                                                          // ※exercise名などは親から取得
                                                          Text(
                                                            '$exercise$weightInfo $displayMeasure',
                                                            style: TextStyle(
                                                              fontSize:
                                                                  detailFontSize, // 統一されたフォントサイズ
                                                              fontWeight:
                                                                  FontWeight
                                                                      .bold,
                                                              color:
                                                                  const Color(
                                                                    0xFF333333,
                                                                  ),
                                                            ),
                                                          ),
                                                          const SizedBox(
                                                            width: 8,
                                                          ),
                                                          Text(
                                                            '(${calories.toStringAsFixed(2)}kcal)',
                                                            style: TextStyle(
                                                              fontSize:
                                                                  detailFontSize, // 統一されたフォントサイズ
                                                              fontWeight:
                                                                  FontWeight
                                                                      .bold,
                                                              color:
                                                                  const Color(
                                                                    0xFF333333,
                                                                  ),
                                                            ),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ],
                                          ),
                                        );
                                        // ★★★ itemPreview作成終了 ★★★

                                        late OverlayEntry overlayEntry;
                                        overlayEntry = OverlayEntry(
                                          builder: (context) =>
                                              _AnimatedDeleteConfirmOverlay(
                                                title: '削除確認',
                                                content:
                                                    'この履歴を削除しますか?', // テキストは履歴削除用に少し変えています
                                                itemPreview:
                                                    previewWidget, // ★作成したプレビューを渡す
                                                startRect: startRect,
                                                onClose: () {
                                                  overlayEntry.remove();
                                                },
                                                onConfirm: () async {
                                                  onDeleteHistoryItem(
                                                    index,
                                                    documentId,
                                                  ); // ★documentIdを渡す
                                                },
                                              ),
                                        );
                                        Overlay.of(
                                          context,
                                        ).insert(overlayEntry);
                                      },
                                      child: Container(
                                        height: _clamp(
                                          size.width * 0.0718,
                                          24,
                                          56,
                                        ),
                                        alignment: Alignment.center,
                                        padding: EdgeInsets.symmetric(
                                          horizontal: _clamp(
                                            size.width * 0.041,
                                            12,
                                            50,
                                          ),
                                        ),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFFF6666),
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                        ),
                                        child: Text(
                                          '削除',
                                          style: TextStyle(
                                            color: Colors.white,
                                            fontSize: _clamp(
                                              size.width * 0.0462,
                                              12,
                                              40,
                                            ),
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            // リスト表示用（ここは元のままシンプルに）
                            Text(
                              '$displayMeasure（${calories.toStringAsFixed(2)}kcal）',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: detailFontSize,
                                color: const Color(0xFF333333),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _AnimatedDeleteConfirmOverlay extends StatefulWidget {
  final String title;
  final String content;
  final Widget itemPreview; // ★追加: プレビュー用のウィジェット
  final Rect startRect;
  final VoidCallback onClose;
  final Future<void> Function() onConfirm;

  const _AnimatedDeleteConfirmOverlay({
    required this.title,
    required this.content,
    required this.itemPreview, // ★追加
    required this.startRect,
    required this.onClose,
    required this.onConfirm,
  });

  @override
  State<_AnimatedDeleteConfirmOverlay> createState() =>
      _AnimatedDeleteConfirmOverlayState();
}

class _AnimatedDeleteConfirmOverlayState
    extends State<_AnimatedDeleteConfirmOverlay>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scaleAnimation;
  late Animation<double> _fadeAnimation;
  late Animation<Rect?> _rectAnimation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    );

    _scaleAnimation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.5, curve: Curves.easeOut),
      ),
    );

    _controller.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final screenSize = MediaQuery.of(context).size;

    // ★修正: ダイアログの高さを内容に合わせて広げる（ここでは例として300に設定）
    // ※内容量に応じて高さを動的に計算したい場合はLayoutBuilder等が必要ですが、
    // ここではシンプルに少し高さを確保します。
    final targetWidth = screenSize.width * 0.85;
    const targetHeight = 320.0; // ★高さを増やしました

    final targetRect = Rect.fromCenter(
      center: Offset(screenSize.width / 2, screenSize.height / 2),
      width: targetWidth,
      height: targetHeight,
    );

    _rectAnimation = RectTween(
      begin: widget.startRect,
      end: targetRect,
    ).animate(_scaleAnimation);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _closeWithAnimation() async {
    await _controller.reverse();
    widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: FadeTransition(
            opacity: _fadeAnimation,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (_) {},
              onPanDown: (_) {},
              onTap: _closeWithAnimation,
              child: Material(
                color: Colors.black54,
                type: MaterialType.canvas,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
        AnimatedBuilder(
          animation: _rectAnimation,
          builder: (context, child) {
            final rect = _rectAnimation.value;
            if (rect == null) return const SizedBox.shrink();

            return Positioned(
              left: rect.left,
              top: rect.top,
              width: rect.width,
              height: rect.height,
              child: FadeTransition(
                opacity: _scaleAnimation,
                child: Material(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  elevation: 4,
                  child: SingleChildScrollView(
                    // 内容が多い場合にスクロール可能に
                    padding: EdgeInsets.zero,
                    physics: const ClampingScrollPhysics(),
                    child: Container(
                      padding: const EdgeInsets.all(20),
                      // 幅は固定、高さは最小高さを確保しつつ中身なりに
                      width: rect.width,
                      constraints: BoxConstraints(minHeight: rect.height),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center, // 縦方向中央寄せ
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Text(
                            widget.title,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            widget.content,
                            style: const TextStyle(fontSize: 14),
                          ),
                          const SizedBox(height: 16),

                          // ★★★ ここに追加したプレビューを表示 ★★★
                          // 背景が白なので、少し区別するために枠などをつけても良いですが
                          // ここでは渡されたウィジェットをそのまま表示します
                          widget.itemPreview,

                          const SizedBox(height: 20),
                          SizedBox(
                            width: double.infinity,
                            child: ElevatedButton(
                              // TextButton -> ElevatedButtonに変更
                              onPressed: () async {
                                await widget.onConfirm();
                                await _closeWithAnimation();
                              },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.red, // 背景赤
                                foregroundColor: Colors.white, // 文字白
                                padding: const EdgeInsets.symmetric(
                                  vertical: 12,
                                ),
                                elevation: 0, // フラットなデザインにしたい場合
                              ),
                              child: const Text(
                                '削除',
                                style: TextStyle(fontWeight: FontWeight.bold),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _AnimatedRecordDetailOverlay extends StatefulWidget {
  final String exercise;
  final double? weight;
  final List<Map<String, dynamic>> history;
  final String dateStr;
  final Rect? startRect;
  final VoidCallback onClose;
  final Future<void> Function(int index)
  onDeleteHistoryItem; // ★修正: Future<void>に変更
  final void Function(String message) onShowPopup;
  final String documentId;

  const _AnimatedRecordDetailOverlay({
    required this.exercise,
    required this.weight,
    required this.history,
    required this.dateStr,
    required this.startRect,
    required this.onClose,
    required this.onDeleteHistoryItem,
    required this.onShowPopup,
    required this.documentId,
  });

  @override
  State<_AnimatedRecordDetailOverlay> createState() =>
      _AnimatedRecordDetailOverlayState();
}

class _AnimatedRecordDetailOverlayState
    extends State<_AnimatedRecordDetailOverlay>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scaleAnimation;
  late Animation<double> _fadeAnimation;
  late Animation<Rect?> _rectAnimation;

  @override
  void initState() {
    super.initState();

    _controller = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    );

    _scaleAnimation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.5, curve: Curves.easeOut),
      ),
    );

    _controller.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    final screenSize = MediaQuery.of(context).size;
    final targetWidth = screenSize.width * 0.9;
    final targetHeight = screenSize.height * 0.7;

    final targetRect = Rect.fromCenter(
      center: Offset(screenSize.width / 2, screenSize.height / 2),
      width: targetWidth,
      height: targetHeight,
    );

    _rectAnimation = RectTween(
      begin: widget.startRect ?? targetRect,
      end: targetRect,
    ).animate(_scaleAnimation);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _closeWithAnimation() async {
    await _controller.reverse();
    widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque, // すでに設定済み ✓
      onTap: _closeWithAnimation,
      child: Stack(
        children: [
          // 背景の暗転
          FadeTransition(
            opacity: _fadeAnimation,
            child: Container(
              color: Colors.black54,
              // ★ここにもGestureDetectorを追加して確実にイベントを捕捉
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _closeWithAnimation,
              ),
            ),
          ),

          // モーダル本体
          AnimatedBuilder(
            animation: _rectAnimation,
            builder: (context, child) {
              final rect = _rectAnimation.value;
              if (rect == null) return const SizedBox.shrink();

              return Positioned(
                left: rect.left,
                top: rect.top,
                width: rect.width,
                height: rect.height,
                child: FadeTransition(
                  opacity: _scaleAnimation,
                  child: GestureDetector(
                    onTap: () {}, // モーダル内タップは閉じない
                    behavior: HitTestBehavior.opaque,
                    child: Material(
                      color: Colors.transparent,
                      elevation: 0,
                      borderRadius: BorderRadius.circular(10),
                      child: _RecordDetailModal(
                        exercise: widget.exercise,
                        weight: widget.weight,
                        history: widget.history,
                        dateStr: widget.dateStr,
                        documentId: widget.documentId,
                        onDeleteHistoryItem: (index, docId) async {
                          await widget.onDeleteHistoryItem(index); // ★これでOK
                        },
                        onShowPopup: widget.onShowPopup,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _RecordListPanel extends StatefulWidget {
  const _RecordListPanel({
    super.key,
    required this.date,
    required this.anchorKey,
    this.onLayoutComplete,
    required this.onShowPopup, // ★追加
    required this.onShowRecordDetail,
  });

  final DateTime date;
  final GlobalKey anchorKey;
  final VoidCallback? onLayoutComplete;
  final void Function(String message) onShowPopup; // ★追加
  final void Function({
    // ★追加：コールバック
    required String exercise,
    required double? weight,
    required List<Map<String, dynamic>> history,
    required String dateStr,
    required Rect? itemRect,
    required String documentId,
  })
  onShowRecordDetail;

  @override
  State<_RecordListPanel> createState() => _RecordListPanelState();
}

class _RecordListPanelState extends State<_RecordListPanel> {
  bool _hasNotified = false;
  bool _hasScrolled = false;

  @override
  void initState() {
    super.initState();
    // 初回表示時にスクロールを予約
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _performScroll();
    });
  }

  void _performScroll() {
    if (_hasScrolled || !mounted) return;

    // 親ウィジェットのスクロールコントローラーを取得
    // （IndexPageの_pageScrollCtrlにアクセスする必要があるため、
    //  Providerやコールバックを使う必要があります）

    _hasScrolled = true;
  }

  String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Firestoreの timestamp 文字列を「H時m分」へ
  /// 想定入力:
  /// - "13:05"
  /// - "13:05:22"
  /// - "午後 1:05" / "午前 11:07"（TimeOfDay.format がこうなる端末あり）
  String _formatToHourMinJp(String raw) {
    if (raw.isEmpty) return '';

    final s = raw.trim();

    // まず AM/PM（午前/午後）を判定
    final isPm = s.contains('午後') || s.toLowerCase().contains('pm');
    final isAm = s.contains('午前') || s.toLowerCase().contains('am');

    // 数字と ":" 以外を落として "H:mm(:ss)" っぽくする
    // 例: "午後 1:05" -> "1:05"
    final cleaned = s.replaceAll(RegExp(r'[^0-9:]'), '');
    if (!cleaned.contains(':')) return s; // 想定外は元文字列で返す

    final parts = cleaned.split(':');
    if (parts.length < 2) return s;

    int h = int.tryParse(parts[0]) ?? 0;
    final m = int.tryParse(parts[1]) ?? 0;

    // 午前/午後が付いている場合の 12時間→24時間補正
    // 午後: 1..11 -> +12, 12 -> 12
    // 午前: 12 -> 0
    if (isPm && h >= 1 && h <= 11) h += 12;
    if (isAm && h == 12) h = 0;

    return '$h時$m分';
  }

  double _clamp(double value, double min, double max) {
    if (value < min) return min;
    if (value > max) return max;
    return value;
  }

  double _calculateResponsiveSize(
    double basePx,
    double baseViewport,
    bool isWidth,
    double min,
    double max,
    BuildContext context,
  ) {
    final viewport = isWidth
        ? MediaQuery.of(context).size.width
        : MediaQuery.of(context).size.height;
    final ratio = viewport / baseViewport;
    final calculated = basePx * ratio;
    return _clamp(calculated, min, max);
  }

  // ★追加1：「時間分秒」形式を秒数に変換
  int _parseTimeToSeconds(String time) {
    int total = 0;
    final hourMatch = RegExp(r'(\d+)時間').firstMatch(time);
    final minMatch = RegExp(r'(\d+)分').firstMatch(time);
    final secMatch = RegExp(r'(\d+)秒').firstMatch(time);

    if (hourMatch != null) total += int.parse(hourMatch.group(1)!) * 3600;
    if (minMatch != null) total += int.parse(minMatch.group(1)!) * 60;
    if (secMatch != null) total += int.parse(secMatch.group(1)!);

    return total;
  }

  // ★追加2：秒数を「時間分秒」形式に変換
  String _formatSecondsToHMS(int seconds) {
    final hours = seconds ~/ 3600;
    final minutes = (seconds % 3600) ~/ 60;
    final secs = seconds % 60;

    final parts = <String>[];
    if (hours > 0) parts.add('$hours時間');
    if (minutes > 0) parts.add('$minutes分');
    if (secs > 0) parts.add('$secs秒');

    return parts.isEmpty ? '0秒' : parts.join('');
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return const SizedBox.shrink();

    final dateStr = _ymd(widget.date); // ★修正：widget.dateを使用
    final size = MediaQuery.of(context).size;

    final liPaddingV = _calculateResponsiveSize(
      30,
      844,
      false,
      20,
      60,
      context,
    );
    final liPaddingH = _calculateResponsiveSize(22, 390, true, 15, 60, context);
    final liMarginV = _calculateResponsiveSize(10, 844, false, 8, 45, context);
    final liRadius = _calculateResponsiveSize(10, 390, true, 8, 56, context);
    final liGap = _calculateResponsiveSize(20, 844, false, 15, 60, context);
    final titleFontSize = _clamp(size.width * 0.0615, 20, 50);
    final outerBorderWidth = _clamp(size.width * 0.00713, 2, 5);

    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instanceFor(app: Firebase.app('app'))
          .collection('users')
          .doc(user.uid)
          .collection('workoutRecords')
          .where('date', isEqualTo: dateStr)
          .orderBy('timestamp', descending: false)
          .snapshots(),
      builder: (context, snap) {
        // ★追加：エラーチェック
        if (snap.hasError) {
          debugPrint('❌ Firestoreエラー: ${snap.error}');
          return Container(
            key: widget.anchorKey,
            margin: EdgeInsets.symmetric(horizontal: liPaddingH),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.red[50],
              borderRadius: BorderRadius.circular(liRadius),
              border: Border.all(color: Colors.red, width: 2),
            ),
            child: Column(
              children: [
                const Icon(Icons.error, color: Colors.red, size: 48),
                const SizedBox(height: 8),
                Text(
                  'エラーが発生しました',
                  style: TextStyle(
                    fontSize: titleFontSize,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${snap.error}',
                  style: const TextStyle(fontSize: 12),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          );
        }
        // ★データ取得完了後に通知
        // ★修正：データ取得完了かつレイアウト完了後に通知
        // データ取得完了後に通知
        if (snap.connectionState == ConnectionState.active &&
            snap.hasData &&
            !_hasNotified) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && !_hasNotified) {
              _hasNotified = true;
              widget.onLayoutComplete?.call();
            }
          });
        }

        // データ待機中
        if (snap.connectionState == ConnectionState.waiting) {
          return Container(
            key: widget.anchorKey, // ★修正：widget.anchorKeyを使用
            height: 150,
            margin: EdgeInsets.symmetric(horizontal: liPaddingH),
            child: const Center(child: CircularProgressIndicator()),
          );
        }

        if (!snap.hasData) {
          return SizedBox(
            key: widget.anchorKey, // ★修正：widget.anchorKeyを使用
            height: 80,
            child: const Center(child: Text('データがありません')),
          );
        }
        final docs = snap.data!.docs;
        debugPrint('📊 取得したドキュメント数: ${docs.length}, dateStr: $dateStr');
        final weekdays = ["日", "月", "火", "水", "木", "金", "土"];
        final dt = widget.date;
        final weekday = weekdays[dt.weekday % 7];
        final formattedDate = '${dt.year}年${dt.month}月${dt.day}日 ($weekday)';

        // ★「記録はありません」の場合
        if (docs.isEmpty) {
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {},
            child: Container(
              key: widget.anchorKey,
              margin: EdgeInsets.symmetric(horizontal: liPaddingH),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(liRadius),
                border: Border.all(
                  color: Colors.black,
                  width: outerBorderWidth,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Text(
                      formattedDate,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: titleFontSize,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Center(
                    child: Text(
                      '記録はありません',
                      style: TextStyle(
                        fontSize: _clamp(size.width * 0.0359, 12, 50),
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {},
          child: Container(
            key: widget.anchorKey,
            margin: EdgeInsets.symmetric(horizontal: liPaddingH),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(liRadius),
              border: Border.all(color: Colors.black, width: outerBorderWidth),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  // ★追加
                  child: Text(
                    formattedDate,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: titleFontSize,
                    ),
                    textAlign: TextAlign.center, // ★追加（念のため）
                  ),
                ),
                const SizedBox(height: 8),

                // レコードリスト
                ...docs.map((d) {
                  final data = d.data();
                  final ex = data['exercise'] ?? '';
                  final cal = (data['calories'] as num?)?.toDouble() ?? 0.0;
                  final w = (data['weight'] as num?)?.toDouble();
                  final timestamp = data['timestamp'] ?? '';
                  // ★ 各アイテム用のキーを作成
                  final itemKey = GlobalKey();

                  final history = data['history'] != null
                      ? List<Map<String, dynamic>>.from(data['history'])
                      : <Map<String, dynamic>>[];

                  String displayTimestamp = timestamp;
                  if (history.isNotEmpty) {
                    displayTimestamp = history.last['timestamp'] ?? timestamp;
                  }

                  final formattedTime = _formatToHourMinJp(displayTimestamp);

                  String weightInfo = '';
                  if (w != null &&
                      ['ベンチプレス', 'バーベルスクワット', 'デッドリフト'].contains(ex)) {
                    weightInfo = '（${w.toStringAsFixed(0)}kg）';
                  }

                  // historyから常に合計を計算
                  String displayMeasure;

                  // 回数ベースの種目の場合
                  if ([
                    '腕立て伏せ',
                    'スクワット',
                    '腹筋',
                    '背筋',
                    'ジャンプスクワット',
                    'ベンチプレス',
                    'バーベルスクワット',
                    'デッドリフト',
                    '懸垂',
                  ].contains(ex)) {
                    // historyから合計回数を計算
                    int totalReps = 0;
                    if (history.isNotEmpty) {
                      totalReps = history.fold(
                        0,
                        (sum, h) => sum + ((h['reps'] as int?) ?? 0),
                      );
                    }
                    displayMeasure = '$totalReps回';
                  } else {
                    // 時間ベースの種目の場合
                    int totalSeconds = 0;
                    if (history.isNotEmpty) {
                      for (final h in history) {
                        final timeStr = h['time'] as String? ?? '0秒';
                        totalSeconds += _parseTimeToSeconds(timeStr);
                      }
                    }
                    displayMeasure = _formatSecondsToHMS(totalSeconds);
                  }

                  Future<void> updateQuestHPDirectly(double calories) async {
                    try {
                      final user = FirebaseAuth.instanceFor(
                        app: Firebase.app('app'),
                      ).currentUser;
                      if (user == null) return;

                      final prefs = await SharedPreferences.getInstance();
                      final currentHP =
                          prefs.getDouble('questPlayerCalories_${user.uid}') ??
                          0.0;

                      debugPrint('💊 HP更新処理開始（記録削除）');
                      debugPrint('  - 現在のHP: $currentHP');
                      debugPrint('  - 削除されるカロリー: $calories');

                      // ★★★ 重要: HP < 0の場合、記録削除 = 必要カロリー増加 ★★★
                      if (currentHP < 0) {
                        final currentRemainingCalories = currentHP
                            .abs(); // 例: -20.65 → 20.65
                        final newRemainingCalories =
                            currentRemainingCalories +
                            calories; // 20.65 + 10 = 30.65
                        final newHP = -newRemainingCalories; // -30.65

                        await prefs.setDouble(
                          'questPlayerCalories_${user.uid}',
                          newHP,
                        );

                        // ★★★ 最重要: gameOverNegativeHP も更新 ★★★
                        await prefs.setDouble(
                          'gameOverNegativeHP_${user.uid}',
                          newRemainingCalories,
                        );

                        debugPrint('✅ HP減少完了: $currentHP → $newHP');
                        debugPrint(
                          '✅ 残り必要カロリー: $currentRemainingCalories → $newRemainingCalories',
                        );
                      } else {
                        // HP >= 0の場合は通常の減算
                        final newHP = currentHP - calories;
                        await prefs.setDouble(
                          'questPlayerCalories_${user.uid}',
                          newHP,
                        );
                        debugPrint('✅ HP減算: $currentHP - $calories = $newHP');
                      }
                    } catch (e) {
                      debugPrint('❌ HP直接更新エラー: $e');
                    }
                  }

                  // ★★★★★ ここで performDelete を定義します（スコープ修正） ★★★★★
                  Future<void> performDelete() async {
                    try {
                      final updater = CalorieUpdater();

                      final summaryDeleted = await updater
                          .removeTrainingRecordComplete(
                            calories: cal,
                            dateStr: dateStr,
                            userId: user.uid,
                            workoutRecordRef: d.reference,
                          );
                      if (!mounted) return;

                      // UI更新のみ実行
                      final indexPageState = this.context
                          .findAncestorStateOfType<_IndexPageState>();

                      if (indexPageState != null) {
                        indexPageState.setState(() {
                          if (summaryDeleted) {
                            indexPageState._dailyCaloriesMap.remove(dateStr);
                            indexPageState._currentlyDisplayedDate = null;
                            indexPageState._selectedDay = null;
                            indexPageState._selectedDailyCalories = 0;
                          } else {
                            final newCalories =
                                (indexPageState._dailyCaloriesMap[dateStr] ??
                                    0) -
                                cal;
                            if (newCalories > 0) {
                              indexPageState._dailyCaloriesMap[dateStr] =
                                  newCalories;
                              indexPageState._selectedDailyCalories =
                                  newCalories;
                            } else {
                              indexPageState._dailyCaloriesMap.remove(dateStr);
                              indexPageState._currentlyDisplayedDate = null;
                              indexPageState._selectedDay = null;
                              indexPageState._selectedDailyCalories = 0;
                            }
                          }
                        });
                      }

                      widget.onShowPopup('削除しました');
                    } catch (e) {
                      debugPrint('❌ 削除エラー: $e');
                      widget.onShowPopup('削除に失敗しました');
                    }
                  }
                  // ★★★★★ performDelete 定義終了 ★★★★★

                  return GestureDetector(
                    key: itemKey,
                    onTap: () {
                      final RenderBox? renderBox =
                          itemKey.currentContext?.findRenderObject()
                              as RenderBox?;

                      Rect? itemRect;
                      if (renderBox != null) {
                        final position = renderBox.localToGlobal(Offset.zero);
                        final size = renderBox.size;
                        itemRect = Rect.fromLTWH(
                          position.dx,
                          position.dy,
                          size.width,
                          size.height,
                        );
                      }

                      widget.onShowRecordDetail(
                        exercise: ex,
                        weight: w,
                        history: history,
                        dateStr: dateStr,
                        itemRect: itemRect,
                        documentId: d.id,
                      );
                    },
                    child: Container(
                      margin: EdgeInsets.symmetric(vertical: liMarginV),
                      padding: EdgeInsets.symmetric(
                        vertical: liPaddingV,
                        horizontal: liPaddingH,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF0F0F0),
                        borderRadius: BorderRadius.circular(liRadius),
                        border: Border.all(
                          color: const Color(0xFFAAAAAA),
                          width: _clamp(size.width * 0.00713, 2, 5),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.1),
                            blurRadius: 4,
                            offset: const Offset(1, 1),
                          ),
                        ],
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Flexible(
                                child: Text(
                                  formattedTime,
                                  style: TextStyle(
                                    fontSize: _clamp(
                                      size.width * 0.0513,
                                      14,
                                      50,
                                    ),
                                    fontWeight: FontWeight.bold,
                                    color: const Color(0xFF222222),
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 8),

                              // ★★★ 新しい削除ボタンの実装（Overlay呼び出し） ★★★
                              Builder(
                                builder: (btnContext) {
                                  return GestureDetector(
                                    onTap: () {
                                      final indexPageState = context
                                          .findAncestorStateOfType<
                                            _IndexPageState
                                          >();
                                      if (indexPageState != null) {
                                        indexPageState.setState(() {
                                          indexPageState._showDeleteConfirm =
                                              true;
                                        });
                                      }

                                      final RenderBox box =
                                          btnContext.findRenderObject()
                                              as RenderBox;
                                      final position = box.localToGlobal(
                                        Offset.zero,
                                      );
                                      final startRect = Rect.fromLTWH(
                                        position.dx,
                                        position.dy,
                                        box.size.width,
                                        box.size.height,
                                      );

                                      // ★★★ プレビュー用ウィジェットの作成 ★★★
                                      // 元のカードデザインと同じ変数を使い、削除ボタンのないContainerを作る
                                      final previewWidget = Container(
                                        padding: EdgeInsets.symmetric(
                                          vertical: liPaddingV,
                                          horizontal: liPaddingH,
                                        ),
                                        decoration: BoxDecoration(
                                          color: const Color(
                                            0xFFF0F0F0,
                                          ), // 元と同じ背景色
                                          borderRadius: BorderRadius.circular(
                                            liRadius,
                                          ),
                                          border: Border.all(
                                            color: const Color(0xFFAAAAAA),
                                            width: _clamp(
                                              size.width * 0.00713,
                                              2,
                                              5,
                                            ),
                                          ),
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisSize:
                                              MainAxisSize.min, // 必要な高さだけ使う
                                          children: [
                                            // 上段：時間のみ（削除ボタンを除外）
                                            Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment
                                                      .spaceBetween,
                                              children: [
                                                Flexible(
                                                  child: Text(
                                                    formattedTime,
                                                    style: TextStyle(
                                                      fontSize: _clamp(
                                                        size.width * 0.0513,
                                                        14,
                                                        50,
                                                      ),
                                                      fontWeight:
                                                          FontWeight.bold,
                                                      color: const Color(
                                                        0xFF222222,
                                                      ),
                                                    ),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                ),
                                                // ★ ここにあった削除ボタンを配置しない
                                              ],
                                            ),
                                            SizedBox(height: liGap),

                                            // 下段：内容とカロリー（元と同じ）
                                            Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              children: [
                                                Expanded(
                                                  child: FittedBox(
                                                    fit: BoxFit.scaleDown,
                                                    alignment:
                                                        Alignment.centerLeft,
                                                    child: Row(
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        Text(
                                                          '$ex$weightInfo $displayMeasure',
                                                          style: TextStyle(
                                                            fontSize: _clamp(
                                                              size.width *
                                                                  0.0359,
                                                              14,
                                                              24,
                                                            ),
                                                            fontWeight:
                                                                FontWeight.bold,
                                                            color: const Color(
                                                              0xFF333333,
                                                            ),
                                                          ),
                                                        ),
                                                        const SizedBox(
                                                          width: 8,
                                                        ),
                                                        Text(
                                                          '(${cal.toStringAsFixed(2)}kcal)',
                                                          style: TextStyle(
                                                            fontSize: _clamp(
                                                              size.width *
                                                                  0.0359,
                                                              14,
                                                              24,
                                                            ),
                                                            fontWeight:
                                                                FontWeight.bold,
                                                            color: const Color(
                                                              0xFF333333,
                                                            ),
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      );

                                      late OverlayEntry overlayEntry;
                                      overlayEntry = OverlayEntry(
                                        builder: (context) =>
                                            _AnimatedDeleteConfirmOverlay(
                                              title: '削除確認',
                                              content:
                                                  '以下の記録を削除しますか？', // テキストをシンプルに変更
                                              itemPreview:
                                                  previewWidget, // ★作成したプレビューを渡す
                                              startRect: startRect,
                                              onClose: () {
                                                overlayEntry.remove();
                                                if (indexPageState != null &&
                                                    indexPageState.mounted) {
                                                  indexPageState.setState(() {
                                                    indexPageState
                                                            ._showDeleteConfirm =
                                                        false;
                                                  });
                                                }
                                              },
                                              onConfirm: () async {
                                                await performDelete();
                                                overlayEntry.remove();
                                                if (indexPageState != null &&
                                                    indexPageState.mounted) {
                                                  indexPageState.setState(() {
                                                    indexPageState
                                                            ._showDeleteConfirm =
                                                        false;
                                                  });
                                                }
                                              },
                                            ),
                                      );

                                      Overlay.of(context).insert(overlayEntry);
                                    },
                                    child: Container(
                                      // ... (削除ボタン自体のデザインは変更なし) ...
                                      height: _clamp(
                                        size.width * 0.0718,
                                        24,
                                        56,
                                      ),
                                      alignment: Alignment.center,
                                      padding: EdgeInsets.symmetric(
                                        horizontal: _clamp(
                                          size.width * 0.041,
                                          12,
                                          50,
                                        ),
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFFF6666),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        '削除',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontSize: _clamp(
                                            size.width * 0.0462,
                                            12,
                                            40,
                                          ),
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),

                              // ★★★ ここにあった古い GestureDetector ブロックは削除済み ★★★
                            ],
                          ),

                          SizedBox(height: liGap),

                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Expanded(
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        '$ex$weightInfo $displayMeasure',
                                        style: TextStyle(
                                          fontSize: _clamp(
                                            size.width * 0.0359,
                                            14,
                                            24,
                                          ),
                                          fontWeight: FontWeight.bold,
                                          color: const Color(0xFF333333),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        '(${cal.toStringAsFixed(2)}kcal)',
                                        style: TextStyle(
                                          fontSize: _clamp(
                                            size.width * 0.0359,
                                            14,
                                            24,
                                          ),
                                          fontWeight: FontWeight.bold,
                                          color: const Color(0xFF333333),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ページ遷移の際、一瞬で切り替わるようにする
class NoAnimPageRoute<T> extends PageRouteBuilder<T> {
  final Widget page;

  NoAnimPageRoute({required this.page})
    : super(
        pageBuilder: (_, _, _) => page,
        transitionsBuilder: (_, _, _, child) => child,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
      );
}

class AppPageInsets {
  AppPageInsets._();

  static double scrollBottomPadding(
    BuildContext context, {
    double extra = 24,
    bool showBanner = true,
  }) {
    final safeAreaBottom = MediaQuery.paddingOf(context).bottom;
    final safeAreaAdjustment = safeAreaBottom > 0 ? 8.0 : 0.0;
    final bannerHeight = showBanner && AdManager.supportsBannerAds
        ? AdManager.bannerAdHeight
        : 0.0;

    return extra + bannerHeight + safeAreaAdjustment;
  }
}

class AppBannerVisibility {
  AppBannerVisibility._();

  static const Set<Type> _bannerVisiblePageTypes = <Type>{
    IndexPage,
    QuestSelectPage,
    FriendsPage,
    TimerPage,
    RankingPage,
    ProfileSettingsPage,
    FriendApplicationPage,
    FriendApplicationedPage,
    FriendCountPage,
    HowToPage,
    UserFriendsDetailPage,
  };

  static const Set<Type> _bannerFreePageTypes = <Type>{
    QuestPage,
    NicknamePage,
    LoginPage,
    SignUpPage,
    IconSettingsPage,
  };

  static bool shouldShowForPageType(Type pageType) {
    if (_bannerVisiblePageTypes.contains(pageType)) {
      return true;
    }

    if (_bannerFreePageTypes.contains(pageType)) {
      return false;
    }

    return false;
  }
}

class AppBottomBarArea extends StatelessWidget {
  const AppBottomBarArea({
    super.key,
    required this.currentIndex,
    required this.onTap,
    required this.showBanner,
    this.fixedButtonsBarKey,
  });

  final int currentIndex;
  final Function(int) onTap;
  final bool showBanner;
  final Key? fixedButtonsBarKey;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showBanner && AdManager.supportsBannerAds) const BannerAdWidget(),
        FixedButtonsBar(
          key: fixedButtonsBarKey,
          currentIndex: currentIndex,
          onTap: onTap,
        ),
      ],
    );
  }
}

class FixedButtonsBar extends StatelessWidget {
  final int currentIndex;
  final Function(int) onTap;

  const FixedButtonsBar({
    super.key,
    required this.currentIndex,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final size = mq.size;
    final bottomInset = mq.padding.bottom;

    // アイコンとテキストのサイズ計算
    final barH = size.height * 0.0592;
    final iconSize = size.height * 0.0284;
    final fontSize = size.height * 0.0189; // 少し小さくして収まりやすく

    return Container(
      height: barH + bottomInset,
      decoration: BoxDecoration(
        color: Colors.grey[800], // 背景色を濃いグレーに
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.2),
            blurRadius: 4,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            _buildNavItem(
              icon: Icons.home,
              label: 'ホーム',
              index: 0,
              iconSize: iconSize,
              fontSize: fontSize,
            ),
            _buildNavItem(
              icon: Icons.fitness_center,
              label: 'クエスト',
              index: 1,
              iconSize: iconSize,
              fontSize: fontSize,
            ),
            _buildNavItem(
              icon: Icons.people,
              label: 'フレンド',
              index: 2,
              iconSize: iconSize,
              fontSize: fontSize,
            ),
            _buildNavItem(
              icon: Icons.timer,
              label: 'タイマー',
              index: 3,
              iconSize: iconSize,
              fontSize: fontSize,
            ),
            _buildNavItem(
              icon: Icons.emoji_events,
              label: 'ランキング',
              index: 4,
              iconSize: iconSize,
              fontSize: fontSize,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNavItem({
    required IconData icon,
    required String label,
    required int index,
    required double iconSize,
    required double fontSize,
  }) {
    final isActive = currentIndex == index && currentIndex >= 0;

    return Expanded(
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () async {
            // ★ 追加：タイマーページから離れる際の保存処理
            if (currentIndex == 3 && index != 3) {
              await _saveTimerBeforeNavigation();
            }
            onTap(index);
          },
          splashColor: Colors.white.withValues(alpha: 0.2),
          highlightColor: Colors.white.withValues(alpha: 0.1),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: LayoutBuilder(
              builder: (context, c) {
                // この中の高さに収まるように shrink させる
                return Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.max,
                  children: [
                    Flexible(
                      flex: 6,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Icon(
                          icon,
                          size: iconSize,
                          color: isActive ? Colors.blue : Colors.white,
                        ),
                      ),
                    ),
                    // 固定 2px をやめて「余裕があれば空く」spacerにする
                    const SizedBox(height: 2),
                    Flexible(
                      flex: 4,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          label,
                          style: TextStyle(
                            fontSize: fontSize,
                            color: isActive ? Colors.blue : Colors.white,
                            fontWeight: isActive
                                ? FontWeight.bold
                                : FontWeight.normal,
                          ),
                          maxLines: 1,
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  // ★ 新規追加：タイマー時間の保存
  Future<void> _saveTimerBeforeNavigation() async {
    // TimerPageの状態にアクセスできないため、
    // disposeでの保存に依存するか、Providerを使用する必要があります
    // この実装は参考として記載（実際には dispose での保存で十分）
  }
}

class AppScaffold extends StatelessWidget {
  const AppScaffold({
    super.key,
    required this.body,
    required this.currentIndex,
    required this.onTap,
    this.backgroundColor = Colors.white,
    this.showBanner = true,
  });

  final Widget body;
  final int currentIndex;
  final void Function(int) onTap;
  final Color backgroundColor;
  final bool showBanner;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: backgroundColor,
      body: body,
      bottomNavigationBar: AppBottomBarArea(
        currentIndex: currentIndex,
        onTap: onTap,
        showBanner: showBanner,
      ),
    );
  }
}

class AppNameHeader extends StatelessWidget {
  const AppNameHeader({
    super.key,
    required this.title,
    required this.showMenu,
    required this.onTapSettings,
    required this.onTapHowTo,
    required this.onTapProfile,
    required this.onTapLogout,
    required this.onTapDeleteAccount,
    this.showSettings = true,
    this.showBack = false,
    this.onTapBack,
  });

  final String title;
  final bool showMenu;

  final VoidCallback onTapSettings;
  final VoidCallback onTapHowTo;
  final VoidCallback onTapProfile;
  final VoidCallback onTapLogout;
  final VoidCallback onTapDeleteAccount;

  final bool showSettings;
  final bool showBack;
  final VoidCallback? onTapBack;

  static double calculateHeight(
    BuildContext context, {
    bool showSettings = true,
    bool showBack = false,
  }) {
    return _AppNameHeaderMetrics.fromContext(
      context,
      showSettings: showSettings,
      showBack: showBack,
    ).headerHeight;
  }

  @override
  Widget build(BuildContext context) {
    final metrics = _AppNameHeaderMetrics.fromContext(
      context,
      showSettings: showSettings,
      showBack: showBack,
    );
    final titleStyle = TextStyle(
      fontSize: metrics.titleFont,
      fontWeight: FontWeight.bold,
      color: Colors.black,
    );

    return SizedBox(
      height: metrics.headerHeight,
      child: Stack(
        children: [
          const Positioned.fill(child: ColoredBox(color: Colors.white)),
          Padding(
            padding: EdgeInsets.only(
              top: metrics.paddingTopBottom,
              bottom: metrics.bottomPadding,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: metrics.titleRowHeight,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: metrics.leftSlotW,
                        child: showBack
                            ? GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTapDown: (_) {},
                                onTap: onTapBack,
                                child: Padding(
                                  padding: const EdgeInsets.all(8),
                                  child: Icon(
                                    Icons.arrow_back,
                                    size: metrics.iconSize,
                                    color: Colors.black,
                                  ),
                                ),
                              )
                            : showSettings
                            ? GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTapDown: (_) {},
                                onTap: onTapSettings,
                                child: Padding(
                                  padding: const EdgeInsets.all(8),
                                  child: Icon(
                                    Icons.settings,
                                    size: metrics.iconSize,
                                    color: Colors.black,
                                  ),
                                ),
                              )
                            : const SizedBox.shrink(),
                      ),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              title,
                              style: titleStyle,
                              maxLines: 1,
                              overflow: TextOverflow.visible,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(width: metrics.leftSlotW),
                    ],
                  ),
                ),
                SizedBox(height: metrics.lineGap),
                Container(height: 1, color: Colors.black),
                SizedBox(height: metrics.lineSpacing),
                Container(height: 1, color: Colors.black),
              ],
            ),
          ),

          // settings menu（歯車押下で出すメニューを使うなら残す）
          if (showMenu)
            Positioned(
              top: metrics.menuTop,
              left: metrics.menuLeft,
              child: _HtmlLikeSettingsMenu(
                onTapHowTo: onTapHowTo,
                onTapProfile: onTapProfile,
                onTapLogout: onTapLogout,
                onTapDeleteAccount: onTapDeleteAccount,
              ),
            ),
        ],
      ),
    );
  }
}

class _AppNameHeaderMetrics {
  const _AppNameHeaderMetrics({
    required this.paddingTopBottom,
    required this.bottomPadding,
    required this.iconSize,
    required this.titleFont,
    required this.titleRowHeight,
    required this.lineGap,
    required this.lineSpacing,
    required this.headerHeight,
    required this.menuTop,
    required this.menuLeft,
    required this.leftSlotW,
  });

  final double paddingTopBottom;
  final double bottomPadding;
  final double iconSize;
  final double titleFont;
  final double titleRowHeight;
  final double lineGap;
  final double lineSpacing;
  final double headerHeight;
  final double menuTop;
  final double menuLeft;
  final double leftSlotW;

  static _AppNameHeaderMetrics fromContext(
    BuildContext context, {
    required bool showSettings,
    required bool showBack,
  }) {
    final mq = MediaQuery.of(context);
    final h = mq.size.height;
    final w = mq.size.width;

    double clamp(double min, double v, double max) =>
        v < min ? min : (v > max ? max : v);

    final paddingTopBottom = clamp(8, h * 0.0118, 100);
    final iconSize = clamp(16, w * 0.0513, 30);
    final titleFont = clamp(27, w * 0.0385, 100);
    final titleTextPainter = TextPainter(
      text: TextSpan(
        text: 'Hg',
        style: TextStyle(fontSize: titleFont, fontWeight: FontWeight.bold),
      ),
      textDirection: Directionality.of(context),
      textScaler: mq.textScaler,
      maxLines: 1,
    )..layout(minWidth: 0, maxWidth: double.infinity);
    final leadingHeight = (showBack || showSettings) ? iconSize + 16 : 0.0;
    final titleRowHeight = leadingHeight > titleTextPainter.height
        ? leadingHeight
        : titleTextPainter.height;
    final lineGap = clamp(3, h * 0.004, 8);
    final lineSpacing = clamp(2, h * 0.0024, 4);
    final bottomPadding = clamp(2, h * 0.0024, 6);
    final headerHeight =
        paddingTopBottom +
        titleRowHeight +
        lineGap +
        2 +
        lineSpacing +
        bottomPadding;

    return _AppNameHeaderMetrics(
      paddingTopBottom: paddingTopBottom,
      bottomPadding: bottomPadding,
      iconSize: iconSize,
      titleFont: titleFont,
      titleRowHeight: titleRowHeight,
      lineGap: lineGap,
      lineSpacing: lineSpacing,
      headerHeight: headerHeight,
      menuTop: clamp(40, h * 0.0592, 80),
      menuLeft: clamp(8, w * 0.0256, 40),
      leftSlotW: iconSize + 16,
    );
  }
}

class _HtmlLikeSettingsMenu extends StatelessWidget {
  const _HtmlLikeSettingsMenu({
    required this.onTapHowTo,
    required this.onTapProfile,
    required this.onTapLogout,
    required this.onTapDeleteAccount,
  });

  final VoidCallback onTapHowTo;
  final VoidCallback onTapProfile;
  final VoidCallback onTapLogout;
  final VoidCallback onTapDeleteAccount;

  double _clamp(double min, double v, double max) =>
      v < min ? min : (v > max ? max : v);

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final w = mq.size.width;
    final h = mq.size.height;

    final padV = _clamp(8, h * 0.0118, 100);
    final padH = _clamp(8, w * 0.0256, 200);
    final fontSize = _clamp(14, w * 0.041, 100);
    final radius = 6.0;

    return Material(
      color: Colors.transparent,
      child: Container(
        // ★ IntrinsicWidthを削除し、代わりに固定幅の範囲を指定
        constraints: BoxConstraints(
          minWidth: _clamp(120, w * 0.4, 300), // HTMLの見た目に近い最小幅
          maxWidth: _clamp(200, w * 0.6, 400), // 最大幅も設定
        ),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(radius),
          boxShadow: const [
            BoxShadow(
              blurRadius: 8,
              offset: Offset(0, 2),
              color: Color(0x33000000),
            ),
          ],
        ),
        // ★ IntrinsicWidthを削除
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            _HtmlLikeMenuItem(
              text: '使い方',
              fontSize: fontSize,
              padV: padV,
              padH: padH,
              onTap: onTapHowTo,
            ),
            _HtmlLikeMenuItem(
              text: 'プロフィール設定',
              fontSize: fontSize,
              padV: padV,
              padH: padH,
              onTap: onTapProfile,
            ),
            _HtmlLikeMenuItem(
              text: 'ログアウト',
              fontSize: fontSize,
              padV: padV,
              padH: padH,
              onTap: onTapLogout,
            ),
            _HtmlLikeMenuItem(
              text: 'アカウント削除',
              fontSize: fontSize,
              padV: padV,
              padH: padH,
              onTap: onTapDeleteAccount,
            ),
          ],
        ),
      ),
    );
  }
}

class _HtmlLikeMenuItem extends StatelessWidget {
  const _HtmlLikeMenuItem({
    required this.text,
    required this.fontSize,
    required this.padV,
    required this.padH,
    required this.onTap,
  });

  final String text;
  final double fontSize;
  final double padV;
  final double padH;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // HTML hover: #f0f0f0 を「押下/ハイライト」で再現
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        splashColor: Colors.transparent, // HTMLにスプラッシュ無いので消す
        highlightColor: const Color(0xFFF0F0F0), // hover色に寄せる
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: padH, vertical: padV),
          child: Text(
            text,
            textAlign: TextAlign.center, // ✅ 横幅に対して中央
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: FontWeight.w900, // ✅ さらに太く（w800/w900で調整）
              color: const Color(0xFF333333), // HTML: #333
            ),
          ),
        ),
      ),
    );
  }
}

class _UserInfoSection extends StatelessWidget {
  const _UserInfoSection({
    required this.iconUrl,
    required this.nickname,
    required this.totalCalories,
    required this.level,
    required this.friendId,
    required this.trainingDays,
    required this.badgeImage,
    required this.friendCount,
    required this.friendRequestsSent,
    required this.friendRequests,
  });

  final String iconUrl;
  final String nickname;
  final double totalCalories;
  final int level;
  final String friendId;
  final int trainingDays;
  final String badgeImage;
  final int friendCount;
  final int friendRequestsSent;
  final int friendRequests;

  double _clamp(double value, double min, double max) {
    return value < min ? min : (value > max ? max : value);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final w = size.width;
    final h = size.height;

    final lineGap = _clamp(h * 0.012, 6, 14); // ← 各行の間隔（広め）
    final blockGap = _clamp(
      h * 0.018,
      10,
      20,
    ); // ← friendId と trainingDays の前後など大きめ

    // HTML: clamp関数を再現
    final iconSize = _clamp(w * 0.2564, 60, 1000);
    final nicknameFontSize = _clamp(
      [w * 0.051282, h * 0.023697].reduce((a, b) => a < b ? a : b),
      14,
      100,
    );
    final infoFontSize = _clamp(
      [w * 0.041026, h * 0.018957].reduce((a, b) => a < b ? a : b),
      12,
      100,
    );
    final levelFontSize = _clamp(
      [w * 0.046154, h * 0.021327].reduce((a, b) => a < b ? a : b),
      13,
      100,
    );
    final streakFontSize = _clamp(w * 0.0359, 20, 100);
    final badgeIconSize = _clamp(w * 0.0821, 40, 200);

    final topPad = 0.0; // ←ここだけ触ればOK
    final gapAfterIcon = _clamp(h * 0.02, 10, 24);
    final bottomPad = _clamp(h * 0.01, 6, 12);

    // ★修正：表示用の値を作成（0未満は0として表示）
    final displayCalories = totalCalories < 0 ? 0.0 : totalCalories;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start, // ★追加：Column全体を左寄せ
      children: [
        // アイコン（アイコンだけ中央にしたいなら Align を使う）
        Padding(
          padding: EdgeInsets.only(top: topPad),
          child: Align(
            alignment: Alignment.centerLeft, // ←アイコンは中央のまま
            child: ClipOval(
              child: Image.asset(
                iconUrl,
                width: iconSize,
                height: iconSize,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Container(
                  width: iconSize,
                  height: iconSize,
                  color: Colors.grey[300],
                  child: const Icon(Icons.person, size: 50),
                ),
              ),
            ),
          ),
        ),

        SizedBox(height: gapAfterIcon),

        // ★左寄せブロック（ここに iconUrl / nickname / totalCalories / level / friendId / trainingDays）
        Padding(
          padding: EdgeInsets.symmetric(horizontal: w * 0.041), // HTMLっぽく左右余白
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '名前：$nickname',
                textAlign: TextAlign.left,
                style: TextStyle(
                  fontSize: nicknameFontSize,
                  fontWeight: FontWeight.bold,
                ),
              ),
              SizedBox(height: lineGap),
              Text(
                '累計消費カロリー：${displayCalories.toStringAsFixed(2)}kcal',
                textAlign: TextAlign.left,
                style: TextStyle(fontSize: infoFontSize),
              ),
              SizedBox(height: lineGap),
              Text(
                'あなたのレベル：Lv.$level',
                textAlign: TextAlign.left,
                style: TextStyle(fontSize: levelFontSize),
              ),
              SizedBox(height: lineGap),
              Text(
                'フレンドID：$friendId',
                textAlign: TextAlign.left,
                style: TextStyle(fontSize: infoFontSize),
              ),
              SizedBox(height: blockGap),

              // 継続日数＆バッジ：左寄せにするなら Row を start に
              if (trainingDays > 0)
                Row(
                  mainAxisAlignment: MainAxisAlignment.start, // ★変更：左寄せ
                  children: [
                    Text(
                      '筋トレ継続 $trainingDays日目！',
                      style: TextStyle(
                        fontSize: streakFontSize,
                        fontWeight: FontWeight.bold,
                        color: Colors.red,
                      ),
                    ),
                    if (badgeImage.isNotEmpty) ...[
                      SizedBox(width: _clamp(w * 0.0205, 6, 50)),
                      Image.asset(
                        'assets/$badgeImage',
                        width: badgeIconSize,
                        height: badgeIconSize,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      ),
                    ],
                  ],
                ),
            ],
          ),
        ),

        SizedBox(height: bottomPad),

        // フレンド情報（3列）は今まで通り中央/均等でOKならそのまま
        // 端ぴったりにしたいなら horizontal padding は 0 にする（または好みで2〜8程度）
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 0),
          child: SizedBox(
            height: _clamp(h * 0.09, 72, 110), // ここで3つの高さを統一（好みで調整）
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch, // 高さを揃える
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: _FriendBox(
                      label: 'フレンド数',
                      value: '$friendCount 人',
                      onTap: friendCount > 0
                          ? () {
                              Navigator.of(context).push(
                                NoAnimPageRoute(page: const FriendCountPage()),
                              );
                            }
                          : null,
                    ),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: _FriendBox(
                      label: 'フレンド申請数',
                      value: '$friendRequestsSent 人',
                      onTap: friendRequestsSent > 0
                          ? () async {
                              // ★asyncを追加
                              // ★修正：戻り値を受け取る
                              final selectedIndex = await Navigator.of(context)
                                  .push(
                                    NoAnimPageRoute(
                                      page: const FriendApplicationPage(),
                                    ),
                                  );

                              // ★戻り値がある場合は、MainNavigationPageを再構築して該当ページへ
                              if (selectedIndex != null &&
                                  selectedIndex is int &&
                                  selectedIndex >= 0) {
                                if (!context.mounted) return;

                                Navigator.of(context).pushReplacement(
                                  NoAnimPageRoute(
                                    page: MainNavigationPage(
                                      initialIndex: selectedIndex,
                                    ),
                                  ),
                                );
                              }
                            }
                          : null,
                    ),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: _FriendBox(
                      label: 'フレンド依頼数',
                      value: '$friendRequests 人',
                      onTap: friendRequests > 0
                          ? () {
                              Navigator.of(context).push(
                                NoAnimPageRoute(
                                  page: const FriendApplicationedPage(),
                                ),
                              );
                            }
                          : null, // 0人の場合はタップ無効
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
      ],
    );
  }
}

class _FriendBox extends StatelessWidget {
  const _FriendBox({required this.label, required this.value, this.onTap});

  final String label;
  final String value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
        decoration: BoxDecoration(
          color: const Color(0xFFF5F5F5),
          borderRadius: BorderRadius.circular(14),
          boxShadow: const [
            BoxShadow(
              color: Color(0x1A000000),
              blurRadius: 6,
              offset: Offset(0, 2),
            ),
          ],
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.max,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
                maxLines: 1,
              ),
            ),
            const SizedBox(height: 6),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                style: const TextStyle(fontSize: 14, color: Color(0xFF333333)),
                maxLines: 1,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class FriendsPage extends StatefulWidget {
  const FriendsPage({super.key});

  @override
  State<FriendsPage> createState() => _FriendsPageState();
}

// メッセージタイプの列挙型
enum MessageType {
  noResults, // 該当ユーザーなし
  selfSearch, // 自分自身を検索
  alreadySent, // 申請済み
  requestReceived, // 相手から申請あり
  alreadyFriend, // 既にフレンド
}

class _FriendsPageState extends State<FriendsPage> {
  final TextEditingController _searchController = TextEditingController();
  final FirebaseAuth _auth = FirebaseAuth.instanceFor(app: Firebase.app('app'));
  final FirebaseFirestore _firestore = FirebaseFirestore.instanceFor(
    app: Firebase.app('app'),
  );
  final UserSafetyService _userSafetyService = UserSafetyService();

  bool _showSettingsMenu = false;

  // ★ メッセージ表示用の状態変数を追加
  String? _errorMessage;
  String? _infoMessage;

  // メッセージ表示ウィジェット
  Widget _buildMessageBox() {
    if (_errorMessage == null && _infoMessage == null) {
      return const SizedBox.shrink();
    }

    final size = MediaQuery.of(context).size;
    final message = _errorMessage ?? _infoMessage ?? '';

    return Container(
      width: double.infinity,
      margin: EdgeInsets.symmetric(
        horizontal: size.width * 0.0256,
        vertical: size.height * 0.0118,
      ),
      padding: EdgeInsets.symmetric(
        vertical: size.height * 0.0237,
        horizontal: size.width * 0.0513,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFFF8F8F8),
        borderRadius: BorderRadius.circular(size.width * 0.0205),
        border: Border.all(color: const Color(0xFFE0E0E0), width: 1),
      ),
      child: Text(
        message,
        style: TextStyle(
          fontSize: _clamp(size.width * 0.041, 16, 20),
          color: const Color(0xFF666666),
          fontStyle: FontStyle.italic,
        ),
        textAlign: TextAlign.center,
      ),
    );
  }

  // ★ 詳細カード表示用のフィールドを追加
  RankingUser? _selectedUserForDetail;
  bool _showUserDetail = false;
  // ★ 追加: アニメーション開始位置を保持する変数
  Rect? _selectedItemRect;

  // ★ 追加: ユーザー選択時の処理（位置情報を取得して状態更新）
  void _selectUserWithAnimation(RankingUser user, GlobalKey key) {
    final RenderBox? box = key.currentContext?.findRenderObject() as RenderBox?;

    // Rectの取得を試みる（失敗したら null になるだけ）
    Rect? itemRect;
    if (box != null) {
      final position = box.localToGlobal(Offset.zero);
      final size = box.size;
      itemRect = position & size;
    }

    // ★重要: boxがnullでも詳細画面を開く処理を実行する
    setState(() {
      _selectedItemRect = itemRect; // nullなら中央からフェードイン等の挙動になる（Overlay側の実装による）
      _selectedUserForDetail = user;
      _showUserDetail = true;
    });
  }

  // ★ 追加: 詳細を閉じる処理
  void _closeUserDetail() {
    setState(() {
      _showUserDetail = false;
      _selectedUserForDetail = null;
      _selectedItemRect = null;
    });
  }

  void _toggleSettingsMenu() {
    setState(() => _showSettingsMenu = !_showSettingsMenu);
  }

  void _closeSettingsMenu() {
    if (_showSettingsMenu) setState(() => _showSettingsMenu = false);
  }

  double _calculateMenuTop(BuildContext context) {
    final h = MediaQuery.of(context).size.height;
    return h * 0.0592 < 40 ? 40 : (h * 0.0592 > 80 ? 80 : h * 0.0592);
  }

  double _calculateMenuLeft(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    return w * 0.0256 < 8 ? 8 : (w * 0.0256 > 40 ? 40 : w * 0.0256);
  }

  static const int _maxOldSearchUsers = 5;

  List<String> _recentUids = []; // recentlyResult_${uid} の本体

  String _recentlyKey() => 'recentlyResult_$_currentUid';

  Future<void> _loadRecentUids() async {
    if (_currentUid == null) return;
    final prefs = await SharedPreferences.getInstance();

    final raw = prefs.getString(_recentlyKey());
    if (raw != null && raw.isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        _recentUids = decoded.whereType<String>().toList();
      }
    }

    if (mounted) setState(() {});
  }

  Future<void> _saveRecentUids() async {
    if (_currentUid == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_recentlyKey(), jsonEncode(_recentUids));
  }

  Future<void> _touchRecent(String uid) async {
    if (_currentUid == null) return;
    if (_blockedUserIds.contains(uid)) return;

    _recentUids.remove(uid);
    _recentUids.insert(0, uid);

    if (_recentUids.length > _maxOldSearchUsers) {
      _recentUids = _recentUids.take(_maxOldSearchUsers).toList();
    }

    if (mounted) setState(() {});
    await _saveRecentUids();
  }

  Future<void> _loadBlockedUserIds() async {
    if (_auth.currentUser == null) {
      if (!mounted) return;
      setState(() {
        _blockedUserIds = {};
      });
      return;
    }

    try {
      final blockedUserIds = await _userSafetyService.loadBlockedUserIds();
      final filteredSearchResults = _searchResults
          .where((user) => !blockedUserIds.contains(user['uid']))
          .toList();
      final filteredRecentUids = _recentUids
          .where((uid) => !blockedUserIds.contains(uid))
          .toList();
      final shouldCloseDetail =
          _selectedUserForDetail != null &&
          blockedUserIds.contains(_selectedUserForDetail!.uid);
      final recentChanged = filteredRecentUids.length != _recentUids.length;

      if (!mounted) return;

      setState(() {
        _blockedUserIds = blockedUserIds;
        _searchResults = filteredSearchResults;
        _recentUids = filteredRecentUids;
        if (shouldCloseDetail) {
          _showUserDetail = false;
          _selectedUserForDetail = null;
          _selectedItemRect = null;
        }
      });

      if (recentChanged) {
        await _saveRecentUids();
      }
    } catch (e) {
      debugPrint('❌ block一覧の取得に失敗しました: $e');
    }
  }

  Future<void> _handleBlockedUser(String blockedUid) async {
    final recentChanged = _recentUids.contains(blockedUid);

    if (!mounted) return;

    setState(() {
      _blockedUserIds = {..._blockedUserIds, blockedUid};
      _searchResults.removeWhere((user) => user['uid'] == blockedUid);
      _recentUids.remove(blockedUid);

      if (_selectedUserForDetail?.uid == blockedUid) {
        _showUserDetail = false;
        _selectedUserForDetail = null;
        _selectedItemRect = null;
      }
    });

    if (recentChanged) {
      await _saveRecentUids();
    }
  }

  Stream<DocumentSnapshot<Map<String, dynamic>>> _myDocStream() {
    return _firestore.collection('users').doc(_currentUid).snapshots();
  }

  Stream<DocumentSnapshot<Map<String, dynamic>>> _userDocStream(String uid) {
    return _firestore.collection('users').doc(uid).snapshots();
  }

  String? _currentUid;
  String _myFriendId = '';
  String _myNickname = '';
  String _myIconUrl = '';
  String _myComment = '';
  int _myTrainingDays = 0;

  List<Map<String, dynamic>> _searchResults = [];
  Set<String> _blockedUserIds = {};
  bool _isSearching = false;

  @override
  void initState() {
    super.initState();
    _initializeUser();
    _loadRecentUids();
    _searchController.addListener(_onSearchChanged);
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  // ユーザー初期化（_currentUidが設定された後に_loadOldSearchResultsを再実行）
  Future<void> _initializeUser() async {
    final user = _auth.currentUser;
    if (user == null) return;

    setState(() => _currentUid = user.uid);
    await _loadRecentUids();
    await _loadBlockedUserIds();

    final doc = await _firestore.collection('users').doc(user.uid).get();
    if (!doc.exists) return;

    final data = doc.data()!;

    // フレンドIDが存在しない場合は生成
    String friendId = data['friendId'] ?? '';
    if (friendId.isEmpty) {
      friendId = await _generateUniqueFriendId();
      await _firestore.collection('users').doc(user.uid).update({
        'friendId': friendId,
      });
    }

    setState(() {
      _myFriendId = friendId;
      _myNickname = data['nickname'] ?? '名無し';
      _myIconUrl = data['iconURL'] ?? '';
      _myComment = data['comment'] ?? '';
      _myTrainingDays = data['trainingDays'] ?? 0;
    });
  }

  // ユニークなフレンドID生成
  Future<String> _generateUniqueFriendId() async {
    const chars =
        'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';

    while (true) {
      String id = List.generate(
        6,
        (index) => chars[(DateTime.now().microsecond + index) % chars.length],
      ).join();

      final query = await _firestore
          .collection('users')
          .where('friendId', isEqualTo: id)
          .get();

      if (query.docs.isEmpty) return id;
    }
  }

  // 検索処理
  void _onSearchChanged() {
    final query = _searchController.text.trim();

    if (query.isEmpty) {
      setState(() {
        _searchResults.clear();
        _isSearching = false;
        _errorMessage = null; // ★ メッセージもリセット
        _infoMessage = null;
      });
      return;
    }

    setState(() => _isSearching = true);
    _performSearch(query);
  }

  Future<void> _performSearch(String query) async {
    if (_currentUid == null) return;

    // ★ メッセージをリセット
    setState(() {
      _errorMessage = null;
      _infoMessage = null;
    });

    // 自分のドキュメントを取得
    final myDoc = await _firestore.collection('users').doc(_currentUid).get();
    final myData = myDoc.data() ?? {};

    final myFriendRequestsSent = List<String>.from(
      myData['friendRequestsSent'] ?? [],
    );
    final myFriendRequests = List<String>.from(myData['friendRequests'] ?? []);
    final myFriends = List<String>.from(myData['friends'] ?? []);

    // ★ 1. 自分自身を検索した場合
    if (query.toLowerCase() == _myNickname.toLowerCase() ||
        query.toLowerCase() == _myFriendId.toLowerCase()) {
      setState(() {
        _searchResults.clear();
        _isSearching = false;
        _errorMessage = '自分自身にフレンド申請はできません';
      });
      return;
    }

    // 全ユーザーを取得して検索
    final snapshot = await _firestore.collection('users').get();
    final results = <Map<String, dynamic>>[];
    final lowerQuery = query.toLowerCase();

    String? exactMatchUid;

    for (var doc in snapshot.docs) {
      final userUid = doc.id;

      if (userUid == _currentUid) continue;
      if (_blockedUserIds.contains(userUid)) continue;

      final data = doc.data();
      final nickname = (data['nickname'] ?? '').toString().toLowerCase();
      final friendId = (data['friendId'] ?? '').toString().toLowerCase();

      // ★ 完全一致チェック
      if (nickname == lowerQuery || friendId == lowerQuery) {
        exactMatchUid = userUid;
      }

      // 部分一致チェック
      if (!nickname.contains(lowerQuery) && !friendId.contains(lowerQuery)) {
        continue;
      }

      // 既に関係があるユーザーを除外
      if (myFriendRequestsSent.contains(userUid) ||
          myFriends.contains(userUid) ||
          myFriendRequests.contains(userUid)) {
        continue;
      }

      results.add({
        'uid': userUid,
        'nickname': data['nickname'] ?? '名無し',
        'friendId': data['friendId'] ?? '',
        'iconURL': data['iconURL'] ?? '',
        'comment': data['comment'] ?? '',
        'trainingDays': data['trainingDays'] ?? 0,
        'friendRequests': data['friendRequests'] ?? [],
        'friendRequestsSent': data['friendRequestsSent'] ?? [],
        'friends': data['friends'] ?? [],
      });
    }

    // ★ 2. 完全一致ユーザーの状態チェック
    if (exactMatchUid != null) {
      String? statusMessage;

      if (myFriendRequestsSent.contains(exactMatchUid)) {
        statusMessage = 'このユーザーはフレンド申請中のユーザーです';
      } else if (myFriendRequests.contains(exactMatchUid)) {
        statusMessage = 'このユーザーからフレンド承認依頼が届いています';
      } else if (myFriends.contains(exactMatchUid)) {
        statusMessage = 'このユーザーはあなたのフレンドです';
      }

      if (statusMessage != null) {
        setState(() {
          _infoMessage = statusMessage;
        });
      }
    }

    // ★ 3. 検索結果が空の場合
    if (results.isEmpty && exactMatchUid == null) {
      setState(() {
        _errorMessage = '該当するユーザーが見つかりません';
      });
    }

    setState(() {
      _searchResults = results;
    });
  }

  // フレンド申請送信
  Future<void> _sendFriendRequest(
    String targetUid,
    String targetNickname,
  ) async {
    debugPrint(
      '🔵 _sendFriendRequest 開始: targetUid=$targetUid, targetNickname=$targetNickname',
    );

    if (_currentUid == null) {
      debugPrint('🔴 _currentUid が null です');
      showTopPopup(context, 'ログインしていません');
      return;
    }

    debugPrint('✅ _currentUid=$_currentUid, 処理を続行します');

    try {
      final functions = FirebaseFunctions.instanceFor(
        app: Firebase.app('app'),
        region: 'us-central1',
      );
      debugPrint('🔵 FirebaseFunctions インスタンス取得完了');

      final currentUser = FirebaseAuth.instanceFor(
        app: Firebase.app('app'),
      ).currentUser;
      debugPrint(
        '👤 currentUser=${currentUser?.uid}, email=${currentUser?.email}',
      );

      if (currentUser == null) {
        debugPrint('🔴 FirebaseAuth.currentUser が null です');
        showTopPopup(context, '認証エラー: ユーザー情報が取得できません');
        return;
      }

      debugPrint('🔵 本番呼び出し開始: toUid=$targetUid');

      final result = await functions.httpsCallable('sendFriendRequest').call({
        'toUid': targetUid,
      });

      debugPrint('✅ Functions 呼び出し成功: ${result.data}');

      if (!mounted) return;
      await AnalyticsService().logFriendRequestSent();
      if (!mounted) return;
      showTopPopup(context, '$targetNicknameさんにフレンド申請を送信しました');

      setState(() {
        _searchResults.removeWhere((user) => user['uid'] == targetUid);
        _errorMessage = null;
        _infoMessage = null;
      });
    } on FirebaseFunctionsException catch (e) {
      debugPrint(
        '❌ FirebaseFunctionsException: code=${e.code}, message=${e.message}, details=${e.details}',
      );
      if (!mounted) return;

      // ★★★ エラーメッセージの分岐処理 ★★★
      if (e.message?.contains('フレンド申請数が上限に達しています') == true ||
          e.message?.contains('フレンド数が上限に達しています') == true) {
        showTopPopup(context, '申請できませんでした');
      } else {
        showTopPopup(context, 'フレンド申請の送信に失敗しました');
      }
    } catch (e, stackTrace) {
      debugPrint('❌ 予期しないエラー: $e');
      debugPrint('StackTrace: $stackTrace');
      if (mounted) showTopPopup(context, 'フレンド申請の送信に失敗しました');
    }
  }

  // ==========================================
  // アカウント削除関連のメソッド
  // ==========================================
  Future<void> _handleDeleteAccount(BuildContext context) async {
    await runDeleteAccountFlow(context: context, showTopPopup: showTopPopup);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: Stack(
        children: [
          // メインコンテンツエリア（SafeAreaで囲む）
          SafeArea(
            child: Stack(
              children: [
                SingleChildScrollView(
                  padding: EdgeInsets.only(
                    top: AppNameHeader.calculateHeight(context),
                    bottom: AppPageInsets.scrollBottomPadding(
                      context,
                      showBanner: AppBannerVisibility.shouldShowForPageType(
                        FriendsPage,
                      ),
                      extra: 24,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // マイプロフィール
                      if (_myNickname.isNotEmpty)
                        _buildMyProfile(MediaQuery.of(context).size),

                      // フレンドID表示
                      Padding(
                        padding: const EdgeInsets.only(
                          left: 10,
                          top: 8,
                          bottom: 8,
                        ),
                        child: Text(
                          'フレンドID：$_myFriendId',
                          style: TextStyle(
                            fontSize: _clamp(
                              MediaQuery.of(context).size.width * 0.037,
                              14,
                              20,
                            ),
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),

                      // 検索ボックス
                      _buildSearchBox(MediaQuery.of(context).size),

                      // ★ メッセージ表示エリア（ここに追加）
                      _buildMessageBox(),

                      // 検索結果 or 最近表示したユーザー
                      SizedBox(
                        height: MediaQuery.of(context).size.height * 0.6,
                        child: _isSearching
                            ? _buildSearchResults(MediaQuery.of(context).size)
                            : _buildRecentUsers(MediaQuery.of(context).size),
                      ),
                    ],
                  ),
                ),
                // ヘッダー
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: AppNameHeader(
                    title: 'フレンド',
                    showMenu: false,
                    onTapSettings: _toggleSettingsMenu,
                    // ★ ここを修正：HowToPageへ遷移
                    onTapHowTo: () {
                      _closeSettingsMenu();
                      Navigator.of(
                        context,
                      ).push(NoAnimPageRoute(page: const HowToPage()));
                    },
                    onTapProfile: () {
                      Navigator.of(context).push(
                        NoAnimPageRoute(page: const ProfileSettingsPage()),
                      );
                    },
                    onTapLogout: () async {
                      _closeSettingsMenu();
                      await _handleLogout(context);
                    },
                    onTapDeleteAccount: () async {
                      // ★修正
                      _closeSettingsMenu();
                      await _handleDeleteAccount(context); // ★追加
                    },
                  ),
                ),

                // 設定メニュー部分も同様に修正
                if (_showSettingsMenu) ...[
                  // ... 既存のコード ...
                  Positioned(
                    top: _calculateMenuTop(context),
                    left: _calculateMenuLeft(context),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {},
                      child: _HtmlLikeSettingsMenu(
                        // ★ ここを修正
                        onTapHowTo: () {
                          _closeSettingsMenu();
                          Navigator.of(
                            context,
                          ).push(NoAnimPageRoute(page: const HowToPage()));
                        },
                        onTapProfile: () {
                          _closeSettingsMenu();
                          Navigator.of(context).push(
                            NoAnimPageRoute(page: const ProfileSettingsPage()),
                          );
                        },
                        onTapLogout: () async {
                          _closeSettingsMenu();
                          await _handleLogout(context);
                        },
                        onTapDeleteAccount: () async {
                          // ★修正
                          _closeSettingsMenu();
                          await _handleDeleteAccount(context); // ★追加
                        },
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          // RankingPage と全く同じアニメーションウィジェットを使用
          if (_showUserDetail && _selectedUserForDetail != null)
            Positioned.fill(
              child: _AnimatedUserDetailOverlay(
                user: _selectedUserForDetail!,
                startRect: _selectedItemRect, // ★ 取得した位置を渡す
                onClose: _closeUserDetail, // ★ 閉じる処理を渡す
                currentUserId: _currentUid,
                onBlocked: () {
                  if (_selectedUserForDetail == null) {
                    return;
                  }
                  unawaited(_handleBlockedUser(_selectedUserForDetail!.uid));
                },
                onMessage: (message) => showTopPopup(context, message),
              ),
            ),
        ],
      ),
    );
  }

  double _calculateUserCardWidth(Size size) {
    // _buildRecentUsers の実際のカード幅を計算
    final horizontalPadding = size.width * 0.0256 * 2; // 左右のパディング
    final iconButtonWidth = _clamp(size.width * 0.0769, 30, 60); // IconButton幅
    return size.width - horizontalPadding - iconButtonWidth;
  }

  // 自分のプロフィール
  Widget _buildMyProfile(Size size) {
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: size.width * 0.0256,
        vertical: 4,
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: _calculateUserCardWidth(size),
            margin: EdgeInsets.symmetric(vertical: size.height * 0.0095),
            padding: EdgeInsets.all(size.width * 0.0308),
            decoration: BoxDecoration(
              color: _getBackgroundColor(_myTrainingDays),
              borderRadius: BorderRadius.circular(size.width * 0.0205),
              border: Border.all(
                color: _getBorderColor(_myTrainingDays),
                width: 2,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // 1番目：アイコン列
                Column(
                  children: [
                    _buildFriendRequestPlaceholder(),
                    SizedBox(height: size.height * 0.005),
                    _buildFriendUserIcon(_myIconUrl, size.width * 0.2051),
                  ],
                ),
                SizedBox(width: size.width * 0.001),

                // 2番目：ランクバッジスペーサー
                SizedBox(
                  width: size.width * 0.0769,
                  height: size.width * 0.0769,
                ),
                SizedBox(width: size.width * 0.001),

                // 3番目：ユーザー情報
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 吹き出し
                      SizedBox(
                        width: _clamp(150, size.width * 0.5128, 2000),
                        height: _clamp(30, size.width * 0.1026, 100),
                        child: _myComment.isNotEmpty
                            ? SpeechBubble(
                                text: _myComment,
                                maxWidth: _clamp(
                                  150,
                                  size.width * 0.5128,
                                  2000,
                                ),
                                bubbleHeight: _clamp(
                                  30,
                                  size.width * 0.1026,
                                  100,
                                ),
                                upwardOffset: 0,
                              )
                            : null,
                      ),

                      // ★ ここに追加：_buildFriendUserCardと同じスペース
                      SizedBox(height: size.height * 0.04),

                      // 名前表示
                      LayoutBuilder(
                        builder: (context, constraints) {
                          return Container(
                            width: constraints.maxWidth,
                            alignment: Alignment.center,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                '名前：$_myNickname',
                                style: TextStyle(
                                  fontSize: size.width * 0.0385,
                                  fontWeight: FontWeight.bold,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.visible,
                              ),
                            ),
                          );
                        },
                      ),
                      SizedBox(height: size.height * 0.0047),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // 継続日数に応じた背景色を取得
  Color _getBackgroundColor(int trainingDays) {
    if (trainingDays >= 800) {
      return const Color(0xFFFFF8DC);
    } else if (trainingDays >= 700) {
      return const Color(0xFFFFFFFF);
    } else if (trainingDays >= 600) {
      return const Color(0xFFFDF6E3);
    }
    return Colors.grey[300]!;
  }

  // 継続日数に応じたボーダー色を取得
  Color _getBorderColor(int trainingDays) {
    if (trainingDays >= 800) {
      return const Color(0xFFFFD700);
    } else if (trainingDays >= 700) {
      return const Color(0xFFC0C0C0);
    } else if (trainingDays >= 600) {
      return const Color(0xFFCD7F32);
    }
    return Colors.grey[700]!;
  }

  OutlineInputBorder _profileLikeBorder(Color color, {double width = 2.5}) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(25),
      borderSide: BorderSide(color: color, width: width),
    );
  }

  // 検索ボックス
  Widget _buildSearchBox(Size size) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: TextField(
        controller: _searchController,
        decoration: InputDecoration(
          hintText: 'フレンドIDまたはニックネームを入力',
          contentPadding: EdgeInsets.symmetric(
            vertical: _clamp(size.width * 0.0308, 12, 100),
            horizontal: _clamp(size.width * 0.041, 16, 100),
          ),
          enabledBorder: _profileLikeBorder(
            const Color(0xFFCCCCCC),
            width: 2.5,
          ),
          focusedBorder: _profileLikeBorder(
            const Color(0xFF4CAF50),
            width: 2.5,
          ),
          border: _profileLikeBorder(const Color(0xFFCCCCCC), width: 2.5),
          suffixIcon: _searchController.text.isNotEmpty
              ? IconButton(
                  icon: const Icon(Icons.clear),
                  onPressed: () {
                    _searchController.clear();
                    setState(() {}); // suffixIcon反映
                    // クリアしたらフォーカスも外したいなら
                    FocusManager.instance.primaryFocus?.unfocus();
                  },
                )
              : null,
        ),
        onTapOutside: (_) {
          // ★これで外部クリック時に focusedBorder → enabledBorder に戻る
          FocusManager.instance.primaryFocus?.unfocus();
        },
        onChanged: (_) => setState(() {}),
      ),
    );
  }

  // 検索結果表示
  Widget _buildSearchResults(Size size) {
    final visibleSearchResults = _searchResults
        .where((user) => !_blockedUserIds.contains(user['uid']))
        .toList();

    if (visibleSearchResults.isEmpty) {
      return const Center(child: Text('該当するユーザーが見つかりません'));
    }

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: _myDocStream(),
      builder: (context, mySnap) {
        if (!mySnap.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        return ListView.builder(
          itemCount: visibleSearchResults.length,
          padding: EdgeInsets.only(
            bottom: AppPageInsets.scrollBottomPadding(
              context,
              showBanner: AppBannerVisibility.shouldShowForPageType(
                FriendsPage,
              ),
              extra: 50,
            ),
          ),
          itemBuilder: (context, index) {
            final userMap = visibleSearchResults[index];
            final uid = userMap['uid'] as String;

            return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
              stream: _userDocStream(uid),
              builder: (context, userSnap) {
                if (!userSnap.hasData || !userSnap.data!.exists) {
                  return const SizedBox.shrink();
                }

                // ★ ここに追加：検索結果に表示された時点で履歴に追加
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  // 既にリストに含まれていない場合のみ追加（重複防止）
                  if (!_recentUids.contains(uid)) {
                    _touchRecent(uid);
                  }
                });

                final userData = userSnap.data!.data() ?? {};

                final rankingUser = RankingUser(
                  uid: uid,
                  nickname: userData['nickname'] ?? '名無し',
                  friendId: userData['friendId'] ?? '',
                  iconURL: userData['iconURL'] ?? '',
                  comment: userData['comment'] ?? '',
                  level: userData['level'] ?? 1,
                  totalCalories: (userData['totalCalories'] ?? 0).toDouble(),
                  trainingDays: userData['trainingDays'] ?? 0,
                  questProgress: userData['questProgress'],
                  currentEnemy: userData['currentEnemy'],
                  friendRequests: List<String>.from(
                    userData['friendRequests'] ?? [],
                  ),
                  friendRequestsSent: List<String>.from(
                    userData['friendRequestsSent'] ?? [],
                  ),
                  friends: List<String>.from(userData['friends'] ?? []),
                );

                final isSelected =
                    _showUserDetail && _selectedUserForDetail?.uid == uid;

                return Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: size.width * 0.0256,
                    vertical: 4,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: _calculateUserCardWidth(size),
                        child: Builder(
                          builder: (cardContext) {
                            return _buildFriendUserCard(
                              user: rankingUser,
                              rank: 0,
                              isSelected: isSelected,
                              itemKey: GlobalKey(),
                              size: size,
                              onTap: () {
                                // タップ時の処理（履歴追加は上で既に行われている）
                                if (_showUserDetail &&
                                    _selectedUserForDetail?.uid == uid) {
                                  _closeUserDetail();
                                } else {
                                  final RenderBox? box =
                                      cardContext.findRenderObject()
                                          as RenderBox?;
                                  Rect? itemRect;
                                  if (box != null) {
                                    final position = box.localToGlobal(
                                      Offset.zero,
                                    );
                                    final size = box.size;
                                    itemRect = position & size;
                                  }

                                  setState(() {
                                    _selectedItemRect = itemRect;
                                    _selectedUserForDetail = rankingUser;
                                    _showUserDetail = true;
                                  });
                                }
                              },
                              onFriendRequest: () async {
                                await _sendFriendRequest(
                                  uid,
                                  rankingUser.nickname,
                                );
                                setState(() {
                                  _searchResults.removeWhere(
                                    (u) => u['uid'] == uid,
                                  );
                                });
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildFriendUserCard({
    required RankingUser user,
    required int rank,
    required bool isSelected,
    required VoidCallback onTap,
    required VoidCallback onFriendRequest,
    required GlobalKey itemKey,
    required Size size,
    double? width,
  }) {
    // フレンド申請ボタンの表示判定
    final alreadySent = user.friendRequestsSent.contains(_currentUid);
    final isRequester = user.friendRequests.contains(_currentUid);
    final isFriend = user.friends.contains(_currentUid);
    final showButton =
        !alreadySent && !isRequester && !isFriend && user.uid != _currentUid;

    // 継続日数に応じた装飾の取得
    final glowClass = user.getGlowClass();
    Color? borderColor;
    Color? backgroundColor;

    if (glowClass == 'gold') {
      borderColor = const Color(0xFFFFD700);
      backgroundColor = const Color(0xFFFFF8DC);
    } else if (glowClass == 'silver') {
      borderColor = const Color(0xFFC0C0C0);
      backgroundColor = const Color(0xFFFFFFFF);
    } else if (glowClass == 'bronze') {
      borderColor = const Color(0xFFCD7F32);
      backgroundColor = const Color(0xFFFDF6E3);
    }

    return GestureDetector(
      key: itemKey,
      onTap: onTap,
      child: Container(
        width: width ?? _calculateUserCardWidth(size),
        margin: EdgeInsets.symmetric(vertical: size.height * 0.0095),
        padding: EdgeInsets.all(size.width * 0.0308),
        decoration: BoxDecoration(
          color: isSelected
              ? const Color(0xFFFFD966)
              : (backgroundColor ?? Colors.grey[300]),
          borderRadius: BorderRadius.circular(size.width * 0.0205),
          border: Border.all(
            color: isSelected
                ? const Color(0xFFFFD966)
                : (borderColor ?? Colors.grey[700]!),
            width: 2,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Column(
              children: [
                if (showButton)
                  _buildFriendRequestButton(onFriendRequest)
                else
                  _buildFriendRequestPlaceholder(),
                SizedBox(height: size.height * 0.005),
                _buildFriendUserIcon(user.iconURL, size.width * 0.2051),
              ],
            ),
            SizedBox(width: size.width * 0.001),

            // ★ 2番目：ランクバッジ
            _buildFriendRankBadge(rank),
            SizedBox(width: size.width * 0.001),

            // ★ 3番目：ユーザー情報（右側に拡張）
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: _clamp(
                      150,
                      size.width * 0.5128,
                      2000,
                    ), // ★ RankingItemと同じ
                    height: _clamp(30, size.width * 0.1026, 100),
                    child: user.comment.isNotEmpty
                        ? SpeechBubble(
                            text: user.comment,
                            maxWidth: _clamp(
                              150,
                              size.width * 0.5128,
                              2000,
                            ), // ★ RankingItemと同じ
                            bubbleHeight: _clamp(30, size.width * 0.1026, 100),
                            upwardOffset: 0,
                          )
                        : null,
                  ),
                  // ★ ここに追加：スペースを追加
                  SizedBox(height: size.height * 0.04), // 値を調整して好みの間隔に
                  // 名前表示も同様に修正
                  LayoutBuilder(
                    builder: (context, constraints) {
                      return Container(
                        width: constraints.maxWidth, // 利用可能な全幅を使用
                        alignment: Alignment.center,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '名前：${user.nickname}',
                            style: TextStyle(
                              fontSize: size.width * 0.0385,
                              fontWeight: FontWeight.bold,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.visible,
                          ),
                        ),
                      );
                    },
                  ),
                  SizedBox(height: size.height * 0.0047),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFriendRankBadge(int rank) {
    final size = MediaQuery.of(context).size;

    if (rank == 0) {
      return SizedBox(width: size.width * 0.0769, height: size.width * 0.0769);
    }

    String? crownImage;
    if (rank == 1) {
      crownImage = 'assets/images/rankingIcon1.png';
    } else if (rank == 2) {
      crownImage = 'assets/images/rankingIcon2.png';
    } else if (rank == 3) {
      crownImage = 'assets/images/rankingIcon3.png';
    }

    if (crownImage != null) {
      return Image.asset(
        crownImage,
        width: size.width * 0.0769,
        height: size.width * 0.0769,
      );
    }

    return Container(
      width: size.width * 0.0769,
      height: size.width * 0.0769,
      alignment: Alignment.center,
      child: Text(
        '$rank',
        style: TextStyle(
          fontSize: size.width * 0.046,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  Widget _buildFriendRequestButton(VoidCallback onPressed) {
    final w = MediaQuery.of(context).size.width;

    final fontSize = w * 0.0308;
    final height = w * 0.0462;
    final paddingH = w * 0.0205;
    final borderW = w * 0.00513;
    final radius = w * 0.0103;
    final minWidth = w * 0.20;

    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: minWidth, minHeight: height),
      child: SizedBox(
        height: height,
        child: OutlinedButton(
          onPressed: () {
            debugPrint('🟢 フレンド申請ボタンが押されました');
            onPressed();
          },
          style: OutlinedButton.styleFrom(
            padding: EdgeInsets.symmetric(horizontal: paddingH, vertical: 0),
            minimumSize: Size(minWidth, height),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
            side: BorderSide(color: Colors.black, width: borderW),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(radius),
            ),
            backgroundColor: Colors.white,
            foregroundColor: Colors.black,
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              'フレンド申請',
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.visible,
              style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFriendRequestPlaceholder() {
    final w = MediaQuery.of(context).size.width;
    final height = w * 0.0462;
    final minWidth = w * 0.20;

    return SizedBox(height: height, width: minWidth);
  }

  Widget _buildFriendUserIcon(String iconUrlOrPath, double size) {
    final isNetwork =
        iconUrlOrPath.startsWith('http://') ||
        iconUrlOrPath.startsWith('https://');

    if (isNetwork) {
      return CachedNetworkImage(
        imageUrl: iconUrlOrPath,
        width: size,
        height: size,
        imageBuilder: (context, imageProvider) => Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            image: DecorationImage(image: imageProvider, fit: BoxFit.cover),
          ),
        ),
        placeholder: (context, url) => const CircularProgressIndicator(),
        errorWidget: (context, url, error) => const Icon(Icons.error),
      );
    }

    return ClipOval(
      child: Image.asset(
        iconUrlOrPath,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) {
          return Container(
            width: size,
            height: size,
            color: Colors.grey,
            child: const Icon(Icons.person, color: Colors.white),
          );
        },
      ),
    );
  }

  // ★ 最近表示したユーザーの RankingItem の onTap も同様に修正
  Widget _buildRecentUsers(Size size) {
    final visibleRecentUids = _recentUids
        .where((uid) => !_blockedUserIds.contains(uid))
        .toList();

    if (_currentUid == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (visibleRecentUids.isEmpty) {
      return const Center(child: Text('最近表示したユーザーはいません'));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            '＜最近表示したユーザー＞',
            style: TextStyle(fontSize: _clamp(size.width * 0.0359, 14, 50)),
          ),
        ),
        Expanded(
          child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: _myDocStream(),
            builder: (context, snap) {
              if (!snap.hasData) {
                return const Center(child: CircularProgressIndicator());
              }

              return ListView.builder(
                itemCount: visibleRecentUids.length, // リストの長さは履歴数
                padding: EdgeInsets.only(
                  bottom: AppPageInsets.scrollBottomPadding(
                    context,
                    showBanner: AppBannerVisibility.shouldShowForPageType(
                      FriendsPage,
                    ),
                    extra: 50,
                  ),
                ),
                itemBuilder: (context, index) {
                  // ★★★ 修正箇所：ここを修正してください ★★★
                  // searchResultsではなく、recentUidsから直接IDを取得します
                  final uid = visibleRecentUids[index];

                  // ユニークキーの生成
                  final itemKey = GlobalKey();

                  return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
                    stream: _userDocStream(uid),
                    builder: (context, userSnap) {
                      if (!userSnap.hasData || !userSnap.data!.exists) {
                        // ユーザーが削除されている場合などは表示しない
                        return const SizedBox.shrink();
                      }
                      final u = userSnap.data!.data() ?? {};

                      // Firestoreから取得したデータ(u)を使ってオブジェクトを作成
                      final rankingUser = RankingUser(
                        uid: uid,
                        nickname: u['nickname'] ?? '名無し',
                        friendId: u['friendId'] ?? '',
                        iconURL: u['iconURL'] ?? '',
                        comment: u['comment'] ?? '',
                        level: u['level'] ?? 1,
                        totalCalories: (u['totalCalories'] ?? 0).toDouble(),
                        trainingDays: u['trainingDays'] ?? 0,
                        questProgress: u['questProgress'],
                        currentEnemy: u['currentEnemy'],
                        friendRequests: List<String>.from(
                          u['friendRequests'] ?? [],
                        ),
                        friendRequestsSent: List<String>.from(
                          u['friendRequestsSent'] ?? [],
                        ),
                        friends: List<String>.from(u['friends'] ?? []),
                      );

                      // ★ 詳細カード表示用の isSelected を追加
                      final isSelected =
                          _showUserDetail && _selectedUserForDetail?.uid == uid;

                      return Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal:
                              MediaQuery.of(context).size.width * 0.0256,
                          vertical: 4,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: _buildFriendUserCard(
                                user: rankingUser,
                                rank: 0,
                                isSelected: isSelected,
                                itemKey: itemKey,
                                size: size,
                                onTap: () {
                                  // ★ 修正: 直接setStateせず、アニメーション関数を呼ぶ（検索結果と同じロジックにする）
                                  if (_showUserDetail &&
                                      _selectedUserForDetail?.uid == uid) {
                                    _closeUserDetail();
                                  } else {
                                    _selectUserWithAnimation(
                                      rankingUser,
                                      itemKey,
                                    );
                                  }
                                },
                                onFriendRequest: () async {
                                  await _sendFriendRequest(
                                    uid,
                                    rankingUser.nickname,
                                  );
                                },
                              ),
                            ),
                            SizedBox(
                              width: _clamp(size.width * 0.0769, 30, 60),
                              child: IconButton(
                                icon: Icon(
                                  Icons.close,
                                  color: Colors.grey[600],
                                  size: _clamp(size.width * 0.0513, 20, 30),
                                ),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                                onPressed: () async {
                                  _recentUids.remove(uid);
                                  if (_selectedUserForDetail?.uid == uid) {
                                    _selectedUserForDetail = null;
                                    _showUserDetail = false;
                                  }
                                  if (mounted) setState(() {});
                                  await _saveRecentUids();
                                },
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  // clamp関数（レスポンシブ対応）
  double _clamp(double min, double value, double max) {
    if (value < min) return min;
    if (value > max) return max;
    return value;
  }
}

class TimerPage extends StatefulWidget {
  final bool isGuestPreview;
  const TimerPage({super.key, this.isGuestPreview = false});

  @override
  State<TimerPage> createState() => _TimerPageState();
}

class _TimerPageState extends State<TimerPage> with TickerProviderStateMixin {
  bool _running = false;
  int _seconds = 0;
  Timer? _tick;
  bool _isReset = false; // ★追加: リセット状態を追跡
  bool _hasLoadedInitialTime = false; // ★追加: 初回読み込み済みフラグ

  // ★追加: ゲスト/本番でキーを分離する
  String get _prefKeyTime =>
      widget.isGuestPreview ? 'guest_exerciseTime' : 'exerciseTime';
  String get _prefKeyShouldShow => widget.isGuestPreview
      ? 'guest_shouldShowTimerSaveMessage'
      : 'shouldShowTimerSaveMessage';

  // 押し込みアニメ（左右ボタン）
  late final AnimationController _pressCtrlR = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  late final AnimationController _pressCtrlL = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );

  // “ケース内へ押し込む”距離（動的に変える）
  double _pressPxFor(double size) {
    // HTML側: r/200 * pressPx を参考に、4〜18にクランプ
    final px = (10 * (size / 200)).roundToDouble();
    return px.clamp(4, 18);
  }

  final _player = AudioPlayer();

  @override
  void initState() {
    super.initState();
    _player.setReleaseMode(ReleaseMode.stop);
    // ★追加: 初回起動時に保存時間を読み込む
    _loadSavedTimeOnInit();
  }

  // ★新規追加: 初回起動時に保存された時間を読み込む
  Future<void> _loadSavedTimeOnInit() async {
    if (_hasLoadedInitialTime) return;
    _hasLoadedInitialTime = true;

    final prefs = await SharedPreferences.getInstance();
    final savedTime = prefs.getString(_prefKeyTime);

    if (savedTime != null && savedTime != '00:00:00') {
      final parts = savedTime.split(':');
      if (parts.length == 3) {
        final hours = int.tryParse(parts[0]) ?? 0;
        final minutes = int.tryParse(parts[1]) ?? 0;
        final seconds = int.tryParse(parts[2]) ?? 0;

        setState(() {
          _seconds = hours * 3600 + minutes * 60 + seconds;
        });

        debugPrint('✅ タイマー初期値を復元: $_seconds秒');
      }
    }
  }

  @override
  void dispose() {
    // ★修正: 実際に時間を測定した場合のみ保存
    if (_seconds > 0 && !_isReset && _hasActuallyChanged()) {
      _saveExerciseTimeOnDispose();
    } else {
      // ★追加: 何もしていない場合は保存データをクリア
      _clearSavedTime();
    }
    _tick?.cancel();
    _pressCtrlR.dispose();
    _pressCtrlL.dispose();
    _player.dispose();
    super.dispose();
  }

  // ★新規追加: 実際に時間が変更されたかチェック
  bool _hasActuallyChanged() {
    // スタート/ストップボタンが押されたか、リセットされたかをチェック
    // ここでは簡易的に「初期値から変化したか」で判定
    return _seconds != 0 || _running;
  }

  // ★新規追加: 保存データをクリア
  Future<void> _clearSavedTime() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefKeyTime);
      await prefs.remove(_prefKeyShouldShow);
      debugPrint('✅ タイマー保存データをクリアしました');
    } catch (e) {
      debugPrint('❌ タイマーデータクリアエラー: $e');
    }
  }

  // ★ 新規追加：画面破棄時の保存処理
  Future<void> _saveExerciseTimeOnDispose() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefKeyTime, _buildHHMMSS(_seconds));
      await prefs.setBool(_prefKeyShouldShow, true);
      debugPrint('Timer saved: ${_buildHHMMSS(_seconds)}'); // ★ デバッグ用
    } catch (e) {
      debugPrint('Error saving timer: $e');
    }
  }

  Future<void> _playPress() async {
    try {
      await _player.stop();
      await _player.play(AssetSource('sounds/decision31.mp3'), volume: 0.95);
    } catch (_) {}
  }

  void _start() {
    if (_tick != null) return;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      setState(() => _seconds++);
    });
  }

  void _stop() {
    _tick?.cancel();
    _tick = null;
  }

  String _formatTime(int s) {
    final hrs = s ~/ 3600;
    final mins = (s % 3600) ~/ 60;
    final secs = s % 60;
    if (hrs > 0) {
      return '$hrs:${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
    }
    return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  String _buildHHMMSS(int s) {
    final hrs = s ~/ 3600;
    final mins = (s % 3600) ~/ 60;
    final secs = s % 60;
    return '${hrs.toString().padLeft(2, '0')}:${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  Future<void> _saveExerciseTimeIfNeeded() async {
    if (_seconds <= 0) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKeyTime, _buildHHMMSS(_seconds));
  }

  Future<void> _toggleStartStop() async {
    await _playPress();
    HapticFeedback.lightImpact();

    setState(() {
      _running = !_running;
      if (_running) {
        _isReset = false; // ★追加: 再開時はリセットフラグを解除
      }
    });

    if (_running) {
      _start();
    } else {
      _stop();
      await _saveExerciseTimeIfNeeded();
    }
  }

  Future<void> _reset() async {
    await _playPress();
    HapticFeedback.lightImpact();

    _stop();
    setState(() {
      _running = false;
      _seconds = 0;
      _isReset = true; // ★追加: リセットフラグを立てる
    });
    // ★追加: SharedPreferencesからも削除
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefKeyTime);
    await prefs.remove(_prefKeyShouldShow);
    debugPrint('✅ タイマーをリセットし、保存データを削除しました');
  }

  Future<void> _pressAnimate(AnimationController ctrl) async {
    ctrl.stop();
    ctrl.value = 0;
    await ctrl.forward();
    ctrl.reverse();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final watchOuter = size.width;
    final pad = watchOuter * (3.59 / 92.3);
    final caseSize = watchOuter - pad * 2;
    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Stack(
          // ★ Stack に変更
          children: [
            SizedBox(
              width: size.width,
              height: size.height,
              child: Center(
                child: SizedBox(
                  width: watchOuter,
                  height: watchOuter,
                  child: Padding(
                    padding: EdgeInsets.all(pad),
                    child: SizedBox(
                      width: caseSize,
                      height: caseSize,
                      child: _StopwatchWidget(
                        secondsText: _formatTime(_seconds),
                        onRightTap: () async {
                          await _pressAnimate(_pressCtrlR);
                          await _toggleStartStop();
                        },
                        onLeftTap: () async {
                          await _pressAnimate(_pressCtrlL);
                          await _reset();
                        },
                        pressAnimR: _pressCtrlR,
                        pressAnimL: _pressCtrlL,
                        pressPx: _pressPxFor(caseSize),
                        screenWidth: size.width,
                        watchOuter: watchOuter,
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // ★追加: ゲストプレビュー時のみ戻るボタンを表示
            if (widget.isGuestPreview)
              Positioned(
                top: 0,
                left: 0,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => Navigator.of(context).pop(),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    child: Icon(
                      Icons.arrow_back,
                      size: size.width * 0.07,
                      color: Colors.black87,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _StopwatchWidget extends StatelessWidget {
  const _StopwatchWidget({
    required this.secondsText,
    required this.onRightTap,
    required this.onLeftTap,
    required this.pressAnimR,
    required this.pressAnimL,
    required this.pressPx,
    required this.screenWidth,
    required this.watchOuter,
  });

  final String secondsText;
  final VoidCallback onRightTap;
  final VoidCallback onLeftTap;

  final AnimationController pressAnimR;
  final AnimationController pressAnimL;
  final double pressPx;
  final double screenWidth; // 追加
  final double watchOuter;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        const refCase = 360.0;
        const refBtnW = 110.0;
        const refBtnH = 56.0;
        const refRotateCorrectionDeg = 90.0;

        const angAdjRDeg = 9.0;
        const angAdjLDeg = -4.0;
        const extraRotRDeg = -7.0; // watchStartBtn の追加回転

        double degToRad(double d) => d * math.pi / 180.0;

        final s = c.maxWidth; // case の実寸（正方形）
        final glassInset = s * (9.69 / 92.3);
        final scaleFactor = s / refCase;

        // ボタンサイズ（HTMLのJSと同じ）
        final btnW = refBtnW * scaleFactor;
        final btnH = refBtnH * scaleFactor;

        final center = Offset(s / 2, s / 2);

        // SVG ring の半径：viewBox 200 で 半径 88 → 88/200 * s = 0.44s
        final ringRadius = s * (88.0 / 200.0); // = s * 0.44

        Offset calcButtonCenterAboveText({
          required double startDegFromTop,
          required double offsetDistance, // テキストからの距離
        }) {
          final centerAngle = degToRad(-90 + startDegFromTop);

          // テキストが描画されるリング上の位置
          final textX = center.dx + ringRadius * math.cos(centerAngle);
          final textY = center.dy + ringRadius * math.sin(centerAngle);

          // 法線方向（中心から外側への方向）
          var dx = textX - center.dx;
          var dy = textY - center.dy;
          final dist = math.sqrt(dx * dx + dy * dy);
          if (dist == 0) return center;

          var nx = dx / dist;
          var ny = dy / dist;

          // テキストの位置から外側（法線方向）にoffsetDistance分移動
          return Offset(
            textX + nx * offsetDistance,
            textY + ny * offsetDistance,
          );
        }

        // 使用例（ボタンをテキストから特定距離上に配置）
        final textToButtonDistance = btnH * 0.4; // 調整可能
        final pR = calcButtonCenterAboveText(
          startDegFromTop: 360 * 0.15,
          offsetDistance: textToButtonDistance,
        );
        final pL = calcButtonCenterAboveText(
          startDegFromTop: 360 * 0.85,
          offsetDistance: textToButtonDistance,
        );
        // 回転角（HTML: atan2(ry,rx)+90、右だけさらに -7）
        // ※ calcButtonCenter 内で回転後ベクトル(rx,ry)を作っているので、同じロジックをもう一回作るのが一番確実。
        //    ここでは “見た目を完全一致” させるため、回転も同じ計算を関数化して取るのがおすすめ。
        double calcRotationRad({
          required double pct,
          required double angleAdjustDeg,
          required double extraDeg,
        }) {
          // HTML JSと完全に同じロジック

          // 1) path上の基準角度
          final pathAngleDeg = -90 + (pct / 100) * 360;
          final pathAngleRad = degToRad(pathAngleDeg);

          // 2) angleAdjust を加算（方向ベクトル回転と同じ）
          final adjustedRad = pathAngleRad + degToRad(angleAdjustDeg);

          // 3) HTMLの「atan2(ry, rx) + ROTATE_CORRECTION」に相当
          //    adjustedRad がすでに方向を表しているので:
          final degResult =
              (adjustedRad * 180 / math.pi) + refRotateCorrectionDeg + extraDeg;

          return degToRad(degResult);
        }

        final rotR = calcRotationRad(
          pct: 14,
          angleAdjustDeg: angAdjRDeg,
          extraDeg: extraRotRDeg,
        );
        final rotL = calcRotationRad(
          pct: 86,
          angleAdjustDeg: angAdjLDeg,
          extraDeg: 0,
        );
        return Stack(
          clipBehavior: Clip.none,
          children: [
            // ---- 左ボタン（SPLIT/RESET）----
            Positioned(
              left: pL.dx - btnW / 2,
              top: pL.dy - btnH / 2,
              child: _WatchButton(
                width: btnW,
                height: btnH,
                rotation: rotL,
                pressCtrl: pressAnimL,
                pressPx: pressPx,
                onTap: onLeftTap,
              ),
            ),

            // ---- 右ボタン（START/STOP）----
            Positioned(
              left: pR.dx - btnW / 2,
              top: pR.dy - btnH / 2,
              child: _WatchButton(
                width: btnW,
                height: btnH,
                rotation: rotR,
                pressCtrl: pressAnimR,
                pressPx: pressPx,
                onTap: onRightTap,
              ),
            ),
            // ---- case（黒い円） ----
            Positioned.fill(
              child: ClipOval(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xFF0A0A0A), Color(0xFF030303)],
                    ),
                    boxShadow: const [
                      BoxShadow(blurRadius: 0), // ClipOval内なので影は別で付ける
                    ],
                  ),
                  child: Stack(
                    children: [
                      // 中央ハイライト
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: RadialGradient(
                              center: const Alignment(-0.4, -0.6),
                              radius: 1.2,
                              colors: [
                                const Color.fromRGBO(120, 120, 120, 0.65),
                                const Color.fromRGBO(40, 40, 40, 0.85),
                                const Color.fromRGBO(6, 6, 6, 1),
                              ],
                              stops: const [0.0, 0.35, 0.7],
                            ),
                          ),
                        ),
                      ),
                      // 上の薄い光沢
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                const Color.fromRGBO(255, 255, 255, 0.10),
                                const Color.fromRGBO(255, 255, 255, 0.02),
                                const Color.fromRGBO(0, 0, 0, 0.0),
                              ],
                              stops: const [0.0, 0.10, 0.30],
                            ),
                          ),
                        ),
                      ),
                      // 下の内側影
                      Positioned.fill(
                        child: DecoratedBox(
                          decoration: const BoxDecoration(
                            boxShadow: [
                              BoxShadow(
                                color: Color.fromRGBO(0, 0, 0, 0.70),
                                offset: Offset(0, 18),
                                blurRadius: 40,
                                spreadRadius: -20,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // 外周リム（HTMLの ::after 相当）
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.all(
                  s * (4 / 360),
                ), // HTMLの 4px 相当。基準case=360px
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: const Color.fromRGBO(255, 255, 255, 0.02),
                        width: s * (2 / 360), // 2px 相当
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // 王冠（case::before 相当）
            Positioned(
              top: -s * 0.0513, // -5.13% of case size
              left: s * 0.5 - (s * 0.2051) / 2, // 中央揃え
              child: Container(
                width: s * 0.2051, // 20.51% of case size
                height: s * 0.0613, // 5.13% of case size
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(s * 0.0205), // 2.05%
                  gradient: const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xFFE9E9E9), Color(0xFFBDBDBD)],
                  ),
                  border: Border.all(
                    color: const Color.fromRGBO(0, 0, 0, 0.25),
                    width: s * 0.0077, // 0.77%
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: const Color.fromRGBO(0, 0, 0, 0.2),
                      blurRadius: s * 0.0256, // 2.56%
                      offset: Offset(0, s * 0.0154), // y: 1.54%
                    ),
                  ],
                ),
              ),
            ),
            // 円弧テキスト（SVG textPath の代替）
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _ArcTextPainter(
                    radius: ringRadius,
                    rightText: 'START / STOP',
                    leftText: 'SPLIT / RESET',
                  ),
                ),
              ),
            ),

            // ---- display-screen（ガラス） ----
            Positioned.fill(
              child: Padding(
                padding: EdgeInsets.all(glassInset),
                child: ClipOval(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      // 背景ぼかし（backdrop-filter 相当）
                      BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 8, sigmaY: 8),
                        child: Container(
                          color: Colors.white.withValues(alpha: 0.01),
                        ),
                      ),
                      // ガラスの白グラデ
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Color.fromRGBO(255, 255, 255, 0.88),
                              Color.fromRGBO(255, 255, 255, 0.72),
                              Color.fromRGBO(255, 255, 255, 0.48),
                              Color.fromRGBO(255, 255, 255, 0.30),
                            ],
                            stops: [0, 0.18, 0.50, 1],
                          ),
                          border: Border.all(
                            color: const Color.fromRGBO(255, 255, 255, 0.6),
                            width: 1,
                          ),
                          boxShadow: const [
                            BoxShadow(
                              color: Color.fromRGBO(0, 0, 0, 0.55),
                              blurRadius: 22,
                              offset: Offset(0, 10),
                            ),
                          ],
                        ),
                      ),
                      // 内側リング（display-screen::before 相当）
                      Padding(
                        padding: const EdgeInsets.all(6),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            boxShadow: const [
                              BoxShadow(
                                color: Color.fromRGBO(255, 255, 255, 0.75),
                                blurRadius: 0,
                                offset: Offset(0, 1),
                              ),
                              BoxShadow(
                                color: Color.fromRGBO(0, 0, 0, 0.08),
                                blurRadius: 12,
                                offset: Offset(0, 6),
                              ),
                            ],
                          ),
                        ),
                      ),
                      // timeDisplay
                      Center(
                        child: Padding(
                          padding: const EdgeInsets.all(8),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              secondsText,
                              style: TextStyle(
                                fontSize: s * 0.22, // HTML: 21.79vw 相当
                                fontWeight: FontWeight.w700,
                                color: const Color(0xFF07221A),
                                height: 1,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                                shadows: const [
                                  Shadow(
                                    color: Color.fromRGBO(255, 255, 255, 0.12),
                                    offset: Offset(0, 1),
                                    blurRadius: 0,
                                  ),
                                  Shadow(
                                    color: Color.fromRGBO(0, 0, 0, 0.4),
                                    offset: Offset(0, 6),
                                    blurRadius: 18,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _WatchButton extends StatelessWidget {
  const _WatchButton({
    required this.width,
    required this.height,
    required this.rotation,
    required this.pressCtrl,
    required this.pressPx,
    required this.onTap,
  });

  final double width;
  final double height;
  final double rotation;
  final AnimationController pressCtrl;
  final double pressPx;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // 押し込み：pressCtrlが進むほど中心方向へ移動＋capが沈む
    final press = CurvedAnimation(parent: pressCtrl, curve: Curves.easeOut);

    return AnimatedBuilder(
      animation: press,
      builder: (context, _) {
        final t = press.value; // 0..1
        final shift = pressPx * t;

        return Transform.rotate(
          angle: rotation,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Transform.translate(
              offset: Offset(0, shift), // “ケース方向”の簡易押し込み（より正確には法線方向に寄せる）
              child: SizedBox(
                width: width,
                height: height,
                child: Center(
                  child: Container(
                    width: width,
                    height: height,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(width * 0.11),
                    ),
                    child: Center(
                      child: _ButtonCap(
                        pressT: t,
                        radius: width * 0.10,
                        fontSize: width * 0.11,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ButtonCap extends StatelessWidget {
  const _ButtonCap({
    required this.pressT,
    required this.radius,
    required this.fontSize,
  });

  final double pressT;
  final double radius;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    // HTML: cap gradient + border + shadow + pressでtransform/inner shadow
    final down = 4.0 * pressT;

    return Transform.translate(
      offset: Offset(0, down),
      child: Container(
        width: double.infinity,
        height: double.infinity,
        margin: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFFFF6B6B), Color(0xFFD93B3B)],
          ),
          border: Border.all(
            color: const Color.fromRGBO(0, 0, 0, 0.24),
            width: 2,
          ),
          boxShadow: [
            BoxShadow(
              color: const Color.fromRGBO(0, 0, 0, 0.2),
              blurRadius: 10,
              offset: const Offset(0, 6),
            ),
            BoxShadow(
              color: Color.fromRGBO(0, 0, 0, 0.12 + 0.26 * pressT),
              blurRadius: 0,
              offset: const Offset(0, -6),
              spreadRadius: -2,
            ),
          ],
        ),
        alignment: Alignment.center,
        child: Text(
          '',
          style: TextStyle(
            color: Colors.white,
            fontSize: fontSize,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _ArcTextPainter extends CustomPainter {
  _ArcTextPainter({
    required this.radius,
    required this.rightText,
    required this.leftText,
  });

  final double radius;
  final String rightText;
  final String leftText;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);

    // SVG(viewBox=200) の font-size: 9.5px 相当 → size.width * 0.045
    final fontSize = size.width * 0.045;

    // SVG側は letter spacing を強く付けていないので「控えめ」に。
    // 必要ならここだけ微調整（0.00〜0.25 * fontSize あたりで追い込み）
    final letterSpacingPx = fontSize * 0.06;

    final baseStyle = TextStyle(
      color: Colors.white,
      fontWeight: FontWeight.w700,
      fontSize: fontSize,
    );

    void drawArcTextCentered({
      required String text,
      required double startDegFromTop, // 上を0°として時計回り（SVGのstartOffset基準）
    }) {
      // SVG: startOffset の点が「文字列の中心」になる（text-anchor="middle"）
      final centerAngle = _deg(-90 + startDegFromTop); // 上起点に合わせる

      // 文字ごとの advance（幅）を測る
      final advances = <double>[];
      final painters = <TextPainter>[];

      for (int i = 0; i < text.length; i++) {
        final ch = text[i];
        final tp = TextPainter(
          text: TextSpan(text: ch, style: baseStyle),
          textDirection: TextDirection.ltr,
        )..layout();
        painters.add(tp);
        advances.add(tp.width);
      }

      // 全体の弧長（px） = Σ(width) + Σ(letterSpacing)
      final totalPx =
          advances.fold<double>(0, (a, b) => a + b) +
          letterSpacingPx * math.max(0, text.length - 1);

      // px → angle（ラジアン）に変換
      final totalAngle = totalPx / radius;

      // 先頭を「中心 - 半分」にずらす（SVGのtext-anchor=middleを再現）
      var angleCursor = centerAngle - totalAngle / 2;

      for (int i = 0; i < text.length; i++) {
        final tp = painters[i];
        final adv = advances[i];

        // この文字が占める角度（ラジアン）
        final advAngle = adv / radius;

        // 文字の中心位置へ（角度カーソル + 半分）
        final a = angleCursor + advAngle / 2;

        final x = center.dx + radius * math.cos(a);
        final y = center.dy + radius * math.sin(a);

        canvas.save();
        canvas.translate(x, y);

        // 接線方向へ回転（SVGのパスに沿う向き）
        canvas.rotate(a + _deg(90));

        // SVGは dominant-baseline: middle 相当 → 高さ中心に合わせる
        tp.paint(canvas, Offset(-tp.width / 2, -tp.height / 2));
        canvas.restore();

        // 次の文字へ（幅 + letterSpacing）
        angleCursor += advAngle + (letterSpacingPx / radius);
      }
    }

    // HTML: startOffset 14% / 86% と同じ
    drawArcTextCentered(text: rightText, startDegFromTop: 360 * 0.14);
    drawArcTextCentered(text: leftText, startDegFromTop: 360 * 0.86);
  }

  @override
  bool shouldRepaint(covariant _ArcTextPainter oldDelegate) {
    return oldDelegate.radius != radius ||
        oldDelegate.rightText != rightText ||
        oldDelegate.leftText != leftText;
  }
}

double _deg(double d) => d * 3.1415926535 / 180;

class UnlockCinematicOverlay extends StatefulWidget {
  final bool isActive;
  final VoidCallback? onTap;

  const UnlockCinematicOverlay({super.key, required this.isActive, this.onTap});

  @override
  State<UnlockCinematicOverlay> createState() => _UnlockCinematicOverlayState();
}

class _UnlockCinematicOverlayState extends State<UnlockCinematicOverlay>
    with SingleTickerProviderStateMixin {
  late AnimationController _fadeController;

  @override
  void initState() {
    super.initState();
    _fadeController = AnimationController(
      duration: const Duration(milliseconds: 260), // HTML版と同じ
      vsync: this,
    );
  }

  @override
  void didUpdateWidget(UnlockCinematicOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive != oldWidget.isActive) {
      if (widget.isActive) {
        _fadeController.forward();
      } else {
        _fadeController.reverse();
      }
    }
  }

  @override
  void dispose() {
    _fadeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _fadeController,
      builder: (context, child) {
        return Positioned.fill(
          child: AbsorbPointer(
            // ★ IgnorePointer から変更
            absorbing: widget.isActive, // ★ アクティブ時にタッチを吸収
            child: GestureDetector(
              onTap: () {}, // ★ タップしても何もしない
              child: Container(
                color: Colors.black.withValues(
                  alpha: 0.8 * _fadeController.value,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class EnhancedCinematicBurstPainter extends CustomPainter {
  final double progress;
  final int rayCount;
  final Color baseColor;

  EnhancedCinematicBurstPainter({
    required this.progress,
    this.rayCount = 24, // より多くの光線
    this.baseColor = Colors.amber,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);

    // 光線の描画
    for (int i = 0; i < rayCount; i++) {
      final angle = (2 * pi / rayCount) * i;
      final jitter = (Random(i).nextDouble() - 0.5) * 0.2;
      final actualAngle = angle + jitter;

      // 長さの計算（ランダムな遅延を含む）
      final maxLength = size.width * 1.2;
      final delay = Random(i).nextDouble() * 0.3;
      final delayedProgress = (progress - delay).clamp(0.0, 1.0);

      if (delayedProgress <= 0) continue;

      final length = maxLength * delayedProgress;

      // 透明度の計算（より鮮やかに）
      double opacity;
      if (delayedProgress < 0.4) {
        opacity = delayedProgress / 0.4; // フェードイン
      } else if (delayedProgress < 0.6) {
        opacity = 1.0; // ピーク
      } else {
        opacity = 1.0 - ((delayedProgress - 0.6) / 0.4); // フェードアウト
      }

      // グラデーション光線を描画
      final path = Path();
      path.moveTo(center.dx, center.dy);

      final endX = center.dx + cos(actualAngle) * length;
      final endY = center.dy + sin(actualAngle) * length;

      // 光線の幅（先端ほど細く）
      final baseWidth = 3 + Random(i).nextDouble() * 4;
      final gradient = RadialGradient(
        colors: [
          baseColor.withValues(alpha: opacity * 0.9),
          baseColor.withValues(alpha: opacity * 0.6),
          baseColor.withValues(alpha: 0),
        ],
        stops: const [0.0, 0.7, 1.0],
      );

      final paint = Paint()
        ..shader = gradient.createShader(
          Rect.fromCircle(center: center, radius: length),
        )
        ..strokeWidth = baseWidth * (1 - delayedProgress * 0.5)
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..maskFilter = MaskFilter.blur(
          BlurStyle.normal,
          4 + delayedProgress * 6,
        );

      canvas.drawLine(center, Offset(endX, endY), paint);
    }

    // 中心部の強いブルーム効果
    final bloomPaint = Paint()
      ..color = baseColor.withValues(alpha: 0.95 * (1 - progress))
      ..maskFilter = MaskFilter.blur(
        BlurStyle.normal,
        20 + (40 - 20) * progress,
      );

    final bloomRadius = size.width * (0.3 + (0.8 - 0.3) * progress);
    canvas.drawCircle(center, bloomRadius, bloomPaint);

    // 内側の輝き（パルス効果）
    if (progress < 0.7) {
      final innerGlow = Paint()
        ..color = Colors.white.withValues(alpha: 0.8 * (1 - progress / 0.7))
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 15);

      canvas.drawCircle(center, size.width * 0.25, innerGlow);
    }
  }

  @override
  bool shouldRepaint(EnhancedCinematicBurstPainter oldDelegate) {
    return oldDelegate.progress != progress;
  }
}

// ========================================
// 2. アイコン浮かび上がり効果付きバーストエフェクト
// ========================================
class IconRevealBurstEffect extends StatefulWidget {
  final Widget child;
  final bool isActive;
  final int rayCount;
  final Duration duration;

  const IconRevealBurstEffect({
    super.key,
    required this.child,
    required this.isActive,
    this.rayCount = 24,
    this.duration = const Duration(milliseconds: 2000),
  });

  @override
  State<IconRevealBurstEffect> createState() => _IconRevealBurstEffectState();
}

class _IconRevealBurstEffectState extends State<IconRevealBurstEffect>
    with TickerProviderStateMixin {
  late AnimationController _burstController;
  late AnimationController _scaleController;
  late Animation<double> _scaleAnimation;

  @override
  void initState() {
    super.initState();

    // バースト効果用
    _burstController = AnimationController(
      duration: widget.duration,
      vsync: this,
    );

    // スケール効果用（アイコンの浮かび上がり）
    _scaleController = AnimationController(
      duration: const Duration(milliseconds: 800),
      vsync: this,
    );

    _scaleAnimation = CurvedAnimation(
      parent: _scaleController,
      curve: Curves.elasticOut,
    );
  }

  @override
  void didUpdateWidget(IconRevealBurstEffect oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      _burstController.forward(from: 0);

      // バースト開始後、少し遅れてスケールアニメーション
      Future.delayed(const Duration(milliseconds: 400), () {
        if (mounted) _scaleController.forward(from: 0);
      });
    }
  }

  @override
  void dispose() {
    _burstController.dispose();
    _scaleController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.center,
      children: [
        // バースト効果
        if (widget.isActive)
          Positioned.fill(
            child: AnimatedBuilder(
              animation: _burstController,
              builder: (context, _) {
                return CustomPaint(
                  painter: EnhancedCinematicBurstPainter(
                    progress: _burstController.value,
                    rayCount: widget.rayCount,
                  ),
                );
              },
            ),
          ),

        // アイコン本体（浮かび上がり効果付き）
        AnimatedBuilder(
          animation: _scaleAnimation,
          builder: (context, child) {
            final scale = widget.isActive
                ? 1.0 + (_scaleAnimation.value * 0.15)
                : 1.0;

            return Transform.scale(scale: scale, child: widget.child);
          },
        ),
      ],
    );
  }
}

class ProfileSettingsPage extends StatefulWidget {
  final String? pendingIconUnlock; // ★追加

  const ProfileSettingsPage({
    super.key,
    this.pendingIconUnlock, // ★追加
  });

  @override
  State<ProfileSettingsPage> createState() => _ProfileSettingsPageState();
}

// ★★★ 修正：with の位置を修正 ★★★
class _ProfileSettingsPageState extends State<ProfileSettingsPage>
    with SingleTickerProviderStateMixin {
  AudioPool? _cursorPool; // ★追加

  // ★ 追加：メニュー表示直後のタップ無視フラグ
  bool _ignoreMenuTaps = false;

  // ★★★ 追加: UI操作音用のプレイヤー ★★★
  final AudioPlayer _uiSoundPlayer = AudioPlayer();

  // ★★★ 追加: パス正規化ヘルパー関数 ★★★
  String _normalizeIconPath(String? path) {
    if (path == null || path.isEmpty) {
      return 'assets/images/icon1.png'; // デフォルト
    }

    // 既にassetsで始まっている場合はそのまま返す
    if (path.startsWith('assets/')) {
      return path;
    }

    // imagesで始まっている場合はassetsを追加
    if (path.startsWith('images/')) {
      return 'assets/$path';
    }

    // icon数字のみの場合
    if (path.startsWith('icon')) {
      return 'assets/images/$path.png';
    }

    // その他の場合はデフォルト
    return 'assets/images/icon1.png';
  }

  final TextEditingController _nicknameController = TextEditingController();
  final TextEditingController _commentController = TextEditingController();

  // ★ uid変数を追加
  String? uid;

  Timer? _autoSaveTimer;
  Timer? _iconCheckTimer;

  // ★ アニメーション用のコントローラー
  AnimationController? _glowAnimationController;

  // ★ 追加：タッチブロック用のオーバーレイ
  OverlayEntry? _touchBlockOverlay;

  final ValueNotifier<String?> _glowingIconNotifier = ValueNotifier<String?>(
    null,
  );

  // ★★★ 修正：static const をクラスレベルに正しく配置 ★★★
  static const String ICON_LOCK_STATE_PREFIX = 'iconLockedState:';
  static const String PENDING_KEY = 'pendingIconUnlock';

  // ========== 開発者パネル用の追加変数（開発中に限り） ==========
  static const bool DEV_MODE = kDebugMode; // ✅ Debug時のみ自動的にtrue
  static const String DEV_ICON_LOCK_PREFIX = 'devIconLocked:';
  static const String DEV_PANEL_COLLAPSED_KEY = 'devLockPanelCollapsed';

  bool _devPanelCollapsed = false;
  bool _devPanelVisible = false;

  int? _cachedUserLevel;
  bool? _cachedAllQuestsCleared;

  // ★ 追加: 元の保存済み値を保持
  String _originalNickname = '';
  String _originalComment = '';
  double _originalWeight = 50.0;

  final LayerLink _iconMenuLink = LayerLink();
  OverlayEntry? _iconMenuEntry;
  bool _iconMenuOpen = false;

  String _userIconUrl = 'assets/images/icon1.png';
  String _nickname = '名無し';
  String _comment = '';
  double _weight = 50.0;
  bool _isWeightPickerOpen = false;

  // バリデーション状態
  bool _hasNicknameError = false;
  bool _hasCommentError = false;
  String _nicknameError = '';
  String _commentError = '';

  final FocusNode _commentFocusNode = FocusNode();

  // ★★★ 修正：初期化を追加 ★★★
  bool _pendingWeightSave = false;

  // ★★★ 修正：初期化を追加 ★★★
  final Object _iconMenuRegionId = Object();

  // ★★★ 修正：メソッドを正しく定義 ★★★
  OutlineInputBorder _border(Color color, {double width = 2.5}) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(25),
      borderSide: BorderSide(color: color, width: width),
    );
  }

  ScrollController? _iconMenuScrollController;

  // ★ 新規追加：画面全体をブロックするオーバーレイを表示
  void _showTouchBlockOverlay() {
    if (_touchBlockOverlay != null) {
      _hideTouchBlockOverlay();
    }

    debugPrint('[TouchBlock] Showing overlay...');

    _touchBlockOverlay = OverlayEntry(
      builder: (context) => Positioned.fill(
        // ★ Positioned.fillを直接使用
        child: AbsorbPointer(
          absorbing: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              debugPrint('[TouchBlock] Tap blocked');
            },
            child: Container(
              color: Colors.transparent,
              // ★ デバッグ用（確認後は削除）
              // color: Colors.red.withValues(alpha: 0.05),
            ),
          ),
        ),
      ),
    );

    // ★ rootOverlayを使用してFixedButtonsBarの上にも配置
    final overlay = Overlay.of(context, rootOverlay: true);
    overlay.insert(_touchBlockOverlay!);
    debugPrint('[TouchBlock] Overlay inserted on ROOT overlay');
  }

  // ★ 新規追加：ブロックオーバーレイを削除
  void _hideTouchBlockOverlay() {
    if (_touchBlockOverlay == null) return;

    debugPrint('[TouchBlock] Removing overlay...');

    try {
      _touchBlockOverlay!.remove();
      _touchBlockOverlay = null;
      debugPrint('[TouchBlock] Overlay removed');
    } catch (e) {
      debugPrint('[TouchBlock] Error removing overlay: $e');
      _touchBlockOverlay = null;
    }
  }

  @override
  void initState() {
    super.initState();

    _initCursorSoundPool();

    _iconMenuScrollController = ScrollController();
    _glowAnimationController = AnimationController(
      duration: const Duration(milliseconds: 1500),
      vsync: this,
    );

    _commentController.addListener(() {
      setState(() {});
    });

    _loadUserData();
    _loadCachedData();

    // ★★★ 修正：pendingIconUnlockがある場合は即座にオーバーレイを表示 ★★★
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final user = FirebaseAuth.instanceFor(
        app: Firebase.app('app'),
      ).currentUser;
      if (user != null) {
        final prefs = await SharedPreferences.getInstance();
        final pendingIcon = prefs.getString('pendingIconUnlock_${user.uid}');

        // ★ pendingIconUnlockがある場合は即座にタッチブロックを表示
        if (pendingIcon != null && mounted) {
          _showTouchBlockOverlay();
          debugPrint(
            '[ProfileSettings] Touch block shown immediately for: $pendingIcon',
          );
        }
      }

      // 引数でpendingが渡されている場合
      if (widget.pendingIconUnlock != null) {
        await Future.delayed(const Duration(milliseconds: 500));

        if (mounted) {
          await _playIconUnlockAnimationEnhanced(widget.pendingIconUnlock!);
        }
      } else {
        // 通常のpendingチェック
        await _checkPendingIconUnlock();

        if (mounted) {
          await Future.delayed(const Duration(milliseconds: 500));
          _checkIconLock();
        }
      }

      _iconCheckTimer = Timer.periodic(const Duration(seconds: 30), (_) {
        if (mounted) {
          _checkIconLock();
        }
      });
    });

    if (DEV_MODE) {
      _loadDevPanelState();
    }

    _checkRecheckFlag();
  }

  Future<void> _initCursorSoundPool() async {
    try {
      // IndexPageと同じ設定にする（maxPlayersは好みで 3〜6 くらい）
      _cursorPool = await AudioPool.createFromAsset(
        path: 'sounds/cursor12.mp3',
        maxPlayers: 4,
      );
    } catch (e) {
      debugPrint('Cursor pool init error: $e');
    }
  }

  Future<void> _checkRecheckFlag() async {
    final prefs = await SharedPreferences.getInstance();
    final needRecheck = prefs.getBool('needIconRecheck') ?? false;

    if (needRecheck) {
      await prefs.remove('needIconRecheck');
      if (mounted) {
        await _checkIconLock(); // 即座に再チェック
      }
    }
  }

  // ========== 開発パネル用ヘルパーメソッド ==========

  /// 開発パネルの折りたたみ状態を読み込み（開発中に限り）
  Future<void> _loadDevPanelState() async {
    if (!DEV_MODE) return;
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() {
        _devPanelCollapsed = prefs.getBool(DEV_PANEL_COLLAPSED_KEY) ?? false;
      });
    }
  }

  /// 開発用アイコンロック状態を取得（開発中に限り）
  Future<bool?> getDevIconLockState(String iconName) async {
    if (!DEV_MODE) return null;
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString('$DEV_ICON_LOCK_PREFIX$iconName');
    if (value == null) return null;
    return value == 'locked';
  }

  /// 開発用アイコンロック状態を設定（開発中に限り）
  Future<void> setDevIconLock(String iconName, bool locked) async {
    if (!DEV_MODE) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      '$DEV_ICON_LOCK_PREFIX$iconName',
      locked ? 'locked' : 'unlocked',
    );

    if (mounted) {
      setState(() {});
      // checkIconLockも再実行
      _checkIconLock();
    }
  }

  /// 特定アイコンの開発用ロックをクリア（開発中に限り）
  Future<void> clearDevIconLock(String iconName) async {
    if (!DEV_MODE) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$DEV_ICON_LOCK_PREFIX$iconName');

    if (mounted) {
      setState(() {});
      _checkIconLock();
    }
  }

  /// すべての開発用ロックをクリア（開発中に限り）
  Future<void> clearAllDevIconLocks() async {
    if (!DEV_MODE) return;
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs.getKeys();

    for (final key in keys) {
      if (key.startsWith(DEV_ICON_LOCK_PREFIX)) {
        await prefs.remove(key);
      }
    }

    if (mounted) {
      setState(() {});
      _checkIconLock();
    }
  }

  /// 解放フラグをリセット（開発中に限り）
  Future<void> resetIconUnlockShown(String iconName) async {
    if (!DEV_MODE) return;
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();

      // 1. iconUnlockShownフラグを削除
      await prefs.remove('iconUnlockShown:$uid:$iconName');

      // 2. unlockedIconsから削除
      final unlockedJson = prefs.getString('unlockedIcons') ?? '[]';
      final unlocked = List<String>.from(json.decode(unlockedJson));
      unlocked.remove(iconName);
      await prefs.setString('unlockedIcons', json.encode(unlocked));

      // 3. pendingIconUnlockをクリア（該当する場合）
      final pending = prefs.getString(PENDING_KEY);
      if (pending == iconName) {
        await prefs.remove(PENDING_KEY);
        await prefs.remove('pendingIconUnlock_${user.uid}');
      }

      // 4. ロック状態をリセット
      await prefs.setString('$ICON_LOCK_STATE_PREFIX$iconName', 'locked');

      if (mounted) {
        setState(() {});
        _checkIconLock();
        showTopPopup(context, '$iconName の解放フラグをリセットしました');
      }
    } catch (e) {
      debugPrint('Reset unlock shown failed: $e');
      if (mounted) {
        showTopPopup(context, 'リセットに失敗しました');
      }
    }
  }

  /// 今すぐ演出を実行（開発中に限り）
  Future<void> playIconUnlockNow(String iconName) async {
    if (!DEV_MODE) return;
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();

      // 開発用ロックを解除
      await prefs.setString('$DEV_ICON_LOCK_PREFIX$iconName', 'unlocked');

      // iconUnlockShownフラグを削除
      await prefs.remove('iconUnlockShown:$uid:$iconName');

      // ★★★ 追加: 強制実行フラグを設定 ★★★
      await prefs.setBool('forceUnlockAnimation', true);

      // pendingを設定
      await prefs.setString(PENDING_KEY, iconName);
      await prefs.setString('pendingIconUnlock_${user.uid}', iconName);
      await prefs.setInt(
        'iconUnlockTimestamp_${user.uid}',
        DateTime.now().millisecondsSinceEpoch,
      );

      if (mounted) {
        await _checkIconLock();
        await _checkPendingIconUnlock();

        // ★★★ 追加: 強制実行フラグをクリア ★★★
        await prefs.remove('forceUnlockAnimation');
      }
    } catch (e) {
      debugPrint('Play unlock animation failed: $e');
      if (mounted) {
        showTopPopup(context, '演出の実行に失敗しました');
      }
    }
  }

  // ========== 開発パネルUI ==========

  /// 開発パネルを表示/非表示（開発中に限り）
  void _toggleDevPanel() {
    if (!DEV_MODE) return;

    setState(() {
      _devPanelVisible = !_devPanelVisible;
    });
  }

  /// 開発パネルのウィジェットを構築（開発中に限り）
  Widget _buildDevPanel() {
    if (!DEV_MODE || !_devPanelVisible) return const SizedBox.shrink();

    // 対象アイコンのリスト
    final icons = [
      'icon3',
      'icon4',
      'icon5',
      'icon6',
      'icon7',
      'icon8',
      'icon9',
      'icon13',
    ];

    return Positioned(
      right: 12,
      bottom: 80, // FixedButtonsBarの上に表示
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.6,
          maxWidth: 280,
        ),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(12),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.3),
              blurRadius: 8,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // ヘッダー（クリックで折りたたみ）
            InkWell(
              onTap: () async {
                setState(() {
                  _devPanelCollapsed = !_devPanelCollapsed;
                });
                final prefs = await SharedPreferences.getInstance();
                await prefs.setBool(
                  DEV_PANEL_COLLAPSED_KEY,
                  _devPanelCollapsed,
                );
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: _devPanelCollapsed
                      ? Colors.white.withValues(alpha: 0.03)
                      : Colors.transparent,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(12),
                  ),
                ),
                child: Row(
                  children: [
                    const Text(
                      'DEV: Icon locks',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const Spacer(),
                    Icon(
                      _devPanelCollapsed
                          ? Icons.chevron_right
                          : Icons.expand_more,
                      color: Colors.white.withValues(alpha: 0.85),
                      size: 20,
                    ),
                  ],
                ),
              ),
            ),

            // コンテンツ（折りたたみ可能）
            if (!_devPanelCollapsed) ...[
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // アイコンごとのコントロール
                      ...icons.map((iconName) => _buildDevIconRow(iconName)),

                      const SizedBox(height: 12),

                      // Clear all ボタン
                      ElevatedButton(
                        onPressed: () async {
                          await clearAllDevIconLocks();
                          if (!mounted) return;
                          showTopPopup(context, 'すべての開発用ロックをクリアしました');
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.red.shade700,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                        ),
                        child: const Text('Clear all'),
                      ),

                      const SizedBox(height: 8),

                      // 閉じるボタン
                      TextButton(
                        onPressed: () =>
                            setState(() => _devPanelVisible = false),
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white70,
                        ),
                        child: const Text('閉じる'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 個別アイコンの操作行を構築（開発中に限り）
  Widget _buildDevIconRow(String iconName) {
    return FutureBuilder<bool?>(
      future: getDevIconLockState(iconName),
      builder: (context, snapshot) {
        final devLocked = snapshot.data;

        return Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // アイコン名
              Text(
                iconName,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  fontFamily: 'monospace',
                ),
              ),
              const SizedBox(height: 6),

              // ボタン群
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  // LOCK/UNLOCK トグルボタン
                  _buildDevButton(
                    label: devLocked == true ? 'UNLOCK' : 'LOCK',
                    color: devLocked == true ? Colors.green : Colors.orange,
                    onPressed: () async {
                      await setDevIconLock(iconName, !(devLocked == true));
                    },
                  ),

                  // 解放フラグリセットボタン
                  _buildDevButton(
                    label: 'リセット',
                    color: Colors.blue,
                    onPressed: () async {
                      // icon4の特別警告
                      if (iconName == 'icon4') {
                        final level = _getUserLevel();
                        if (level < 4) {
                          final confirm = await _showConfirmDialog(
                            '警告',
                            'レベル4未満の状態でリセットすると不整合が発生します。\nレベル4以上になってからリセットすることを推奨します。\n\nそれでもリセットしますか?',
                          );
                          if (confirm != true) return;
                        }
                      }

                      await resetIconUnlockShown(iconName);
                    },
                  ),

                  // 今すぐ演出ボタン
                  _buildDevButton(
                    label: '演出',
                    color: Colors.purple,
                    onPressed: () async {
                      await playIconUnlockNow(iconName);
                    },
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  /// 開発パネル用の小さなボタン（開発中に限り）
  Widget _buildDevButton({
    required String label,
    required Color color,
    required VoidCallback onPressed,
  }) {
    return SizedBox(
      height: 28,
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: color,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          minimumSize: const Size(0, 28),
          textStyle: const TextStyle(fontSize: 11),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
        child: Text(label),
      ),
    );
  }

  /// 確認ダイアログを表示（開発中に限り）
  Future<bool?> _showConfirmDialog(String title, String message) {
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('キャンセル'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  // ★★★ 新規追加：保留中のアイコン解放をチェック ★★★
  Future<void> _checkPendingIconUnlock() async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      final pendingIcon = prefs.getString('pendingIconUnlock_${user.uid}');

      if (pendingIcon == null) {
        _hideTouchBlockOverlay();
        return;
      }

      // ★ 既に演出済みチェック
      final alreadyShown =
          prefs.getBool('iconUnlockShown:$uid:$pendingIcon') ?? false;
      if (alreadyShown) {
        debugPrint(
          '[Icon Unlock] $pendingIcon already shown, clearing pending',
        );
        await _clearPendingIconUnlock();
        _hideTouchBlockOverlay();
        return;
      }

      // ★★★ 条件の再確認 ★★★
      final meetsCondition = await _checkIconAvailability(pendingIcon);
      if (!meetsCondition) {
        debugPrint(
          '[Icon Unlock] $pendingIcon no longer meets condition, clearing pending',
        );
        await _clearPendingIconUnlock();
        _hideTouchBlockOverlay();
        return;
      }

      // タイムスタンプチェック（5分以内）
      final timestamp = prefs.getInt('iconUnlockTimestamp_${user.uid}');
      if (timestamp != null) {
        final elapsed = DateTime.now().millisecondsSinceEpoch - timestamp;
        if (elapsed > 300000) {
          debugPrint('[Icon Unlock] Timestamp expired');
          await _clearPendingIconUnlock();
          _hideTouchBlockOverlay();
          return;
        }
      }

      // すべてのチェックをパス → 演出実行
      await _playIconUnlockAnimationEnhanced(pendingIcon);
      await _clearPendingIconUnlock();
    } catch (e) {
      debugPrint('[Icon Unlock] Error: $e');
      _hideTouchBlockOverlay();
      await _clearPendingIconUnlock();
    }
  }

  // ★★★ 新規追加：フレンド数条件を再確認するメソッド ★★★
  Future<bool> _recheckFriendCountCondition(String iconName) async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return false;

    try {
      // Firestoreから最新のフレンドリストを取得
      final doc = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).get();

      final data = doc.data();
      if (data == null) return false;

      final friendUids = List<String>.from(data['friends'] ?? []);

      // ★ 実際に存在するフレンドのみをカウント
      int actualFriendCount = 0;
      for (final friendUid in friendUids) {
        try {
          final friendDoc = await FirebaseFirestore.instanceFor(
            app: Firebase.app('app'),
          ).collection('users').doc(friendUid).get();

          if (friendDoc.exists) {
            actualFriendCount++;
          }
        } catch (e) {
          debugPrint('[Recheck] Friend existence check error: $e');
        }
      }

      // 必要なフレンド数を判定
      final requiredCount =
          {'icon3': 1, 'icon6': 20, 'icon7': 40, 'icon8': 60}[iconName] ?? 0;

      final meetsCondition = actualFriendCount >= requiredCount;

      debugPrint(
        '[Recheck] $iconName: actualFriendCount=$actualFriendCount, required=$requiredCount, meets=$meetsCondition',
      );

      return meetsCondition;
    } catch (e) {
      debugPrint('[Recheck] Error checking friend count for $iconName: $e');
      return false;
    }
  }

  // ★★★ 新規追加: アイコンメニューの準備を確実に待つ ★★★
  Future<void> _ensureIconMenuReady() async {
    debugPrint('[ensureIconMenuReady] Starting...');

    // メニューが閉じている場合は開く
    if (!_iconMenuOpen) {
      debugPrint('[ensureIconMenuReady] Opening menu...');
      _showIconMenu();

      // オーバーレイ挿入直後の待機
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;

      // 初期レンダリング完了を待つ
      await Future.delayed(const Duration(milliseconds: 300));
      if (!mounted) return;
    }

    // スクロールコントローラーの完全な準備を待つ
    int maxRetries = 30;
    int retryCount = 0;

    while (retryCount < maxRetries) {
      final hasController = _iconMenuScrollController != null;
      final hasClients = hasController && _iconMenuScrollController!.hasClients;
      final hasContent =
          hasClients &&
          _iconMenuScrollController!.position.hasContentDimensions;
      final hasPixels =
          hasClients && _iconMenuScrollController!.position.hasPixels;
      final hasValidExtent =
          hasContent &&
          _iconMenuScrollController!.position.maxScrollExtent >= 0;

      debugPrint(
        '[ensureIconMenuReady] Status: controller=$hasController, '
        'clients=$hasClients, content=$hasContent, pixels=$hasPixels, '
        'validExtent=$hasValidExtent (attempt ${retryCount + 1}/$maxRetries)',
      );

      if (hasController &&
          hasClients &&
          hasContent &&
          hasPixels &&
          hasValidExtent) {
        debugPrint('[ensureIconMenuReady] Controller ready!');

        // レイアウト完全確定を待つ（5フレーム分）
        for (int i = 0; i < 5; i++) {
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted) return;
        }

        // さらに待機
        await Future.delayed(const Duration(milliseconds: 500));
        if (!mounted) return;

        // 最終確認
        if (_iconMenuScrollController!.hasClients &&
            _iconMenuScrollController!.position.hasContentDimensions) {
          debugPrint(
            '[ensureIconMenuReady] Final check passed, ready to scroll',
          );
          return;
        }
      }

      await Future.delayed(const Duration(milliseconds: 200));
      retryCount++;

      if (!mounted) return;
    }

    debugPrint(
      '[ensureIconMenuReady] WARNING: Controller not ready after $maxRetries attempts',
    );
    throw Exception('Icon menu controller not ready');
  }

  // ★★★ 新規追加：フラグをクリア ★★★
  Future<void> _clearPendingIconUnlock() async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(PENDING_KEY); // 'pendingIconUnlock'
    await prefs.remove('pendingIconUnlock_${user.uid}');
    await prefs.remove('iconUnlockTimestamp_${user.uid}');
  }

  // ========================================
  // 3. 改善版アイコン解放演出メソッド
  // ========================================
  Future<void> _playIconUnlockAnimationEnhanced(String iconName) async {
    if (!mounted) return;
    if (_isUnlockAnimationPlaying.value) return;

    // ★★★ 演出直前の条件再確認 ★★★
    if (['icon3', 'icon6', 'icon7', 'icon8'].contains(iconName)) {
      final stillUnlocked = await _recheckFriendCountCondition(iconName);
      if (!mounted) return;
      if (!stillUnlocked) {
        debugPrint(
          '[Animation] Condition no longer met for $iconName, aborting',
        );
        _hideTouchBlockOverlay();
        // ★★★ 重要：条件を満たさない場合、演出済みフラグは設定しない ★★★
        return;
      }
    }

    // 他のアイコンの条件チェックも追加
    final meetsCondition = await _checkIconAvailability(iconName);
    if (!mounted) return;
    if (!meetsCondition) {
      debugPrint('[Animation] $iconName no longer meets条件, aborting');
      _hideTouchBlockOverlay();
      return;
    }

    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final alreadyShown =
        prefs.getBool('iconUnlockShown:$uid:$iconName') ?? false;

    if (alreadyShown) {
      debugPrint(
        '[playIconUnlockAnimationEnhanced] $iconName already shown, skipping animation',
      );
      _hideTouchBlockOverlay();
      return;
    }
    _isUnlockAnimationPlaying.value = true; // ★ .valueで設定
    // ★ オーバーレイが既に表示されていることを確認（念のため再表示）
    if (_touchBlockOverlay == null) {
      _showTouchBlockOverlay();
    }
    debugPrint('=== Enhanced Icon Unlock Animation Start: $iconName ===');

    try {
      // STEP 1: 暗転オーバーレイを表示（フェードイン）
      debugPrint('[Step 1] Showing cinematic overlay...');
      _cinematicOverlay = OverlayEntry(
        builder: (context) =>
            UnlockCinematicOverlay(isActive: true, onTap: () {}),
      );

      Overlay.of(context).insert(_cinematicOverlay!);
      await Future.delayed(const Duration(milliseconds: 400)); // 少し長めに
      if (!mounted) return;

      // STEP 2: アイコンメニューの準備
      debugPrint('[Step 2] Preparing icon menu...');
      try {
        await _ensureIconMenuReady();
        debugPrint('[Step 2] Icon menu ready');
      } catch (e) {
        debugPrint('[Step 2] ERROR: $e');
        _cinematicOverlay?.remove();
        _cinematicOverlay = null;
        _isUnlockAnimationPlaying.value = false;
        return;
      }

      await Future.delayed(const Duration(milliseconds: 300));
      if (!mounted) return;

      // STEP 3: 対象アイコンまでスクロール（より滑らかに）
      debugPrint('[Step 3] Scrolling to $iconName...');
      try {
        await _scrollToIconSmooth(iconName);
        debugPrint('[Step 3] Scroll complete');
      } catch (e) {
        debugPrint('[Step 3] WARNING: $e');
      }

      await Future.delayed(const Duration(milliseconds: 600)); // スクロール後の待機時間を延長
      if (!mounted) return;

      // STEP 4: 予備的なグロー開始（柔らかく）
      debugPrint('[Step 4] Starting pre-glow...');
      _glowingIconNotifier.value = iconName;
      _glowAnimationController?.repeat(reverse: true);

      await Future.delayed(const Duration(milliseconds: 500));
      if (!mounted) return;

      // STEP 5: メインのバースト効果（音と同時）
      debugPrint('[Step 5] Main burst effect...');
      // ★★★ 追加: バースト効果開始と同時にアイコンを解放 ★★★
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('$ICON_LOCK_STATE_PREFIX$iconName', 'unlocked');
      debugPrint('[Step 5] Icon unlocked: $iconName');

      if (mounted) setState(() {});
      try {
        await _unlockSoundPlayer.play(AssetSource('sounds/ひらめく2.mp3'));
      } catch (e) {
        debugPrint('[Step 5] Sound error: $e');
      }

      // バースト効果の持続時間
      await Future.delayed(const Duration(milliseconds: 2000));
      if (!mounted) return;

      // STEP 6: グロー演出を徐々に停止
      debugPrint('[Step 6] Fading out glow...');
      _glowAnimationController?.stop();
      await Future.delayed(const Duration(milliseconds: 300));
      if (!mounted) return;

      _glowAnimationController?.reset();
      _glowingIconNotifier.value = null;

      await Future.delayed(const Duration(milliseconds: 400));
      if (!mounted) return;

      // STEP 7: オーバーレイをフェードアウト
      debugPrint('[Step 7] Removing overlay...');
      _cinematicOverlay?.remove();
      _cinematicOverlay = null;

      await Future.delayed(const Duration(milliseconds: 300));
      if (!mounted) return;

      // STEP 8: メニューを閉じる
      if (_iconMenuOpen) {
        _hideIconMenu();
        await Future.delayed(const Duration(milliseconds: 200));
      }
      if (!mounted) return;

      // STEP 9: 解放アナウンス
      debugPrint('[Step 9] Showing announcement...');
      await _showPostCinematicAnnouncement(iconName);
      debugPrint('=== Enhanced Icon Unlock Animation Complete ===');
    } catch (e, stackTrace) {
      debugPrint('=== ERROR: $e ===');
      debugPrint('Stack: $stackTrace');
    } finally {
      _isUnlockAnimationPlaying.value = false;
      _cinematicOverlay?.remove();
      _cinematicOverlay = null;

      // ★ 追加：演出終了後にタッチブロックを削除
      _hideTouchBlockOverlay();

      final prefs = await SharedPreferences.getInstance();

      // ★★★ 確実に保存（既にあるコード）★★★
      await prefs.setBool('iconUnlockShown:$uid:$iconName', true);

      final unlockedJson = prefs.getString('unlockedIcons') ?? '[]';
      final unlocked = List<String>.from(json.decode(unlockedJson));

      if (!unlocked.contains(iconName)) {
        unlocked.add(iconName);
        await prefs.setString('unlockedIcons', json.encode(unlocked));
        debugPrint('Added $iconName to unlockedIcons list');
      }

      if (mounted) {
        setState(() {});
      }
    }
  }

  // ========================================
  // 4. より滑らかなスクロール
  // ========================================
  Future<void> _scrollToIconSmooth(String iconName) async {
    if (_iconMenuScrollController == null ||
        !_iconMenuScrollController!.hasClients) {
      throw Exception('Scroll controller not ready');
    }

    final icons = List.generate(
      13,
      (i) => i + 1,
    ).where((n) => n != 10 && n != 11 && n != 12).toList();

    final iconNumber = int.tryParse(iconName.replaceAll('icon', ''));
    if (iconNumber == null) throw Exception('Invalid icon name');

    final index = icons.indexOf(iconNumber);
    if (index == -1) throw Exception('Icon not found');

    const iconWidth = 72.0;
    const padding = 6.0;
    final itemWidth = iconWidth + (padding * 2);
    final screenWidth = MediaQuery.of(context).size.width;
    final offset = (index * itemWidth) - (screenWidth / 2) + (iconWidth / 2);

    final maxExtent = _iconMenuScrollController!.position.maxScrollExtent;
    final targetOffset = offset.clamp(0.0, maxExtent);

    debugPrint('[Smooth Scroll] Target: $targetOffset');

    // より滑らかで長いアニメーション
    await _iconMenuScrollController!.animateTo(
      targetOffset,
      duration: const Duration(milliseconds: 1200),
      curve: Curves.easeInOutCubic,
    );

    await Future.delayed(const Duration(milliseconds: 200));
  }

  int _calculateLevel(double totalCalories) {
    final effectiveCalories = totalCalories < 0 ? 0.0 : totalCalories;

    const levelThresholds = [
      0,
      500,
      1500,
      3000,
      5000,
      7500,
      10000,
      15000,
      20000,
      30000,
    ];

    int level = 1;
    for (int i = 0; i < levelThresholds.length; i++) {
      if (effectiveCalories >= levelThresholds[i]) {
        level = i + 1;
      } else {
        break;
      }
    }

    return level;
  }

  // アイコンの解放条件をチェック
  Future<bool> _checkIconAvailability(String iconName) async {
    final prefs = await SharedPreferences.getInstance();
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return false;

    // ★★★ フレンド数依存アイコンの動的チェック ★★★
    if (['icon3', 'icon6', 'icon7', 'icon8'].contains(iconName)) {
      try {
        final doc = await FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(user.uid).get();

        final data = doc.data();
        if (data == null) return false;

        final friends = (data['friends'] as List<dynamic>?) ?? [];
        final currentFriendCount = friends.length;

        final requiredCount =
            {'icon3': 1, 'icon6': 20, 'icon7': 40, 'icon8': 60}[iconName] ?? 0;

        return currentFriendCount >= requiredCount;
      } catch (e) {
        debugPrint('Friend count check error for $iconName: $e');
        return false;
      }
    }

    // レベル依存のアイコン（既存のコード）
    if (iconName == 'icon4' || iconName == 'icon9') {
      final user = FirebaseAuth.instanceFor(
        app: Firebase.app('app'),
      ).currentUser;
      if (user == null) return false;

      try {
        final doc = await FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(user.uid).get();

        final data = doc.data();
        if (data == null) return false;

        final level = data['level'] as int? ?? 1;
        final totalCalories = (data['totalCalories'] ?? 0).toDouble();
        final actualLevel = level > 0 ? level : _calculateLevel(totalCalories);

        final requiredLevel = iconName == 'icon4' ? 4 : 10;
        final meetsRequirement = actualLevel >= requiredLevel;

        return meetsRequirement;
      } catch (e) {
        debugPrint('Level check error for $iconName: $e');
        return false;
      }
    }

    // ★★★ 演出中の場合は特別処理（既存のコード） ★★★
    final pendingIcon = prefs.getString('pendingIconUnlock_${user.uid}');

    if (pendingIcon == iconName) {
      if (kDebugMode)
        debugPrint(
          '[Icon Check] $iconName is pending unlock, checking conditions only',
        );

      switch (iconName) {
        case 'icon13':
          try {
            final doc = await FirebaseFirestore.instanceFor(
              app: Firebase.app('app'),
            ).collection('users').doc(user.uid).get();

            final data = doc.data();
            if (data == null) return false;

            for (int i = 1; i <= 6; i++) {
              final cleared = data['quest${i}Cleared'] ?? false;
              if (!cleared) return false;
            }

            return true;
          } catch (e) {
            debugPrint('Quest check error: $e');
            return false;
          }
        default:
          break;
      }
    }

    // ★ 通常処理: unlockedIconsをチェック
    final unlockedJson = prefs.getString('unlockedIcons') ?? '[]';
    final unlocked = List<String>.from(json.decode(unlockedJson));
    if (unlocked.contains(iconName)) {
      return true;
    }

    // 開発用ロック状態のチェック
    final devLocked = prefs.getBool('devIconLocked:$iconName');
    if (devLocked == true) return false;
    if (devLocked == false) return true;

    // 既存の条件チェック
    switch (iconName) {
      case 'icon1':
      case 'icon2':
        return true;

      case 'icon3':
        return await _checkFriendCount(1);

      case 'icon4':
      case 'icon9':
        // ★ ここには到達しない（上で処理済み）
        return false;

      case 'icon5':
        final quest4Cleared = prefs.getBool('quest4Cleared') ?? false;
        if (quest4Cleared) return true;

        final progressJson = prefs.getString('questProgress_$uid');
        if (progressJson != null) {
          try {
            final progress = json.decode(progressJson) as Map<String, dynamic>;
            if (progress['4'] == true) return true;
          } catch (e) {
            debugPrint('Quest progress parse error: $e');
          }
        }

        try {
          final user = FirebaseAuth.instanceFor(
            app: Firebase.app('app'),
          ).currentUser;
          if (user != null) {
            final doc = await FirebaseFirestore.instanceFor(
              app: Firebase.app('app'),
            ).collection('users').doc(user.uid).get();

            final quest4ClearedFirestore =
                doc.data()?['quest4Cleared'] ?? false;
            if (quest4ClearedFirestore) {
              await prefs.setBool('quest4Cleared', true);
              return true;
            }
          }
        } catch (e) {
          debugPrint('Firestore check error: $e');
        }

        return false;

      case 'icon6':
        return await _checkFriendCount(20);

      case 'icon7':
        return await _checkFriendCount(40);

      case 'icon8':
        return await _checkFriendCount(60);

      case 'icon13':
        return _areAllQuestsCleared();

      default:
        return false;
    }
  }

  // フレンド数をチェック
  Future<bool> _checkFriendCount(int requiredCount) async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return false;

    try {
      final doc = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).get();

      final friendUids = List<String>.from(doc.data()?['friends'] ?? []);

      // ★ 実際に存在するフレンドのみをカウント
      int actualFriendCount = 0;
      for (final friendUid in friendUids) {
        try {
          final friendDoc = await FirebaseFirestore.instanceFor(
            app: Firebase.app('app'),
          ).collection('users').doc(friendUid).get();
          if (friendDoc.exists) {
            actualFriendCount++;
          }
        } catch (e) {
          debugPrint('Friend existence check error: $e');
        }
      }

      return actualFriendCount >= requiredCount;
    } catch (e) {
      debugPrint('Friend count check error: $e');
      return false;
    }
  }

  // ユーザーレベルを取得（同期版）
  int _getUserLevel() {
    return _cachedUserLevel ?? 1;
  }

  // 全クエストクリア判定
  bool _areAllQuestsCleared() {
    return _cachedAllQuestsCleared ?? false;
  }

  Future<void> _loadCachedData() async {
    final prefs = await SharedPreferences.getInstance();

    if (mounted) {
      setState(() {
        _cachedUserLevel = prefs.getInt('userLevel') ?? 1;
        _cachedAllQuestsCleared =
            prefs.getBool('allQuestsCleared') == true ||
            prefs.getString('questCompleteStatus') == '完全制覇' ||
            prefs.getBool('icon13Unlocked') == true;
      });
    }
  }

  @override
  void dispose() {
    _iconMenuScrollController?.dispose();
    _glowAnimationController?.dispose();
    _glowingIconNotifier.dispose();
    _commentFocusNode.dispose();
    _autoSaveTimer?.cancel();
    _iconCheckTimer?.cancel(); // ★ 追加: 定期チェックタイマーをキャンセル
    _nicknameController.dispose();
    _commentController.dispose();
    // ★★★ 追加: プレイヤーの破棄 ★★★
    _uiSoundPlayer.dispose();
    // ★ 追加：タッチブロックオーバーレイを削除
    _hideTouchBlockOverlay();
    _cursorPool?.dispose();
    _isUnlockAnimationPlaying.dispose();
    super.dispose();
  }

  // ★★★ 追加: カーソル音を再生するメソッド ★★★
  void _playCursorSound() {
    try {
      _cursorPool?.start(); // ★ロード済みを鳴らすだけなので滑らか
    } catch (e) {
      debugPrint('Cursor pool play error: $e');
    }
  }

  /// 5秒後に自動保存をスケジュール
  void _scheduleAutoSave() {
    // 既存のタイマーをキャンセル
    _autoSaveTimer?.cancel();

    // 体重ピッカーが開いている場合は自動保存しない
    if (_isWeightPickerOpen) return;

    // 有効な変更がない場合は自動保存しない
    if (!_hasValidChanges()) return;

    // 5秒後に自動保存を実行
    _autoSaveTimer = Timer(const Duration(seconds: 5), () {
      _saveChanges();
    });
  }

  /// 即座に保存を実行（外部クリック時）
  void _saveImmediately() {
    // タイマーをキャンセル
    _autoSaveTimer?.cancel();

    // 体重ピッカーが閉じていて、有効な変更がある場合のみ保存
    if (!_isWeightPickerOpen && _hasValidChanges()) {
      _saveChanges();
    }
  }

  // アイコンのロック状態をチェックして更新
  Future<void> _checkIconLock() async {
    final prefs = await SharedPreferences.getInstance();
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    // チェック対象のアイコンリスト
    final iconsToCheck = [
      'icon3',
      'icon4',
      'icon5',
      'icon6',
      'icon7',
      'icon8',
      'icon9',
      'icon13',
    ];

    for (final iconName in iconsToCheck) {
      // ★ 既に演出済みかチェック
      final alreadyShown =
          prefs.getBool('iconUnlockShown:$uid:$iconName') ?? false;
      if (alreadyShown) {
        // 演出済みの場合は、ロック状態のみ更新
        final isUnlocked = await _checkIconAvailability(iconName);
        if (isUnlocked) {
          await prefs.setString('$ICON_LOCK_STATE_PREFIX$iconName', 'unlocked');
        }
        continue;
      }

      // ★ 未演出の場合、条件チェック
      final isUnlockedNow = await _checkIconAvailability(iconName);
      await _maybeTriggerUnlock(iconName, isUnlockedNow);
    }

    if (mounted) {
      setState(() {});
    }
  }

  // アイコン解放のトリガー
  Future<void> _maybeTriggerUnlock(String iconName, bool isUnlockedNow) async {
    final prefs = await SharedPreferences.getInstance();

    // ★ 最優先チェック：既に演出済みかどうか
    final alreadyShown =
        prefs.getBool('iconUnlockShown:$uid:$iconName') ?? false;
    if (alreadyShown) {
      // 演出済みの場合はロック状態のみ更新
      if (isUnlockedNow) {
        await prefs.setString('$ICON_LOCK_STATE_PREFIX$iconName', 'unlocked');
      }
      return;
    }

    // ★ pendingチェック（重複演出防止）
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user != null) {
      final pendingIcon = prefs.getString('pendingIconUnlock_${user.uid}');
      if (pendingIcon == iconName) {
        debugPrint('$iconName is pending unlock, skipping duplicate animation');
        return;
      }
    }

    final lockKey = '$ICON_LOCK_STATE_PREFIX$iconName';
    final prevState = prefs.getString(lockKey);

    // ★★★ 修正：条件を満たしている場合のみ処理 ★★★
    if (isUnlockedNow) {
      // ロック状態を更新
      await prefs.setString(lockKey, 'unlocked');

      // ★ 前回の状態が locked または null（初回）の場合のみ演出
      final becameUnlocked = (prevState == 'locked' || prevState == null);

      if (becameUnlocked) {
        debugPrint('$iconName が新規解放されました。演出を準備します。');

        // pendingをセット
        await prefs.setString(PENDING_KEY, iconName);
        debugPrint('Set pending: $iconName');

        // 解放演出を実行
        if (mounted) {
          await _showUnlockAnimation(iconName);
        }
      }
    } else {
      // 条件を満たしていない場合はlocked状態に
      await prefs.setString(lockKey, 'locked');
    }
  }

  OverlayEntry? _cinematicOverlay;
  final ValueNotifier<bool> _isUnlockAnimationPlaying = ValueNotifier<bool>(
    false,
  ); // ★ 修正
  final AudioPlayer _unlockSoundPlayer = AudioPlayer();

  Future<void> _showUnlockAnimation(String iconName) async {
    if (!mounted) return;
    if (_isUnlockAnimationPlaying.value) return;

    // ★★★ 追加：既に表示済みかチェック ★★★
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final alreadyShown =
        prefs.getBool('iconUnlockShown:$uid:$iconName') ?? false;

    if (alreadyShown) {
      debugPrint(
        '[showUnlockAnimation] $iconName already shown, skipping animation',
      );
      return;
    }

    _isUnlockAnimationPlaying.value = true;
    // ★ 追加：タッチブロックを表示
    _showTouchBlockOverlay();
    debugPrint('=== Icon Unlock Animation Start: $iconName ===');

    try {
      // STEP 1: 暗転オーバーレイを表示
      debugPrint('[Step 1] Showing cinematic overlay...');
      _cinematicOverlay = OverlayEntry(
        builder: (context) =>
            UnlockCinematicOverlay(isActive: true, onTap: () {}),
      );

      Overlay.of(context).insert(_cinematicOverlay!);
      await Future.delayed(const Duration(milliseconds: 260));
      if (!mounted) return;
      debugPrint('[Step 1] Overlay fade-in complete');

      // STEP 2: アイコンメニューの準備
      debugPrint('[Step 2] Preparing icon menu...');
      try {
        await _ensureIconMenuReady();
        debugPrint('[Step 2] Icon menu ready');
      } catch (e) {
        debugPrint('[Step 2] ERROR: Menu preparation failed: $e');
        _cinematicOverlay?.remove();
        _cinematicOverlay = null;
        _isUnlockAnimationPlaying.value = false;
        await Future.delayed(const Duration(milliseconds: 500));
        if (mounted) {
          await _showPostCinematicAnnouncement(iconName);
        }
        return;
      }

      await Future.delayed(const Duration(milliseconds: 180));
      if (!mounted) return;

      // STEP 3: 対象アイコンまでスクロール
      debugPrint('[Step 3] Scrolling to $iconName...');
      try {
        await _scrollToIcon(iconName);
        debugPrint('[Step 3] Scroll complete');
      } catch (e) {
        debugPrint('[Step 3] WARNING: Scroll failed: $e');
      }

      await Future.delayed(const Duration(milliseconds: 1000));
      if (!mounted) return;

      // STEP 4: グロー演出開始
      debugPrint('[Step 4] Starting glow animation...');
      _glowingIconNotifier.value = iconName;
      await Future.delayed(const Duration(milliseconds: 100));
      if (!mounted) return;

      // ★★★ 追加: ここでアイコンを解放する ★★★
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('$ICON_LOCK_STATE_PREFIX$iconName', 'unlocked');
      debugPrint('[Step 4] Icon unlocked: $iconName');

      // UIを更新してアイコンメニューに反映
      if (mounted) setState(() {});

      // 少し待機してから音を再生（視覚的変化と同期）
      await Future.delayed(const Duration(milliseconds: 200));
      if (!mounted) return;

      try {
        await _unlockSoundPlayer.play(AssetSource('sounds/ひらめく2.mp3'));
        debugPrint('[Step 4] Sound played');
      } catch (e) {
        debugPrint('[Step 4] WARNING: Sound play failed: $e');
      }

      _glowAnimationController?.repeat(reverse: true);

      // STEP 5: バースト効果
      debugPrint('[Step 5] Burst effect running...');
      await Future.delayed(const Duration(milliseconds: 1500));
      if (!mounted) return;
      debugPrint('[Step 5] Burst effect complete');

      // STEP 6: グロー演出を停止
      debugPrint('[Step 6] Stopping glow...');
      _glowAnimationController?.stop();
      _glowAnimationController?.reset();
      _glowingIconNotifier.value = null;

      await Future.delayed(const Duration(milliseconds: 300));
      if (!mounted) return;
      debugPrint('[Step 6] Glow stopped');

      // STEP 7: アイコンメニューを閉じる
      debugPrint('[Step 7] Closing icon menu...');
      if (_iconMenuOpen) {
        _hideIconMenu();
        await Future.delayed(const Duration(milliseconds: 200));
      }
      if (!mounted) return;
      debugPrint('[Step 7] Menu closed');

      // ★★★ 追加：ダイアログ表示前にオーバーレイを削除 ★★★
      debugPrint('[Step 7.5] Removing cinematic overlay...');
      _cinematicOverlay?.remove();
      _cinematicOverlay = null;
      await Future.delayed(const Duration(milliseconds: 100));
      if (!mounted) return;
      debugPrint('[Step 7.5] Overlay removed');

      // STEP 8: 解放アナウンスダイアログを表示
      debugPrint('[Step 8] Showing announcement...');
      await _showPostCinematicAnnouncement(iconName);
      debugPrint('=== Icon Unlock Animation Complete: $iconName ===');
    } catch (e, stackTrace) {
      debugPrint('=== FATAL ERROR in unlock animation: $e ===');
      debugPrint('Stack trace: $stackTrace');
    } finally {
      _isUnlockAnimationPlaying.value = false;
      _cinematicOverlay?.remove();
      _cinematicOverlay = null;

      // ★ 追加：タッチブロックを削除
      _hideTouchBlockOverlay();

      final prefs = await SharedPreferences.getInstance();

      // ★★★ 確実に保存（既にあるコード）★★★
      await prefs.setBool('iconUnlockShown:$uid:$iconName', true);

      final unlockedJson = prefs.getString('unlockedIcons') ?? '[]';
      final unlocked = List<String>.from(json.decode(unlockedJson));

      if (!unlocked.contains(iconName)) {
        unlocked.add(iconName);
        await prefs.setString('unlockedIcons', json.encode(unlocked));
        debugPrint('Added $iconName to unlockedIcons list');
      }

      if (mounted) {
        setState(() {});
      }
    }
  }

  Widget _buildIconMenuContentEnhanced() {
    final icons = List.generate(
      13,
      (i) => i + 1,
    ).where((n) => n != 10 && n != 11 && n != 12).toList();

    return ValueListenableBuilder<String?>(
      valueListenable: _glowingIconNotifier,
      builder: (context, glowingIconName, _) {
        return SingleChildScrollView(
          controller: _iconMenuScrollController,
          scrollDirection: Axis.horizontal,
          child: Row(
            children: icons.map((n) {
              // ✅ すでに正しい形式
              final iconPath = 'assets/images/icon$n.png';
              final iconName = 'icon$n';
              final selected =
                  (_userIconUrl == _normalizeIconPath(iconPath)); // ★★★ 修正 ★★★

              return FutureBuilder<bool>(
                future: _checkIconAvailability(iconName),
                builder: (context, snapshot) {
                  final locked = !(snapshot.data ?? false);
                  final isGlowing = glowingIconName == iconName;

                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: GestureDetector(
                      onTap: () async {
                        if (locked) {
                          showTopPopup(context, _unlockMessage(iconName));
                          return;
                        }

                        setState(() => _userIconUrl = iconPath);
                        _hideIconMenu();

                        final user = FirebaseAuth.instanceFor(
                          app: Firebase.app('app'),
                        ).currentUser;
                        if (user != null) {
                          // ✅ Firestoreには完全パスを保存
                          await FirebaseFirestore.instanceFor(
                            app: Firebase.app('app'),
                          ).collection('users').doc(user.uid).update({
                            'iconURL': iconPath,
                          });
                        }
                      },
                      child: AnimatedBuilder(
                        animation: _glowAnimationController!,
                        builder: (context, child) {
                          final glowIntensity = isGlowing
                              ? _glowAnimationController!.value
                              : 0.0;

                          return IconRevealBurstEffect(
                            isActive: isGlowing,
                            rayCount: 24,
                            duration: const Duration(milliseconds: 2000),
                            child: Container(
                              width: 72,
                              height: 72,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: selected
                                      ? Colors.black
                                      : Colors.grey.shade300,
                                  width: selected ? 3 : 2,
                                ),
                                boxShadow: isGlowing
                                    ? [
                                        BoxShadow(
                                          color: Colors.amber.withValues(
                                            alpha: 0.8 * glowIntensity,
                                          ),
                                          blurRadius: 15 + (35 * glowIntensity),
                                          spreadRadius: 3 + (8 * glowIntensity),
                                        ),
                                        BoxShadow(
                                          color: Colors.white.withValues(
                                            alpha: 0.6 * glowIntensity,
                                          ),
                                          blurRadius: 8 + (15 * glowIntensity),
                                          spreadRadius: 1 + (4 * glowIntensity),
                                        ),
                                      ]
                                    : null,
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Opacity(
                                opacity: locked ? 0.5 : 1,
                                child: Image.asset(
                                  iconPath,
                                  fit: BoxFit.cover,
                                  // ★★★ 追加: エラーハンドリング ★★★
                                  errorBuilder: (context, error, stackTrace) {
                                    debugPrint(
                                      'Menu icon load error: $error for $iconPath',
                                    );
                                    return Container(
                                      color: Colors.grey.shade300,
                                      child: const Icon(Icons.broken_image),
                                    );
                                  },
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  );
                },
              );
            }).toList(),
          ),
        );
      },
    );
  }

  Future<void> _showPostCinematicAnnouncement(String iconName) async {
    if (!mounted) return;

    debugPrint('[Announcement] Waiting 2 seconds before showing dialog...');
    await Future.delayed(const Duration(milliseconds: 2000));

    if (!mounted) return;

    debugPrint('[Announcement] Showing dialog for $iconName');

    final w = MediaQuery.of(context).size.width;

    Timer? autoCloseTimer;
    bool dialogClosed = false;

    showDialog(
      context: context,
      barrierDismissible: true,
      barrierColor: Colors.black87,
      builder: (dialogContext) => Dialog(
        backgroundColor: Colors.transparent,
        child: Container(
          constraints: BoxConstraints(maxWidth: _clamp(250, w * 0.8, 300)),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image.asset(
                _normalizeIconPath(iconName), // ★ 修正: .pngを削除
                width: 100,
                height: 100,
                errorBuilder: (context, error, stackTrace) {
                  debugPrint('Announcement icon error: $error');
                  return Container(
                    width: 100,
                    height: 100,
                    color: Colors.grey.shade300,
                    child: const Icon(Icons.celebration, size: 50),
                  );
                },
              ),
              const SizedBox(height: 16),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  '新しいアイコンが解放されました！',
                  style: TextStyle(
                    fontSize: _clamp(14, w * 0.045, 18),
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    ).then((_) {
      debugPrint('[Announcement] Dialog closed');
      dialogClosed = true;
      autoCloseTimer?.cancel();
    });

    autoCloseTimer = Timer(const Duration(seconds: 3), () {
      if (!dialogClosed && mounted) {
        debugPrint('[Announcement] Auto-closing dialog');
        Navigator.of(context).pop();
      }
    });
  }

  Future<void> _loadUserData() async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    uid = user.uid;

    try {
      final doc = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).get();

      if (!doc.exists) return;

      final data = doc.data()!;
      if (mounted) {
        setState(() {
          // ★★★ 修正: パスを正規化 ★★★
          _userIconUrl = _normalizeIconPath(data['iconURL']);
          _nickname = data['nickname'] ?? '名無し';
          _comment = data['comment'] ?? '';
          _weight = (data['weight'] as num?)?.toDouble() ?? 50.0;

          _originalNickname = _nickname;
          _originalComment = _comment;
          _originalWeight = _weight;

          _nicknameController.text = _nickname;
          _commentController.text = _comment;
        });
      }
    } catch (e) {
      debugPrint('ユーザーデータ読み込みエラー: $e');
    }
  }

  // ★ 追加: 各フィールドに実際の変更があるかチェック
  bool _hasNicknameChanged() {
    return _nicknameController.text.trim() != _originalNickname;
  }

  bool _hasCommentChanged() {
    return _commentController.text.trim() != _originalComment;
  }

  bool _hasWeightChanged() {
    return _weight != _originalWeight || _pendingWeightSave;
  }

  // または _hasValidChanges() で使用
  bool _hasValidChanges() {
    if (_hasNicknameError || _hasCommentError) return false;

    return _hasNicknameChanged() ||
        _hasCommentChanged() ||
        _hasWeightChanged() ||
        _pendingWeightSave; // ピッカーで変更があった場合
  }

  bool _validateNickname(String value) {
    if (value.length > _kNicknameMaxLength) {
      setState(() {
        _nicknameController.text = value.substring(0, _kNicknameMaxLength);
        _nicknameController.selection = TextSelection.fromPosition(
          TextPosition(offset: _nicknameController.text.length),
        );
      });
      return true;
    }

    setState(() {
      _hasNicknameError = false;
      _nicknameError = '';
    });
    return true;
  }

  bool _validateComment(String value) {
    if (value.length > _kCommentMaxLength) {
      setState(() {
        _commentController.text = value.substring(0, _kCommentMaxLength);
        _commentController.selection = TextSelection.fromPosition(
          TextPosition(offset: _commentController.text.length),
        );
      });
      return true;
    }

    setState(() {
      _hasCommentError = false;
      _commentError = '';
    });
    return true;
  }

  Future<void> _saveChanges() async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    if (_hasNicknameError || _hasCommentError) {
      showTopPopup(context, '入力エラーがあります');
      return;
    }

    if (!_hasValidChanges()) {
      debugPrint('有効な変更がないため保存をスキップ');
      return;
    }

    try {
      final Map<String, dynamic> updates = {};

      if (_hasNicknameChanged()) {
        final newNickname = _nicknameController.text.trim();
        final nicknameError = _validateNicknameForSave(newNickname);

        if (nicknameError != null) {
          setState(() {
            _hasNicknameError = true;
            _nicknameError = nicknameError;
          });
          return;
        }

        final isTaken = await _isNicknameTaken(newNickname);
        if (!mounted) return;

        if (isTaken) {
          setState(() {
            _hasNicknameError = true;
            _nicknameError = 'このニックネームは設定できません';
          });
          return;
        }

        updates['nickname'] = newNickname;
      }

      if (_hasCommentChanged()) {
        final trimmedComment = _commentController.text.trim();
        final commentError = _validateCommentForSave(trimmedComment);

        if (commentError != null) {
          setState(() {
            _hasCommentError = true;
            _commentError = commentError;
          });
          return;
        }

        updates['comment'] = trimmedComment;
      }

      if (_hasWeightChanged()) {
        if (_weight < 30 || _weight > 150) {
          showTopPopup(context, '体重は30kg〜150kgの範囲で設定してください');
          return;
        }
        updates['weight'] = _weight;
      }

      if (updates.isNotEmpty) {
        updates['updatedAt'] = FieldValue.serverTimestamp();

        debugPrint('=== Firestore Update Start ===');
        debugPrint('Path: users/${user.uid}');
        debugPrint('Updates: $updates');

        await FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(user.uid).update(updates);

        debugPrint('=== Firestore Update Success ===');

        if (mounted) {
          setState(() {
            if (updates.containsKey('nickname')) {
              _originalNickname = _nicknameController.text.trim();
            }
            if (updates.containsKey('comment')) {
              _originalComment = _commentController.text.trim();
            }
            if (updates.containsKey('weight')) {
              _originalWeight = _weight;
              _pendingWeightSave = false;
            }
          });
        }

        if (mounted) {
          showTopPopup(context, 'プロフィールの変更を保存しました');
        }
      }
    } on FirebaseException catch (e, st) {
      debugPrint('=== Firestore Error ===');
      debugPrint('Code: ${e.code}');
      debugPrint('Message: ${e.message}');
      debugPrint('Stack trace: $st');
      if (!mounted) return;

      if (e.code == 'permission-denied') {
        showTopPopup(context, '保存権限がありません。再ログインしてください。');
      } else {
        showTopPopup(context, '保存に失敗しました: ${e.code}');
      }
    } catch (e, st) {
      debugPrint('=== Unknown Error ===');
      debugPrint('Error: $e');
      debugPrint('Stack trace: $st');
      if (!mounted) return;
      showTopPopup(context, '保存に失敗しました');
    }
  }

  double _clamp(double value, double min, double max) {
    if (value < min) return min;
    if (value > max) return max;
    return value;
  }

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.of(context).size.height;
    final w = MediaQuery.of(context).size.width;

    double clamp(double min, double v, double max) =>
        v < min ? min : (v > max ? max : v);

    final headerHeight = AppNameHeader.calculateHeight(
      context,
      showSettings: false,
    );

    // アイコンサイズと位置
    final iconSize = clamp(60, w * 0.2564, 1000);
    final userIconTopOffset = clamp(20, h * 0.03, 40);
    final userIconTop = headerHeight + userIconTopOffset;
    final iconLeft = clamp(8, w * 0.0256, 40);

    // コメント吹き出しの設定
    final commentText = _commentController.text.trim();
    final showBubble = commentText.isNotEmpty;
    final bubbleWidth = clamp(150, w * 0.5128, 2000);
    final bubbleHeight = clamp(30, w * 0.1026, 100);
    final bubbleLeft = iconLeft + iconSize + clamp(8, w * 0.0256, 20);
    final bubbleTopOffset = w * -0.0538;
    final bubbleTop =
        userIconTop + (iconSize - bubbleHeight) / 2 + bubbleTopOffset;

    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: GestureDetector(
          // ★ 画面全体のタップを監視
          behavior: HitTestBehavior.translucent,
          onTap: () {
            // フォーカスを外す
            FocusManager.instance.primaryFocus?.unfocus();

            // ★ 体重ピッカーが開いている場合は閉じる + 即時保存
            if (_isWeightPickerOpen) {
              setState(() => _isWeightPickerOpen = false);
              _saveImmediately();
            } else if (_autoSaveTimer != null && _autoSaveTimer!.isActive) {
              // ★ タイマーが動いている場合（つまり未保存の変更がある場合）即時保存
              _saveImmediately();
            }
          },
          child: Stack(
            children: [
              // スクロール部分
              SingleChildScrollView(
                padding: EdgeInsets.only(
                  top: userIconTop + iconSize + 16,
                  bottom: AppPageInsets.scrollBottomPadding(
                    context,
                    showBanner: AppBannerVisibility.shouldShowForPageType(
                      ProfileSettingsPage,
                    ),
                  ),
                ),
                child: Column(
                  children: [
                    const SizedBox(height: 20),
                    _buildCommentSection(),
                    const SizedBox(height: 20),
                    _buildNicknameSection(),
                    const SizedBox(height: 20),
                    _buildWeightSection(),
                  ],
                ),
              ),

              // ヘッダー
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: AppNameHeader(
                  title: 'プロフィール',
                  showMenu: false,
                  showSettings: false,
                  onTapSettings: () {},
                  onTapHowTo: () {},
                  onTapProfile: () {},
                  onTapLogout: () async {},
                  onTapDeleteAccount: () {},
                ),
              ),

              // アイコン
              Positioned(
                top: userIconTop,
                left: iconLeft,
                child: _buildUserIconSection(),
              ),

              // 吹き出し
              if (showBubble)
                Positioned(
                  top: bubbleTop,
                  left: bubbleLeft,
                  child: SizedBox(
                    width: bubbleWidth,
                    height: bubbleHeight,
                    child: SpeechBubble(
                      text: commentText,
                      maxWidth: bubbleWidth,
                      bubbleHeight: bubbleHeight,
                      upwardOffset: 0,
                    ),
                  ),
                ),
              // ★ 開発パネルを追加（開発中に限り）
              if (DEV_MODE) _buildDevPanel(),
            ],
          ),
        ),
      ),

      // ★ 開発パネル表示用のFloatingActionButton（開発中に限り）
      floatingActionButton: DEV_MODE
          ? FloatingActionButton(
              mini: true,
              backgroundColor: Colors.black87,
              onPressed: _toggleDevPanel,
              child: const Icon(
                Icons.developer_mode,
                color: Colors.white,
                size: 20,
              ),
            )
          : null,
      floatingActionButtonLocation: FloatingActionButtonLocation.endTop,

      bottomNavigationBar: AppBottomBarArea(
        currentIndex: -1,
        onTap: (i) async {
          // ★ 念のため、演出中は早期リターン
          if (_isUnlockAnimationPlaying.value) return;

          // 体重ピッカーが開いている場合は閉じる
          if (_isWeightPickerOpen) {
            setState(() => _isWeightPickerOpen = false);
          }

          // フォーカスを外す
          FocusManager.instance.primaryFocus?.unfocus();

          // タイマーをキャンセル
          _autoSaveTimer?.cancel();

          // 有効な変更がある場合は保存
          if (_hasValidChanges()) {
            await _saveChanges();
            if (!mounted) return;
          }

          // 保存後にページ遷移
          Navigator.of(this.context).pushAndRemoveUntil(
            NoAnimPageRoute(page: MainNavigationPage(initialIndex: i)),
            (route) => false,
          );
        },
        showBanner: AppBannerVisibility.shouldShowForPageType(
          ProfileSettingsPage,
        ),
      ),
    );
  }

  String _unlockMessage(String iconName) {
    const map = {
      'icon3': 'フレンド数1人になると開放されます！',
      'icon4': 'レベル4に到達すると開放されます！',
      'icon5': '細マッチョモードをクリアすると開放されます！',
      'icon6': 'フレンド数20人になると開放されます！',
      'icon7': 'フレンド数40人になると開放されます！',
      'icon8': 'フレンド数60人になると開放されます！',
      'icon9': 'レベル10に到達すると開放されます！',
      'icon13': 'すべてのクエストをクリアすると開放されます！',
    };
    return map[iconName] ?? 'このアイコンはまだロックされています。';
  }

  /// ニックネームが他のユーザーに使用されているかチェック
  Future<bool> _isNicknameTaken(String nickname) async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return false;

    try {
      // Firestoreで同じニックネームを持つユーザーを検索
      final querySnapshot = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').where('nickname', isEqualTo: nickname).get();

      // 検索結果を確認
      for (final doc in querySnapshot.docs) {
        // 自分以外のユーザーが同じニックネームを使用している場合
        if (doc.id != user.uid) {
          return true; // 重複あり
        }
      }

      return false; // 重複なし
    } catch (e) {
      debugPrint('ニックネーム重複チェックエラー: $e');
      // エラーが発生した場合は安全のため重複ありとして扱う
      return true;
    }
  }

  Future<void> _scrollToIcon(String iconName) async {
    debugPrint('[ScrollToIcon] Starting scroll to $iconName');

    // 事前チェック
    if (_iconMenuScrollController == null) {
      throw Exception('Scroll controller is null');
    }
    if (!_iconMenuScrollController!.hasClients) {
      throw Exception('Scroll controller has no clients');
    }
    if (!_iconMenuScrollController!.position.hasContentDimensions) {
      throw Exception('Position has no content dimensions');
    }

    // アイコンリスト（icon10, 11, 12は除外）
    final icons = List.generate(
      13,
      (i) => i + 1,
    ).where((n) => n != 10 && n != 11 && n != 12).toList();

    // アイコン番号を取得
    final iconNumber = int.tryParse(iconName.replaceAll('icon', ''));
    if (iconNumber == null) {
      throw Exception('Invalid icon name: $iconName');
    }

    // インデックスを取得
    final index = icons.indexOf(iconNumber);
    if (index == -1) {
      throw Exception('Icon not found in list: $iconName');
    }

    debugPrint('[ScrollToIcon] Icon index: $index');

    // スクロール位置を計算（画面中央に来るように）
    const iconWidth = 72.0;
    const padding = 6.0;
    final itemWidth = iconWidth + (padding * 2);
    final screenWidth = MediaQuery.of(context).size.width;
    final offset = (index * itemWidth) - (screenWidth / 2) + (iconWidth / 2);

    // maxScrollExtentの範囲内にクランプ
    final maxExtent = _iconMenuScrollController!.position.maxScrollExtent;
    final targetOffset = offset.clamp(0.0, maxExtent);

    debugPrint('[ScrollToIcon] Target offset: $targetOffset (max: $maxExtent)');

    try {
      // 現在位置を確認
      final currentOffset = _iconMenuScrollController!.offset;
      debugPrint('[ScrollToIcon] Current offset: $currentOffset');

      // ★★★ 修正：jumpToを削除し、animateToのみを使用 ★★★
      // メニュー表示後、少し待機してからスクロール開始
      await Future.delayed(const Duration(milliseconds: 300));
      if (!mounted) return;

      // ★★★ 滑らかなアニメーションスクロール ★★★
      await _iconMenuScrollController!.animateTo(
        targetOffset,
        duration: const Duration(milliseconds: 1000), // より長めの時間
        curve: Curves.easeInOutCubic, // より滑らかなカーブ
      );
      debugPrint('[ScrollToIcon] Scroll animation completed successfully');

      // スクロール完了後の確認
      await Future.delayed(const Duration(milliseconds: 100));
      if (!mounted) return;

      final finalOffset = _iconMenuScrollController!.offset;
      debugPrint(
        '[ScrollToIcon] Final offset: $finalOffset (target was: $targetOffset)',
      );
    } catch (e, stackTrace) {
      debugPrint('[ScrollToIcon] ERROR during scroll: $e');
      debugPrint('[ScrollToIcon] Stack trace: $stackTrace');
      rethrow;
    }
  }

  void _toggleIconMenu() {
    if (_iconMenuOpen) {
      _hideIconMenu();
    } else {
      _showIconMenu();
    }
  }

  void _showIconMenu() {
    if (_iconMenuEntry != null) return;

    _iconMenuOpen = true;

    // ★ 追加：メニュー表示直後は500msタップを無視
    _ignoreMenuTaps = true;
    Future.delayed(const Duration(milliseconds: 500), () {
      if (mounted) {
        setState(() {
          _ignoreMenuTaps = false;
        });
      }
    });

    _iconMenuScrollController?.dispose();
    _iconMenuScrollController = ScrollController();

    _iconMenuEntry = OverlayEntry(
      builder: (context) {
        final media = MediaQuery.of(context);
        final screenW = media.size.width;
        final screenH = media.size.height;

        final menuW = screenW;
        final menuH = _clamp(130, screenH * 0.18, 180);

        return Stack(
          children: [
            ValueListenableBuilder<bool>(
              valueListenable: _isUnlockAnimationPlaying,
              builder: (context, isAnimating, child) {
                return Positioned.fill(
                  child: AbsorbPointer(
                    absorbing: isAnimating || _ignoreMenuTaps, // ★ 修正
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () {
                        // ★ 修正：両方のフラグをチェック
                        if (!isAnimating && !_ignoreMenuTaps) {
                          _hideIconMenu();
                        }
                      },
                      child: const SizedBox.expand(),
                    ),
                  ),
                );
              },
            ),

            CompositedTransformFollower(
              link: _iconMenuLink,
              showWhenUnlinked: false,
              offset: const Offset(0, 90),
              child: Material(
                color: Colors.transparent,
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _isUnlockAnimationPlaying,
                    builder: (context, isAnimating, child) {
                      return TapRegion(
                        groupId: _iconMenuRegionId,
                        onTapOutside: (_) {
                          // ★ 修正：両方のフラグをチェック
                          if (_iconMenuOpen &&
                              !isAnimating &&
                              !_ignoreMenuTaps) {
                            _hideIconMenu();
                          }
                        },
                        child: Container(
                          width: menuW,
                          height: menuH,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            border: Border.all(
                              color: Colors.grey.shade400,
                              width: 2,
                            ),
                            borderRadius: BorderRadius.circular(12),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.12),
                                blurRadius: 12,
                                offset: const Offset(0, 6),
                              ),
                            ],
                          ),
                          child: _buildIconMenuContentEnhanced(),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );

    Overlay.of(context, rootOverlay: true).insert(_iconMenuEntry!);
    setState(() {});
  }

  void _hideIconMenu() {
    // ★ 追加：タップ無視期間中は閉じない
    if (_ignoreMenuTaps) {
      debugPrint('[IconMenu] Ignoring close request during ignore period');
      return;
    }

    _iconMenuOpen = false;
    _iconMenuEntry?.remove();
    _iconMenuEntry = null;
    setState(() {});
  }

  Widget _buildUserIconSection() {
    return TapRegion(
      groupId: _iconMenuRegionId,
      child: CompositedTransformTarget(
        link: _iconMenuLink,
        child: GestureDetector(
          onTap: _toggleIconMenu,
          child: Column(
            children: [
              ClipOval(
                child: Image.asset(
                  _normalizeIconPath(_userIconUrl), // ★★★ 修正 ★★★
                  width: _clamp(
                    60,
                    MediaQuery.of(context).size.width * 0.2564,
                    1000,
                  ),
                  height: _clamp(
                    60,
                    MediaQuery.of(context).size.width * 0.2564,
                    1000,
                  ),
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) {
                    // ★★★ 追加: エラー時のフォールバック ★★★
                    debugPrint('Icon load error: $error');
                    return Container(
                      color: Colors.grey.shade300,
                      child: Icon(
                        Icons.person,
                        size: _clamp(
                          30,
                          MediaQuery.of(context).size.width * 0.128,
                          500,
                        ),
                        color: Colors.grey.shade600,
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNicknameSection() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'ニックネーム: ',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                Text(
                  _nicknameController.text.isEmpty
                      ? _originalNickname
                      : _nicknameController.text,
                  style: const TextStyle(
                    fontSize: 14,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _nicknameController,
            maxLength: _kNicknameMaxLength,
            decoration: InputDecoration(
              counterText: '', // ★ これで右下カウントが消える
              hintText: 'ニックネームを入力してください',
              errorText: _hasNicknameError ? _nicknameError : null,
              enabledBorder: _border(const Color(0xFFCCCCCC), width: 2.5),
              focusedBorder: _border(const Color(0xFF4CAF50), width: 2.5),
              border: _border(const Color(0xFFCCCCCC), width: 2.5),
              suffixIcon: _nicknameController.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _nicknameController.clear();
                        setState(() {});
                        _scheduleAutoSave(); // ★ クリア時も自動保存をスケジュール
                      },
                    )
                  : null,
            ),
            onTapOutside: (_) {
              FocusManager.instance.primaryFocus?.unfocus();
              _saveImmediately(); // ★ 外部クリック時に即座に保存
            },
            onChanged: (value) {
              _validateNickname(value);
              setState(() {});
              _scheduleAutoSave(); // ★ 変更時に自動保存をスケジュール
            },
          ),
        ],
      ),
    );
  }

  Widget _buildCommentSection() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Center(
            child: Text(
              'コメント',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            focusNode: _commentFocusNode,
            controller: _commentController,
            maxLength: _kCommentMaxLength,
            decoration: InputDecoration(
              counterText: '', // ★ これで右下カウントが消える
              hintText: 'コメントを入力してください',
              errorText: _hasCommentError ? _commentError : null,
              enabledBorder: _border(const Color(0xFFCCCCCC), width: 2.5),
              focusedBorder: _border(const Color(0xFF4CAF50), width: 2.5),
              border: _border(const Color(0xFFCCCCCC), width: 2.5),
              suffixIcon: _commentController.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _commentController.clear();
                        setState(() {});
                        _scheduleAutoSave();

                        // ★ 追加：IconButton に移ったフォーカスを TextField に戻す
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted) _commentFocusNode.requestFocus();
                        });
                      },
                    )
                  : null,
            ),
            onTapOutside: (_) {
              FocusManager.instance.primaryFocus?.unfocus();
              _saveImmediately(); // ★ 外部クリック時に即座に保存
            },
            onChanged: (value) {
              _validateComment(value);
              setState(() {});
              _scheduleAutoSave(); // ★ 変更時に自動保存をスケジュール
            },
          ),
        ],
      ),
    );
  }

  Widget _buildWeightSection() {
    final h = MediaQuery.of(context).size.height;
    final w = MediaQuery.of(context).size.width;

    double clamp(double min, double v, double max) =>
        v < min ? min : (v > max ? max : v);

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: clamp(16, w * 0.041, 100)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // 1. ラベルと現在の体重表示
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                '体重:',
                style: TextStyle(
                  fontSize: clamp(14, w * 0.041, 100),
                  fontWeight: FontWeight.bold,
                ),
              ),
              SizedBox(width: clamp(6, w * 0.0205, 50)),
              Text(
                '${_weight.toStringAsFixed(0)}kg',
                style: TextStyle(
                  fontSize: clamp(14, w * 0.041, 100),
                  color: const Color(0xFF555555),
                ),
              ),
            ],
          ),

          SizedBox(height: clamp(8, h * 0.0118, 20)),

          // 2. 体重設定ボタン
          SizedBox(
            width: clamp(200, w * 0.641, 2000),
            child: ElevatedButton(
              onPressed: () {
                final wasOpen = _isWeightPickerOpen;
                FocusManager.instance.primaryFocus?.unfocus();
                setState(() => _isWeightPickerOpen = !_isWeightPickerOpen);

                // ★ ピッカーが閉じられた時に自動保存をスケジュール
                if (wasOpen && !_isWeightPickerOpen) {
                  _saveImmediately();
                }
              },
              style: ElevatedButton.styleFrom(
                padding: EdgeInsets.symmetric(
                  vertical: clamp(8, h * 0.0118, 100),
                  horizontal: clamp(10, w * 0.0359, 100),
                ),
                backgroundColor: _isWeightPickerOpen
                    ? const Color(0xFFE8E8E8)
                    : const Color(0xFFF9F9F9),
                foregroundColor: Colors.black,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(
                    clamp(4, w * 0.0154, 100),
                  ),
                  side: BorderSide(
                    color: _isWeightPickerOpen
                        ? const Color(0xFF4CAF50)
                        : const Color(0xFFCCCCCC),
                    width: 2.5,
                  ),
                ),
                elevation: 0,
              ),
              child: Text(
                _weight > 0
                    ? '現在の体重:　${_weight.toStringAsFixed(0)}kg'
                    : '体重を設定してください',
                style: TextStyle(fontSize: clamp(14, w * 0.041, 100)),
              ),
            ),
          ),

          // 3. ピッカーの表示
          if (_isWeightPickerOpen) ...[
            SizedBox(height: clamp(8, h * 0.0118, 100)),
            Container(
              width: clamp(250, w * 0.7692, 2000),
              height: clamp(120, h * 0.1777, 300),
              padding: EdgeInsets.symmetric(
                horizontal: clamp(10, w * 0.0256, 100),
                vertical: clamp(8, h * 0.0118, 100),
              ),
              decoration: BoxDecoration(
                color: const Color(0xFFE0E0E0),
                border: Border.all(color: const Color(0xFFCCCCCC), width: 1),
                borderRadius: BorderRadius.circular(clamp(6, w * 0.0205, 100)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // ピッカー本体
                  SizedBox(
                    width: clamp(60, w * 0.2051, 300),
                    height: clamp(120, h * 0.1777, 300),
                    child: Stack(
                      children: [
                        Center(
                          child: Container(
                            height: clamp(40, w * 0.1282, 100),
                            color: Colors.white.withValues(alpha: 0.3),
                          ),
                        ),
                        // ピッカー本体
                        ListWheelScrollView.useDelegate(
                          controller: FixedExtentScrollController(
                            initialItem: (_weight - 30.0).round().clamp(0, 120),
                          ),
                          itemExtent: clamp(40, w * 0.1282, 100),
                          perspective: 0.003,
                          diameterRatio: 1.5,
                          physics: const FixedExtentScrollPhysics(),
                          onSelectedItemChanged: (index) {
                            setState(() {
                              _weight = 30.0 + index;
                              _pendingWeightSave = true; // ★ 体重変更したので未保存
                            });
                            _autoSaveTimer?.cancel(); // ピッカー開いてる間は保存しない

                            // ★★★ 追加: 音を再生 ★★★
                            _playCursorSound();
                          },
                          childDelegate: ListWheelChildBuilderDelegate(
                            builder: (context, index) {
                              final weight = 30.0 + index;
                              final isSelected =
                                  (_weight - weight).abs() < 0.01;
                              return Center(
                                child: Text(
                                  weight.toStringAsFixed(0),
                                  style: TextStyle(
                                    fontSize: clamp(18, w * 0.0564, 100),
                                    fontWeight: isSelected
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                                    color: isSelected
                                        ? Colors.black
                                        : const Color(0xFF333333),
                                  ),
                                ),
                              );
                            },
                            childCount: 121, // 30〜150 = 121個
                          ),
                        ),
                      ],
                    ),
                  ),

                  // "kg" ラベル
                  SizedBox(width: clamp(6, w * 0.0205, 100)),
                  Text(
                    'kg',
                    style: TextStyle(
                      fontSize: clamp(18, w * 0.0564, 100),
                      fontWeight: FontWeight.bold,
                      color: const Color(0xFF333333),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class IconBurstEffect extends StatefulWidget {
  final Widget child;
  final bool isActive;

  const IconBurstEffect({
    super.key,
    required this.child,
    required this.isActive,
  });

  @override
  State<IconBurstEffect> createState() => _IconBurstEffectState();
}

class _IconBurstEffectState extends State<IconBurstEffect>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 1500),
      vsync: this,
    );
  }

  @override
  void didUpdateWidget(IconBurstEffect oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return CustomPaint(
          painter: widget.isActive
              ? BurstPainter(progress: _controller.value)
              : null,
          child: widget.child,
        );
      },
    );
  }
}

class BurstPainter extends CustomPainter {
  final double progress;
  final int rayCount;

  BurstPainter({required this.progress, this.rayCount = 16});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final paint = Paint()
      ..style = PaintingStyle.fill
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3);

    for (int i = 0; i < rayCount; i++) {
      final angle = (2 * pi / rayCount) * i;
      final length = size.width * 0.8 * progress;

      paint.color = Colors.amber.withValues(alpha: (1 - progress) * 0.8);

      final path = Path();
      path.moveTo(center.dx, center.dy);
      path.lineTo(
        center.dx + cos(angle) * length,
        center.dy + sin(angle) * length,
      );

      canvas.drawPath(path, paint..strokeWidth = 2);
    }
  }

  @override
  bool shouldRepaint(BurstPainter oldDelegate) {
    return oldDelegate.progress != progress;
  }
}

class QuestSelectPage extends StatefulWidget {
  const QuestSelectPage({super.key});
  @override
  State<QuestSelectPage> createState() => _QuestSelectPageState();
}

class _UnlockAnimationDialog extends StatefulWidget {
  const _UnlockAnimationDialog({required this.questId});

  final int questId;

  @override
  State<_UnlockAnimationDialog> createState() => _UnlockAnimationDialogState();
}

class _UnlockAnimationDialogState extends State<_UnlockAnimationDialog>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _fadeAnimation;
  late Animation<double> _scaleAnimation;

  @override
  void initState() {
    super.initState();

    _controller = AnimationController(
      duration: const Duration(milliseconds: 2000),
      vsync: this,
    );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.5, curve: Curves.easeIn),
      ),
    );

    _scaleAnimation = Tween<double>(begin: 0.5, end: 1.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.8, curve: Curves.elasticOut),
      ),
    );

    _controller.forward();

    // 3秒後に自動で閉じる
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted) {
        Navigator.of(context).pop();
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // questIdからクエスト名を取得
    final questNames = [
      'わがままボディーモード',
      'ノーマルモード',
      '細マッチョモード',
      'マッチョモード',
      'ボディービルモード',
      '世紀末モード',
    ];

    final questName = widget.questId > 0 && widget.questId <= questNames.length
        ? questNames[widget.questId - 1]
        : 'クエスト${widget.questId}';

    return Material(
      color: Colors.black.withValues(alpha: 0.8),
      child: Center(
        child: FadeTransition(
          opacity: _fadeAnimation,
          child: ScaleTransition(
            scale: _scaleAnimation,
            child: Container(
              padding: const EdgeInsets.all(32),
              margin: const EdgeInsets.symmetric(horizontal: 32),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: Colors.yellow.withValues(alpha: 0.5),
                    blurRadius: 20,
                    spreadRadius: 5,
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.lock_open, size: 64, color: Colors.amber),
                  const SizedBox(height: 16),
                  Text(
                    '$questNameが',
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const Text(
                    '解放されました！',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: Colors.red,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AnimatedHPText extends StatefulWidget {
  final double targetHP;
  final Duration duration;
  final TextStyle? style;

  const _AnimatedHPText({
    required this.targetHP,
    this.duration = const Duration(milliseconds: 500),
    this.style,
  });

  @override
  State<_AnimatedHPText> createState() => _AnimatedHPTextState();
}

class _AnimatedHPTextState extends State<_AnimatedHPText>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;
  double _previousHP = 0;

  @override
  void initState() {
    super.initState();
    _previousHP = widget.targetHP;
    _controller = AnimationController(duration: widget.duration, vsync: this);
    _animation = Tween<double>(
      begin: _previousHP,
      end: widget.targetHP,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));
    // ✅ 初回アニメーションを開始
    _controller.forward();
  }

  @override
  void didUpdateWidget(_AnimatedHPText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.targetHP != widget.targetHP) {
      _previousHP = _animation.value;
      _animation = Tween<double>(
        begin: _previousHP,
        end: widget.targetHP,
      ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));
      _controller.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) {
        // ★ 修正：表示時のみ0.0にクランプ
        final displayValue = _animation.value < 0 ? 0.0 : _animation.value;
        return Text(
          'あなたのHP: ${displayValue.toStringAsFixed(2)}',
          style: widget.style,
        );
      },
    );
  }
}

class _AnimatedEnemyHPText extends StatefulWidget {
  final double targetHP;
  final Duration duration;
  final TextStyle? style;

  const _AnimatedEnemyHPText({
    required this.targetHP,
    this.duration = const Duration(milliseconds: 500),
    this.style,
  });

  @override
  State<_AnimatedEnemyHPText> createState() => _AnimatedEnemyHPTextState();
}

class _AnimatedEnemyHPTextState extends State<_AnimatedEnemyHPText>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;
  double _previousHP = 0;

  @override
  void initState() {
    super.initState();
    _previousHP = widget.targetHP;
    _controller = AnimationController(duration: widget.duration, vsync: this);
    _animation = Tween<double>(
      begin: _previousHP,
      end: widget.targetHP,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));
    // ✅ 初回アニメーションを開始
    _controller.forward();
  }

  @override
  void didUpdateWidget(_AnimatedEnemyHPText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.targetHP != widget.targetHP) {
      _previousHP = _animation.value;
      _animation = Tween<double>(
        begin: _previousHP,
        end: widget.targetHP,
      ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));
      _controller.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) {
        return Text(
          'HP: ${_animation.value.round()}', // ← 整数表示
          style: widget.style,
        );
      },
    );
  }
}

class QuestPage extends StatefulWidget {
  final List<Enemy> enemies; // ★ 敵リストを受け取る

  final int questId;

  const QuestPage({
    super.key,
    required this.enemies, // ★ 必須パラメータ
    required this.questId,
  });

  @override
  State<QuestPage> createState() => _QuestPageState();
}

class _QuestPageState extends State<QuestPage> with TickerProviderStateMixin {
  late QuestGameState gameState;
  Timer? _indicatorTimer;
  late AnimationController _enemyEntranceController;
  late AnimationController _attackFlashController;
  late AnimationController _attackMessageController;
  late Animation<double> _attackMessageOpacity;
  late Animation<Offset> _attackMessagePosition; // 名前を変更
  late Animation<double> _attackMessageScale; // 追加
  late Animation<double> _attackMessageRotationY; // rotateY用
  late AnimationController _enemyTurnMessageController;
  late Animation<double> _enemyTurnMessageOpacity;
  late Animation<Offset> _enemyTurnMessagePosition;
  late Animation<double> _enemyTurnMessageScale;
  late Animation<double> _enemyTurnMessageRotationY;
  // ★ HP減少アニメーション用のコントローラー
  late AnimationController _playerHpShrinkController;
  late AnimationController _enemyHpShrinkController;
  late Animation<double> _playerHpScale;
  late Animation<double> _enemyHpScale;
  // ★ AudioPlayerを追加
  final AudioPlayer _audioPlayer = AudioPlayer();

  final AudioPlayer _landingSoundPlayer = AudioPlayer();

  // ★ 追加：呼吸アニメーション用
  late AnimationController _enemyBreathingController;
  late Animation<double> _enemyBreathingScale;

  // ★ 初期化状態を追跡
  bool _isSoundInitialized = false;

  // ★ 追加：砂埃エフェクトの表示状態
  bool _isShowingDust = false;
  Offset _dustPosition = Offset.zero;

  // 敵登場演出を実行
  Future<void> _playEnemyEntranceAnimation() async {
    final enemyIndex = gameState.currentEnemyIndex;

    if (gameState.isEnemyEntranceCompleted(enemyIndex)) {
      if (kDebugMode)
        debugPrint(
          '✅ [Entrance] Enemy $enemyIndex already shown, skipping animation',
        );
      // ★ 追加：既に登場済みの場合も呼吸アニメーション開始
      _startBreathingAnimation();
      return;
    }

    // 1. 落下アニメーション
    await _playDropAnimation();

    // 2. 少し待機
    await Future.delayed(const Duration(milliseconds: 100));

    // 3. 着地音を先に再生（音声の遅延対策）
    _playLandingSound(); // awaitを外す

    // 4. 砂埃エフェクト（音と並行して実行）
    await _playLandingDust();

    gameState.markEnemyEntranceCompleted(enemyIndex);
    if (kDebugMode)
      debugPrint('✅ [Entrance] Marked enemy $enemyIndex as completed');

    // ★ 追加：登場アニメーション完了後に呼吸アニメーション開始
    _startBreathingAnimation();
  }

  // ★ 新規追加：呼吸アニメーションを開始するメソッド
  void _startBreathingAnimation() {
    if (!mounted) return;

    // 既に実行中なら何もしない
    if (_enemyBreathingController.isAnimating) return;

    // reverse: true で往復アニメーション
    _enemyBreathingController.repeat(reverse: true);
    if (kDebugMode) debugPrint('[Breathing] Animation started');
  }

  // ★ 新規追加：呼吸アニメーションを停止するメソッド
  void _stopBreathingAnimation() {
    if (!mounted) return;

    _enemyBreathingController.stop();
    _enemyBreathingController.reset();
    if (kDebugMode) debugPrint('[Breathing] Animation stopped');
  }

  // 1. 落下アニメーション
  Future<void> _playDropAnimation() async {
    // ★ 修正：アニメーション開始前に必ずリセット
    _enemyEntranceController.reset();
    await _enemyEntranceController.forward();
  }

  // ============================================
  // 2. 砂埃エフェクト再生メソッドを修正
  // ============================================
  Future<void> _playLandingDust() async {
    // ★ レイアウト完了を保証
    await Future.delayed(const Duration(milliseconds: 100));

    // ★ 次のフレームで位置を取得
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;

      final enemyPosition = _getEnemyPosition();

      setState(() {
        _dustPosition = enemyPosition;
        _isShowingDust = true;
      });

      if (kDebugMode)
        debugPrint('[Entrance] Dust effect shown at: $enemyPosition');

      // 700ms後に自動非表示
      Future.delayed(const Duration(milliseconds: 700), () {
        if (mounted) {
          setState(() {
            _isShowingDust = false;
          });
        }
      });
    });
  }

  // 3. 着地音再生
  // ★ シンプルな再生メソッド
  Future<void> _playLandingSound() async {
    if (!_isSoundInitialized) {
      if (kDebugMode)
        debugPrint('[Entrance] ⚠️ Sound not initialized, skipping playback');
      return;
    }

    try {
      await _landingSoundPlayer.seek(Duration.zero);
      await _landingSoundPlayer.resume();
      if (kDebugMode) debugPrint('[Entrance] 🔊 Landing sound played');
    } catch (e) {
      if (kDebugMode)
        debugPrint('[Entrance] ❌ Failed to play landing sound: $e');
    }
  }

  // 敵の画面上の位置を取得
  Offset _getEnemyPosition() {
    final RenderBox? renderBox =
        _enemySpriteKey.currentContext?.findRenderObject() as RenderBox?;

    if (renderBox == null || !renderBox.hasSize) {
      if (kDebugMode)
        debugPrint('[Entrance] RenderBox not available, using fallback');
      return _calculateFallbackPosition();
    }

    try {
      // ★ グローバル座標を取得（Transformの影響を含む）
      final globalPosition = renderBox.localToGlobal(Offset.zero);
      final size = renderBox.size;

      // ★ 足元の座標を計算（画像の下部中央）
      final footPosition = Offset(
        globalPosition.dx + size.width / 2, // 横方向の中央
        globalPosition.dy + size.height, // 下端
      );

      if (kDebugMode) debugPrint('[Entrance] Global position: $globalPosition');
      if (kDebugMode) debugPrint('[Entrance] Size: $size');
      if (kDebugMode) debugPrint('[Entrance] Foot position: $footPosition');

      return footPosition;
    } catch (e) {
      if (kDebugMode) debugPrint('[Entrance] Error getting position: $e');
      return _calculateFallbackPosition();
    }
  }

  // ★ フォールバック位置計算を別メソッドに分離
  Offset _calculateFallbackPosition() {
    final screenWidth = MediaQuery.of(context).size.width;
    final screenHeight = MediaQuery.of(context).size.height;

    // quest2の場合の調整
    final gameState = Provider.of<QuestGameState>(context, listen: false);
    final heightRatio = (gameState.currentQuestIdIndex == 2) ? 0.48 : 0.48;

    final enemyHeight = screenHeight * heightRatio;

    // Centerでラップされているため、画面中央が基準
    final footX = screenWidth / 2;
    final footY = (screenHeight / 2) + (enemyHeight / 2);

    if (kDebugMode)
      debugPrint('[Entrance] Fallback position: ($footX, $footY)');
    return Offset(footX, footY);
  }

  // アニメーションコントローラー（initStateに追加）
  late AnimationController _shakeController;

  @override
  void initState() {
    super.initState();

    // ★ 敵データを渡してQuestGameStateを初期化
    gameState = QuestGameState(
      enemies: widget.enemies,
      questId: widget.questId,
    );

    // ★ 着地音プレイヤーを事前に準備
    _initializeLandingSound();

    // ★ 追加：呼吸アニメーションの初期化
    _enemyBreathingController = AnimationController(
      duration: const Duration(milliseconds: 1500), // 1秒で1サイクル
      vsync: this,
    );

    _enemyBreathingScale =
        Tween<double>(
          begin: 1.0, // 通常サイズ
          end: 1.01, // 5%拡大（HTML版と同じ）
        ).animate(
          CurvedAnimation(
            parent: _enemyBreathingController,
            curve: Curves.easeInOut, // 滑らかな拡大縮小
          ),
        );

    // ★ 敵登場アニメーション用のコントローラーを初期化
    _enemyEntranceController = AnimationController(
      duration: const Duration(milliseconds: 1000),
      vsync: this,
    );

    // ★ 攻撃フラッシュ用のコントローラーを初期化
    _attackFlashController = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    );

    // 攻撃メッセージ用のコントローラー
    _attackMessageController = AnimationController(
      duration: const Duration(milliseconds: 4000),
      vsync: this,
    );

    // 透明度アニメーション
    _attackMessageOpacity = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 0.0,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeIn)),
        weight: 30,
      ),
      TweenSequenceItem(tween: ConstantTween<double>(1.0), weight: 20),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.0,
          end: 0.0,
        ).chain(CurveTween(curve: Curves.easeIn)),
        weight: 50,
      ),
    ]).animate(_attackMessageController);

    // 位置アニメーション
    _attackMessagePosition = TweenSequence<Offset>([
      TweenSequenceItem(
        tween: Tween<Offset>(
          begin: const Offset(-200, -70),
          end: const Offset(0, -70), // ← 中央位置 (x=0)
        ).chain(CurveTween(curve: Curves.easeOut)),
        weight: 30,
      ),
      TweenSequenceItem(
        tween: Tween<Offset>(
          begin: const Offset(0, -70),
          end: const Offset(2, -70),
        ),
        weight: 5,
      ),
      TweenSequenceItem(
        tween: Tween<Offset>(
          begin: const Offset(2, -70),
          end: const Offset(4, -70),
        ),
        weight: 5,
      ),
      TweenSequenceItem(
        tween: Tween<Offset>(
          begin: const Offset(4, -70),
          end: const Offset(6, -70),
        ),
        weight: 5,
      ),
      TweenSequenceItem(
        tween: Tween<Offset>(
          begin: const Offset(6, -70),
          end: const Offset(8, -70),
        ),
        weight: 5,
      ),
      TweenSequenceItem(
        tween: Tween<Offset>(
          begin: const Offset(8, -70),
          end: const Offset(200, -70),
        ).chain(CurveTween(curve: Curves.easeIn)),
        weight: 50,
      ),
    ]).animate(_attackMessageController);
    // スケールアニメーション
    _attackMessageScale = TweenSequence<double>([
      TweenSequenceItem(tween: ConstantTween<double>(1.0), weight: 50),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.0,
          end: 0.5,
        ).chain(CurveTween(curve: Curves.easeIn)),
        weight: 50,
      ),
    ]).animate(_attackMessageController);

    // rotateY（常に30度 = 0.524ラジアン）
    _attackMessageRotationY = ConstantTween<double>(
      0.524,
    ).animate(_attackMessageController);

    // 敵ターンメッセージ用コントローラー
    _enemyTurnMessageController = AnimationController(
      duration: const Duration(milliseconds: 4000),
      vsync: this,
    );

    // 透明度アニメーション（変更なし）
    _enemyTurnMessageOpacity = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 0.0,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeIn)),
        weight: 30,
      ),
      TweenSequenceItem(tween: ConstantTween<double>(1.0), weight: 20),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.0,
          end: 0.0,
        ).chain(CurveTween(curve: Curves.easeIn)),
        weight: 50,
      ),
    ]).animate(_enemyTurnMessageController);

    // 位置アニメーション（変更なし）
    _enemyTurnMessagePosition = TweenSequence<Offset>([
      TweenSequenceItem(
        tween: Tween<Offset>(
          begin: const Offset(-200, -70),
          end: const Offset(0, -70),
        ).chain(CurveTween(curve: Curves.easeOut)),
        weight: 30,
      ),
      TweenSequenceItem(
        tween: Tween<Offset>(
          begin: const Offset(0, -70),
          end: const Offset(0, -70),
        ),
        weight: 20,
      ),
      TweenSequenceItem(
        tween: Tween<Offset>(
          begin: const Offset(0, -70),
          end: const Offset(200, -70),
        ).chain(CurveTween(curve: Curves.easeIn)),
        weight: 50,
      ),
    ]).animate(_enemyTurnMessageController);

    // スケールアニメーション（変更なし）
    _enemyTurnMessageScale = TweenSequence<double>([
      TweenSequenceItem(tween: ConstantTween<double>(1.0), weight: 50),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.0,
          end: 0.5,
        ).chain(CurveTween(curve: Curves.easeIn)),
        weight: 50,
      ),
    ]).animate(_enemyTurnMessageController);

    // ★ 修正：フェードアウト時にrotateYを0に戻す
    _enemyTurnMessageRotationY = TweenSequence<double>([
      TweenSequenceItem(
        tween: ConstantTween<double>(0.524), // 前半は30度維持
        weight: 50,
      ),
      TweenSequenceItem(
        tween:
            Tween<double>(begin: 0.524, end: 0.0) // 後半で正面に戻す
                .chain(CurveTween(curve: Curves.easeIn)),
        weight: 50,
      ),
    ]).animate(_enemyTurnMessageController);
    // 敵HP位置の初期化
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final gameState = Provider.of<QuestGameState>(context, listen: false);
      gameState.setEnemyHpKey(_enemyHpKey);
    });
    // ★ プレイヤーHP用アニメーション初期化
    _playerHpShrinkController = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    );

    _playerHpScale = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.0,
          end: 1.15,
        ).chain(CurveTween(curve: Curves.easeOut)),
        weight: 50,
      ),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.15,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeIn)),
        weight: 50,
      ),
    ]).animate(_playerHpShrinkController);

    // ★ 敵HP用アニメーション初期化
    _enemyHpShrinkController = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    );

    _enemyHpScale = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.0,
          end: 1.15,
        ).chain(CurveTween(curve: Curves.easeOut)),
        weight: 50,
      ),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.15,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeIn)),
        weight: 50,
      ),
    ]).animate(_enemyHpShrinkController);

    // 画面振動用コントローラー
    _shakeController = AnimationController(
      duration: const Duration(milliseconds: 520),
      vsync: this,
    );

    // ★ 非同期初期化
    WidgetsBinding.instance.addPostFrameCallback((_) {
      gameState.setEnemySpriteKey(_enemySpriteKey);
      gameState.setQuestScreenActive(true);
      gameState.setEnemyHpKey(_enemyHpKey);
      _initializeAsync();
    });
  }

  // ★ 非同期初期化を一元管理
  Future<void> _initializeAsync() async {
    try {
      // 1. 音声を初期化（失敗しても続行）
      await _initializeLandingSound();
      // 2. ゲームを初期化
      await _initializeGame();
    } catch (e) {
      if (kDebugMode) debugPrint('[Init] Initialization error: $e');
    }
  }

  // ★ 音声ファイルを事前にロード
  Future<void> _initializeLandingSound() async {
    try {
      if (kDebugMode) debugPrint('[Entrance] Initializing landing sound...');

      // ★ ファイルの存在確認（デバッグ用）
      await _landingSoundPlayer.setSource(AssetSource('sounds/impact.mp3'));
      await Future.delayed(const Duration(milliseconds: 50)); // 少し待つ

      await _landingSoundPlayer.setReleaseMode(ReleaseMode.stop);
      await _landingSoundPlayer.setVolume(1.0);

      _isSoundInitialized = true;
      if (kDebugMode)
        debugPrint('[Entrance] ✅ Landing sound initialized successfully');
    } catch (e, stackTrace) {
      if (kDebugMode)
        debugPrint('[Entrance] ❌ Failed to initialize landing sound: $e');
      if (kDebugMode) debugPrint('[Entrance] Stack trace: $stackTrace');
      _isSoundInitialized = false;

      // ★ エラーの種類に応じた対処
      if (e.toString().contains('Unable to load asset')) {
        if (kDebugMode)
          debugPrint(
            '[Entrance] 💡 Solution: Check if "assets/sounds/impact.mp3" exists',
          );
        if (kDebugMode)
          debugPrint(
            '[Entrance] 💡 Solution: Verify pubspec.yaml has "- assets/sounds/"',
          );
        if (kDebugMode)
          debugPrint(
            '[Entrance] 💡 Solution: Run "flutter clean" and "flutter pub get"',
          );
      }
    }
  }

  // 初期化処理を修正
  Future<void> _initializeGame() async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    gameState.resetButtonState();
    gameState._resetAttackBarState();

    gameState.setAttackMessageController(_attackMessageController);
    gameState.setEnemyTurnMessageController(_enemyTurnMessageController);
    gameState.setScreenShakeCallback(() {
      _triggerScreenShake();
    });

    gameState.setPlayerHpDecreaseCallback(() {
      _playerHpShrinkController.forward(from: 0.0);
    });

    gameState.setEnemyHpDecreaseCallback(() {
      _enemyHpShrinkController.forward(from: 0.0);
    });

    gameState.setOnPlayEnemyEntrance(() async {
      await _playEnemyEntranceAnimation();
    });

    // ★ 追加：呼吸アニメーション停止のコールバックを設定
    gameState.setStopBreathingCallback(() {
      _stopBreathingAnimation();
    });

    await gameState.initialize(user.uid);

    await _playEnemyEntranceAnimation();
  }

  @override
  void dispose() {
    // ★追加：画面が非アクティブであることを通知
    gameState.setQuestScreenActive(false);
    _landingSoundPlayer.dispose();
    _playerHpShrinkController.dispose();
    _enemyHpShrinkController.dispose();
    _enemyTurnMessageController.dispose();
    _attackMessageController.dispose();
    _indicatorTimer?.cancel();
    _enemyEntranceController.dispose();
    _attackFlashController.dispose();
    _audioPlayer.dispose();
    _shakeController.dispose();
    _enemyBreathingController.dispose();
    super.dispose();
  }

  // 画面振動を実行するメソッド
  void _triggerScreenShake() {
    _shakeController.reset();
    _shakeController.forward();
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: gameState,
      child: Consumer<QuestGameState>(
        builder: (context, gameState, child) {
          gameState.updateScreenSize(MediaQuery.of(context).size);

          return AnimatedBuilder(
            animation: _shakeController,
            builder: (context, child) {
              // HTML版と同じシーケンス
              double dx = 0;
              double dy = 0;
              double rotation = 0;

              final t = _shakeController.value;
              if (t < 0.1) {
                final progress = t / 0.1;
                dx = -8 * progress;
                dy = 4 * progress;
                rotation = -0.6 * progress;
              } else if (t < 0.3) {
                final progress = (t - 0.1) / 0.2;
                dx = -8 + (6 - (-8)) * progress;
                dy = 4 + (-6 - 4) * progress;
                rotation = -0.6 + (0.8 - (-0.6)) * progress;
              } else if (t < 0.5) {
                final progress = (t - 0.3) / 0.2;
                dx = 6 + (-4 - 6) * progress;
                dy = -6 + (6 - (-6)) * progress;
                rotation = 0.8 + (-0.4 - 0.8) * progress;
              } else if (t < 0.7) {
                final progress = (t - 0.5) / 0.2;
                dx = -4 + (3 - (-4)) * progress;
                dy = 6 + (-2 - 6) * progress;
                rotation = -0.4 + (0.2 - (-0.4)) * progress;
              } else {
                final progress = (t - 0.7) / 0.3;
                dx = 3 * (1 - progress);
                dy = -2 * (1 - progress);
                rotation = 0.2 * (1 - progress);
              }

              return Transform.translate(
                offset: Offset(dx, dy),
                child: Transform.rotate(
                  angle: rotation * pi / 180,
                  child: Scaffold(
                    backgroundColor: const Color(0xFF993333),
                    body: Stack(
                      children: [
                        SafeArea(
                          child: Column(
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(16.0),
                                child: Text(
                                  'わがままボディーモード',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize:
                                        MediaQuery.of(context).size.width *
                                        0.05,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              _buildPlayerHP(gameState),

                              if (!gameState.isShowingDefeatExplosion &&
                                  !gameState.isShowingDefeatOverlay &&
                                  !gameState.isTransitioningToNextEnemy)
                                _buildEnemyInfo(gameState),

                              Expanded(
                                child: Center(
                                  child:
                                      !gameState.isShowingDefeatExplosion &&
                                          !gameState.isShowingDefeatOverlay &&
                                          !gameState.isTransitioningToNextEnemy
                                      ? _buildAnimatedEnemySprite(gameState)
                                      : const SizedBox.shrink(),
                                ),
                              ),

                              _buildButtonArea(gameState),
                            ],
                          ),
                        ),

                        // ★ 砂埃エフェクトを敵画像の後ろに配置
                        // （敵画像より前に配置することで、敵の下に表示される）
                        if (_isShowingDust)
                          Positioned(
                            // ★ エフェクトサイズの半分を引いて中央揃え
                            left: _dustPosition.dx - 100, // effectSize / 2
                            top: _dustPosition.dy - 100 - 90, // effectSize / 2
                            child: IgnorePointer(
                              child: _DustParticleEffect(
                                enemyPosition: _dustPosition,
                                onComplete: () {
                                  if (mounted) {
                                    setState(() {
                                      _isShowingDust = false;
                                    });
                                  }
                                },
                              ),
                            ),
                          ),
                        // ★ 攻撃バー表示中の全画面タップ処理を追加
                        // タップ検出エリア（画面全体）
                        if (gameState.isAttackBarVisible &&
                            gameState.isIndicatorMoving &&
                            !gameState.isEnemyTurn)
                          Positioned.fill(
                            // ← 画面全体に変更
                            child: GestureDetector(
                              behavior: HitTestBehavior.translucent,
                              onTap: () {
                                final containerWidth =
                                    MediaQuery.of(context).size.width * 0.7692;
                                final indicatorWidth = 10.0;
                                gameState.stopIndicator(
                                  containerWidth,
                                  indicatorWidth,
                                );
                              },
                              child: Container(color: Colors.transparent),
                            ),
                          ),

                        // ★ 追加：爆弾配置メッセージ（爆弾表示中のみ）
                        if (gameState.isShowingBombPlacementMessage &&
                            gameState.isBombVisible)
                          _BombPlacementMessage(
                            onTap: () {
                              gameState.skipBombPlacementMessage();
                            },
                          ),

                        // 爆弾表示中の全画面タップ処理
                        if (gameState.isBombVisible)
                          Positioned.fill(
                            child: GestureDetector(
                              behavior: HitTestBehavior.translucent,
                              onTap: () {
                                gameState.onBombTapped();
                              },
                              child: Container(color: Colors.transparent),
                            ),
                          ),

                        // ★ 敵画像の爆発演出（既存）
                        if (gameState.isShowingDefeatExplosion &&
                            gameState.defeatExplosionTargets.contains('enemy'))
                          Positioned.fill(
                            child: _DefeatExplosionEffect(
                              center: Offset(
                                MediaQuery.of(context).size.width * 0.6,
                                MediaQuery.of(context).size.height * 0.4,
                              ),
                              onComplete: () {},
                              sliceCount: 18,
                              child: _buildAnimatedEnemySprite(gameState),
                            ),
                          ),

                        // ★ 敵HPの爆発演出（既存）
                        if (gameState.isShowingDefeatExplosion &&
                            gameState.defeatExplosionTargets.contains(
                              'enemyHp',
                            ))
                          Positioned(
                            top: 80,
                            left: 0,
                            right: 0,
                            child: _DefeatExplosionEffect(
                              center: Offset(
                                MediaQuery.of(context).size.width * 0.5,
                                100,
                              ),
                              onComplete: () {},
                              sliceCount: 12,
                              child: _buildEnemyInfo(gameState),
                            ),
                          ),

                        // 既存の爆発エフェクト（炎）も同時に表示
                        if (gameState.isShowingDefeatExplosion)
                          _EnhancedExplosionEffect(
                            center: Offset(
                              MediaQuery.of(context).size.width * 0.6,
                              MediaQuery.of(context).size.height * 0.4,
                            ),
                            screenSize: MediaQuery.of(context).size,
                            onComplete: () {},
                          ),

                        if (gameState.isShowingAttackPowerDisplay)
                          _AttackPowerDisplayWidget(
                            // ← Positioned.fillを削除
                            attackPower: gameState.attackPowerDisplayValue,
                            onComplete: gameState.onAttackPowerDisplayComplete,
                          ),
                        if (gameState.isShowingExplosion)
                          Positioned.fill(
                            child: _EnhancedExplosionEffect(
                              center: gameState.explosionCenter,
                              screenSize: MediaQuery.of(context).size,
                              onComplete: () {},
                            ),
                          ),

                        if (gameState.isBombVisible)
                          Positioned(
                            left: gameState.bombPosition.dx,
                            top: gameState.bombPosition.dy,
                            child: IgnorePointer(
                              child: Image.asset(
                                'assets/images/bomb.png',
                                width: gameState.bombSize,
                                height: gameState.bombSize,
                              ),
                            ),
                          ),
                        // ★ ダメージラベルを追加
                        ...gameState.damageLabels.map((labelData) {
                          return _DamageLabel(
                            key: ValueKey(labelData.id),
                            damage: labelData.damage,
                            position: labelData.position,
                            onComplete: () {
                              // 完了時の処理（必要に応じて）
                            },
                          );
                        }),

                        // ★ FloatingZeroラベルを追加
                        ...gameState.floatingZeros.map((zeroData) {
                          return _FloatingZeroLabel(
                            key: ValueKey(zeroData.id),
                            onComplete: () {
                              // 完了時の処理（必要に応じて）
                            },
                          );
                        }),

                        if (gameState.isShowingAttackMessage)
                          _buildAttackMessage(gameState),

                        if (gameState.isShowingEnemyTurnMessage)
                          _buildEnemyTurnMessage(gameState),

                        // ★ 追加：DefeatOverlay
                        if (gameState.isShowingDefeatOverlay)
                          DefeatOverlay(
                            onComplete: gameState.onDefeatOverlayComplete,
                            isLastEnemy: gameState.isLastEnemyDefeated,
                          ),

                        // ★ GameOverOverlayを追加
                        if (gameState.isShowingGameOver)
                          GameOverOverlay(
                            enemyHP: gameState.currentEnemy.currentHp,
                            onBackToQuestSelect: () async {
                              await gameState.handleGameOverBack();
                              if (context.mounted) {
                                Navigator.of(context).pop(); // questSelectへ戻る
                              }
                            },
                          ),

                        // ★ クエストクリアオーバーレイを追加
                        if (gameState.isShowingQuestClear)
                          QuestClearOverlay(
                            onBackToQuestSelect: () async {
                              await gameState.handleQuestClearBack();
                              if (context.mounted) {
                                Navigator.of(
                                  context,
                                ).pop(true); // questSelectへ戻る
                              }
                            },
                          ),

                        // ★ デバッグパネルを追加（開発モードのみ）
                        if (kDebugMode) const DebugPanel(),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  // 敵スプライトにGlobalKeyを設定
  final GlobalKey _enemySpriteKey = GlobalKey();

  // プレイヤーの攻撃メッセージ
  // アニメーション付き敵スプライト
  Widget _buildAnimatedEnemySprite(QuestGameState gameState) {
    double widthRatio;
    double heightRatio;

    if (gameState.currentQuestIdIndex == 2) {
      widthRatio = 0.4;
      heightRatio = 0.48;
    } else {
      widthRatio = 0.4;
      heightRatio = 0.48;
    }

    final screenWidth = MediaQuery.of(context).size.width;
    final screenHeight = MediaQuery.of(context).size.height;

    return AnimatedBuilder(
      animation: Listenable.merge([
        _enemyEntranceController,
        _enemyBreathingController, // ★ 追加：呼吸アニメーションも監視
      ]),
      builder: (context, child) {
        final baseContainer = RepaintBoundary(
          key: _enemySpriteKey,
          child: Container(
            width: screenWidth * widthRatio,
            height: screenHeight * heightRatio,
            decoration: BoxDecoration(
              image: DecorationImage(
                image: AssetImage(gameState.currentEnemy.imagePath),
                fit: BoxFit.contain,
              ),
            ),
          ),
        );

        // 登場アニメーション完了済みかチェック
        final isEntranceCompleted = gameState.isEnemyEntranceCompleted(
          gameState.currentEnemyIndex,
        );

        if (isEntranceCompleted) {
          // ★ 修正：登場完了後は呼吸アニメーションを適用
          return Transform.scale(
            scale: _enemyBreathingScale.value,
            child: baseContainer,
          );
        }

        // 登場アニメーション中
        final slideValue = Curves.elasticOut.transform(
          _enemyEntranceController.value,
        );
        return Transform.translate(
          offset: Offset(0, (1 - slideValue) * -200),
          child: Opacity(
            opacity: _enemyEntranceController.value,
            child: baseContainer,
          ),
        );
      },
    );
  }

  // ヘルパー関数（クラスの外側に配置）
  String toFixedLikeJS(double value, int fractionDigits) {
    if (value.isNaN) return 'NaN';
    if (value.isInfinite) return value.isNegative ? '-Infinity' : 'Infinity';
    if (value == 0.0 && value.isNegative) return '0.${'0' * fractionDigits}';
    return value.toStringAsFixed(fractionDigits);
  }

  Widget _buildPlayerHP(QuestGameState gameState) {
    final displayHP = gameState.playerHP;
    final remainingCalories = gameState.playerHP < 0
        ? gameState.playerHP.abs()
        : 0.0;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        children: [
          AnimatedBuilder(
            animation: _playerHpScale,
            builder: (context, child) {
              return Transform.scale(
                scale: _playerHpScale.value,
                child: _AnimatedHPText(
                  targetHP: displayHP, // ← マイナス値も含めて渡す
                  duration: const Duration(milliseconds: 500),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              );
            },
          ),
          if (gameState.playerHP < 0)
            Text(
              'HP0脱出まであと${toFixedLikeJS(remainingCalories, 2)}kcal頑張って!',
              style: const TextStyle(color: Colors.yellowAccent, fontSize: 14),
            ),
        ],
      ),
    );
  }

  final GlobalKey _enemyHpKey = GlobalKey();

  Widget _buildEnemyInfo(QuestGameState gameState) {
    final enemy = gameState.currentEnemy;
    return Container(
      key: _enemyHpKey,
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          // ★ 爆発中は名前も非表示
          if (!gameState.isShowingDefeatExplosion)
            Text(
              enemy.name,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 24,
                fontWeight: FontWeight.bold,
              ),
            ),

          const SizedBox(height: 8),

          // ★ 爆発中はHPも非表示
          if (!gameState.isShowingDefeatExplosion)
            AnimatedBuilder(
              animation: _enemyHpScale,
              builder: (context, child) {
                return Transform.scale(
                  scale: _enemyHpScale.value,
                  child: _AnimatedEnemyHPText(
                    targetHP: enemy.currentHp.toDouble(),
                    duration: const Duration(milliseconds: 500),
                    style: const TextStyle(color: Colors.white, fontSize: 20),
                  ),
                );
              },
            ),

          if (gameState.isAttackBarVisible) ...[
            const SizedBox(height: 16),
            _buildAttackBar(gameState),
          ],
        ],
      ),
    );
  }

  Widget _buildAttackBar(QuestGameState gameState) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final containerWidth = MediaQuery.of(context).size.width * 0.7692;
        final containerHeight = MediaQuery.of(context).size.width * 0.0769;
        final indicatorWidth = 10.0;

        // ★ 追加：gameStateに実際のcontainerWidthを伝える
        WidgetsBinding.instance.addPostFrameCallback((_) {
          gameState.updateAttackBarDimensions(containerWidth, indicatorWidth);
        });

        return Column(
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                // 攻撃バー本体
                Container(
                  width: containerWidth,
                  height: containerHeight,
                  decoration: BoxDecoration(
                    color: Colors.grey[300],
                    border: Border.all(color: Colors.black),
                  ),
                  child: Stack(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: List.generate(
                          gameState.shuffledNumbers.length,
                          (index) {
                            final isFlashing =
                                gameState.flashingLabelIndex == index;
                            final intensity = gameState.flashIntensity;

                            return Expanded(
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 50),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  gradient: isFlashing
                                      ? RadialGradient(
                                          colors: [
                                            // 中心: 黄色から白へのグラデーション（intensity依存）
                                            Color.lerp(
                                              Colors.yellow,
                                              Colors.white,
                                              intensity * 0.8,
                                            )!,
                                            // 中間: 黄色（透明度をintensityで制御）
                                            Colors.yellow.withValues(
                                              alpha: 0.9 * intensity,
                                            ),
                                            // 外側: オレンジ（透明度をintensityで制御）
                                            Colors.orange.withValues(
                                              alpha: 0.5 * intensity,
                                            ),
                                          ],
                                          stops: const [0.0, 0.6, 1.0],
                                        )
                                      : null,
                                  border:
                                      index <
                                          gameState.shuffledNumbers.length - 1
                                      ? const Border(
                                          right: BorderSide(color: Colors.grey),
                                        )
                                      : null,
                                ),
                                child: Text(
                                  '${gameState.shuffledNumbers[index]}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: isFlashing
                                        ? Colors.black
                                        : Colors.black87,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      AnimatedPositioned(
                        duration: const Duration(milliseconds: 16),
                        curve: Curves.linear,
                        left: gameState.indicatorPosition,
                        top: 0,
                        child: Container(
                          width: indicatorWidth,
                          height: containerHeight,
                          color: Colors.red,
                        ),
                      ),
                    ],
                  ),
                ),

                // ★ 眩しい発光オーバーレイ
                if (gameState.flashingLabelIndex >= 0)
                  Positioned(
                    left:
                        (containerWidth / gameState.shuffledNumbers.length) *
                        gameState.flashingLabelIndex,
                    top: -10,
                    child: Container(
                      width: containerWidth / gameState.shuffledNumbers.length,
                      height: containerHeight + 20,
                      decoration: BoxDecoration(
                        boxShadow: [
                          // 第1層: 黄色の強い光（intensityで強度調整）
                          BoxShadow(
                            color: Colors.yellow.withValues(
                              alpha: 0.6 * gameState.flashIntensity,
                            ),
                            blurRadius: 30,
                            spreadRadius: 15,
                          ),
                          // 第2層: 白い光（より広範囲）
                          BoxShadow(
                            color: Colors.white.withValues(
                              alpha: 0.4 * gameState.flashIntensity,
                            ),
                            blurRadius: 20,
                            spreadRadius: 10,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _buildButtonArea(QuestGameState gameState) {
    // ★ シンプルに playerHP が 0 以下かチェック
    final bool isHpZeroOrLess = gameState.playerHP <= 0;

    // 攻撃ボタンの無効化条件
    final bool isAttackButtonLocked =
        isHpZeroOrLess ||
        gameState.isEnemyTurn ||
        gameState.areButtonsDisabled ||
        gameState.isAttackBarVisible;

    // 逃げるボタンの無効化条件（HP0以下のときは有効にする）
    final bool isEscapeButtonLocked =
        !isHpZeroOrLess &&
        (gameState.isEnemyTurn ||
            gameState.areButtonsDisabled ||
            gameState.isAttackBarVisible);

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).size.height * 0.02, // 画面高さの2%
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _buildIconButton(
            icon: Icons.gavel,
            label: '攻撃する!',
            onPressed: isAttackButtonLocked
                ? null
                : () => gameState.startAttack(),
          ),
          _buildIconButton(
            icon: Icons.directions_run,
            label: '逃げる!',
            onPressed: isEscapeButtonLocked
                ? null
                : () async {
                    // ★ cleanupOnExit の完了を待つ
                    await gameState.cleanupOnExit();
                    if (!mounted) return;

                    // ★ 少し待機して保存を確実にする
                    await Future.delayed(const Duration(milliseconds: 100));
                    if (!mounted) return;

                    Navigator.of(context).pop();
                  },
          ),
        ],
      ),
    );
  }

  // 攻撃メッセージのWidget（3秒表示）
  Widget _buildAttackMessage(QuestGameState gameState) {
    return Positioned.fill(
      child: GestureDetector(
        onTap: () {
          gameState.skipAttackMessage();
        },
        child: Container(
          color: Colors.black.withValues(alpha: 0.8), // HTML版と同じ背景
          // ★ 修正: Center の代わりに Stack + Align を使用
          child: Stack(
            children: [
              // ★ HTML版の align-items: center, justify-content: center を再現
              Align(
                alignment: Alignment.center,
                child: AnimatedBuilder(
                  animation: _attackMessageController,
                  builder: (context, child) {
                    final position = _attackMessagePosition.value;
                    final opacity = _attackMessageOpacity.value;
                    final scale = _attackMessageScale.value;
                    final rotateY = _attackMessageRotationY.value;

                    // 画面幅を取得してレスポンシブ対応
                    final screenWidth = MediaQuery.of(context).size.width;
                    final baseFontSize =
                        screenWidth * 0.1333; // 52px / 390px = 約13.33%

                    return Opacity(
                      opacity: opacity,
                      child: Transform(
                        alignment: Alignment.center,
                        transform: Matrix4.identity()
                          ..setEntry(3, 2, 0.001) // 透視投影(perspective: 1000px)
                          ..translateByDouble(
                            position.dx,
                            position.dy,
                            0.0,
                            1.0,
                          )
                          ..rotateY(rotateY)
                          ..scaleByDouble(scale, scale, scale, 1.0),
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: screenWidth * 0.1026, // 40px / 390px
                            vertical: screenWidth * 0.0513, // 20px / 390px
                          ),
                          decoration: BoxDecoration(
                            color: Colors.transparent, // HTML版は透明
                            borderRadius: BorderRadius.circular(
                              screenWidth * 0.0308, // 12px / 390px
                            ),
                          ),
                          child: Text(
                            '襲撃開始',
                            softWrap: false,
                            maxLines: 1,
                            overflow: TextOverflow.visible,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: baseFontSize,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 2,
                              shadows: const [
                                Shadow(
                                  color: Colors.black54,
                                  blurRadius: 20,
                                  offset: Offset(0, 5),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildIconButton({
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
  }) {
    final isEnabled = onPressed != null;
    return SizedBox(
      width: MediaQuery.of(context).size.width * 0.26,
      height: MediaQuery.of(context).size.width * 0.18, // ← 0.075 → 0.18に変更
      child: IgnorePointer(
        // ← 追加（ボタンが無効の時だけ）
        ignoring: !isEnabled,
        child: ElevatedButton(
          onPressed: onPressed,
          style: ElevatedButton.styleFrom(
            backgroundColor: isEnabled ? const Color(0xFF444444) : Colors.grey,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: Colors.white, size: 20),
              const SizedBox(height: 4),
              Text(
                label,
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // 敵ターンメッセージWidget
  Widget _buildEnemyTurnMessage(QuestGameState gameState) {
    // ← 引数を追加
    return Positioned.fill(
      child: GestureDetector(
        onTap: () {
          // ★ 修正：引数のgameStateを直接使用
          gameState.skipEnemyTurnMessage();
        },
        child: Container(
          color: Colors.black.withValues(alpha: 0.8),
          child: Center(
            child: AnimatedBuilder(
              animation: _enemyTurnMessageController,
              builder: (context, child) {
                final position = _enemyTurnMessagePosition.value;
                final opacity = _enemyTurnMessageOpacity.value;
                final scale = _enemyTurnMessageScale.value;
                final rotateY = _enemyTurnMessageRotationY.value;

                final screenWidth = MediaQuery.of(context).size.width;
                final baseFontSize = screenWidth * 0.1333;

                return Opacity(
                  opacity: opacity,
                  child: Transform(
                    alignment: Alignment.center,
                    transform: Matrix4.identity()
                      ..setEntry(3, 2, 0.001)
                      ..translateByDouble(position.dx, position.dy, 0.0, 1.0)
                      ..rotateY(rotateY)
                      ..scaleByDouble(scale, scale, scale, 1.0),
                    child: Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: screenWidth * 0.1026,
                        vertical: screenWidth * 0.0513,
                      ),
                      child: Text(
                        '反撃をかわせ',
                        softWrap: false,
                        maxLines: 1,
                        overflow: TextOverflow.visible,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: baseFontSize,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 2,
                          shadows: const [
                            Shadow(
                              color: Colors.black54,
                              blurRadius: 20,
                              offset: Offset(0, 5),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

// ★ HTML版に近い爆発エフェクト
class _EnhancedExplosionEffect extends StatefulWidget {
  final Offset center;
  final VoidCallback onComplete;
  final Size screenSize;

  const _EnhancedExplosionEffect({
    required this.center,
    required this.onComplete,
    required this.screenSize,
  });

  @override
  State<_EnhancedExplosionEffect> createState() =>
      _EnhancedExplosionEffectState();
}

class _EnhancedExplosionEffectState extends State<_EnhancedExplosionEffect>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  // HTML版の3つの炎レイヤー用アニメーション
  late Animation<double> _flameCore;
  late Animation<double> _flameMid;
  late Animation<double> _flameOuter;
  late Animation<double> _flash;

  @override
  void initState() {
    super.initState();

    // HTML: 最長1160ms (980ms + 180ms delay)
    _controller = AnimationController(
      duration: const Duration(milliseconds: 1200),
      vsync: this,
    );

    // flame-core: 520ms, 遅延なし
    _flameCore = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.0, 0.433, curve: Curves.easeOut),
    );

    // flame-mid: 720ms, 遅延80ms
    _flameMid = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.067, 0.667, curve: Curves.easeOut),
    );

    // flame-outer: 980ms, 遅延160ms
    _flameOuter = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.133, 0.95, curve: Curves.easeOut),
    );

    // flash: 240ms
    _flash = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.0, 0.2, curve: Curves.easeOut),
    );

    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return CustomPaint(
          painter: _HtmlAccurateExplosionPainter(
            center: widget.center,
            screenSize: widget.screenSize,
            coreProgress: _flameCore.value,
            midProgress: _flameMid.value,
            outerProgress: _flameOuter.value,
            flashProgress: _flash.value,
          ),
          size: Size.infinite,
        );
      },
    );
  }
}

class _HtmlAccurateExplosionPainter extends CustomPainter {
  final Offset center;
  final Size screenSize;
  final double coreProgress;
  final double midProgress;
  final double outerProgress;
  final double flashProgress;

  _HtmlAccurateExplosionPainter({
    required this.center,
    required this.screenSize,
    required this.coreProgress,
    required this.midProgress,
    required this.outerProgress,
    required this.flashProgress,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final explosionSizes = _getScaledExplosionSizes();

    // 1. 外側の炎リング（最背面）
    _drawFlameRing(
      canvas,
      explosionSizes['outer']!,
      outerProgress,
      _outerColors(),
      delay: 0.16, // HTML: 160ms
    );

    // 2. 中間の炎リング
    _drawFlameRing(
      canvas,
      explosionSizes['mid']!,
      midProgress,
      _midColors(),
      delay: 0.08, // HTML: 80ms
    );

    // 3. 内側の炎リング（最前面）
    _drawFlameRing(
      canvas,
      explosionSizes['inner']!,
      coreProgress,
      _coreColors(),
      delay: 0.0,
    );

    // 4. フラッシュ（中心の明るい光）
    _drawFlash(canvas, explosionSizes['scale']!);

    // 5. パーティクル（破片）
    _drawParticles(canvas, explosionSizes['scale']!);
  }

  // HTMLと同じカラー定義
  List<Color> _coreColors() => [
    const Color(0xFFFFFAC8), // rgba(255, 250, 200, 1)
    const Color(0xFFFFB446), // rgba(255, 180, 70, 0.95)
    const Color(0xFFE65A1E), // rgba(230, 90, 30, 0.9)
    const Color(0xFFA02814), // rgba(160, 40, 20, 0.7)
  ];

  List<Color> _midColors() => [
    const Color(0xFFFFDC96), // rgba(255, 220, 150, 0.95)
    const Color(0xFFFF8C32), // rgba(255, 140, 50, 0.9)
    const Color(0xFFC8461E), // rgba(200, 70, 30, 0.75)
  ];

  List<Color> _outerColors() => [
    const Color(0xFFFFB45A), // rgba(255, 180, 90, 0.9)
    const Color(0xFFDC5A28), // rgba(220, 90, 40, 0.7)
    const Color(0xFF8C1E14), // rgba(140, 30, 20, 0.5)
  ];

  void _drawFlameRing(
    Canvas canvas,
    double baseRadius,
    double progress,
    List<Color> colors, {
    double delay = 0.0,
  }) {
    // HTML: transform: scale(0.45) translateY(0) rotate(0deg)
    //        -> scale(3.6) translateY(-36px) rotate(8deg)
    final scale = 0.45 + (3.6 - 0.45) * progress;
    final translateY = -36.0 * progress;
    final rotate = 8.0 * progress * (pi / 180);

    // HTML: opacity: 1 -> 0.95 (45%) -> 0
    double opacity;
    if (progress < 0.45) {
      opacity = 1.0 - (1.0 - 0.95) * (progress / 0.45);
    } else {
      opacity = 0.95 * (1.0 - (progress - 0.45) / 0.55);
    }

    final radius = baseRadius * scale;

    canvas.save();
    canvas.translate(center.dx, center.dy + translateY);
    canvas.rotate(rotate);

    // HTML: radial-gradient(circle at 50% 40%, ...)
    final paint = Paint()
      ..shader = RadialGradient(
        center: const Alignment(0.0, -0.2), // 50% 40%
        colors: [
          colors[0].withValues(alpha: opacity),
          colors[1].withValues(alpha: opacity * 0.95),
          colors.length > 2
              ? colors[2].withValues(alpha: opacity * 0.75)
              : Colors.transparent,
          Colors.transparent,
        ],
        stops: colors.length > 2
            ? const [0.0, 0.35, 0.6, 0.9]
            : const [0.0, 0.35, 0.6, 1.0],
      ).createShader(Rect.fromCircle(center: Offset.zero, radius: radius))
      ..blendMode = BlendMode.screen
      ..maskFilter = MaskFilter.blur(
        BlurStyle.normal,
        _getBlurRadius(progress),
      );

    canvas.drawCircle(Offset.zero, radius, paint);
    canvas.restore();
  }

  double _getBlurRadius(double progress) {
    // HTML: blur(2px) -> blur(18px)
    return 2.0 + 16.0 * progress;
  }

  void _drawFlash(Canvas canvas, double scale) {
    // HTML: flame-flash 40px -> 104px (scale 2.6)
    final baseSize = 40.0 * scale;
    final size = baseSize * (0.6 + 2.0 * flashProgress);
    final opacity = (1.0 - flashProgress).clamp(0.0, 1.0);

    final paint = Paint()
      ..shader = RadialGradient(
        colors: [
          Color.lerp(
            const Color(0xFFFFFFDC),
            const Color(0xFFFFFFF0),
            flashProgress,
          )!.withValues(alpha: opacity),
          const Color(0xFFFFC850).withValues(alpha: opacity * 0.95),
          const Color(0xFFFF7828).withValues(alpha: opacity * 0.6),
          Colors.transparent,
        ],
        stops: const [0.0, 0.35, 0.6, 0.85],
      ).createShader(Rect.fromCircle(center: center, radius: size))
      ..blendMode = BlendMode.screen
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.0);

    canvas.drawCircle(center, size, paint);
  }

  void _drawParticles(Canvas canvas, double scale) {
    final random = Random(42);

    for (int i = 0; i < 20; i++) {
      final progress = coreProgress;
      final angle = (i / 20) * 2 * pi;

      // HTML: 30 + random * 120
      final baseDistance = (30.0 + random.nextDouble() * 120.0) * scale;
      final distance = baseDistance * progress;

      final particlePos = Offset(
        center.dx + distance * cos(angle),
        center.dy + distance * sin(angle),
      );

      final baseSize = 8.0 * scale;
      final size = baseSize * (1.0 - progress * 0.3);
      final opacity = (1.0 - progress).clamp(0.0, 1.0);

      // グローエフェクト
      final glowPaint = Paint()
        ..color = const Color(0xFFFF781E).withValues(alpha: opacity * 0.6)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10.0);

      canvas.drawCircle(particlePos, size, glowPaint);

      // パーティクル本体
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [
            const Color(0xFFFFDC78).withValues(alpha: opacity),
            const Color(0xFFFF5028).withValues(alpha: opacity * 0.9),
          ],
          stops: const [0.0, 0.6],
        ).createShader(Rect.fromCircle(center: particlePos, radius: size))
        ..blendMode = BlendMode.screen
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.6);

      canvas.drawCircle(particlePos, size, paint);
    }
  }

  Map<String, double> _getScaledExplosionSizes() {
    const baseWidth = 390.0;
    const baseHeight = 844.0;
    const baseInner = 60.0;
    const baseMid = 120.0;
    const baseOuter = 200.0;

    final scaleW = screenSize.width / baseWidth;
    final scaleH = screenSize.height / baseHeight;
    final scale = min(scaleW, scaleH);

    return {
      'inner': baseInner * scale,
      'mid': baseMid * scale,
      'outer': baseOuter * scale,
      'scale': scale,
    };
  }

  @override
  bool shouldRepaint(_HtmlAccurateExplosionPainter oldDelegate) {
    return oldDelegate.coreProgress != coreProgress ||
        oldDelegate.midProgress != midProgress ||
        oldDelegate.outerProgress != outerProgress ||
        oldDelegate.flashProgress != flashProgress;
  }
}

// ==============================================
// 砂埃パーティクルエフェクトWidget
// ==============================================
class _DustParticleEffect extends StatefulWidget {
  final Offset enemyPosition;
  final VoidCallback onComplete;

  const _DustParticleEffect({
    required this.enemyPosition,
    required this.onComplete,
  });

  @override
  State<_DustParticleEffect> createState() => _DustParticleEffectState();
}

class _DustParticleEffectState extends State<_DustParticleEffect>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  final List<_Particle> _particles = [];

  @override
  void initState() {
    super.initState();

    _controller = AnimationController(
      duration: const Duration(milliseconds: 700),
      vsync: this,
    );

    _generateParticles();

    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        widget.onComplete();
      }
    });

    _controller.forward();
  }

  void _generateParticles() {
    final random = Random();
    const particleCount = 12;

    for (int i = 0; i < particleCount; i++) {
      final isLeft = i < particleCount / 2;

      final baseAngle = isLeft ? pi : 0.0;
      final spreadAngle = (random.nextDouble() - 0.5) * (pi / 4);
      final angle = baseAngle + spreadAngle;

      final distance = 80.0 + random.nextDouble() * 80.0;

      _particles.add(
        _Particle(
          startX: 0, // ★ 相対座標に変更
          startY: 0, // ★ 相対座標に変更
          angle: angle,
          distance: distance,
          size: 8.0 + random.nextDouble() * 18.0,
          color: Color.lerp(
            const Color(0xFFC8B496),
            const Color(0xFF96785A),
            random.nextDouble(),
          )!,
        ),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // ★ 修正：固定サイズを指定
    const effectSize = 200.0; // パーティクルの最大飛距離 × 2

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return SizedBox(
          width: effectSize,
          height: effectSize,
          child: CustomPaint(
            size: const Size(effectSize, effectSize), // ★ 固定サイズ
            painter: _DustParticlePainter(
              particles: _particles,
              progress: _controller.value,
            ),
          ),
        );
      },
    );
  }
}

// パーティクルデータクラス
class _Particle {
  final double startX; // 使用しない（互換性のため残す）
  final double startY; // 使用しない（互換性のため残す）
  final double angle;
  final double distance;
  final double size;
  final Color color;

  _Particle({
    required this.startX,
    required this.startY,
    required this.angle,
    required this.distance,
    required this.size,
    required this.color,
  });
}

// パーティクル描画
class _DustParticlePainter extends CustomPainter {
  final List<_Particle> particles;
  final double progress;

  _DustParticlePainter({required this.particles, required this.progress});

  @override
  void paint(Canvas canvas, Size size) {
    // ★ キャンバスの中心を基準にする
    final centerX = size.width / 2;
    final centerY = size.height / 2;

    for (final particle in particles) {
      final easedProgress = Curves.easeOut.transform(progress);

      // ★ 中心からの相対位置を計算
      final dx =
          centerX + cos(particle.angle) * particle.distance * easedProgress;
      final dy =
          centerY + sin(particle.angle) * particle.distance * easedProgress;

      final opacity = 1.0 - progress;

      final paint = Paint()
        ..color = particle.color.withValues(alpha: opacity * 0.7)
        ..style = PaintingStyle.fill;

      canvas.drawCircle(
        Offset(dx, dy),
        particle.size * (1.0 - progress * 0.3),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_DustParticlePainter oldDelegate) {
    return oldDelegate.progress != progress;
  }
}

class _DamageLabel extends StatefulWidget {
  final int damage;
  final Offset position;
  final VoidCallback onComplete;

  const _DamageLabel({
    super.key,
    required this.damage,
    required this.position,
    required this.onComplete,
  });

  @override
  State<_DamageLabel> createState() => _DamageLabelState();
}

class _DamageLabelState extends State<_DamageLabel>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _opacityAnimation;
  late Animation<Offset> _positionAnimation;
  late Animation<double> _scaleAnimation;

  @override
  void initState() {
    super.initState();

    // HTML版: 1s ease-out forwards
    _controller = AnimationController(
      duration: const Duration(milliseconds: 1000),
      vsync: this,
    );

    // HTML版: 0% opacity:0, 20% opacity:1, 100% opacity:0
    _opacityAnimation = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 0.0,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeOut)),
        weight: 20,
      ),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.0,
          end: 0.0,
        ).chain(CurveTween(curve: Curves.easeOut)),
        weight: 80,
      ),
    ]).animate(_controller);

    // HTML版: translateY(0px) -> translateY(-50px)
    _positionAnimation = Tween<Offset>(
      begin: const Offset(0, 0),
      end: const Offset(0, -50),
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));

    // HTML版: scale(1.2) -> scale(1)
    _scaleAnimation = Tween<double>(
      begin: 1.2,
      end: 1.0,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));

    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        widget.onComplete();
      }
    });

    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  // HTML版のCSS変数ベースのフォントサイズ計算
  double _calculateFontSize() {
    const baseWidth = 390.0; // iPhone12Pro基準
    const baseHeight = 844.0;
    const baseFont = 28.0; // --base-damage-label-font

    final screenWidth = MediaQuery.of(context).size.width;
    final screenHeight = MediaQuery.of(context).size.height;

    // HTML版: min(vw, vh)
    final fontVw = (baseFont / baseWidth) * screenWidth;
    final fontVh = (baseFont / baseHeight) * screenHeight;

    return min(fontVw, fontVh);
  }

  @override
  Widget build(BuildContext context) {
    // 正規化（HTML版のnormalizeMinusZero相当）
    final normalizedDamage = (widget.damage == -0) ? 0 : widget.damage;
    final displayText = normalizedDamage == 0 ? "0" : "-$normalizedDamage";

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return Positioned(
          left: widget.position.dx,
          top: widget.position.dy + _positionAnimation.value.dy,
          child: Transform.scale(
            scale: _scaleAnimation.value,
            child: Opacity(
              opacity: _opacityAnimation.value,
              child: Text(
                displayText,
                style: TextStyle(
                  fontSize: _calculateFontSize(),
                  fontWeight: FontWeight.bold,
                  color: Colors.red,
                  // HTML版: text-shadow: 1px 1px 2px black
                  shadows: const [
                    Shadow(
                      color: Colors.black,
                      blurRadius: 2,
                      offset: Offset(1, 1),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _FloatingZeroLabel extends StatefulWidget {
  final VoidCallback onComplete;

  const _FloatingZeroLabel({super.key, required this.onComplete});

  @override
  State<_FloatingZeroLabel> createState() => _FloatingZeroLabelState();
}

class _FloatingZeroLabelState extends State<_FloatingZeroLabel>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _opacityAnimation;
  late Animation<double> _clipAnimation;

  @override
  void initState() {
    super.initState();

    // HTML版: 1.2s (1200ms)
    _controller = AnimationController(
      duration: const Duration(milliseconds: 1200),
      vsync: this,
    );

    // 不透明度アニメーション
    // 0%〜50%: opacity 1.0
    // 50%〜100%: opacity 1.0 → 0.0
    _opacityAnimation = TweenSequence<double>([
      TweenSequenceItem(tween: ConstantTween<double>(1.0), weight: 50),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.0,
          end: 0.0,
        ).chain(CurveTween(curve: Curves.easeOut)),
        weight: 50,
      ),
    ]).animate(_controller);

    // クリップアニメーション（下から消える効果）
    // 0%〜50%: clip 0% (全体表示)
    // 50%〜100%: clip 0% → 100% (下から消える)
    _clipAnimation = TweenSequence<double>([
      TweenSequenceItem(tween: ConstantTween<double>(0.0), weight: 50),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 0.0,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeOut)),
        weight: 50,
      ),
    ]).animate(_controller);

    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        widget.onComplete();
      }
    });

    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  // HTML版のスケール計算を再現
  double _calculateFontSize() {
    const baseWidth = 390.0; // iPhone12Pro基準
    const baseFont = 36.0; // 基準フォントサイズ

    final screenWidth = MediaQuery.of(context).size.width;
    final scale = screenWidth / baseWidth;

    return baseFont * scale;
  }

  @override
  Widget build(BuildContext context) {
    final gameState = Provider.of<QuestGameState>(context, listen: false);
    final enemyHpPosition = gameState.enemyHpPosition;

    // フォールバック位置（敵HP位置が取得できない場合）
    final fallbackLeft = MediaQuery.of(context).size.width / 2;
    final fallbackTop = MediaQuery.of(context).size.height * 0.25;

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return Positioned(
          left: enemyHpPosition?.dx ?? fallbackLeft,
          top: (enemyHpPosition?.dy ?? fallbackTop) + 50.0, // 20px下に表示
          child: Transform.translate(
            offset: Offset(-_calculateFontSize() / 2, 0),
            child: Opacity(
              opacity: _opacityAnimation.value,
              child: ClipRect(
                clipper: _BottomClipper(_clipAnimation.value),
                child: Text(
                  '0',
                  style: TextStyle(
                    fontSize: _calculateFontSize(),
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                    shadows: const [
                      Shadow(
                        color: Colors.black,
                        blurRadius: 2,
                        offset: Offset(1, 1),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// 下から消えるクリッパー
class _BottomClipper extends CustomClipper<Rect> {
  final double clipProgress;

  _BottomClipper(this.clipProgress);

  @override
  Rect getClip(Size size) {
    // clipProgress 0.0 → 1.0 で下から上に向かって消える
    final clipHeight = size.height * (1.0 - clipProgress);
    return Rect.fromLTWH(0, 0, size.width, clipHeight);
  }

  @override
  bool shouldReclip(_BottomClipper oldClipper) {
    return oldClipper.clipProgress != clipProgress;
  }
}

class Quest2Page extends StatelessWidget {
  const Quest2Page({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('ノーマルモード')),
      body: const Center(child: Text('Quest 2ページ（実装予定）')),
    );
  }
}

class Quest3Page extends StatelessWidget {
  const Quest3Page({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('細マッチョモード')),
      body: const Center(child: Text('Quest 3ページ（実装予定）')),
    );
  }
}

class Quest4Page extends StatelessWidget {
  const Quest4Page({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('マッチョモード')),
      body: const Center(child: Text('Quest 4ページ（実装予定）')),
    );
  }
}

class Quest5Page extends StatelessWidget {
  const Quest5Page({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('ボディービルモード')),
      body: const Center(child: Text('Quest 5ページ（実装予定）')),
    );
  }
}

class Quest6Page extends StatelessWidget {
  const Quest6Page({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('世紀末モード')),
      body: const Center(child: Text('Quest 6ページ（実装予定）')),
    );
  }
}

// 新しく作成する共通Widget（「クリア」のハンコの表示）
class CommonStampWidget extends StatelessWidget {
  final Size? size; // 指定がない場合は親に合わせる

  const CommonStampWidget({super.key, this.size});

  @override
  Widget build(BuildContext context) {
    // サイズ指定がある場合はSizedBoxで囲む（アニメーション用）
    // 指定がない場合はContainerのみ（Positioned.fill用）
    Widget content = Container(
      width: size?.width, // サイズ指定があれば適用
      height: size?.height, // サイズ指定があれば適用
      decoration: BoxDecoration(
        color: const Color(0x1FED6262),
        border: Border.all(color: const Color(0xF5B41414), width: 10),
        borderRadius: BorderRadius.circular(10),
      ),
      child: const Center(
        child: Text(
          'クリア',
          style: TextStyle(
            fontSize: 60,
            fontWeight: FontWeight.w900,
            color: Color(0xFFDC1E01),
          ),
        ),
      ),
    );

    return Material(type: MaterialType.transparency, child: content);
  }
}

class _QuestSelectPageState extends State<QuestSelectPage>
    with TickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  final List<Map<String, dynamic>> _quests = [
    {'id': 1, 'name': 'わがままボディーモード', 'description': '初練者用のクエストだぞ！！'},
    {'id': 2, 'name': 'ノーマルモード', 'description': '生半可な気持ちでは戦えないぞ！！'},
    {'id': 3, 'name': '細マッチョモード', 'description': 'ここから難しくなるぞ！！'},
    {'id': 4, 'name': 'マッチョモード', 'description': '自慢の刺客の登場だ！！'},
    {'id': 5, 'name': 'ボディービルモード', 'description': '君への最後の試練だ！！'},
    {'id': 6, 'name': '世紀末モード', 'description': '乗り越えられるなら'},
  ];

  // ★ 追加：破棄済みフラグ
  bool _isDisposed = false;

  // ★ 追加：連続アニメーション実行中フラグ
  bool _isPlayingSequentialAnimation = false;

  // ★ 追加：画面全体をブロックするオーバーレイ
  OverlayEntry? _blockingOverlayEntry;

  // ★ 追加：進行中のCompleterを追跡
  final List<Completer<void>> _activeCompleters = [];

  // ★ 追加：カードアニメーション開始フラグ
  int? _cardAnimationStartedQuestId;

  final Map<int, GlobalKey> _cardKeys = {};

  // ★ 追加：フェードイン用のマップ
  final Map<int, double> _stampOpacity = {};

  final Map<int, double> _backgroundOpacity = {};

  // ★ 追加：解放演出中のクエストIDを管理
  int? _unlockingQuestId;

  // ★ 追加：各種アニメーション値を管理
  final Map<int, AnimationController?> _overlayControllers = {};
  final Map<int, AnimationController?> _floatControllers = {};
  final Map<int, AnimationController?> _scaleControllers = {};
  final Map<int, AnimationController?> _glowControllers = {};
  final Map<int, AnimationController?> _chainBurstControllers = {};
  final Map<int, AnimationController?> _globalGlowControllers = {};

  // ★ 追加: 解放演出用の音声プレイヤー
  final AudioPlayer _unlockSoundPlayer = AudioPlayer();
  bool _isUnlockSoundInitialized = false;
  double _currentUnlockVolume = 1.0;

  // ★ 新規追加：鎖が外れる音用
  final AudioPlayer _chainBurstSoundPlayer = AudioPlayer();
  bool _isChainBurstSoundInitialized = false;

  // ★ 新規追加：光エフェクト音用
  final AudioPlayer _flashSoundPlayer = AudioPlayer();
  bool _isFlashSoundInitialized = false;
  double _currentFlashVolume = 1.0;

  // ★ 新規追加：画面全体をブロックするオーバーレイを表示
  void _showBlockingOverlay() {
    if (_blockingOverlayEntry != null) return;

    if (kDebugMode)
      debugPrint('[Blocking] ⚠️ Creating overlay - Current stack:');
    if (kDebugMode) debugPrint('${StackTrace.current}'); // ★ どこから呼ばれたか記録

    final overlay = Overlay.of(context, rootOverlay: true);

    _blockingOverlayEntry = OverlayEntry(
      builder: (context) => Positioned.fill(
        child: AbsorbPointer(
          absorbing: true,
          child: Container(color: Colors.transparent),
        ),
      ),
    );

    overlay.insert(_blockingOverlayEntry!);
    if (kDebugMode)
      debugPrint(
        '[Blocking] ✅ Overlay inserted - ID: ${_blockingOverlayEntry.hashCode}',
      );
  }

  void _hideBlockingOverlay() {
    if (_blockingOverlayEntry == null) {
      if (kDebugMode) debugPrint('[Blocking] ⚠️ No overlay to remove');
      return;
    }

    if (kDebugMode)
      debugPrint(
        '[Blocking] 🗑️ Removing overlay - ID: ${_blockingOverlayEntry.hashCode}',
      );

    try {
      _blockingOverlayEntry!.remove();
      _blockingOverlayEntry = null;
      if (kDebugMode) debugPrint('[Blocking] ✅ Overlay removed successfully');
    } catch (e) {
      if (kDebugMode) debugPrint('[Blocking] ❌ Error removing overlay: $e');
      _blockingOverlayEntry = null;
    }
  }

  // ★ 鎖が外れる音の初期化
  Future<void> _initializeChainBurstSound() async {
    try {
      if (kDebugMode) debugPrint('[ChainBurst] Initializing sound...');

      await _chainBurstSoundPlayer.setSource(
        AssetSource('sounds/chainBurstSound.mp3'),
      );
      await Future.delayed(const Duration(milliseconds: 50));

      await _chainBurstSoundPlayer.setReleaseMode(ReleaseMode.stop);
      await _chainBurstSoundPlayer.setVolume(1.0);

      _isChainBurstSoundInitialized = true;
      if (kDebugMode)
        debugPrint('[ChainBurst] ✅ Sound initialized successfully');
    } catch (e, stackTrace) {
      if (kDebugMode) debugPrint('[ChainBurst] ❌ Failed to initialize: $e');
      if (kDebugMode) debugPrint('[ChainBurst] Stack trace: $stackTrace');
      _isChainBurstSoundInitialized = false;
    }
  }

  // ★ 光エフェクト音の初期化
  Future<void> _initializeFlashSound() async {
    try {
      if (kDebugMode) debugPrint('[FlashSound] Initializing sound...');

      await _flashSoundPlayer.setSource(AssetSource('sounds/flashSound2.mp3'));
      await Future.delayed(const Duration(milliseconds: 50));

      await _flashSoundPlayer.setReleaseMode(ReleaseMode.stop);
      await _flashSoundPlayer.setVolume(1.0);
      _currentFlashVolume = 1.0;

      _isFlashSoundInitialized = true;
      if (kDebugMode)
        debugPrint('[FlashSound] ✅ Sound initialized successfully');
    } catch (e, stackTrace) {
      if (kDebugMode) debugPrint('[FlashSound] ❌ Failed to initialize: $e');
      if (kDebugMode) debugPrint('[FlashSound] Stack trace: $stackTrace');
      _isFlashSoundInitialized = false;
    }
  }

  // ★ 追加：スタンプ管理用のSet
  final Set<int> _questsWithStamp = {};
  Future<void> _triggerCompleteOverlayAfterStamp() async {
    if (kDebugMode)
      debugPrint('[CompleteOverlay] Triggering after stamp animation');

    _hideBlockingOverlay();
    _showBlockingOverlay();

    try {
      final prefs = await SharedPreferences.getInstance();
      final user = FirebaseAuth.instanceFor(
        app: Firebase.app('app'),
      ).currentUser;
      if (user == null) {
        return; // ★ finallyで削除されるのでreturnのみ
      }

      final uid = user.uid;

      await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).update({
        'questProgress': '完全制覇',
        'currentEnemy': '完全制覇',
        'completeStatus': '完全制覇',
        'updatedAt': FieldValue.serverTimestamp(),
      });

      await prefs.remove('iconUnlockShown:$uid:icon13');

      final completeOverlayKey = '__showCompleteOverlay_${user.uid}';
      final flagData = json.encode({
        'ts': DateTime.now().millisecondsSinceEpoch,
        'msg': '完全制覇',
      });
      await prefs.setString(completeOverlayKey, flagData);

      if (!mounted) return;
      await _showCompleteVictoryOverlay();
    } catch (e) {
      if (kDebugMode) debugPrint('[CompleteOverlay] Failed: $e');
    } finally {
      // ★★★ 追加：必ずオーバーレイを削除 ★★★
      _hideBlockingOverlay();
      if (kDebugMode)
        debugPrint('[CompleteOverlay] Blocking overlay removed in finally');
    }
  }

  Future<void> _showCompleteVictoryOverlay() async {
    if (!mounted) return;

    await Future.delayed(const Duration(milliseconds: 300));
    if (!mounted) return;

    // ★ ダイアログ表示前にブロッキングオーバーレイが確実に存在することを確認
    if (_blockingOverlayEntry == null) {
      _showBlockingOverlay();
      await Future.delayed(const Duration(milliseconds: 50));
    }
    if (!mounted) return;

    await showDialog(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black.withValues(alpha: 0.9), // ★ 不透明に
      useRootNavigator: true,
      builder: (dialogContext) => PopScope(
        // ★ 戻るボタンも無効化
        canPop: false,
        child: CompleteVictoryOverlay(
          onComplete: () {
            Navigator.of(context, rootNavigator: true).pop();
          },
        ),
      ),
    );

    if (!mounted) return;
    await _prepareIcon13Unlock();
  }

  Future<void> _prepareIcon13Unlock() async {
    if (kDebugMode) debugPrint('[Icon13] === START: Preparing unlock ===');

    try {
      final prefs = await SharedPreferences.getInstance();
      final user = FirebaseAuth.instanceFor(
        app: Firebase.app('app'),
      ).currentUser;
      if (user == null) {
        if (kDebugMode) debugPrint('[Icon13] ERROR: User is null');
        return;
      }

      await prefs.setString('pendingIconUnlock_${user.uid}', 'icon13');
      await prefs.setInt(
        'iconUnlockTimestamp_${user.uid}',
        DateTime.now().millisecondsSinceEpoch,
      );

      if (kDebugMode) debugPrint('[Icon13] Redirecting to profile settings...');
      await Future.delayed(const Duration(milliseconds: 500));

      if (!mounted || !context.mounted) return;

      // ★★★ 追加:遷移前にオーバーレイを削除 ★★★
      _hideBlockingOverlay();
      if (kDebugMode)
        debugPrint('[Icon13] Blocking overlay removed BEFORE navigation');

      await Navigator.of(
        context,
        rootNavigator: false,
      ).push(NoAnimPageRoute(page: const ProfileSettingsPage()));

      if (kDebugMode)
        debugPrint('[Icon13] === END: Returned from ProfileSettingsPage ===');

      // ★★★ 削除または念のため再度呼ぶ ★★★
      // 既に削除済みなので、この行は削除しても問題ありません
      // _hideBlockingOverlay();
    } catch (e, stackTrace) {
      if (kDebugMode) debugPrint('[Icon13] FATAL ERROR: $e');
      if (kDebugMode) debugPrint('[Icon13] Stack trace: $stackTrace');
      _hideBlockingOverlay(); // ★ エラー時も削除
    }
  }

  @override
  void initState() {
    super.initState();
    _loadQuestProgress();

    _initializeUnlockSound();
    _initializeChainBurstSound();
    _initializeFlashSound();

    for (var quest in _quests) {
      _cardKeys[quest['id']] = GlobalKey(
        debugLabel: 'quest_card_${quest['id']}',
      );
      _backgroundOpacity[quest['id']] = 0.2;
    }

    // ★ 追加：quest6オーバーレイを最優先でチェック
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkQuest6Overlay();
    });
  }

  // 既存の_initializeAsyncを修正
  Future<void> _initializeAsync() async {
    await _loadQuestProgress();

    // ★ quest6オーバーレイチェック後にスタンプアニメーション
    await _checkAndPlayClearAnimation();
    await _checkAndPlayDevUnlockPreview();
  }

  Future<void> _checkQuest6Overlay() async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null || !mounted) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      final timestampStr = prefs.getString('quest6CompleteOverlay_${user.uid}');

      if (timestampStr == null) {
        // quest6オーバーレイフラグがない場合、通常の初期化へ
        await _initializeAsync();
        return;
      }

      final timestamp = int.tryParse(timestampStr);
      if (timestamp == null) {
        await _initializeAsync();
        return;
      }

      // 5分以内のフラグのみ有効
      final elapsed = DateTime.now().millisecondsSinceEpoch - timestamp;
      if (elapsed > 300000) {
        await prefs.remove('quest6CompleteOverlay_${user.uid}');
        await _initializeAsync();
        return;
      }

      if (kDebugMode)
        debugPrint('[Quest6 Overlay] Found valid quest6 overlay flag');

      // フラグをクリア
      await prefs.remove('quest6CompleteOverlay_${user.uid}');

      // クリア状態も保存
      await prefs.setString('justClearedQuestId_${user.uid}', '6');
      await prefs.setInt(
        'clearAnimationTimestamp_${user.uid}',
        DateTime.now().millisecondsSinceEpoch,
      );

      // ★ 進捗をロードしてから即座にアニメーション開始
      await _loadQuestProgress();

      if (!mounted) return;

      // 画面表示を待ってからアニメーション実行
      await Future.delayed(const Duration(milliseconds: 100));

      if (!mounted) return;

      // スタンプアニメーション → 完全制覇オーバーレイの流れを実行
      await _checkAndPlayClearAnimation();
    } catch (e) {
      if (kDebugMode) debugPrint('[Quest6 Overlay] Error: $e');
      await _initializeAsync();
    }
  }

  // ★ 追加: 解放演出音の初期化メソッド
  Future<void> _initializeUnlockSound() async {
    try {
      if (kDebugMode)
        debugPrint('[UnlockSound] Initializing preFlash sound...');

      // ★ 音声ファイルをロード
      await _unlockSoundPlayer.setSource(AssetSource('sounds/preFlash1.mp3'));

      // ★ ループ再生に設定
      await _unlockSoundPlayer.setReleaseMode(ReleaseMode.loop);

      // ★ 音量を設定
      await _unlockSoundPlayer.setVolume(1.0);
      _currentUnlockVolume = 1.0;

      _isUnlockSoundInitialized = true;
      if (kDebugMode)
        debugPrint('[UnlockSound] ✅ PreFlash sound initialized successfully');
    } catch (e, stackTrace) {
      if (kDebugMode) debugPrint('[UnlockSound] ❌ Failed to initialize: $e');
      if (kDebugMode) debugPrint('[UnlockSound] Stack trace: $stackTrace');
      _isUnlockSoundInitialized = false;
    }
  }

  // ★ 追加: 音声をフェードアウトして停止する
  Future<void> _fadeOutAndStopSound(
    AudioPlayer player, {
    int durationMs = 140,
  }) async {
    try {
      // 現在の音量を取得
      double currentVolume = 1.0;

      // プレイヤーに応じて現在の音量を設定
      if (player == _unlockSoundPlayer) {
        currentVolume = _currentUnlockVolume;
      } else if (player == _flashSoundPlayer) {
        currentVolume = _currentFlashVolume;
      }

      final steps = (durationMs / 16).round().clamp(4, 20);

      for (int i = 1; i <= steps; i++) {
        final newVolume = currentVolume * (1 - i / steps);
        await player.setVolume(newVolume.clamp(0.0, 1.0));

        // 音量を記録
        if (player == _unlockSoundPlayer) {
          _currentUnlockVolume = newVolume.clamp(0.0, 1.0);
        } else if (player == _flashSoundPlayer) {
          _currentFlashVolume = newVolume.clamp(0.0, 1.0);
        }

        await Future.delayed(Duration(milliseconds: durationMs ~/ steps));
      }

      // 停止して音量を元に戻す
      await player.pause();
      await player.seek(Duration.zero);
      await player.setVolume(1.0);

      if (player == _unlockSoundPlayer) {
        _currentUnlockVolume = 1.0;
      } else if (player == _flashSoundPlayer) {
        _currentFlashVolume = 1.0;
      }

      if (kDebugMode) debugPrint('[Sound] Faded out successfully');
    } catch (e) {
      if (kDebugMode) debugPrint('[Sound] Fade out failed: $e');
      try {
        await player.pause();
        await player.seek(Duration.zero);
      } catch (_) {}
    }
  }

  // ★ 新規追加：デバッグ用解放演出チェック（開発中に限り）
  Future<void> _checkAndPlayDevUnlockPreview() async {
    final prefs = await SharedPreferences.getInstance();
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    final questIdStr = prefs.getString(
      'devUnlockPreview_${user.uid}', // ★ gameState.currentUserIdの代わりにuser.uidを使用
    );

    if (questIdStr == null) return;

    final questId = int.tryParse(questIdStr);
    if (questId == null) return;

    // タイムスタンプチェック（5分以内のみ有効）
    final timestamp = prefs.getInt(
      'devUnlockPreviewTimestamp_${user.uid}', // ★ 修正
    );
    if (timestamp != null) {
      final elapsed = DateTime.now().millisecondsSinceEpoch - timestamp;
      if (elapsed > 300000) {
        await _clearDevPreviewFlags();
        return;
      }
    }

    // フラグをクリア
    await _clearDevPreviewFlags();

    // 少し待機してから解放演出を再生
    await Future.delayed(const Duration(milliseconds: 500));

    if (!mounted) return;

    if (kDebugMode)
      debugPrint('[DEV] Playing unlock preview for quest $questId');
    await _playUnlockAnimation(questId);
  }

  // （開発中に限り）
  Future<void> _clearDevPreviewFlags() async {
    final prefs = await SharedPreferences.getInstance();
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    await prefs.remove('devUnlockPreview_${user.uid}'); // ★ 修正
    await prefs.remove('devUnlockPreviewTimestamp_${user.uid}'); // ★ 修正
  }

  Future<void> _checkAndPlayClearAnimation() async {
    // ★ 修正: 最初にフラグを設定してタッチをブロック
    if (mounted) {
      setState(() {
        _isPlayingSequentialAnimation = true;
      });
    }

    if (_questsWithStamp.isEmpty && _questCleared.isEmpty) {
      if (kDebugMode)
        debugPrint('[Animation] Quest progress not loaded yet, skipping');
      // ★ 追加: 早期リターン時もフラグ解除
      if (mounted) {
        setState(() {
          _isPlayingSequentialAnimation = false;
        });
      }
      return;
    }

    if (_isDisposed || !mounted) {
      if (kDebugMode)
        debugPrint('[Animation] Widget disposed, skipping animation');
      return;
    }

    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) {
      if (kDebugMode) debugPrint('[Animation] No user logged in');
      // ★ 追加: フラグ解除
      if (mounted) {
        setState(() {
          _isPlayingSequentialAnimation = false;
        });
      }
      return;
    }

    final userId = user.uid;
    final prefs = await SharedPreferences.getInstance();

    if (_isDisposed || !mounted) return;

    final clearedQuestIdStr = prefs.getString('justClearedQuestId_$userId');

    if (clearedQuestIdStr == null) {
      if (kDebugMode) debugPrint('[Animation] No cleared quest ID found');
      // ★ 追加: フラグ解除
      if (mounted) {
        setState(() {
          _isPlayingSequentialAnimation = false;
        });
      }
      return;
    }

    final clearedQuestId = int.tryParse(clearedQuestIdStr);
    if (clearedQuestId == null) {
      if (kDebugMode) debugPrint('[Animation] Invalid quest ID format');
      // ★ 追加: フラグ解除
      if (mounted) {
        setState(() {
          _isPlayingSequentialAnimation = false;
        });
      }
      return;
    }

    if (_questCleared[clearedQuestId] == true) {
      if (kDebugMode)
        debugPrint(
          '[Animation] Quest $clearedQuestId already cleared in Firestore, skipping animation',
        );
      await _clearAnimationFlags(userId);
      // ★ 追加: フラグ解除
      if (mounted) {
        setState(() {
          _isPlayingSequentialAnimation = false;
        });
      }
      return;
    }

    if (kDebugMode)
      debugPrint('[Animation] Found cleared quest: $clearedQuestId');

    if (_isDisposed || !mounted) return;

    // ★ 削除: ここでのフラグ設定は不要（最初に設定済み）
    // setState(() {
    //   _isPlayingSequentialAnimation = true;
    //   _stampOpacity[clearedQuestId] = 0.0;
    //   _questsWithStamp.remove(clearedQuestId);
    // });

    // ★ 追加: スタンプの初期化のみ
    setState(() {
      _stampOpacity[clearedQuestId] = 0.0;
      _questsWithStamp.remove(clearedQuestId);
    });

    await _clearAnimationFlags(userId);
    await Future.delayed(const Duration(milliseconds: 100));

    if (_isDisposed || !mounted) return;

    await WidgetsBinding.instance.endOfFrame;
    if (_isDisposed || !mounted) return;

    if (kDebugMode)
      debugPrint(
        '[Animation] Starting stamp animation for quest $clearedQuestId',
      );

    // ★ 修正: try-finallyでフラグ解除を保証
    try {
      await _playClearStampForCard(clearedQuestId);

      if (clearedQuestId == 6) {
        if (kDebugMode)
          debugPrint(
            '[Animation] Quest 6 cleared - triggering complete victory',
          );
        await Future.delayed(const Duration(milliseconds: 800));

        if (_isDisposed || !mounted) return;

        await _triggerCompleteOverlayAfterStamp();
      } else {
        if (clearedQuestId < 6) {
          final nextQuestId = clearedQuestId + 1;
          final isNextQuestAlreadyUnlocked =
              _questProgress[nextQuestId] ?? false;

          if (!isNextQuestAlreadyUnlocked) {
            await _scrollToTargetCard(nextQuestId);
            await Future.delayed(const Duration(milliseconds: 500));
            await _playUnlockAnimation(nextQuestId);
          }
        }
      }
    } finally {
      // ★ 追加：全演出完了後にブロック解除
      _hideBlockingOverlay();

      // ★ 追加: 最終的な状態をFirestoreに保存
      await _saveFinalClearState();

      if (_isDisposed || !mounted) return;
      setState(() {
        _isPlayingSequentialAnimation = false;
      });
      if (kDebugMode)
        debugPrint(
          '[Animation] Animation sequence completed, blocking overlay removed',
        );
    }
  }

  // ★ 新規追加: 最終的なクリア状態を保存
  Future<void> _saveFinalClearState() async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    try {
      final updateData = <String, dynamic>{
        'updatedAt': FieldValue.serverTimestamp(),
      };

      // スタンプがあるクエストのクリア状態を保存
      for (var questId in _questsWithStamp) {
        updateData['quest${questId}Cleared'] = true;
      }

      if (updateData.length > 1) {
        // ★ updatedAt以外のフィールドがある場合のみ保存
        await FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(user.uid).update(updateData);
        if (kDebugMode) debugPrint('[Save] ✅ Final state saved: $updateData');
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[Save] ❌ Error saving final state: $e');
    }
  }

  Future<void> _playClearStampForCard(int questId) async {
    // ★ 追加：スタンプが表示されている場合はスキップ
    if (_questsWithStamp.contains(questId) &&
        (_stampOpacity[questId] ?? 0.0) > 0.5) {
      if (kDebugMode)
        debugPrint(
          '[Stamp] Quest $questId already has stamp, skipping animation',
        );
      return;
    }

    // ★ 追加：演出開始前にブロッキングオーバーレイを表示
    _showBlockingOverlay();

    final completer = Completer<void>();
    _activeCompleters.add(completer);

    try {
      for (int attempt = 0; attempt < 5; attempt++) {
        if (_isDisposed || !mounted) {
          if (!completer.isCompleted) {
            completer.completeError('Widget disposed');
          }
          _hideBlockingOverlay(); // ★ 追加：エラー時も削除
          return;
        }

        final cardKey = _cardKeys[questId];

        if (cardKey?.currentContext != null) {
          final RenderBox renderBox =
              cardKey!.currentContext!.findRenderObject() as RenderBox;
          final cardPosition = renderBox.localToGlobal(Offset.zero);
          final cardSize = renderBox.size;

          final targetSize = cardSize;
          final targetPosition = Offset(
            cardPosition.dx + cardSize.width / 2,
            cardPosition.dy + cardSize.height / 2,
          );

          final startPosition = Offset(
            MediaQuery.of(context).size.width / 2,
            -100,
          );

          final overlay = Overlay.of(context);
          late OverlayEntry entry;

          bool isStampPressed = false;
          bool isAnimationComplete = false;

          entry = OverlayEntry(
            builder: (context) => ClearStampAnimation(
              startPosition: startPosition,
              targetPosition: targetPosition,
              targetSize: targetSize,
              onStampPressed: () async {
                // ← async追加
                if (kDebugMode) debugPrint('[Stamp] onStampPressed called');
                isStampPressed = true;

                if (!_isDisposed && mounted) {
                  setState(() {
                    _stampOpacity[questId] = 1.0;
                    _questsWithStamp.add(questId);
                  });
                }

                // ★ 修正: Future.microtaskを削除し、直接awaitで完了を待つ
                final user = FirebaseAuth.instanceFor(
                  app: Firebase.app('app'),
                ).currentUser;
                if (user != null) {
                  try {
                    await FirebaseFirestore.instanceFor(
                      app: Firebase.app('app'),
                    ).collection('users').doc(user.uid).update({
                      'quest${questId}Cleared': true,
                      'updatedAt': FieldValue.serverTimestamp(),
                    });
                    if (kDebugMode)
                      debugPrint(
                        '[Stamp] ✅ Saved to Firestore: quest${questId}Cleared',
                      );
                  } catch (e) {
                    if (kDebugMode)
                      debugPrint('[Stamp] ❌ Firestore save error: $e');
                  }
                }
              },
              onComplete: () {
                if (kDebugMode) debugPrint('[Stamp] onComplete called');
                isAnimationComplete = true;

                Future.delayed(const Duration(milliseconds: 300), () {
                  try {
                    entry.remove();
                    if (kDebugMode) debugPrint('[Stamp] OverlayEntry removed');
                  } catch (e) {
                    if (kDebugMode) debugPrint('[Stamp] Remove error: $e');
                  }

                  if (isStampPressed &&
                      isAnimationComplete &&
                      !completer.isCompleted) {
                    completer.complete();
                    if (kDebugMode) debugPrint('[Stamp] Completer completed');
                  }
                });
              },
              persist: true,
              questId: questId,
            ),
          );

          overlay.insert(entry);
          if (kDebugMode)
            debugPrint(
              '[Stamp] OverlayEntry inserted (attempt ${attempt + 1})',
            );

          try {
            await completer.future.timeout(
              const Duration(seconds: 5),
              onTimeout: () {
                if (kDebugMode)
                  debugPrint('[Stamp] Animation timeout - force completing');
                try {
                  entry.remove();
                } catch (e) {
                  if (kDebugMode)
                    debugPrint('[Stamp] Timeout remove error: $e');
                }
              },
            );

            _activeCompleters.remove(completer);

            // ★ 追加：スタンプ演出完了後もブロックは維持（次の処理があるため）
            return;
          } catch (e) {
            if (kDebugMode) debugPrint('[Stamp] Error: $e');
            _activeCompleters.remove(completer);
            _hideBlockingOverlay(); // ★ 追加：エラー時は削除
            return;
          }
        }

        if (kDebugMode)
          debugPrint(
            '[Stamp] Card not found for quest $questId, retrying... (attempt ${attempt + 1}/5)',
          );
        await Future.delayed(const Duration(milliseconds: 500));

        if (_isDisposed || !mounted) {
          if (!completer.isCompleted) {
            completer.completeError('Widget disposed');
          }
          _activeCompleters.remove(completer);
          _hideBlockingOverlay(); // ★ 追加
          return;
        }

        await WidgetsBinding.instance.endOfFrame;
      }

      if (kDebugMode)
        debugPrint(
          '[Stamp] Card not found after 5 attempts for quest $questId',
        );
      if (!completer.isCompleted) {
        completer.complete();
      }
      _activeCompleters.remove(completer);
      _hideBlockingOverlay(); // ★ 追加：失敗時も削除
    } catch (e) {
      if (kDebugMode) debugPrint('[Stamp] Unexpected error: $e');
      _activeCompleters.remove(completer);
      _hideBlockingOverlay(); // ★ 追加：例外時も削除
    }
  }

  Widget _buildQuestCard({
    required Map<String, dynamic> quest,
    required bool isUnlocked,
    required bool isCleared,
  }) {
    final questId = quest['id'] as int;
    // ★ 削除：final gameState = Provider.of<QuestGameState>(context);
    final shouldUseKey = true; // ★ 爆発演出チェックを削除

    // ★ アニメーション中は元のカードを透明にする
    final shouldAnimateCard = _cardAnimationStartedQuestId == questId;

    Widget card = Opacity(
      opacity: shouldAnimateCard ? 0.0 : 1.0,
      child: Container(
        margin: const EdgeInsets.only(bottom: 20),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(10),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.2),
              blurRadius: 10,
              offset: const Offset(2, 2),
            ),
          ],
        ),
        child: GestureDetector(
          onTap: () => _onQuestTap(questId, isUnlocked),
          child: Stack(
            key: shouldUseKey ? _cardKeys[questId] : null,
            children: [
              _buildQuestBackground(questId, isUnlocked: isUnlocked),

              Positioned.fill(
                child: Opacity(
                  opacity: isUnlocked ? 1.0 : 0.3,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16.0,
                      vertical: 20.0,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.max,
                      children: [
                        SizedBox(
                          width: double.infinity,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              quest['name'] as String,
                              maxLines: 1,
                              style: const TextStyle(
                                fontSize: 28,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              quest['description'] as String,
                              maxLines: 1,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              if (!isUnlocked) _buildChainOverlay(),

              // ★ スタンプ表示を修正（gameStateなしで動作）
              if (_questsWithStamp.contains(questId))
                Positioned.fill(
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 500),
                    opacity: _stampOpacity[questId] ?? 1.0,
                    child: const CommonStampWidget(),
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    return SizedBox(height: 150, child: card);
  }

  // ★ アニメーションラッパー
  Widget _wrapWithUnlockAnimations(Widget child, int questId) {
    final float = _floatControllers[questId];
    final scale = _scaleControllers[questId];

    if (float == null || scale == null) return child;

    return AnimatedBuilder(
      animation: Listenable.merge([float, scale]),
      builder: (context, child) {
        final floatAnim = Tween<double>(
          begin: 0.3,
          end: 1.0,
        ).animate(CurvedAnimation(parent: float, curve: Curves.easeOut));
        final scaleAnim = Tween<double>(
          begin: 1.0,
          end: 1.04,
        ).animate(CurvedAnimation(parent: scale, curve: Curves.easeOut));

        return Opacity(
          opacity: floatAnim.value,
          child: Transform.scale(scale: scaleAnim.value, child: child),
        );
      },
      child: child,
    );
  }

  // ★ 鎖の爆発エフェクト
  Widget _buildChainBurstEffect(int questId) {
    final controller = _chainBurstControllers[questId]!;

    return AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        if (controller.value == 0) return const SizedBox.shrink();

        // ★ HTML版と同じアニメーションカーブ
        final scaleAnim = Tween<double>(
          begin: 1.0,
          end: 1.8,
        ).animate(CurvedAnimation(parent: controller, curve: Curves.easeOut));

        final opacityAnim = Tween<double>(begin: 0.85, end: 0.0).animate(
          CurvedAnimation(
            parent: controller,
            curve: const Interval(0.0, 0.7, curve: Curves.easeOut),
          ),
        );

        // ★ 回転を追加（HTML版と同じ）
        final rotationAnim = Tween<double>(
          begin: 0.0,
          end: 0.14,
        ).animate(CurvedAnimation(parent: controller, curve: Curves.easeOut));

        return Positioned.fill(
          child: Transform.rotate(
            angle: rotationAnim.value, // ★ 約8度の回転
            child: Transform.scale(
              scale: scaleAnim.value,
              child: Opacity(
                opacity: opacityAnim.value,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.asset(
                    'assets/images/chain.png',
                    fit: BoxFit.cover,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _clearAnimationFlags(String userId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('justClearedQuestId_$userId');
      await prefs.remove('clearAnimationTimestamp_$userId');
      if (kDebugMode)
        debugPrint('[Animation] Cleared animation flags for user: $userId');
    } catch (e) {
      if (kDebugMode) debugPrint('[Animation] Failed to clear flags: $e');
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
  }

  @override
  void dispose() {
    _isDisposed = true;

    // ★ 追加：破棄前に状態を保存（非同期だがベストエフォート）
    _saveFinalClearState().catchError((e) {
      if (kDebugMode) debugPrint('[Dispose] Save error: $e');
    });

    // ★ 追加：ブロッキングオーバーレイを削除
    _hideBlockingOverlay();

    // Completerのクリア
    for (var completer in _activeCompleters) {
      if (!completer.isCompleted) {
        completer.completeError('Widget disposed');
      }
    }
    _activeCompleters.clear();

    _scrollController.dispose();

    // アニメーションコントローラーの破棄
    for (var c in _overlayControllers.values) {
      if (c != null) {
        c.stop();
        c.dispose();
      }
    }
    for (var c in _floatControllers.values) {
      if (c != null) {
        c.stop();
        c.dispose();
      }
    }
    for (var c in _scaleControllers.values) {
      if (c != null) {
        c.stop();
        c.dispose();
      }
    }
    for (var c in _glowControllers.values) {
      if (c != null) {
        c.stop();
        c.dispose();
      }
    }
    for (var c in _chainBurstControllers.values) {
      if (c != null) {
        c.stop();
        c.dispose();
      }
    }
    for (var c in _globalGlowControllers.values) {
      if (c != null) {
        c.stop();
        c.dispose();
      }
    }

    // 音声プレイヤーのクリーンアップ
    _unlockSoundPlayer.dispose();
    _chainBurstSoundPlayer.dispose(); // ★ 追加
    _flashSoundPlayer.dispose(); // ★ 追加

    super.dispose();
  }

  Future<void> _playUnlockAnimation(int questId) async {
    if (kDebugMode)
      debugPrint('[Unlock] Starting unlock animation for quest $questId');

    // ★ mountedチェック
    if (_isDisposed || !mounted) {
      if (kDebugMode) debugPrint('[Unlock] Widget disposed, aborting');
      return;
    }

    setState(() {
      _unlockingQuestId = questId;
      _cardAnimationStartedQuestId = null;
    });

    await _initUnlockAnimationControllers(questId);

    if (!_isCardVisible(questId)) {
      await _scrollToTargetCard(questId);
    }

    // ★ mountedチェック
    if (_isDisposed || !mounted) return;

    await _executeUnlockAnimationSequence(questId);

    // ★ mountedチェック
    if (_isDisposed || !mounted) return;

    setState(() {
      _unlockingQuestId = null;
      _cardAnimationStartedQuestId = null;
    });

    if (kDebugMode) debugPrint('[Unlock] Animation completed');
  }

  // カードが画面内に表示されているかチェック
  bool _isCardVisible(int questId) {
    final cardKey = _cardKeys[questId];
    if (cardKey?.currentContext == null) return false;

    try {
      final RenderBox renderBox =
          cardKey!.currentContext!.findRenderObject() as RenderBox;
      final cardPosition = renderBox.localToGlobal(Offset.zero);
      final cardSize = renderBox.size;
      final screenHeight = MediaQuery.of(context).size.height;

      // カードの上端と下端が画面内にあるかチェック
      final cardTop = cardPosition.dy;
      final cardBottom = cardPosition.dy + cardSize.height;

      return cardTop >= 0 && cardBottom <= screenHeight;
    } catch (e) {
      if (kDebugMode) debugPrint('[Visibility Check] Error: $e');
      return false;
    }
  }

  Future<void> _initUnlockAnimationControllers(int questId) async {
    _overlayControllers[questId] = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    );

    _floatControllers[questId] = AnimationController(
      duration: const Duration(milliseconds: 600),
      vsync: this,
    );

    _scaleControllers[questId] = AnimationController(
      duration: const Duration(milliseconds: 200),
      vsync: this,
    );

    _glowControllers[questId] = AnimationController(
      duration: const Duration(milliseconds: 700),
      vsync: this,
    );

    _chainBurstControllers[questId] = AnimationController(
      duration: const Duration(milliseconds: 600),
      vsync: this,
    );

    _globalGlowControllers[questId] = AnimationController(
      duration: const Duration(milliseconds: 3650),
      vsync: this,
    );
  }

  Future<void> _scrollToTargetCard(int questId) async {
    if (kDebugMode) debugPrint('[Scroll] Starting scroll to quest $questId');

    final cardKey = _cardKeys[questId];
    if (cardKey == null) {
      if (kDebugMode)
        debugPrint('[Scroll] ERROR: cardKey is null for quest $questId');
      return;
    }

    if (cardKey.currentContext == null) {
      if (kDebugMode)
        debugPrint('[Scroll] ERROR: currentContext is null for quest $questId');
      return;
    }

    try {
      final RenderBox renderBox =
          cardKey.currentContext!.findRenderObject() as RenderBox;
      final cardPosition = renderBox.localToGlobal(Offset.zero);
      final cardSize = renderBox.size;

      if (kDebugMode)
        debugPrint('[Scroll] Card position: $cardPosition, size: $cardSize');
      if (kDebugMode)
        debugPrint(
          '[Scroll] Current scroll offset: ${_scrollController.offset}',
        );
      if (kDebugMode)
        debugPrint(
          '[Scroll] Max scroll extent: ${_scrollController.position.maxScrollExtent}',
        );

      final screenHeight = MediaQuery.of(context).size.height;

      // カードを画面中央に配置するオフセットを計算
      final targetScrollOffset =
          _scrollController.offset +
          cardPosition.dy +
          (cardSize.height / 2) -
          (screenHeight / 2);

      if (kDebugMode)
        debugPrint('[Scroll] Target scroll offset: $targetScrollOffset');

      // スクロール実行
      await _scrollController.animateTo(
        targetScrollOffset.clamp(
          0.0,
          _scrollController.position.maxScrollExtent,
        ),
        duration: const Duration(milliseconds: 800),
        curve: Curves.easeInOut,
      );

      if (kDebugMode) debugPrint('[Scroll] Scroll animation completed');

      // スクロール完了後の安定化待機
      await Future.delayed(const Duration(milliseconds: 300));

      if (kDebugMode) debugPrint('[Scroll] Stabilization completed');
    } catch (e) {
      if (kDebugMode) debugPrint('[Scroll] ERROR: $e');
      if (kDebugMode) debugPrint('[Scroll] Stack trace: ${StackTrace.current}');
    }
  }

  Future<void> _executeUnlockAnimationSequence(int questId) async {
    final overlay = _overlayControllers[questId]!;
    final float = _floatControllers[questId]!;
    final scale = _scaleControllers[questId]!;
    final glow = _glowControllers[questId]!;
    final chainBurst = _chainBurstControllers[questId]!;
    final globalGlow = _globalGlowControllers[questId]!;

    // 1. オーバーレイを表示
    await overlay.forward();

    // 2. preFlash音声を再生開始
    if (_isUnlockSoundInitialized) {
      try {
        if (kDebugMode)
          debugPrint('[UnlockSound] Starting preFlash playback...');
        await _unlockSoundPlayer.resume();
        if (kDebugMode) debugPrint('[UnlockSound] 🔊 PreFlash sound started');
      } catch (e) {
        if (kDebugMode) debugPrint('[UnlockSound] Failed to start: $e');
      }
    }

    // 3. 待機
    await Future.delayed(const Duration(milliseconds: 2000));

    // 4. カードアニメーションフラグをセット
    setState(() {
      _cardAnimationStartedQuestId = questId;
    });

    // 5. カード浮上アニメーション開始
    float.forward();

    // 6. 拡大開始
    await Future.delayed(const Duration(milliseconds: 1000));
    scale.forward();

    // 7. 光り始め
    await Future.delayed(const Duration(milliseconds: 2000));

    // preFlash音声をフェードアウト
    if (_isUnlockSoundInitialized) {
      if (kDebugMode) debugPrint('[UnlockSound] Starting fade out...');
      _fadeOutAndStopSound(_unlockSoundPlayer, durationMs: 140);
    }

    glow.forward();

    await Future.delayed(const Duration(milliseconds: 16));
    globalGlow.forward();

    // ★★★ 8. 鎖の爆発開始 + chainBurst音を再生 ★★★
    chainBurst.forward();

    // ★ 鎖が外れる音を再生
    if (_isChainBurstSoundInitialized) {
      try {
        if (kDebugMode) debugPrint('[ChainBurst] 🔊 Playing chain burst sound');
        await _chainBurstSoundPlayer.seek(Duration.zero);
        await _chainBurstSoundPlayer.resume();
      } catch (e) {
        if (kDebugMode) debugPrint('[ChainBurst] Failed to play: $e');
      }
    }

    // ★ 光エフェクト音を再生開始（鎖が外れた直後から）
    if (_isFlashSoundInitialized) {
      try {
        if (kDebugMode) debugPrint('[FlashSound] 🔊 Playing flash sound');
        await _flashSoundPlayer.seek(Duration.zero);
        await _flashSoundPlayer.resume();
      } catch (e) {
        if (kDebugMode) debugPrint('[FlashSound] Failed to play: $e');
      }
    }

    // 9. Firestore更新
    await Future.delayed(const Duration(milliseconds: 1000));
    await _unlockQuest(questId);

    // quest4の事前保存処理（既存コード）
    if (questId == 4) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('quest4Cleared', true);

        final user = FirebaseAuth.instanceFor(
          app: Firebase.app('app'),
        ).currentUser;
        if (user != null) {
          final progressJson = prefs.getString('questProgress_${user.uid}');
          Map<String, dynamic> progress = {};
          if (progressJson != null) {
            try {
              progress = json.decode(progressJson) as Map<String, dynamic>;
            } catch (e) {
              if (kDebugMode)
                debugPrint('[Quest Clear] Progress parse error: $e');
            }
          }
          progress['4'] = true;
          await prefs.setString(
            'questProgress_${user.uid}',
            json.encode(progress),
          );
        }

        if (kDebugMode)
          debugPrint('[Quest Unlock] Pre-saved quest4Cleared for icon5');
      } catch (e) {
        if (kDebugMode) debugPrint('[Quest Unlock] Pre-save error: $e');
      }
    }

    // 10. 残りの演出
    await Future.delayed(const Duration(milliseconds: 50));
    await Future.delayed(const Duration(milliseconds: 1500));
    await Future.delayed(const Duration(milliseconds: 1500));
    await Future.delayed(const Duration(milliseconds: 650));

    // ★ 光エフェクト音をフェードアウト（演出終了前）
    if (_isFlashSoundInitialized) {
      if (kDebugMode) debugPrint('[FlashSound] Starting fade out...');
      await _fadeOutAndStopSound(_flashSoundPlayer, durationMs: 300);
    }

    // 11. オーバーレイを消す
    await overlay.reverse();
    await Future.delayed(const Duration(milliseconds: 900));

    // 12. カードアニメーションフラグをクリア
    setState(() {
      _cardAnimationStartedQuestId = null;

      // ★★★ 追加: 念のため状態を再確認・再設定 ★★★
      _questProgress[questId] = true;
      _backgroundOpacity[questId] = 0.55;
    });

    // 13. quest4の場合、ProfileSettingsPageへの遷移フラグを立てる
    if (questId == 4) {
      await _setProfileNavigationFlag('icon5');
    }

    // 14. ポップアップを表示
    if (mounted) {
      await Future.delayed(const Duration(milliseconds: 300));
      if (!mounted) return;

      FinalUnlockPopup.show(context, questId, durationMs: 3000);

      if (questId == 4) {
        await Future.delayed(const Duration(milliseconds: 3200));

        // ★ 追加：遷移前にオーバーレイを削除
        _hideBlockingOverlay();
        debugPrint('[Quest4] Blocking overlay removed before navigation');

        if (mounted) {
          await _navigateToProfileForIconUnlock();
        }
      }
    }
  }

  Future<void> _setProfileNavigationFlag(String iconName) async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('pendingIconUnlock_${user.uid}', iconName);
      await prefs.setInt(
        'iconUnlockTimestamp_${user.uid}',
        DateTime.now().millisecondsSinceEpoch,
      );
      if (kDebugMode) debugPrint('[Profile Navigation] Set flag for $iconName');
    } catch (e) {
      if (kDebugMode) debugPrint('[Profile Navigation] Error setting flag: $e');
    }
  }

  // ★★★ 新規追加：ProfileSettingsPageへ遷移 ★★★
  Future<void> _navigateToProfileForIconUnlock() async {
    await Navigator.of(
      context,
    ).push(NoAnimPageRoute(page: const ProfileSettingsPage()));

    // 戻ってきた後、フラグをクリア
    await _clearProfileNavigationFlag();
  }

  // ★★★ 新規追加：フラグをクリア ★★★
  Future<void> _clearProfileNavigationFlag() async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('pendingIconUnlock_${user.uid}');
      await prefs.remove('iconUnlockTimestamp_${user.uid}');
    } catch (e) {
      if (kDebugMode)
        debugPrint('[Profile Navigation] Error clearing flag: $e');
    }
  }

  Future<void> _unlockQuest(int questId) async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    try {
      final prevQuestId = questId - 1;
      final updateData = <String, dynamic>{
        'quest${questId}Unlocked': true,
        'updatedAt': FieldValue.serverTimestamp(),
      };

      if (prevQuestId > 0 && _questsWithStamp.contains(prevQuestId)) {
        updateData['quest${prevQuestId}Cleared'] = true;
        if (kDebugMode)
          debugPrint('[Unlock] Also saving quest${prevQuestId}Cleared');
      }

      // ★★★ 修正: まずローカル状態を更新 ★★★
      setState(() {
        _questProgress[questId] = true;
        _backgroundOpacity[questId] = 0.55;
        if (prevQuestId > 0 && _questsWithStamp.contains(prevQuestId)) {
          _questCleared[prevQuestId] = true;
        }
      });

      // ★★★ その後Firestoreに保存 ★★★
      await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).update(updateData);

      await AnalyticsService().logQuestCleared(questId: questId);

      if (kDebugMode)
        debugPrint('[Unlock] ✅ Saved quest${questId}Unlocked to Firestore');
    } catch (e) {
      debugPrint('❌ 解放エラー: $e');

      // ★★★ エラー時もローカル状態は維持（UX向上）★★★
      // Firestoreへの保存に失敗しても、ローカルでは解放状態を保持
    }
  }

  Future<void> unlockNextQuest(int clearedQuestId) async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    final nextQuestId = clearedQuestId + 1;
    if (nextQuestId > 6) return;

    try {
      // Firestoreを更新
      await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).update({
        'quest${nextQuestId}Unlocked': true,
        'quest${clearedQuestId}Cleared': true,
      });

      // ローカル状態を更新
      setState(() {
        _questProgress[nextQuestId] = true;
        _questCleared[clearedQuestId] = true;
      });

      // 解放演出を表示
      _showUnlockAnimation(nextQuestId);
    } catch (e) {
      debugPrint('解放エラー: $e');
    }
  }

  Future<void> _showUnlockAnimation(int questId) async {
    // オーバーレイを表示
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => _UnlockAnimationDialog(questId: questId),
    );
  }

  bool _showSettingsMenu = false;
  Map<int, bool> _questProgress = {};
  Map<int, bool> _questCleared = {};

  // ==========================================
  // アカウント削除関連のメソッド
  // ==========================================
  Future<void> _handleDeleteAccount(BuildContext context) async {
    await runDeleteAccountFlow(context: context, showTopPopup: showTopPopup);
  }

  Future<void> _loadQuestProgress() async {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    try {
      final doc = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(user.uid).get();

      final data = doc.data();
      if (data != null) {
        setState(() {
          // 解放状態を設定
          _questProgress = {
            1: true,
            2: data['quest2Unlocked'] ?? false,
            3: data['quest3Unlocked'] ?? false,
            4: data['quest4Unlocked'] ?? false,
            5: data['quest5Unlocked'] ?? false,
            6: data['quest6Unlocked'] ?? false,
          };

          // クリア状態を設定
          _questCleared = {
            1: data['quest1Cleared'] ?? false,
            2: data['quest2Cleared'] ?? false,
            3: data['quest3Cleared'] ?? false,
            4: data['quest4Cleared'] ?? false,
            5: data['quest5Cleared'] ?? false,
            6: data['quest6Cleared'] ?? false,
          };

          // ★ 追加：Firestoreのクリア情報からスタンプを復元
          _questsWithStamp.clear();
          for (var questId in _questCleared.keys) {
            if (_questCleared[questId] == true) {
              _questsWithStamp.add(questId);
              _stampOpacity[questId] = 1.0;
            }
          }

          // 背景の不透明度を設定
          for (var quest in _quests) {
            final id = quest['id'] as int;
            _backgroundOpacity[id] = _questProgress[id] == true ? 0.55 : 0.2;
          }
        });
      }
    } catch (e) {
      debugPrint('進捗読み込みエラー: $e');
    }
  }

  void _toggleSettingsMenu() {
    setState(() => _showSettingsMenu = !_showSettingsMenu);
  }

  void _closeSettingsMenu() {
    if (_showSettingsMenu) setState(() => _showSettingsMenu = false);
  }

  double _calculateMenuTop(BuildContext context) {
    final h = MediaQuery.of(context).size.height;
    return h * 0.0592 < 40 ? 40 : (h * 0.0592 > 80 ? 80 : h * 0.0592);
  }

  double _calculateMenuLeft(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    return w * 0.0256 < 8 ? 8 : (w * 0.0256 > 40 ? 40 : w * 0.0256);
  }

  @override
  Widget build(BuildContext context) {
    final topPadding = MediaQuery.of(context).padding.top;
    return Scaffold(
      backgroundColor: Colors.white,
      body: Stack(
        children: [
          Padding(
            padding: EdgeInsets.only(top: topPadding), // 手動でトップパディング
            child: Stack(
              // ★ ここをStackに変更
              children: [
                Column(
                  // ★ Columnを子要素に
                  children: [
                    AppNameHeader(
                      title: 'クエストを選択',
                      showMenu: false,
                      onTapSettings: _toggleSettingsMenu,
                      onTapHowTo: () {
                        _closeSettingsMenu();
                        Navigator.of(
                          context,
                        ).push(NoAnimPageRoute(page: const HowToPage()));
                      },
                      onTapProfile: () {
                        _closeSettingsMenu();
                        Navigator.of(context).push(
                          NoAnimPageRoute(page: const ProfileSettingsPage()),
                        );
                      },
                      onTapLogout: () async {
                        _closeSettingsMenu();
                        await _handleLogout(context);
                      },
                      onTapDeleteAccount: () async {
                        // ★修正
                        _closeSettingsMenu();
                        await _handleDeleteAccount(context); // ★追加
                      },
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        controller: _scrollController,
                        padding: EdgeInsets.only(
                          top: 16,
                          bottom: AppPageInsets.scrollBottomPadding(
                            context,
                            showBanner:
                                AppBannerVisibility.shouldShowForPageType(
                                  QuestSelectPage,
                                ),
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: _buildQuestList(),
                        ),
                      ),
                    ),
                  ],
                ),

                // ★ 2. 設定メニュー表示中の背景タップ領域（SafeArea内に移動）
                if (_showSettingsMenu)
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: _closeSettingsMenu,
                      child: const SizedBox.expand(),
                    ),
                  ),

                // ★ 3. 設定メニュー本体（SafeArea内に移動）
                if (_showSettingsMenu)
                  Positioned(
                    top: _calculateMenuTop(context),
                    left: _calculateMenuLeft(context),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {},
                      child: _HtmlLikeSettingsMenu(
                        onTapHowTo: () {
                          _closeSettingsMenu();
                          Navigator.of(
                            context,
                          ).push(NoAnimPageRoute(page: const HowToPage()));
                        },
                        onTapProfile: () {
                          _closeSettingsMenu();
                          Navigator.of(context).push(
                            NoAnimPageRoute(page: const ProfileSettingsPage()),
                          );
                        },
                        onTapLogout: () async {
                          _closeSettingsMenu();
                          await _handleLogout(context);
                        },
                        onTapDeleteAccount: () async {
                          // ★修正
                          _closeSettingsMenu();
                          await _handleDeleteAccount(context); // ★追加
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ),

          // ★ 4. 解放演出の暗転オーバーレイ（SafeArea外に残す）
          if (_unlockingQuestId != null &&
              _overlayControllers[_unlockingQuestId!] != null)
            _buildUnlockOverlay(_unlockingQuestId!),

          // ★ 5. アニメーション中のカード本体（SafeArea外に残す）
          if (_cardAnimationStartedQuestId != null)
            _buildFloatingAnimatedCard(_cardAnimationStartedQuestId!),

          // ★ 6. 解放演出の光エフェクト（SafeArea外に残す）
          if (_unlockingQuestId != null) _buildGlowEffects(_unlockingQuestId!),

          // 8. デバッグパネル（開発モードのみ）
          if (kDebugMode) const DebugPanel2(),
        ],
      ),
    );
  }

  // ★ 新規追加：浮遊アニメーションカード
  Widget _buildFloatingAnimatedCard(int questId) {
    final cardKey = _cardKeys[questId];
    if (cardKey?.currentContext == null) return const SizedBox.shrink();

    try {
      final RenderBox renderBox =
          cardKey!.currentContext!.findRenderObject() as RenderBox;
      final cardPosition = renderBox.localToGlobal(Offset.zero);
      final cardSize = renderBox.size;

      final quest = _quests.firstWhere((q) => q['id'] == questId);
      // ★ gameStateを削除

      return Positioned(
        left: cardPosition.dx,
        top: cardPosition.dy,
        width: cardSize.width,
        height: cardSize.height,
        child: _wrapWithUnlockAnimations(
          _buildCardContent(
            quest: quest,
            questId: questId,
            isUnlocked: false,
            cardSize: cardSize,
            showChainInFloating: true,
          ),
          questId,
        ),
      );
    } catch (e) {
      if (kDebugMode) debugPrint('[FloatingCard] Error: $e');
      return const SizedBox.shrink();
    }
  }

  // ★ カードの内容部分を分離
  Widget _buildCardContent({
    required Map<String, dynamic> quest,
    required int questId,
    required bool isUnlocked,
    required Size cardSize,
    bool showChainInFloating = false,
  }) {
    final chainBurstStarted = _chainBurstControllers[questId]?.value ?? 0.0;
    final shouldShowChain = showChainInFloating && chainBurstStarted == 0.0;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.2),
            blurRadius: 10,
            offset: const Offset(2, 2),
          ),
        ],
      ),
      child: Stack(
        children: [
          // 背景画像
          _buildQuestBackground(questId, isUnlocked: isUnlocked),

          // ★ テキスト部分（ここを _buildQuestCard と完全に同じ構造に修正）
          Positioned.fill(
            child: Opacity(
              // アニメーション中は見やすくするため 1.0 にするか、
              // 元のロック状態に合わせて 0.3 にするか選択できます。
              // ここでは視認性を優先して 1.0 (または元のカードに合わせて調整)
              opacity: 1.0,
              child: Padding(
                // _buildQuestCard と同じパディング
                padding: const EdgeInsets.symmetric(
                  horizontal: 16.0,
                  vertical: 20.0,
                ),
                child: Column(
                  // _buildQuestCard と同じ配置設定
                  crossAxisAlignment: CrossAxisAlignment.center,
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.max,
                  children: [
                    // タイトル (FittedBoxでサイズ調整も合わせる)
                    SizedBox(
                      width: double.infinity,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          quest['name'] as String,
                          maxLines: 1,
                          style: const TextStyle(
                            fontSize: 28, // _buildQuestCard と同じサイズ
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    // 説明文
                    SizedBox(
                      width: double.infinity,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          quest['description'] as String,
                          maxLines: 1,
                          style: const TextStyle(
                            fontSize: 16, // _buildQuestCard と同じサイズ
                            fontWeight:
                                FontWeight.bold, // _buildQuestCard に合わせる
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          if (shouldShowChain) _buildChainOverlay(),

          if (_chainBurstControllers[questId] != null)
            _buildChainBurstEffect(questId),

          // スタンプ表示
          if (_questsWithStamp.contains(questId))
            Positioned.fill(
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 500),
                opacity: _stampOpacity[questId] ?? 1.0,
                child: _buildPersistentStamp(),
              ),
            ),
        ],
      ),
    );
  }

  // ★ 全画面暗転オーバーレイ
  Widget _buildUnlockOverlay(int questId) {
    final controller = _overlayControllers[questId]!;

    return AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        final opacity = Tween<double>(begin: 0.0, end: 0.8)
            .animate(CurvedAnimation(parent: controller, curve: Curves.easeOut))
            .value;

        return IgnorePointer(
          child: Container(color: Colors.black.withValues(alpha: opacity)),
        );
      },
    );
  }

  // ★ 光エフェクト
  Widget _buildGlowEffects(int questId) {
    final cardKey = _cardKeys[questId];
    if (cardKey?.currentContext == null) return const SizedBox.shrink();

    try {
      final RenderBox renderBox =
          cardKey!.currentContext!.findRenderObject() as RenderBox;
      final cardPosition = renderBox.localToGlobal(Offset.zero);
      final cardSize = renderBox.size;

      final centerX = cardPosition.dx + cardSize.width / 2;
      final centerY = cardPosition.dy + cardSize.height / 2;

      return Stack(
        children: [
          // カードの光り
          if (_glowControllers[questId] != null)
            _buildCardGlow(questId, centerX, centerY),

          // グローバルグロー
          if (_globalGlowControllers[questId] != null)
            _buildGlobalGlow(questId, centerX, centerY),
        ],
      );
    } catch (e) {
      return const SizedBox.shrink();
    }
  }

  Widget _buildCardGlow(int questId, double centerX, double centerY) {
    final controller = _glowControllers[questId]!;

    return AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        final intensity = TweenSequence<double>([
          TweenSequenceItem(
            tween: Tween<double>(
              begin: 0.0,
              end: 0.85,
            ).chain(CurveTween(curve: Curves.easeOut)),
            weight: 40,
          ),
          TweenSequenceItem(tween: ConstantTween<double>(0.85), weight: 20),
          TweenSequenceItem(
            tween: Tween<double>(
              begin: 0.85,
              end: 0.55,
            ).chain(CurveTween(curve: Curves.easeOut)),
            weight: 40,
          ),
        ]).animate(controller).value;

        if (intensity == 0) return const SizedBox.shrink();

        return Positioned(
          left: centerX - 150,
          top: centerY - 150,
          child: IgnorePointer(
            child: Container(
              width: 300,
              height: 300,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  center: const Alignment(-0.4, -0.3),
                  colors: [
                    Color.fromRGBO(255, 244, 179, intensity),
                    Color.fromRGBO(255, 223, 90, intensity * 0.92),
                    Color.fromRGBO(255, 198, 40, intensity * 0.68),
                    Color.fromRGBO(255, 160, 10, intensity * 0.28),
                    Colors.transparent,
                  ],
                  stops: const [0.0, 0.18, 0.38, 0.60, 0.85],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildGlobalGlow(int questId, double centerX, double centerY) {
    final controller = _globalGlowControllers[questId]!;

    return AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        final scaleAnim = TweenSequence<double>([
          TweenSequenceItem(
            tween: Tween<double>(
              begin: 0.35,
              end: 1.25,
            ).chain(CurveTween(curve: Curves.easeOut)),
            weight: 480 / 3650,
          ),
          TweenSequenceItem(
            tween: Tween<double>(
              begin: 1.25,
              end: 0.95,
            ).chain(CurveTween(curve: Curves.easeOut)),
            weight: 1500 / 3650,
          ),
          TweenSequenceItem(
            tween: Tween<double>(
              begin: 0.95,
              end: 0.78,
            ).chain(CurveTween(curve: Curves.easeOut)),
            weight: 1200 / 3650,
          ),
          TweenSequenceItem(
            tween: Tween<double>(
              begin: 0.78,
              end: 0.0,
            ).chain(CurveTween(curve: Curves.easeOut)),
            weight: 650 / 3650,
          ),
        ]).animate(controller).value;

        final opacityAnim = TweenSequence<double>([
          TweenSequenceItem(
            tween: Tween<double>(begin: 0.0, end: 1.0),
            weight: 480 / 3650,
          ),
          TweenSequenceItem(
            tween: Tween<double>(begin: 1.0, end: 0.65),
            weight: 1500 / 3650,
          ),
          TweenSequenceItem(
            tween: Tween<double>(begin: 0.65, end: 0.28),
            weight: 1200 / 3650,
          ),
          TweenSequenceItem(
            tween: Tween<double>(begin: 0.28, end: 0.0),
            weight: 650 / 3650,
          ),
        ]).animate(controller).value;

        if (opacityAnim == 0) return const SizedBox.shrink();

        return Positioned(
          left: centerX - 200,
          top: centerY - 200,
          child: IgnorePointer(
            child: Transform.scale(
              scale: scaleAnim,
              child: Opacity(
                opacity: opacityAnim,
                child: Container(
                  width: 400,
                  height: 400,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        Color.fromRGBO(255, 240, 180, 0.98),
                        Color.fromRGBO(255, 220, 90, 0.92),
                        Color.fromRGBO(255, 190, 40, 0.6),
                        Color.fromRGBO(255, 150, 10, 0.25),
                        Colors.transparent,
                      ],
                      stops: const [0.0, 0.15, 0.35, 0.60, 0.85],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildChainOverlay() {
    return Positioned.fill(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 半透明の暗いオーバーレイ
            Container(
              color: Colors.black.withValues(alpha: 0.15), // ★ 0.1 → 0.15 に変更
            ),
            // 鎖の画像
            Transform.scale(
              scale: 1.3,
              child: Image.asset(
                'assets/images/chain.png',
                fit: BoxFit.cover,
                opacity: const AlwaysStoppedAnimation(0.85), // ★ 0.8 → 0.85 に変更
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQuestList() {
    // ★ ListView.builder を廃止し、Column に変更
    // これにより、画面外のカードも常にレンダリングされ、GlobalKeyが取得可能になります
    return Column(
      children: _quests.map((quest) {
        final questId = quest['id'] as int;
        final isUnlocked = _questProgress[questId] ?? false;
        final isCleared = _questCleared[questId] ?? false;

        return _buildQuestCard(
          quest: quest,
          isUnlocked: isUnlocked,
          isCleared: isCleared,
        );
      }).toList(),
    );
  }

  Widget _buildPersistentStamp() {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0x1FED6262),
        border: Border.all(color: const Color(0xF5B41414), width: 10),
        borderRadius: BorderRadius.circular(10),
      ),
      child: const Center(
        child: Text(
          'クリア',
          style: TextStyle(
            fontSize: 60,
            fontWeight: FontWeight.w900,
            color: Color(0xFFDC1E01),
          ),
        ),
      ),
    );
  }

  Widget _buildQuestBackground(int questId, {required bool isUnlocked}) {
    String? imagePath;
    switch (questId) {
      case 1:
        imagePath = 'assets/images/quest1_title.png';
        break;
      case 2:
        imagePath = 'assets/images/quest2_title.png';
        break;
      case 3:
        imagePath = 'assets/images/quest3_title.png';
        break;
      case 4:
        imagePath = 'assets/images/quest4_title.png';
        break;
      case 5:
        imagePath = 'assets/images/quest5_title.png';
        break;
      case 6:
        imagePath = 'assets/images/quest6_title.png';
        break;
    }

    if (imagePath == null) return const SizedBox.shrink();

    return Positioned.fill(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: AnimatedOpacity(
          // ★ Opacity → AnimatedOpacity に変更
          duration: const Duration(milliseconds: 300), // ★ アニメーション時間
          opacity:
              _backgroundOpacity[questId] ??
              (isUnlocked ? 0.55 : 0.2), // ★ 状態変数を使用
          child: Image.asset(imagePath, fit: BoxFit.cover),
        ),
      ),
    );
  }

  void _onQuestTap(int questId, bool isUnlocked) async {
    // ★ 追加：アニメーション中はタップ無効
    if (_isPlayingSequentialAnimation) {
      if (kDebugMode)
        debugPrint('[QuestSelect] Tap ignored - animation in progress');
      return;
    }
    if (isUnlocked) {
      List<Enemy>? enemies;

      if (questId == 1) {
        enemies = quest1Enemies;
      } else if (questId == 2) {
        enemies = quest2Enemies;
      } else if (questId == 3) {
        enemies = quest3Enemies;
      } else if (questId == 4) {
        // ← quest4のケースを追加
        enemies = quest4Enemies;
      } else if (questId == 5) {
        // ← quest4のケースを追加
        enemies = quest5Enemies;
      } else if (questId == 6) {
        // ← quest4のケースを追加
        enemies = quest6Enemies;
      }

      if (enemies != null) {
        final gameState = QuestGameState(enemies: enemies, questId: questId);

        final shouldPlayAnimation = await Navigator.of(context).push<bool>(
          PageRouteBuilder(
            pageBuilder: (context, animation, secondaryAnimation) =>
                ChangeNotifierProvider.value(
                  value: gameState,
                  child: QuestPage(enemies: enemies!, questId: questId),
                ),
            transitionDuration: Duration.zero,
            reverseTransitionDuration: Duration.zero,
          ),
        );

        if (kDebugMode)
          debugPrint(
            '[QuestSelect] Returned from quest: shouldPlayAnimation=$shouldPlayAnimation',
          );

        // ★ mounted チェックを追加
        if (shouldPlayAnimation == true && mounted) {
          if (kDebugMode)
            debugPrint('[QuestSelect] Starting stamp animation...');
          await _checkAndPlayClearAnimation();
        }
      }
    } else {
      final prevQuestId = questId - 1;
      if (prevQuestId > 0) {
        final prevQuestName = _quests[prevQuestId - 1]['name'];
        // ★ mounted チェックを追加
        if (mounted) {
          showTopPopup(context, '$prevQuestNameをクリアしてね!');
        }
      }
    }
  }
}

// 追加機能: 爆発エフェクト用のカスタムペインター
class ExplosionPainter extends CustomPainter {
  final double progress;
  final Offset center;

  ExplosionPainter({required this.progress, required this.center});

  @override
  void paint(Canvas canvas, Size size) {
    // 炎の色グラデーション
    final paint = Paint()
      ..shader = RadialGradient(
        colors: [
          Colors.yellow.withValues(alpha: 1 - progress),
          Colors.orange.withValues(alpha: 1 - progress),
          Colors.red.withValues(alpha: 1 - progress * 0.5),
          Colors.transparent,
        ],
        stops: const [0.0, 0.3, 0.6, 1.0],
      ).createShader(Rect.fromCircle(center: center, radius: 100 * progress));

    // 複数の爆発リング
    for (int i = 0; i < 3; i++) {
      final ringProgress = (progress - (i * 0.1)).clamp(0.0, 1.0);
      canvas.drawCircle(center, 60 * ringProgress + (i * 20), paint);
    }

    // パーティクル
    final random = List.generate(20, (index) => index);
    for (var i in random) {
      final angle = (i / 20) * 2 * pi;
      final distance = 80 * progress;
      final particlePos = Offset(
        center.dx + distance * cos(angle),
        center.dy + distance * sin(angle),
      );

      final particlePaint = Paint()
        ..color = Colors.orange.withValues(alpha: 1 - progress)
        ..style = PaintingStyle.fill;

      canvas.drawCircle(particlePos, 4, particlePaint);
    }
  }

  @override
  bool shouldRepaint(covariant ExplosionPainter oldDelegate) {
    return oldDelegate.progress != progress;
  }
}

// 爆発エフェクトウィジェット
class ExplosionEffect extends StatefulWidget {
  final Offset position;
  final VoidCallback onComplete;

  const ExplosionEffect({
    super.key,
    required this.position,
    required this.onComplete,
  });

  @override
  State<ExplosionEffect> createState() => _ExplosionEffectState();
}

class _ExplosionEffectState extends State<ExplosionEffect>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller =
        AnimationController(
          duration: const Duration(milliseconds: 800),
          vsync: this,
        )..addStatusListener((status) {
          if (status == AnimationStatus.completed) {
            widget.onComplete();
          }
        });
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return CustomPaint(
          painter: ExplosionPainter(
            progress: _controller.value,
            center: widget.position,
          ),
          size: Size.infinite,
        );
      },
    );
  }
}

// ダメージラベル表示
class DamageLabel extends StatefulWidget {
  final int damage;
  final Offset position;

  const DamageLabel({super.key, required this.damage, required this.position});

  @override
  State<DamageLabel> createState() => DamageLabelState();
}

class DamageLabelState extends State<DamageLabel>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _offsetAnimation;
  late Animation<double> _opacityAnimation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 1000),
      vsync: this,
    );

    _offsetAnimation = Tween<double>(
      begin: 0.0,
      end: -50.0,
    ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOut));

    _opacityAnimation = Tween<double>(begin: 1.0, end: 0.0).animate(
      CurvedAnimation(parent: _controller, curve: const Interval(0.5, 1.0)),
    );

    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return Positioned(
          left: widget.position.dx,
          top: widget.position.dy + _offsetAnimation.value,
          child: Opacity(
            opacity: _opacityAnimation.value,
            child: Text(
              '-${widget.damage}',
              style: const TextStyle(
                color: Colors.red,
                fontSize: 28,
                fontWeight: FontWeight.bold,
                shadows: [
                  Shadow(
                    color: Colors.black,
                    blurRadius: 2,
                    offset: Offset(1, 1),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

// 敵データモデル
class Enemy {
  final int id;
  final String name;
  final int maxHp;
  final String imagePath;
  int currentHp;

  Enemy({
    required this.id,
    required this.name,
    required this.maxHp,
    required this.imagePath,
  }) : currentHp = maxHp;
}

class _FullScreenFlameEffect extends StatefulWidget {
  final VoidCallback onComplete;
  final int duration;
  final double intensity;
  final int sparkCount;

  const _FullScreenFlameEffect({
    required this.onComplete,
    this.duration = 700,
    this.intensity = 1.0,
    this.sparkCount = 14,
  });

  @override
  State<_FullScreenFlameEffect> createState() => _FullScreenFlameEffectState();
}

class _FullScreenFlameEffectState extends State<_FullScreenFlameEffect>
    with TickerProviderStateMixin {
  late AnimationController _layer1Controller;
  late AnimationController _layer2Controller;
  late AnimationController _layer3Controller;
  late AnimationController _shakeController;
  late AnimationController _tintController;

  final List<_SparkData> _sparks = [];

  @override
  void initState() {
    super.initState();

    // Layer 1: 650ms
    _layer1Controller = AnimationController(
      duration: Duration(milliseconds: 650),
      vsync: this,
    );

    // Layer 2: 750ms (80ms delay)
    _layer2Controller = AnimationController(
      duration: Duration(milliseconds: 750),
      vsync: this,
    );

    // Layer 3: 900ms (160ms delay)
    _layer3Controller = AnimationController(
      duration: Duration(milliseconds: 900),
      vsync: this,
    );

    // Page shake: 700ms
    _shakeController = AnimationController(
      duration: const Duration(milliseconds: 700),
      vsync: this,
    );

    // Color tint: 700ms
    _tintController = AnimationController(
      duration: const Duration(milliseconds: 700),
      vsync: this,
    );

    // 火花データを生成
    _generateSparks();

    // アニメーション開始
    _startAnimations();
  }

  void _generateSparks() {
    final random = Random();
    final centerX = 0.5;
    final centerY = 0.5;

    for (int i = 0; i < widget.sparkCount; i++) {
      final angle = random.nextDouble() * 2 * pi;
      final distance = (80 + random.nextDouble() * 240) * widget.intensity;

      _sparks.add(
        _SparkData(
          startX: centerX,
          startY: centerY,
          endX: centerX + cos(angle) * distance / 1000,
          endY: centerY + sin(angle) * distance / 1000,
          size: 6.0,
          duration: (widget.duration + random.nextDouble() * 300).toInt(),
        ),
      );
    }
  }

  void _startAnimations() {
    // Layer 1 開始
    _layer1Controller.forward();

    // Layer 2 開始（80ms遅延）
    Future.delayed(const Duration(milliseconds: 80), () {
      if (mounted) _layer2Controller.forward();
    });

    // Layer 3 開始（160ms遅延）
    Future.delayed(const Duration(milliseconds: 160), () {
      if (mounted) _layer3Controller.forward();
    });

    // 振動開始
    _shakeController.forward();

    // ティント開始
    _tintController.forward();

    // 完了コールバック
    Future.delayed(Duration(milliseconds: widget.duration + 120), () {
      if (mounted) {
        widget.onComplete();
      }
    });
  }

  @override
  void dispose() {
    _layer1Controller.dispose();
    _layer2Controller.dispose();
    _layer3Controller.dispose();
    _shakeController.dispose();
    _tintController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        // 炎レイヤー1
        _buildFlameLayer(
          controller: _layer1Controller,
          colors: [
            const Color.fromRGBO(255, 245, 200, 0.98),
            const Color.fromRGBO(255, 140, 30, 0.85),
            const Color.fromRGBO(255, 70, 10, 0.6),
            Colors.transparent,
          ],
          stops: const [0.0, 0.4, 0.65, 0.75],
          blur: 30,
          scale: 0.9,
        ),

        // 炎レイヤー2
        _buildFlameLayer(
          controller: _layer2Controller,
          colors: [
            const Color.fromRGBO(255, 230, 160, 0.9),
            const Color.fromRGBO(255, 120, 20, 0.8),
            const Color.fromRGBO(255, 40, 10, 0.55),
            Colors.transparent,
          ],
          stops: const [0.0, 0.35, 0.6, 0.7],
          blur: 40,
          scale: 1.05,
        ),

        // 炎レイヤー3
        _buildFlameLayer(
          controller: _layer3Controller,
          colors: [
            const Color.fromRGBO(255, 200, 120, 0.85),
            const Color.fromRGBO(255, 100, 10, 0.75),
            const Color.fromRGBO(160, 40, 10, 0.5),
            Colors.transparent,
          ],
          stops: const [0.0, 0.3, 0.55, 0.7],
          blur: 55,
          scale: 1.25,
        ),

        // 火花
        ..._sparks.map((spark) => _buildSpark(spark)),

        // カラーティント
        _buildColorTint(),
      ],
    );
  }

  Widget _buildFlameLayer({
    required AnimationController controller,
    required List<Color> colors,
    required List<double> stops,
    required double blur,
    required double scale,
  }) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        final t = controller.value;

        // 0% -> opacity: 0, scale: 0.6, translateY: 0
        // 30% -> opacity: 1, scale: 1.05, translateY: -6%
        // 100% -> opacity: 0, scale: 1.6, translateY: -22%

        double opacity;
        double currentScale;
        double translateY;

        if (t <= 0.3) {
          final progress = t / 0.3;
          opacity = progress;
          currentScale = 0.6 + (1.05 - 0.6) * progress;
          translateY = -0.06 * progress;
        } else {
          final progress = (t - 0.3) / 0.7;
          opacity = 1.0 - progress;
          currentScale = 1.05 + (1.6 - 1.05) * progress;
          translateY = -0.06 + (-0.22 - (-0.06)) * progress;
        }

        return Positioned.fill(
          child: Transform.translate(
            offset: Offset(0, MediaQuery.of(context).size.height * translateY),
            child: Transform.scale(
              scale: currentScale * scale,
              child: Opacity(
                opacity: opacity,
                child: Container(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(0.3, 0.3),
                      colors: colors,
                      stops: stops,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSpark(_SparkData spark) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: Duration(milliseconds: spark.duration),
      curve: Curves.easeOut,
      builder: (context, value, child) {
        final screenSize = MediaQuery.of(context).size;
        final currentX = spark.startX + (spark.endX - spark.startX) * value;
        final currentY = spark.startY + (spark.endY - spark.startY) * value;
        final currentScale = 1.0 - (0.55 * value);
        final opacity = 1.0 - value;

        return Positioned(
          left: currentX * screenSize.width - spark.size / 2,
          top: currentY * screenSize.height - spark.size / 2,
          child: Opacity(
            opacity: opacity,
            child: Transform.scale(
              scale: currentScale,
              child: Container(
                width: spark.size,
                height: spark.size,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: const RadialGradient(
                    colors: [
                      Color.fromRGBO(255, 255, 255, 1),
                      Color.fromRGBO(255, 190, 60, 1),
                      Color.fromRGBO(255, 90, 10, 0.9),
                    ],
                    stops: [0.0, 0.4, 1.0],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildColorTint() {
    return AnimatedBuilder(
      animation: _tintController,
      builder: (context, child) {
        final t = _tintController.value;

        // 0% -> opacity: 0
        // 30% -> opacity: 1
        // 100% -> opacity: 0

        double opacity;
        if (t <= 0.3) {
          opacity = t / 0.3;
        } else {
          opacity = 1.0 - ((t - 0.3) / 0.7);
        }

        return Positioned.fill(
          child: IgnorePointer(
            child: Opacity(
              opacity: opacity,
              child: Container(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color.fromRGBO(255, 120, 30, 0.08),
                      Color.fromRGBO(255, 40, 0, 0.12),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SparkData {
  final double startX;
  final double startY;
  final double endX;
  final double endY;
  final double size;
  final int duration;

  _SparkData({
    required this.startX,
    required this.startY,
    required this.endX,
    required this.endY,
    required this.size,
    required this.duration,
  });
}

class _AttackPowerDisplayWidget extends StatefulWidget {
  final int attackPower;
  final VoidCallback onComplete;

  const _AttackPowerDisplayWidget({
    required this.attackPower,
    required this.onComplete,
  });

  @override
  State<_AttackPowerDisplayWidget> createState() =>
      _AttackPowerDisplayWidgetState();
}

class _AttackPowerDisplayWidgetState extends State<_AttackPowerDisplayWidget>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scaleAnimation;
  late Animation<double> _opacityAnimation;
  bool _isExploding = false;
  OverlayEntry? _fullScreenFlameEntry;

  @override
  void initState() {
    super.initState();

    // ★ HTML版と同じ1000msに変更
    _controller = AnimationController(
      duration: const Duration(milliseconds: 1000), // 600ms → 1000ms
      vsync: this,
    );

    // ★ HTML版と同じタイミングでスケール変化
    // 0% → 70%: scale 1.0 → 2.5 (最初の700ms)
    // 70% → 100%: scale 2.5を維持 (残りの300ms)
    _scaleAnimation = TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween<double>(begin: 1.0, end: 2.5).chain(
          CurveTween(curve: Curves.easeInOut), // HTML版のeaseに近い
        ),
        weight: 70, // 0% → 70% (700ms相当)
      ),
      TweenSequenceItem(
        tween: ConstantTween<double>(2.5), // 2.5を維持
        weight: 30, // 70% → 100% (300ms相当)
      ),
    ]).animate(_controller);

    // ★ HTML版と同じタイミングで透明度変化
    // 0% → 70%: opacity 1.0を維持
    // 70% → 100%: opacity 1.0 → 0.0 (フェードアウト)
    _opacityAnimation = TweenSequence<double>([
      TweenSequenceItem(
        tween: ConstantTween<double>(1.0), // 1.0を維持
        weight: 70, // 0% → 70% (700ms相当)
      ),
      TweenSequenceItem(
        tween: Tween<double>(
          begin: 1.0,
          end: 0.0,
        ).chain(CurveTween(curve: Curves.easeInOut)),
        weight: 30, // 70% → 100% (300ms相当)
      ),
    ]).animate(_controller);

    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        // ★ アニメーション完了後に爆発フェーズへ
        _startExplosion();
      }
    });

    _controller.forward();
  }

  void _startExplosion() {
    setState(() => _isExploding = true);

    // 爆発音再生
    final gameState = Provider.of<QuestGameState>(context, listen: false);
    gameState.playSFX('sounds/explosion2.mp3');

    // ★ 全画面爆発エフェクトを表示
    _showFullScreenFlame();

    // ★ HTML版と同じ600ms後に完了
    Future.delayed(const Duration(milliseconds: 600), () {
      widget.onComplete();
    });
  }

  void _showFullScreenFlame() {
    final overlay = Overlay.of(context);

    _fullScreenFlameEntry = OverlayEntry(
      builder: (context) => Positioned.fill(
        child: _FullScreenFlameEffect(
          duration: 700,
          intensity: 1.0,
          sparkCount: 14,
          onComplete: () {
            _removeFullScreenFlame();
          },
        ),
      ),
    );

    overlay.insert(_fullScreenFlameEntry!);

    // 画面振動を追加
    final gameState = Provider.of<QuestGameState>(context, listen: false);
    gameState.triggerScreenShake();
  }

  void _removeFullScreenFlame() {
    _fullScreenFlameEntry?.remove();
    _fullScreenFlameEntry = null;
  }

  @override
  void dispose() {
    _removeFullScreenFlame();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // ★ 追加：gameStateとenemyHpPositionを取得
    final gameState = Provider.of<QuestGameState>(context, listen: false);
    final enemyHpPosition = gameState.enemyHpPosition;

    // フォールバック位置（_FloatingZeroLabelと同じ）
    final fallbackLeft = MediaQuery.of(context).size.width / 2;
    final fallbackTop = MediaQuery.of(context).size.height * 0.25;
    if (_isExploding) {
      // 爆発エフェクトは画面中央に表示（変更なし）
      return Positioned.fill(
        child: _EnhancedExplosionEffect(
          center: Offset(
            MediaQuery.of(context).size.width / 2,
            MediaQuery.of(context).size.height / 2,
          ),
          screenSize: MediaQuery.of(context).size,
          onComplete: () {},
        ),
      );
    }

    // ★ 数字の拡大表示を敵HPと同じ位置に配置
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final screenWidth = MediaQuery.of(context).size.width;

        // ★ フォントサイズ計算（_FloatingZeroLabelと統一）
        const baseWidth = 390.0;
        const baseFont = 36.0; // ← 34.0から36.0に変更
        final baseFontSize = (baseFont / baseWidth) * screenWidth;

        // ★ Centerの代わりにPositionedを使用
        return Positioned(
          left: enemyHpPosition?.dx ?? fallbackLeft,
          top: (enemyHpPosition?.dy ?? fallbackTop) + 50.0, // 敵HPから50px下
          child: Transform.translate(
            offset: Offset(
              -baseFontSize / 2, // フォントサイズの半分だけ左にずらして中央揃え
              0,
            ),
            child: Transform.scale(
              scale: _scaleAnimation.value,
              child: Opacity(
                opacity: _opacityAnimation.value,
                child: Text(
                  '${widget.attackPower}',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: baseFontSize,
                    fontWeight: FontWeight.bold,
                    shadows: const [
                      Shadow(
                        color: Colors.black54,
                        blurRadius: 20,
                        offset: Offset(0, 5),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

// データクラスを追加（QuestGameStateの外）
class _DamageLabelData {
  final int damage;
  final Offset position;
  final int id;

  _DamageLabelData({
    required this.damage,
    required this.position,
    required this.id,
  });
}

class _BombPlacementMessage extends StatefulWidget {
  final VoidCallback onTap;

  const _BombPlacementMessage({required this.onTap});

  @override
  State<_BombPlacementMessage> createState() => _BombPlacementMessageState();
}

class _BombPlacementMessageState extends State<_BombPlacementMessage>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _opacityAnimation;

  @override
  void initState() {
    super.initState();

    _controller = AnimationController(
      // ★ ここで点滅の速さを調整します
      // 1500ms 〜 2000ms くらいが「ゆっくり」として自然です
      duration: const Duration(milliseconds: 800),
      vsync: this,
    );

    _opacityAnimation =
        Tween<double>(
          begin: 0.2, // 最も薄い時の不透明度（0.0にすると完全に見えなくなります）
          end: 1.0, // 最も濃い時の不透明度
        ).animate(
          CurvedAnimation(
            parent: _controller,
            curve: Curves.easeInOut, // ふわっとした動きにする
          ),
        );

    // ★ ここが重要：反転を繰り返すことで点滅させます
    // （明るくなる → 暗くなる → 明るくなる... のループ）
    _controller.repeat(reverse: true);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // buildメソッドの中身は変更不要ですが、
    // Opacityウィジェットが正しくアニメーション値を使っているか確認してください。
    return AnimatedBuilder(
      animation: _opacityAnimation,
      builder: (context, child) {
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onTap,
                child: Container(color: Colors.black.withValues(alpha: 0.8)),
              ),
            ),
            Center(
              // ★ ここでアニメーションの値を使用
              child: Opacity(
                opacity: _opacityAnimation.value,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 12,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: MediaQuery.of(context).size.width * 0.9,
                    ),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        'クリックで敵に近いところに爆弾をセットしよう！',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

// データクラス
class _FloatingZeroData {
  final int id;

  _FloatingZeroData({required this.id});
}

class QuestUnlockState {
  final int clearedQuestId;
  final int nextQuestId;
  final DateTime timestamp;

  QuestUnlockState({
    required this.clearedQuestId,
    required this.nextQuestId,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
    'clearedQuestId': clearedQuestId,
    'nextQuestId': nextQuestId,
    'timestamp': timestamp.millisecondsSinceEpoch,
  };

  factory QuestUnlockState.fromJson(Map<String, dynamic> json) {
    return QuestUnlockState(
      clearedQuestId: json['clearedQuestId'],
      nextQuestId: json['nextQuestId'],
      timestamp: DateTime.fromMillisecondsSinceEpoch(json['timestamp']),
    );
  }
}

// ===== 敵撃破時の爆発演出Widget =====
class _DefeatExplosionEffect extends StatefulWidget {
  final Widget child;
  final Offset center;
  final VoidCallback onComplete;
  final int sliceCount;

  const _DefeatExplosionEffect({
    required this.child,
    required this.center,
    required this.onComplete,
    this.sliceCount = 18,
  });

  @override
  State<_DefeatExplosionEffect> createState() => _DefeatExplosionEffectState();
}

class _DefeatExplosionEffectState extends State<_DefeatExplosionEffect>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _mainAnimation;
  final List<_DebrisData> _debris = [];
  final List<_FlameFrameData> _flameFrames = [];
  ui.Image? _capturedImage;
  bool _imageReady = false;

  @override
  void initState() {
    super.initState();

    // HTML版: baseDuration = 900ms
    _controller = AnimationController(
      duration: const Duration(milliseconds: 900),
      vsync: this,
    );

    _mainAnimation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOut,
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _captureWidget();
    });
  }

  Future<void> _captureWidget() async {
    try {
      await Future.delayed(const Duration(milliseconds: 100));
      if (!mounted) return;

      final boundary =
          this.context.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) {
        widget.onComplete();
        return;
      }

      final image = await boundary.toImage(pixelRatio: 2.0);

      if (!mounted) return;

      setState(() {
        _capturedImage = image;
        _imageReady = true;
        _generateFragmentsAndDebris();
        _controller.forward();
      });
    } catch (e) {
      if (kDebugMode) debugPrint('[DefeatExplosion] Capture failed: $e');
      widget.onComplete();
    }
  }

  void _generateFragmentsAndDebris() {
    if (_capturedImage == null) return;

    final random = Random();
    final imageHeight = _capturedImage!.height.toDouble();
    final imageWidth = _capturedImage!.width.toDouble();

    // HTML版の対角線距離を計算
    final diagonal = sqrt(imageWidth * imageWidth + imageHeight * imageHeight);

    // ★ フラグメント生成コードを削除（for文全体を削除）
    // for (int i = 0; i < widget.sliceCount; i++) { ... }

    // 破片（debris）を生成
    const debrisCount = 14;
    for (int d = 0; d < debrisCount; d++) {
      final angle = (-pi / 2) + (random.nextDouble() - 0.5) * pi * 1.4;
      const explosionPower = 1.35;
      final distance =
          diagonal * (0.4 + random.nextDouble() * 1.4) * explosionPower;

      final dx = cos(angle) * distance;
      final dy =
          sin(angle) * distance -
          (imageHeight * (0.12 + random.nextDouble() * 0.2)).abs();

      final rotation = (random.nextDouble() - 0.5) * 720;
      final size = 6.0 + random.nextDouble() * 18.0;

      _debris.add(
        _DebrisData(targetDx: dx, targetDy: dy, rotation: rotation, size: size),
      );
    }
    // 炎フレームを生成（既存コードそのまま）
    final centerX = imageWidth / 2;
    final centerY = imageHeight / 2;

    // メインフレーム（中央、要素サイズに基づく）
    final mainSize =
        max(imageWidth, imageHeight) * (0.45 + random.nextDouble() * 0.35);
    _flameFrames.add(
      _FlameFrameData(x: centerX, y: centerY, size: mainSize, delay: 0),
    );

    // サブフレーム（1〜3個、位置をずらす）
    final subCount = max(1, min(3, random.nextInt(3)));
    for (int s = 0; s < subCount; s++) {
      final offsetX = (random.nextDouble() - 0.5) * imageWidth * 0.36;
      final offsetY = (random.nextDouble() - 0.6) * imageHeight * 0.28;
      final size = max(
        24.0,
        min(140.0, mainSize * (0.28 + random.nextDouble() * 0.6)),
      );
      final delay = 30 + random.nextInt(150);

      _flameFrames.add(
        _FlameFrameData(
          x: centerX + offsetX,
          y: centerY + offsetY,
          size: size,
          delay: delay,
        ),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _capturedImage?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: !_imageReady
          ? widget.child
          : AnimatedBuilder(
              animation: _mainAnimation,
              builder: (context, child) {
                if (_capturedImage == null) {
                  return widget.child;
                }

                // ★ 修正：SizedBoxで明示的にサイズを指定
                return SizedBox(
                  width: _capturedImage!.width.toDouble(),
                  height: _capturedImage!.height.toDouble(),
                  child: Stack(
                    clipBehavior: Clip.none, // ★ 追加：範囲外の描画を許可
                    children: [
                      // 炎フレーム（背景）
                      ..._flameFrames.map((f) => _buildFlameFrame(f)),
                      // フラッシュエフェクト
                      _buildFlashEffect(),
                      // 破片を描画
                      ..._debris.map((d) => _buildDebris(d)),
                    ],
                  ),
                );
              },
            ),
    );
  }

  // 炎フレームを描画
  Widget _buildFlameFrame(_FlameFrameData frame) {
    if (_capturedImage == null) return const SizedBox.shrink();

    return Positioned(
      left: frame.x - frame.size / 2,
      top: frame.y - frame.size / 2,
      child: AnimatedBuilder(
        animation: _mainAnimation,
        builder: (context, child) {
          // 遅延を考慮したプログレス計算
          final delayRatio = frame.delay / 900.0;
          final adjustedProgress =
              ((_controller.value - delayRatio) / (1.0 - delayRatio)).clamp(
                0.0,
                1.0,
              );

          // HTML版: defeat-flame-pop アニメーション
          // 0%: scale(0.2), translateY(0)
          // 30%: scale(1.05), translateY(-10%)
          // 100%: scale(1.9), translateY(-95%)
          double scale;
          double translateY;
          double opacity;

          if (adjustedProgress < 0.3) {
            final t = adjustedProgress / 0.3;
            scale = 0.2 + (1.05 - 0.2) * t;
            translateY = -frame.size * 0.1 * t;
            opacity = 0.95 + 0.05 * t;
          } else {
            final t = (adjustedProgress - 0.3) / 0.7;
            scale = 1.05 + (1.9 - 1.05) * t;
            translateY = -frame.size * (0.1 + 0.85 * t);
            opacity = 1.0 - t;
          }

          return Transform.translate(
            offset: Offset(0, translateY),
            child: Transform.scale(
              scale: scale,
              child: Opacity(
                opacity: opacity.clamp(0.0, 1.0),
                child: Container(
                  width: frame.size,
                  height: frame.size,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      center: const Alignment(-0.4, -0.3),
                      colors: [
                        const Color(0xFFFFF0C8).withValues(alpha: opacity),
                        const Color(
                          0xFFFFBE5A,
                        ).withValues(alpha: opacity * 0.95),
                        const Color(
                          0xFFFF781E,
                        ).withValues(alpha: opacity * 0.75),
                        const Color(
                          0xFFA0280A,
                        ).withValues(alpha: opacity * 0.0),
                      ],
                      stops: const [0.0, 0.22, 0.48, 0.78],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.25),
                        blurRadius: 20,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // フラッシュエフェクト（中央の明るい光）
  Widget _buildFlashEffect() {
    if (_capturedImage == null) return const SizedBox.shrink();

    final imageWidth = _capturedImage!.width.toDouble();
    final imageHeight = _capturedImage!.height.toDouble();
    final flashSize =
        max(imageWidth, imageHeight) * (0.45 + Random().nextDouble() * 0.6);

    return Positioned(
      left: imageWidth / 2 - flashSize / 2,
      top: imageHeight / 2 - flashSize / 2,
      child: AnimatedBuilder(
        animation: _mainAnimation,
        builder: (context, child) {
          // HTML版: flashDuration = 420ms
          final flashProgress = (_controller.value * 900 / 420).clamp(0.0, 1.0);
          final scale =
              1.0 + flashProgress * (1.6 + Random().nextDouble() * 1.6);
          final opacity = (1.0 - flashProgress).clamp(0.0, 1.0);

          return Transform.scale(
            scale: scale,
            child: Opacity(
              opacity: opacity,
              child: Container(
                width: flashSize,
                height: flashSize,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    center: const Alignment(0.0, -0.15),
                    colors: [
                      const Color(0xFFFFFADC).withValues(alpha: opacity),
                      const Color(0xFFFFB450).withValues(alpha: opacity * 0.9),
                      const Color(0xFFFF6E1E).withValues(alpha: opacity * 0.6),
                      Colors.transparent,
                    ],
                    stops: const [0.0, 0.28, 0.55, 0.8],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  // 破片（debris）を描画
  Widget _buildDebris(_DebrisData debris) {
    if (_capturedImage == null) return const SizedBox.shrink();

    final imageWidth = _capturedImage!.width.toDouble();
    final imageHeight = _capturedImage!.height.toDouble();

    return Positioned(
      left: imageWidth / 2 - debris.size / 2,
      top: imageHeight / 2 - debris.size / 2,
      child: AnimatedBuilder(
        animation: _mainAnimation,
        builder: (context, child) {
          final dx = debris.targetDx * _mainAnimation.value;
          final dy = debris.targetDy * _mainAnimation.value;
          final rotation = debris.rotation * _mainAnimation.value;
          final scale = 1.0 - _mainAnimation.value * 0.4;
          final opacity = (1.0 - _mainAnimation.value * 0.9).clamp(0.0, 1.0);

          return Transform.translate(
            offset: Offset(dx, dy),
            child: Transform.rotate(
              angle: rotation * pi / 180,
              child: Transform.scale(
                scale: scale,
                child: Opacity(
                  opacity: opacity,
                  child: Container(
                    width: debris.size,
                    height: debris.size,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(
                        colors: [
                          Color.lerp(
                            const Color(0xFFFFDC78),
                            const Color(0xFFFF5028),
                            Random().nextDouble(),
                          )!.withValues(alpha: opacity),
                          const Color(
                            0xFFFF5028,
                          ).withValues(alpha: opacity * 0.9),
                        ],
                        stops: const [0.0, 0.6],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// 破片データ
class _DebrisData {
  final double targetDx;
  final double targetDy;
  final double rotation;
  final double size;

  _DebrisData({
    required this.targetDx,
    required this.targetDy,
    required this.rotation,
    required this.size,
  });
}

// 炎フレームデータ
class _FlameFrameData {
  final double x;
  final double y;
  final double size;
  final int delay; // ミリ秒

  _FlameFrameData({
    required this.x,
    required this.y,
    required this.size,
    required this.delay,
  });
}

class DefeatOverlay extends StatefulWidget {
  final VoidCallback onComplete;
  final bool isLastEnemy;

  const DefeatOverlay({
    super.key,
    required this.onComplete,
    this.isLastEnemy = false,
  });

  @override
  State<DefeatOverlay> createState() => _DefeatOverlayState();
}

class _DefeatOverlayState extends State<DefeatOverlay>
    with TickerProviderStateMixin {
  late AnimationController _titleController;
  late AnimationController _subController;
  late AnimationController _assassinController;
  late AudioPlayer _assassinAudioPlayer;

  final List<String> _titleChars = ['討', '伐'];
  final List<String> _subChars = ['成', '功'];

  bool _showTitle = true;
  bool _showSub = false;
  bool _showAssassinMessage = false;

  final List<bool> _titleCharsVisible = [false, false];
  final List<bool> _subCharsVisible = [false, false];

  @override
  void initState() {
    super.initState();
    _assassinAudioPlayer = AudioPlayer();

    _titleController = AnimationController(
      duration: const Duration(milliseconds: 500),
      vsync: this,
    );

    _subController = AnimationController(
      duration: const Duration(milliseconds: 500),
      vsync: this,
    );

    _assassinController = AnimationController(
      duration: const Duration(milliseconds: 800),
      vsync: this,
    )..repeat(reverse: true);

    _startSequence();
  }

  Future<void> _startSequence() async {
    try {
      // 1. タイトル「討伐」を1文字ずつ表示
      await _revealPairedTitleAndSub();

      // 2. 表示維持
      await Future.delayed(const Duration(milliseconds: 1600));

      // 3. フェードアウト
      await _fadeOutTitle();

      if (!widget.isLastEnemy) {
        // 4. 刺客メッセージ表示
        await _showAssassinMessagePhase();
      }

      // 5. オーバーレイを閉じる
      await _fadeOutOverlay();

      // ★ 必ずonCompleteを呼ぶ
      if (mounted) {
        widget.onComplete();
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[DefeatOverlay] Error: $e');
      // エラー時も必ず呼ぶ
      if (mounted) {
        widget.onComplete();
      }
    }
  }

  Future<void> _revealPairedTitleAndSub() async {
    const charDelay = 500;
    const waitBeforeSub = 500;

    // タイトル「討伐」を1文字ずつ表示
    for (int i = 0; i < _titleChars.length; i++) {
      await Future.delayed(const Duration(milliseconds: charDelay));
      await _playDonSound(); // ★ 修正：awaitを追加

      setState(() {
        _titleCharsVisible[i] = true;
      });
    }

    await Future.delayed(const Duration(milliseconds: waitBeforeSub));

    setState(() {
      _showSub = true;
    });

    // サブ「成功」を1文字ずつ表示
    for (int i = 0; i < _subChars.length; i++) {
      await Future.delayed(const Duration(milliseconds: charDelay));
      await _playDonSound(); // ★ 修正：awaitを追加

      setState(() {
        _subCharsVisible[i] = true;
      });
    }
  }

  Future<void> _fadeOutTitle() async {
    await Future.delayed(const Duration(milliseconds: 600));
    setState(() {
      _showTitle = false;
      _showSub = false;
    });
  }

  Future<void> _showAssassinMessagePhase() async {
    await _playAssassinSound(); // ★ awaitを追加

    setState(() {
      _showAssassinMessage = true;
    });

    await Future.delayed(const Duration(milliseconds: 3000));

    _stopAssassinSound();

    setState(() {
      _showAssassinMessage = false;
    });
  }

  Future<void> _fadeOutOverlay() async {
    await Future.delayed(const Duration(milliseconds: 380));
  }

  Future<void> _playDonSound() async {
    try {
      // ★ 新しいインスタンスを作成
      final audio = AudioPlayer();
      await audio.setVolume(1.0);
      await audio.play(AssetSource('sounds/wadaiko.mp3'));
      if (kDebugMode) debugPrint('[DefeatOverlay] Played don sound');

      // ★ 再生完了後に自動的にリソース解放
      audio.onPlayerComplete.first.then((_) {
        audio.dispose();
      });
    } catch (e) {
      if (kDebugMode) debugPrint('[DefeatOverlay] Don sound error: $e');
    }
  }

  Future<void> _playAssassinSound() async {
    try {
      await _assassinAudioPlayer.setReleaseMode(ReleaseMode.loop);
      await _assassinAudioPlayer.play(AssetSource('sounds/hitahita.mp3'));
      if (kDebugMode) debugPrint('[DefeatOverlay] Played assassin sound');
    } catch (e) {
      if (kDebugMode) debugPrint('[DefeatOverlay] Assassin sound error: $e');
    }
  }

  void _stopAssassinSound() {
    _assassinAudioPlayer.stop(); // ★ 確実に停止
  }

  @override
  void dispose() {
    _assassinAudioPlayer.dispose(); // ★ リソース解放
    _titleController.dispose();
    _subController.dispose();
    _assassinController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.8),
      child: Stack(
        children: [
          // タイトル・サブ表示
          if (_showTitle || _showSub)
            Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.start,
                children: [
                  SizedBox(height: MediaQuery.of(context).size.height * 0.12),

                  // タイトル「討伐」
                  if (_showTitle) _buildPairedText(),
                ],
              ),
            ),

          // 刺客メッセージ
          if (_showAssassinMessage)
            Center(
              child: AnimatedBuilder(
                animation: _assassinController,
                builder: (context, child) {
                  return Opacity(
                    opacity: 0.2 + 0.8 * _assassinController.value,
                    child: Text(
                      '新たな刺客が現れた！',
                      style: TextStyle(
                        color: Colors.red,
                        fontSize: MediaQuery.of(context).size.width * 0.09,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPairedText() {
    return Column(
      children: [
        // タイトル行
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(_titleChars.length, (i) {
            return Padding(
              padding: EdgeInsets.symmetric(
                horizontal: MediaQuery.of(context).size.width * 0.077,
              ),
              child: AnimatedOpacity(
                opacity: _titleCharsVisible[i] ? 1.0 : 0.0, // ★ 表示状態で制御
                duration: const Duration(milliseconds: 300),
                child: Text(
                  _titleChars[i],
                  style: TextStyle(
                    fontSize: MediaQuery.of(context).size.width * 0.308,
                    color: Colors.amber,
                    fontWeight: FontWeight.bold,
                    fontFamily: 'YujiSyuku',
                  ),
                ),
              ),
            );
          }),
        ),

        SizedBox(height: MediaQuery.of(context).size.height * 0.047),

        // サブ行
        if (_showSub)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: List.generate(_subChars.length, (i) {
              return Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: MediaQuery.of(context).size.width * 0.077,
                ),
                child: AnimatedOpacity(
                  opacity: _subCharsVisible[i] ? 1.0 : 0.0, // ★ 表示状態で制御
                  duration: const Duration(milliseconds: 300),
                  child: Text(
                    _subChars[i],
                    style: TextStyle(
                      fontSize: MediaQuery.of(context).size.width * 0.308,
                      color: Colors.amber,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'YujiSyuku',
                    ),
                  ),
                ),
              );
            }),
          ),
      ],
    );
  }
}

// quest2の敵データ（quest2.htmlのenemies配列と対応）
final List<Enemy> quest2Enemies = [
  Enemy(id: 1, name: '虎太', maxHp: 8000, imagePath: 'assets/images/enemy_6.png'),
  Enemy(
    id: 2,
    name: '武田',
    maxHp: 10000,
    imagePath: 'assets/images/enemy_7.png',
  ),
  Enemy(
    id: 3,
    name: '大亀',
    maxHp: 12000,
    imagePath: 'assets/images/enemy_8.png',
  ),
  Enemy(
    id: 4,
    name: '兎太',
    maxHp: 14000,
    imagePath: 'assets/images/enemy_9.png',
  ),
  Enemy(
    id: 5,
    name: '猫太',
    maxHp: 16000,
    imagePath: 'assets/images/enemy_10.png',
  ),
  Enemy(
    id: 6,
    name: '犬太',
    maxHp: 18000,
    imagePath: 'assets/images/enemy_11.png',
  ),
];

// 敵リスト
final List<Enemy> quest1Enemies = [
  Enemy(id: 1, name: '大虎', maxHp: 100, imagePath: 'assets/images/enemy_0.png'),
  Enemy(id: 2, name: '大武', maxHp: 200, imagePath: 'assets/images/enemy_1.png'),
  Enemy(id: 3, name: '大亀', maxHp: 400, imagePath: 'assets/images/enemy_2.png'),
  Enemy(id: 4, name: '大兎', maxHp: 1000, imagePath: 'assets/images/enemy_3.png'),
  Enemy(id: 5, name: '大猫', maxHp: 2000, imagePath: 'assets/images/enemy_4.png'),
  Enemy(id: 6, name: '大犬', maxHp: 5000, imagePath: 'assets/images/enemy_5.png'),
];

// quest3の敵データ（quest3.htmlのenemies配列と対応）
final List<Enemy> quest3Enemies = [
  Enemy(
    id: 1,
    name: '虎筋',
    maxHp: 20000,
    imagePath: 'assets/images/enemy_12.png',
  ),
  Enemy(
    id: 2,
    name: '武筋',
    maxHp: 25000,
    imagePath: 'assets/images/enemy_13.png',
  ),
  Enemy(
    id: 3,
    name: '亀筋',
    maxHp: 30000,
    imagePath: 'assets/images/enemy_14.png',
  ),
  Enemy(
    id: 4,
    name: '兎筋',
    maxHp: 35000,
    imagePath: 'assets/images/enemy_15.png',
  ),
  Enemy(
    id: 5,
    name: '猫筋',
    maxHp: 40000,
    imagePath: 'assets/images/enemy_16.png',
  ),
  Enemy(
    id: 6,
    name: '犬筋',
    maxHp: 45000,
    imagePath: 'assets/images/enemy_17.png',
  ),
];

// quest4の敵データ（quest4.htmlのenemies配列と対応）
final List<Enemy> quest4Enemies = [
  Enemy(
    id: 1,
    name: '大虎筋',
    maxHp: 50000,
    imagePath: 'assets/images/enemy_18.png',
  ),
  Enemy(
    id: 2,
    name: '大武筋',
    maxHp: 55000,
    imagePath: 'assets/images/enemy_19.png',
  ),
  Enemy(
    id: 3,
    name: '大亀筋',
    maxHp: 60000,
    imagePath: 'assets/images/enemy_20.png',
  ),
  Enemy(
    id: 4,
    name: '大兎筋',
    maxHp: 65000,
    imagePath: 'assets/images/enemy_21.png',
  ),
  Enemy(
    id: 5,
    name: '大猫筋',
    maxHp: 70000,
    imagePath: 'assets/images/enemy_22.png',
  ),
  Enemy(
    id: 6,
    name: '大犬筋',
    maxHp: 75000,
    imagePath: 'assets/images/enemy_23.png',
  ),
];

// quest5の敵データ（quest5.htmlのenemies配列と対応）
final List<Enemy> quest5Enemies = [
  Enemy(
    id: 1,
    name: 'マッスル大虎筋',
    maxHp: 80000,
    imagePath: 'assets/images/enemy_24.png',
  ),
  Enemy(
    id: 2,
    name: 'マッスル大武筋',
    maxHp: 90000,
    imagePath: 'assets/images/enemy_25.png',
  ),
  Enemy(
    id: 3,
    name: 'マッスル大亀筋',
    maxHp: 100000,
    imagePath: 'assets/images/enemy_26.png',
  ),
  Enemy(
    id: 4,
    name: 'マッスル大兎筋',
    maxHp: 110000,
    imagePath: 'assets/images/enemy_27.png',
  ),
  Enemy(
    id: 5,
    name: 'マッスル大猫筋',
    maxHp: 120000,
    imagePath: 'assets/images/enemy_28.png',
  ),
  Enemy(
    id: 6,
    name: 'マッスル大犬筋',
    maxHp: 130000,
    imagePath: 'assets/images/enemy_29.png',
  ),
];

// quest4の敵データ（quest4.htmlのenemies配列と対応）
final List<Enemy> quest6Enemies = [
  Enemy(
    id: 1,
    name: '世紀末虎之助',
    maxHp: 150000,
    imagePath: 'assets/images/enemy_30.png',
  ),
  Enemy(
    id: 2,
    name: '世紀末武之助',
    maxHp: 170000,
    imagePath: 'assets/images/enemy_31.png',
  ),
  Enemy(
    id: 3,
    name: '世紀末亀之助',
    maxHp: 190000,
    imagePath: 'assets/images/enemy_32.png',
  ),
  Enemy(
    id: 4,
    name: '世紀末兎之助',
    maxHp: 210000,
    imagePath: 'assets/images/enemy_33.png',
  ),
  Enemy(
    id: 5,
    name: '世紀末猫之助',
    maxHp: 230000,
    imagePath: 'assets/images/enemy_34.png',
  ),
  Enemy(
    id: 6,
    name: '世紀末犬之助',
    maxHp: 250000,
    imagePath: 'assets/images/enemy_35.png',
  ),
];

// ゲーム状態管理
class QuestGameState extends ChangeNotifier {
  bool _isInitialHPSet = false;

  // 既存のフィールドに追加
  GlobalKey? _enemySpriteKey;

  // セッターメソッドを追加
  void setEnemySpriteKey(GlobalKey key) {
    _enemySpriteKey = key;
  }

  // 既存のコールバック変数の近くに追加
  VoidCallback? _onStopBreathing;

  // ★ 追加：実際の攻撃バーの寸法を保持
  double _actualContainerWidth = 300.0;
  double _actualIndicatorWidth = 10.0;

  bool _isQuestScreenActive = false;

  // 画面がアクティブかどうかを設定するメソッドを追加
  void setQuestScreenActive(bool isActive) {
    _isQuestScreenActive = isActive;
  }

  // ★ 追加：寸法を更新するメソッド
  void updateAttackBarDimensions(double containerWidth, double indicatorWidth) {
    if (_actualContainerWidth != containerWidth ||
        _actualIndicatorWidth != indicatorWidth) {
      _actualContainerWidth = containerWidth;
      _actualIndicatorWidth = indicatorWidth;
      // インジケーター移動中なら、新しい寸法で再計算
      if (_isIndicatorMoving && !_isDecelerating) {
        _indicatorTimer?.cancel();
        startIndicatorMovement(containerWidth, indicatorWidth);
      }
    }
  }

  // セッターメソッドを追加（setPlayerHpDecreaseCallbackなどの近くに）
  void setStopBreathingCallback(VoidCallback callback) {
    _onStopBreathing = callback;
  }

  // 既存のフィールドに追加
  bool _isTransitioningToNextEnemy = false;
  bool get isTransitioningToNextEnemy => _isTransitioningToNextEnemy;

  // ===== 敵ボイスシステム（quest.html互換） =====

  /// オーバーライド定義（特定の敵だけ別ファイルを使う場合）
  static const Map<String, Map<int, String>> _soundFilenameOverrides = {
    'hurt': {
      4: 'sounds/enemy4.mp3', // quest1の特殊ケース
    },
    'last': {},
    'attack': {},
  };

  // 画像番号抽出
  int _getEnemyImageIndex(int enemyIndex) {
    final imagePath = enemies[enemyIndex].imagePath;
    final match = RegExp(r'enemy_(\d+)\.png').firstMatch(imagePath);
    return match != null ? int.parse(match.group(1)!) : enemyIndex;
  }

  // 修正版 _defaultSoundPath
  String _defaultSoundPath(String kind, int enemyIndex) {
    final imageIndex = _getEnemyImageIndex(enemyIndex);

    if (_currentQuestIdIndex == 1) {
      // quest1は画像番号がそのまま音声番号
      switch (kind) {
        case 'hurt':
          return 'sounds/enemy$imageIndex.mp3';
        case 'last':
          return 'sounds/lastEnemy$imageIndex.mp3';
        case 'attack':
          return 'sounds/attackEnemy$imageIndex.mp3';
        default:
          return '';
      }
    }

    // quest2以降
    switch (kind) {
      case 'hurt':
        return 'sounds/quest${_currentQuestIdIndex}_enemy$imageIndex.mp3';
      case 'last':
        return 'sounds/quest${_currentQuestIdIndex}_lastEnemy$imageIndex.mp3';
      case 'attack':
        return 'sounds/quest${_currentQuestIdIndex}_attackEnemy$imageIndex.mp3';
      default:
        return '';
    }
  }

  /// 最終的な音声パス取得（quest.htmlのgetEnemySoundと同じ）
  String _getEnemySound(String kind, int idx) {
    if (_currentQuestIdIndex == 1) {
      final override = _soundFilenameOverrides[kind]?[idx];
      if (override != null) return override;
    }
    return _defaultSoundPath(kind, idx);
  }

  // ★ 修正：enemiesを通常のフィールドとして定義
  late final List<Enemy> enemies;

  // ★ 修正：コンストラクタで受け取る
  QuestGameState({required this.enemies, required int questId}) {
    _currentQuestIdIndex = questId; // ← 初期化時に設定
  }

  // ★ 追加：爆弾配置メッセージの表示済みフラグ
  bool _hasBombMessageBeenShown = false;

  // ★ 追加：外部からアクセスできるgetterを追加(開発中に限り)
  String? get currentUserId => _currentUserId;

  /// スタンプフラグをクリアする（開発中に限り）
  Future<void> clearBigStampFlag(String questId) async {
    try {
      if (_currentUserId == null) return;

      final prefs = await SharedPreferences.getInstance();
      final key = 'clearedQuestsMapV2_$_currentUserId';
      final mapStr = prefs.getString(key);

      if (mapStr == null) return;

      final map = Map<String, dynamic>.from(json.decode(mapStr));

      if (map.containsKey(questId)) {
        final entry = map[questId];
        if (entry is Map) {
          entry.remove('bigStamp');
          entry.remove('bigStampMeta');
        }
      }

      await prefs.setString(key, json.encode(map));
      notifyListeners();

      if (kDebugMode)
        debugPrint('[clearBigStampFlag] Cleared stamp for quest $questId');
    } catch (e) {
      if (kDebugMode) debugPrint('[clearBigStampFlag] Error: $e');
    }
  }

  /// スタンプが存在するか確認する（開発中に限り）
  bool hasBigStampPersist(dynamic questId) {
    try {
      // 実装が必要な場合はここに追加
      return false;
    } catch (e) {
      return false;
    }
  }

  // ゲーム状態
  int _currentEnemyIndex = 0;
  double _playerHP = 0;
  bool _isEnemyTurn = false;
  bool _isAttackBarVisible = false;
  bool _isQuestCompleted = false;
  bool _isShowingAttackMessage = false;
  bool get isShowingAttackMessage => _isShowingAttackMessage;
  bool _isShowingGameOver = false;
  bool get isShowingGameOver => _isShowingGameOver;
  Timer? _attackMessageTimer;
  Timer? _indicatorTimer;
  Timer? _decelerationTimer;
  double _currentSpeed = 6.0; // 現在の速度
  bool _isDecelerating = false; // 減速中フラグ
  int _flashingLabelIndex = -1; // 光っている数字のインデックス
  // ★ AnimationControllerへの参照を追加
  AnimationController? _attackMessageController;
  bool _isShowingEnemyTurnMessage = false;
  Timer? _enemyTurnMessageTimer;
  AnimationController? _enemyTurnMessageController;
  // 攻撃力表示用の追加
  bool _isShowingAttackPowerDisplay = false;
  int _attackPowerDisplayValue = 0;
  // 永続スタンプ管理用
  final Set<int> _questsWithStamp = {};

  // ★ 追加：自動回復を一時的に無効化するフラグ
  bool _skipAutoRecovery = false;
  DateTime? _lastGameOverTime;

  String? _currentUserId; // ユーザーIDを保持

  // ★ ボタン無効化フラグを追加
  bool _areButtonsDisabled = false;
  bool get areButtonsDisabled => _areButtonsDisabled;

  VoidCallback? _screenShakeCallback;

  // ★ アニメーションコールバック
  VoidCallback? _onPlayerHpDecrease;
  VoidCallback? _onEnemyHpDecrease;

  // ★ 追加：点滅アニメーション用
  double _flashIntensity = 0.0;
  Timer? _flashTimer;

  double get flashIntensity => _flashIntensity;

  bool get isShowingAttackPowerDisplay => _isShowingAttackPowerDisplay;
  int get attackPowerDisplayValue => _attackPowerDisplayValue;

  bool get isShowingEnemyTurnMessage => _isShowingEnemyTurnMessage;

  // ★ 追加：ユーザーの累計消費カロリー
  double _totalCalories = 0.0;
  double get totalCalories => _totalCalories;

  bool _isShowingQuestClear = false;
  bool get isShowingQuestClear => _isShowingQuestClear;

  // ★ 追加：現在のクエストIDを数値で管理
  int _currentQuestIdIndex = 1; // 1 = quest1, 2 = quest2, ...

  int get currentQuestIdIndex => _currentQuestIdIndex;

  // 既存のString版も互換性のため残す
  String get currentQuestId => 'quest$_currentQuestIdIndex';

  VoidCallback? _onScreenShake;

  void setScreenShakeCallback(VoidCallback callback) {
    _screenShakeCallback = callback;
  }

  Future<void> saveQuest6CompleteForOverlay() async {
    if (_currentUserId == null) {
      if (kDebugMode)
        debugPrint('[Quest6 Complete] Error: _currentUserId is null');
      return;
    }

    if (kDebugMode)
      debugPrint(
        '[Quest6 Complete] Saving overlay trigger for quest6, userId: $_currentUserId',
      );

    final prefs = await SharedPreferences.getInstance();

    // quest6専用のフラグを保存
    await prefs.setString(
      'quest6CompleteOverlay_$_currentUserId',
      DateTime.now().millisecondsSinceEpoch.toString(),
    );

    if (kDebugMode) debugPrint('[Quest6 Complete] Saved overlay trigger');
  }

  // 現在の敵インデックスを保存（クエストごと）
  Future<void> _saveCurrentEnemyIndex() async {
    if (_currentUserId == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      // ★ questIdを含めたキーに変更
      await prefs.setInt(
        'currentEnemyIndex_${_currentUserId}_quest$_currentQuestIdIndex',
        _currentEnemyIndex,
      );
      if (kDebugMode)
        debugPrint(
          '[Enemy Save] Saved enemy index: $_currentEnemyIndex for quest $_currentQuestIdIndex',
        );
    } catch (e) {
      if (kDebugMode) debugPrint('[Enemy Save] Error saving index: $e');
    }
  }

  // 敵インデックスを読み込み（クエストごと）
  Future<int?> _loadCurrentEnemyIndex() async {
    if (_currentUserId == null) return null;

    try {
      final prefs = await SharedPreferences.getInstance();
      // ★ questIdを含めたキーから読み込み
      final savedIndex = prefs.getInt(
        'currentEnemyIndex_${_currentUserId}_quest$_currentQuestIdIndex',
      );
      if (kDebugMode)
        debugPrint(
          '[Enemy Load] Loaded enemy index: $savedIndex for quest $_currentQuestIdIndex',
        );
      return savedIndex;
    } catch (e) {
      if (kDebugMode) debugPrint('[Enemy Load] Error loading index: $e');
      return null;
    }
  }

  // ★ 修正: _saveCurrentEnemyを拡張
  Future<void> _saveCurrentEnemy() async {
    await _saveCurrentEnemyToFirestore();
  }

  // ★ 新規追加：クエストクリア済みかチェック
  Future<bool> _isQuestCleared(int questId) async {
    if (_currentUserId == null) return false;

    try {
      final doc = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(_currentUserId).get();

      if (!doc.exists) return false;

      final data = doc.data();
      return data?['quest${questId}Cleared'] ?? false;
    } catch (e) {
      if (kDebugMode) debugPrint('[Clear Check] Error: $e');
      return false;
    }
  }

  void triggerScreenShake() {
    _screenShakeCallback?.call();
  }

  Future<QuestUnlockState?> getPendingAnimation() async {
    if (_currentUserId == null) return null;

    try {
      final prefs = await SharedPreferences.getInstance();
      final json = prefs.getString('pendingQuestAnimation_$_currentUserId');

      if (json == null) return null;

      final state = QuestUnlockState.fromJson(jsonDecode(json));

      // 5分以内の情報のみ有効
      if (DateTime.now().difference(state.timestamp).inMinutes > 5) {
        await clearPendingAnimation();
        return null;
      }

      return state;
    } catch (e) {
      if (kDebugMode)
        debugPrint('[Quest Clear] Error getting pending animation: $e');
      return null;
    }
  }

  Future<void> clearPendingAnimation() async {
    if (_currentUserId == null) return;

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('pendingQuestAnimation_$_currentUserId');
  }

  void showQuestClearOverlay() {
    stopBattleAmbient();
    _isShowingQuestClear = true;
    _areButtonsDisabled = true;
    notifyListeners();
  }

  /// ★ 追加：永続スタンプを即座に非表示にする（アニメーション前に使用）
  void hideStampTemporarily(int questId) {
    _questsWithStamp.remove(questId);
    notifyListeners();
  }

  Future<void> handleQuestClearBack() async {
    notifyListeners();
  }

  bool _hasAnimationBeenSaved = false;

  Future<void> saveQuestClearForAnimation(int questId) async {
    if (_currentUserId == null) {
      if (kDebugMode) debugPrint('[Quest Clear] Error: _currentUserId is null');
      return;
    }

    // ★ 既に保存済みなら何もしない
    if (_hasAnimationBeenSaved) {
      if (kDebugMode) debugPrint('[Quest Clear] Already saved, skipping');
      return;
    }

    if (kDebugMode)
      debugPrint(
        '[Quest Clear] Saving animation state for quest $questId, userId: $_currentUserId',
      );

    final prefs = await SharedPreferences.getInstance();

    await prefs.setString(
      'justClearedQuestId_$_currentUserId',
      questId.toString(),
    );
    await prefs.setInt(
      'clearAnimationTimestamp_$_currentUserId',
      DateTime.now().millisecondsSinceEpoch,
    );

    _hasAnimationBeenSaved = true; // ★ フラグを立てる

    if (kDebugMode)
      debugPrint(
        '[Quest Clear] Saved: questId=$questId, timestamp=${DateTime.now().millisecondsSinceEpoch}',
      );
  }

  // ★ 追加：敵登場アニメーション用の参照
  AnimationController? _enemyEntranceController;
  Future<void> Function()? _onPlayEnemyEntrance;

  // ダメージラベル管理用
  final List<_DamageLabelData> _damageLabels = [];
  List<_DamageLabelData> get damageLabels => _damageLabels;

  StreamSubscription<DocumentSnapshot>? _userDataSubscription;

  // ★ 追加：爆弾配置メッセージ用の状態
  bool _isShowingBombPlacementMessage = false;
  Timer? _bombPlacementMessageTimer;

  bool get isShowingBombPlacementMessage => _isShowingBombPlacementMessage;

  GlobalKey? _enemyHpKey;
  Offset? _enemyHpPosition;

  void setEnemyHpKey(GlobalKey key) {
    _enemyHpKey = key;
    _updateEnemyHpPosition();
  }

  void _updateEnemyHpPosition() {
    if (_enemyHpKey?.currentContext != null) {
      final RenderBox renderBox =
          _enemyHpKey!.currentContext!.findRenderObject() as RenderBox;
      final position = renderBox.localToGlobal(Offset.zero);
      final size = renderBox.size;

      // 敵HP表示の下端の座標を保存
      _enemyHpPosition = Offset(
        position.dx + size.width / 2,
        position.dy + size.height,
      );
      notifyListeners();
    }
  }

  Offset? get enemyHpPosition => _enemyHpPosition;

  // FloatingZero用の状態
  final List<_FloatingZeroData> _floatingZeros = [];
  List<_FloatingZeroData> get floatingZeros => _floatingZeros;

  // FloatingZeroを表示
  void showFloatingZero() {
    final zeroData = _FloatingZeroData(
      id: DateTime.now().millisecondsSinceEpoch,
    );

    _floatingZeros.add(zeroData);
    notifyListeners();

    // 1200ms後に削除
    Future.delayed(const Duration(milliseconds: 1200), () {
      _floatingZeros.removeWhere((z) => z.id == zeroData.id);
      notifyListeners();
    });
  }

  /// ★ 修正：アニメーション完了後にスタンプをフェードイン表示
  Future<void> markQuestAsStamped(int questId) async {
    // ★ まずFirestoreに保存
    _questsWithStamp.add(questId);
    await _savePersistentStamps();

    // ★ 即座にnotifyして状態を反映（フェードインは_QuestSelectPageStateが担当）
    notifyListeners();

    if (kDebugMode) debugPrint('[Stamp] Quest $questId marked as stamped');
  }

  Future<void> playClearStampAnimation(
    int questId,
    BuildContext context,
  ) async {
    // カードの位置を取得
    final cardKey = GlobalKey();
    final cardWidget = _findQuestCardWidget(questId, context);
    if (cardWidget == null) {
      if (kDebugMode)
        debugPrint('[Stamp] Card widget not found for quest $questId');
      return;
    }

    // カードの位置を計算
    final RenderBox? renderBox =
        cardKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null) {
      if (kDebugMode) debugPrint('[Stamp] RenderBox not found');
      return;
    }

    final cardPosition = renderBox.localToGlobal(Offset.zero);
    final cardSize = renderBox.size;

    // 目標位置（カード中央）
    final targetPosition = Offset(
      cardPosition.dx + cardSize.width / 2,
      cardPosition.dy + cardSize.height / 2,
    );

    // 開始位置（画面上部中央）
    final startPosition = Offset(MediaQuery.of(context).size.width / 2, -80);

    // オーバーレイにアニメーションを追加
    final overlay = Overlay.of(context);
    late OverlayEntry entry;
    final completer = Completer<void>();

    entry = OverlayEntry(
      builder: (context) => ClearStampAnimation(
        startPosition: startPosition,
        targetPosition: targetPosition,
        targetSize: cardSize,
        onComplete: () {
          entry.remove();
          completer.complete();
        },
        persist: true,
        questId: questId,
      ),
    );

    overlay.insert(entry);
    await completer.future;

    // 永続スタンプのフラグを保存
    _markQuestWithStamp(questId);
    notifyListeners();
  }

  // カードウィジェットを探すヘルパー
  Widget? _findQuestCardWidget(int questId, BuildContext context) {
    // questSelectページのカードを探す
    // 実際の実装では、questSelectPageの状態にアクセスする必要があります
    return null; // 実装が必要
  }

  // 永続スタンプのフラグを保存
  void _markQuestWithStamp(int questId) {
    _questsWithStamp.add(questId);
    // SharedPreferencesにも保存
    _savePersistentStamps();
  }

  Future<void> _savePersistentStamps() async {
    if (_currentUserId == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      final stampList = _questsWithStamp.toList();
      await prefs.setStringList(
        'questStamps_$_currentUserId',
        stampList.map((id) => id.toString()).toList(),
      );
    } catch (e) {
      if (kDebugMode) debugPrint('[Stamp] Save failed: $e');
    }
  }

  bool hasStamp(int questId) {
    return _questsWithStamp.contains(questId);
  }

  // 爆弾配置メッセージを表示
  void showBombPlacementMessage() {
    // プレイヤーターンのみ表示
    if (_isEnemyTurn) return;

    // ★ 追加：既に表示済みなら何もしない
    if (_hasBombMessageBeenShown) {
      if (kDebugMode) debugPrint('[BombMessage] Already shown, skipping');
      return;
    }

    _isShowingBombPlacementMessage = true;
    notifyListeners();

    // 3秒後に自動非表示
    _bombPlacementMessageTimer?.cancel();
    _bombPlacementMessageTimer = Timer(const Duration(milliseconds: 3000), () {
      hideBombPlacementMessage();
    });
  }

  // メッセージを非表示
  void hideBombPlacementMessage() {
    _isShowingBombPlacementMessage = false;
    _bombPlacementMessageTimer?.cancel();
    _bombPlacementMessageTimer = null;

    // ★ 追加：非表示時にフラグを保存
    if (!_hasBombMessageBeenShown) {
      _hasBombMessageBeenShown = true;
      _saveBombMessageFlag();
    }

    notifyListeners();
  }

  // タップでスキップ
  void skipBombPlacementMessage() {
    if (_bombPlacementMessageTimer?.isActive ?? false) {
      hideBombPlacementMessage(); // これでフラグも保存される
    }
  }

  // ★ 新規追加：トレーニングでHPを増やすメソッド
  Future<void> addPlayerHP(double calories) async {
    if (calories <= 0) return;

    final oldHP = _playerHP;
    _playerHP += calories;

    // HPを保存
    await _savePlayerHP();

    // ★ HPが増加した場合もアニメーション発動（オプション）
    if (_playerHP != oldHP && _onPlayerHpDecrease != null) {
      _onPlayerHpDecrease!();
    }

    notifyListeners();

    if (kDebugMode)
      debugPrint(
        '[HP Add] Added HP by +$calories, old HP: $oldHP, new HP: $_playerHP',
      );
  }

  // ★ 新規追加：外部からHPを減らすメソッド
  Future<void> reducePlayerHP(double calories) async {
    if (calories <= 0) return;

    _playerHP -= calories;

    // HPを保存
    await _savePlayerHP();

    // ★ HPが減少したアニメーションを発動
    if (_onPlayerHpDecrease != null) {
      _onPlayerHpDecrease!();
    }

    notifyListeners();

    if (kDebugMode)
      debugPrint('[HP Reduce] Reduced HP by $calories, new HP: $_playerHP');
  }

  // ★ 新規追加：外部からHPを回復させるメソッド（記録保存時用）
  Future<void> recoverPlayerHP(double calories) async {
    if (calories <= 0) return;

    final oldHP = _playerHP;

    debugPrint('[HP Recover] ========================================');
    debugPrint('[HP Recover] 回復処理開始');
    debugPrint('[HP Recover] 現在HP: $oldHP');
    debugPrint('[HP Recover] 回復量: +$calories');

    // ★ 重要：HP < 0の場合の処理
    if (_playerHP < 0) {
      final remainingCalories = _playerHP.abs(); // 必要なカロリー
      debugPrint('[HP Recover] 必要カロリー: $remainingCalories');

      if (calories >= remainingCalories) {
        // 完全回復してプラスに転じる
        _playerHP = calories - remainingCalories;
        debugPrint('[HP Recover] 完全回復: $_playerHP');

        // skipAutoRecoveryフラグをクリア
        _skipAutoRecovery = false;
        await _clearSkipAutoRecoveryFlag();

        // gameOverNegativeHPもクリア
        if (_currentUserId != null) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.remove('gameOverNegativeHP_$_currentUserId');
        }

        // BGMを再開
        if (_isQuestScreenActive) {
          _startBGM();
        }
      } else {
        final newRemaining = remainingCalories - calories;
        _playerHP = -newRemaining;
        debugPrint('[HP Recover] まだマイナス: $_playerHP (残り$newRemaining)');
        // 新しい必要カロリーを保存
        if (_currentUserId != null) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setDouble(
            'gameOverNegativeHP_$_currentUserId',
            newRemaining,
          );
          debugPrint('[HP Recover] gameOverNegativeHP保存: $newRemaining');
        }
      }
    } else {
      // 通常のHP増加
      _playerHP += calories;
      debugPrint('[HP Recover] 通常HP増加: $_playerHP');
    }

    // HPを保存
    await _savePlayerHP();

    // アニメーション発動
    if (_onPlayerHpDecrease != null) {
      _onPlayerHpDecrease!();
    }

    debugPrint('[HP Recover] ========================================');
    notifyListeners();
  }

  void setPlayerHpDecreaseCallback(VoidCallback callback) {
    _onPlayerHpDecrease = callback;
  }

  void setEnemyHpDecreaseCallback(VoidCallback callback) {
    _onEnemyHpDecrease = callback;
  }

  // ゲームオーバー表示
  void showGameOverOverlay() {
    stopBattleAmbient();
    _isShowingGameOver = true;
    _areButtonsDisabled = true;
    _skipAutoRecovery = true; // ← 自動回復を無効化
    _lastGameOverTime = DateTime.now(); // ← タイムスタンプを記録
    _scheduleEnemyResetForNextRun();
    notifyListeners();
  }

  void _scheduleEnemyResetForNextRun() {
    try {
      final prefs = SharedPreferences.getInstance();
      prefs.then((p) {
        p.setInt('pendingEnemyResetIndex', 0);
        p.setInt('pendingEnemyResetHP', enemies[0].maxHp);
        p.setBool('pendingEnemyResetFlag', true);
        if (kDebugMode)
          debugPrint('[GameOver] Scheduled enemy reset for next run');
      });
    } catch (e) {
      if (kDebugMode) debugPrint('[GameOver] Schedule reset error: $e');
    }
  }

  Future<void> handleGameOverBack() async {
    try {
      _isShowingGameOver = false;

      // ★修正：ゲームオーバー時点の正確なマイナスHPを保存
      final exactNegativeHP = _playerHP; // 現在のマイナスHP値
      if (kDebugMode)
        debugPrint(
          '[GameOver] Exact negative HP at game over: $exactNegativeHP',
        );

      if (_currentUserId != null) {
        final prefs = await SharedPreferences.getInstance();

        // ★重要：マイナスHPの絶対値を保存（これが「残りカロリー」）
        await prefs.setDouble(
          'gameOverNegativeHP_$_currentUserId',
          exactNegativeHP.abs(),
        );
        if (kDebugMode)
          debugPrint(
            '[GameOver] Saved remaining calories needed: ${exactNegativeHP.abs()}',
          );

        await prefs.setBool('skipAutoRecovery_$_currentUserId', true);
        await _savePlayerHP();
      }

      await resetQuestCompletely();
      await resetBattleState();
      notifyListeners();
    } catch (e) {
      if (kDebugMode) debugPrint('[GameOver] Back error: $e');
    }
  }

  Future<void> resetBattleState() async {
    if (kDebugMode) debugPrint('[GameOver] Resetting battle state...');

    _isEnemyTurn = false;
    _areButtonsDisabled = false;
    _isAttackBarVisible = false;

    try {
      final prefs = await SharedPreferences.getInstance();
      prefs.remove('isEnemyTurn');
      prefs.remove('isAttackBarVisible');
      prefs.remove('attackDecelInProgress');
    } catch (e) {
      if (kDebugMode) debugPrint('[GameOver] Reset state error: $e');
    }
  }

  Future<void> _clearAllEnemyEntranceFlags() async {
    try {
      final prefs = await SharedPreferences.getInstance();

      // ★ 修正：SharedPreferencesから該当フラグを削除
      final keysToRemove = <String>[];
      for (final key in prefs.getKeys()) {
        if (key.startsWith('enemy_entrance_$currentQuestId')) {
          keysToRemove.add(key);
        }
      }

      for (final key in keysToRemove) {
        await prefs.remove(key);
      }

      // ★ 修正：メモリ上のフラグもクリア
      _enemyEntranceCompleted.clear();

      if (kDebugMode)
        debugPrint('[Entrance] Cleared all entrance flags for $currentQuestId');
    } catch (e) {
      if (kDebugMode) debugPrint('[Entrance] Clear flags error: $e');
    }
  }

  void stopBattleAmbient() {
    try {
      // ambientAudio → _bgmPlayer に変更
      _bgmPlayer.stop();
      if (kDebugMode) debugPrint('[GameOver] Battle BGM stopped');
    } catch (e) {
      if (kDebugMode) debugPrint('[GameOver] Stop BGM error: $e');
    }
  }

  // ダメージラベルを表示
  void showDamageLabel(int damage, Offset position) {
    final labelData = _DamageLabelData(
      damage: damage,
      position: position,
      id: DateTime.now().millisecondsSinceEpoch,
    );

    _damageLabels.add(labelData);
    notifyListeners();

    // HTML版と同じく1秒後に削除
    Future.delayed(const Duration(milliseconds: 1000), () {
      _damageLabels.removeWhere((label) => label.id == labelData.id);
      notifyListeners();
    });
  }

  // 画面サイズに応じた爆発サイズを計算
  Map<String, double> getScaledExplosionSizes() {
    const baseWidth = 390.0;
    const baseHeight = 844.0;
    const baseInner = 60.0;
    const baseMid = 120.0;
    const baseOuter = 200.0;

    // ★ 追加：HTML版と同じ定数
    const baseCmInPx = 37.8;
    const baseAttenuationStep = 20.0;

    final scaleW = _screenSize.width / baseWidth;
    final scaleH = _screenSize.height / baseHeight;
    final scale = min(scaleW, scaleH);

    return {
      'inner': baseInner * scale,
      'mid': baseMid * scale,
      'outer': baseOuter * scale,
      'scale': scale,
      'cmInPx': baseCmInPx * scale, // ★ 追加
      'attenuationStep': baseAttenuationStep * scale, // ★ 追加
    };
  }

  // ★ 追加：セッターメソッド
  void setEnemyEntranceController(AnimationController controller) {
    _enemyEntranceController = controller;
  }

  void resetButtonState() {
    _areButtonsDisabled = false;
    notifyListeners();
  }

  void setOnPlayEnemyEntrance(Future<void> Function() callback) {
    _onPlayEnemyEntrance = callback;
  }

  void setEnemyTurnMessageController(AnimationController controller) {
    _enemyTurnMessageController = controller;
  }

  // 爆弾アニメーション用の変数
  bool _isBombVisible = false;
  Offset _bombPosition = Offset.zero;
  Offset _bombVelocity = Offset.zero;
  double _bombSize = 40.0;
  bool _isBombMoving = false;
  bool _isBombDecelerating = false;
  Timer? _bombAnimationTimer;
  int _currentAttackPower = 0;
  DateTime _lastBombUpdate = DateTime.now();

  bool get isBombVisible => _isBombVisible;
  Offset get bombPosition => _bombPosition;
  double get bombSize => _bombSize;

  Size _screenSize = const Size(390, 844);

  void updateScreenSize(Size size) {
    _screenSize = size;
  }

  static const double _decelerationPerSecond = 1.0;

  // ★ 爆発エフェクト用
  bool _isShowingExplosion = false;
  Offset _explosionCenter = Offset.zero;

  bool get isShowingExplosion => _isShowingExplosion;
  Offset get explosionCenter => _explosionCenter;

  // 爆弾のサイズを計算
  double calculateBombSize(int attackPower) {
    const baseWidth = 390.0;
    const baseMinSize = 30.0;
    const basePowerRatio = 4.0;
    const baseMaxSize = 200.0;

    final currentWidth = _screenSize.width;
    final scale = currentWidth / baseWidth;

    final minSize = baseMinSize * scale;
    final powerRatio = basePowerRatio * scale;
    final maxSize = baseMaxSize * scale;

    final calculatedSize = minSize + (attackPower * powerRatio);

    if (calculatedSize <= 0) return minSize;
    if (calculatedSize > maxSize) return maxSize;

    return calculatedSize;
  }

  // 点から矩形までの最短距離を計算
  double distanceFromPointToRect(double px, double py, Rect rect) {
    final cx = max(rect.left, min(px, rect.right));
    final cy = max(rect.top, min(py, rect.bottom));
    return sqrt(pow(px - cx, 2) + pow(py - cy, 2));
  }

  // 矩形の重複判定
  bool isRectOverlapping(Rect rect1, Rect rect2) {
    return !(rect1.right < rect2.left ||
        rect1.left > rect2.right ||
        rect1.bottom < rect2.top ||
        rect1.top > rect2.bottom);
  }

  /// クエスト完全リセット（クリア/ゲームオーバー時に使用）
  Future<void> resetQuestCompletely() async {
    if (kDebugMode)
      debugPrint(
        '[Quest Reset] Starting complete reset for quest $_currentQuestIdIndex',
      );

    // 1. 敵のインデックスをリセット
    _currentEnemyIndex = 0;

    // 2. 全ての敵のHPを最大値に戻す
    for (var enemy in enemies) {
      enemy.currentHp = enemy.maxHp;
    }

    // 3. SharedPreferencesから敵のHP情報を削除
    await _clearAllEnemyHPFromStorage();

    // 4. 敵の登場フラグをクリア
    await _clearAllEnemyEntranceFlags();

    // 5. 爆弾メッセージフラグをクリア
    _hasBombMessageBeenShown = false;
    await _clearBombMessageFlag();

    // 6. 攻撃バー状態をリセット
    _resetAttackBarState();

    // 7. SharedPreferencesに初期状態を保存
    if (_currentUserId != null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(
        'currentEnemyIndex_${_currentUserId}_quest$_currentQuestIdIndex',
        0,
      );

      // 各敵のHPを最大値で保存
      for (int i = 0; i < enemies.length; i++) {
        final key = 'enemyHp_${_currentUserId}_quest${_currentQuestIdIndex}_$i';
        await prefs.setInt(key, enemies[i].maxHp);
      }
    }

    // ★ 追加：リセット後に最初の敵を保存
    await _saveCurrentEnemy();

    if (kDebugMode) debugPrint('[Quest Reset] Complete reset finished');
    notifyListeners();
  }

  Future<void> _clearAllEnemyHPFromStorage() async {
    if (_currentUserId == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();

      // 現在のquestIdの全敵のHPデータを削除
      for (int i = 0; i < enemies.length; i++) {
        final key = 'enemyHp_${_currentUserId}_quest${_currentQuestIdIndex}_$i';
        await prefs.remove(key);
      }

      if (kDebugMode)
        debugPrint(
          '[HP Clear] Cleared all enemy HP data for quest $_currentQuestIdIndex',
        );
    } catch (e) {
      if (kDebugMode) debugPrint('[HP Clear] Error: $e');
    }
  }

  // ダメージを計算（JavaScriptと完全に同じロジック）
  int calculateAdjustedDamage(
    Rect bombRect,
    Rect enemyRect,
    int originalAttackPower,
  ) {
    final explosionSizes = getScaledExplosionSizes();
    final innerRadius = explosionSizes['inner']!;
    final midRadius = explosionSizes['mid']!;
    final outerRadius = explosionSizes['outer']!;

    // 減衰量もスケールに応じて調整
    final scale = explosionSizes['scale']!;
    final ringReductions = {
      'inner': (40 * scale).round(),
      'mid': (80 * scale).round(),
      'outer': (120 * scale).round(),
    };

    final cmInPx = explosionSizes['cmInPx']!;
    final attenuationStep = explosionSizes['attenuationStep']!;

    int adjustedPower = originalAttackPower;
    double distPx = 0;

    // 爆弾の中心座標を計算
    final bombCX = bombRect.left + bombRect.width / 2;
    final bombCY = bombRect.top + bombRect.height / 2;

    // 矩形の重複判定
    final isOverlapping = isRectOverlapping(bombRect, enemyRect);

    if (isOverlapping) {
      // 重なっている場合はダメージ減衰なし
      adjustedPower = originalAttackPower;
      distPx = 0;
    } else {
      // 距離を計算
      distPx = distanceFromPointToRect(bombCX, bombCY, enemyRect);

      // 距離に応じてダメージを減衰
      if (distPx <= innerRadius) {
        adjustedPower = max(0, adjustedPower - ringReductions['inner']!);
      } else if (distPx <= midRadius) {
        adjustedPower = max(0, adjustedPower - ringReductions['mid']!);
      } else if (distPx <= outerRadius) {
        adjustedPower = max(0, adjustedPower - ringReductions['outer']!);
      } else {
        final steps = (distPx / cmInPx).floor();
        adjustedPower = max(
          0,
          adjustedPower - (steps * attenuationStep).round(),
        );
      }
    }

    if (kDebugMode)
      debugPrint(
        "[calculateAdjustedDamage] original: $originalAttackPower, "
        "isOverlapping: $isOverlapping, distance: $distPx, "
        "scale: $scale, adjusted: $adjustedPower",
      );

    return adjustedPower;
  }

  void _startBombAnimation(int attackPower, Size screenSize) {
    // ★ 追加：プレイヤーターンのときだけメッセージを表示
    if (!_isEnemyTurn) {
      showBombPlacementMessage();
    }
    _currentAttackPower = attackPower;

    // JavaScriptと同じロジックでサイズを計算
    _bombSize = calculateBombSize(attackPower);

    // 初期位置（画面中央）- サイズに応じて調整
    final centerX = screenSize.width / 2 - _bombSize / 2;
    final centerY = screenSize.height / 2 - 100 - _bombSize / 2;
    _bombPosition = Offset(centerX, centerY);

    // ★ 修正：クエストIDに応じた速度を使用
    final baseSpeed = _getBombBaseSpeed();
    const baseWidth = 390.0;
    final scale = screenSize.width / baseWidth;
    final speedPxPerSec = baseSpeed * scale;

    final ang = Random().nextDouble() * pi * 2;
    _bombVelocity = Offset(cos(ang) * speedPxPerSec, sin(ang) * speedPxPerSec);

    _isBombVisible = true;
    _isBombMoving = true;
    _isBombDecelerating = false;
    _lastBombUpdate = DateTime.now();

    _startBombAnimationLoop(screenSize);

    notifyListeners();
  }

  void _startBombAnimationLoop(Size screenSize) {
    _bombAnimationTimer?.cancel();

    _bombAnimationTimer = Timer.periodic(
      const Duration(milliseconds: 16), // 約60fps
      (_) => _updateBombPosition(screenSize),
    );
  }

  void _updateBombPosition(Size screenSize) {
    if (!_isBombMoving) return;

    final now = DateTime.now();
    final deltaSec = now.difference(_lastBombUpdate).inMilliseconds / 1000.0;
    _lastBombUpdate = now;

    if (_isBombDecelerating) {
      // ★ HTML版と同じ指数関数的減速
      final decay = exp(-_decelerationPerSecond * deltaSec);
      _bombVelocity = Offset(
        _bombVelocity.dx * decay,
        _bombVelocity.dy * decay,
      );

      // 位置更新（減速中も移動）
      _bombPosition = Offset(
        _bombPosition.dx + _bombVelocity.dx * deltaSec,
        _bombPosition.dy + _bombVelocity.dy * deltaSec,
      );
    } else {
      // 通常移動
      _bombPosition = Offset(
        _bombPosition.dx + _bombVelocity.dx * deltaSec,
        _bombPosition.dy + _bombVelocity.dy * deltaSec,
      );
    }

    // 端での跳ね返り
    _bounceOnEdges(screenSize);

    // ★ 停止判定（HTML版と同じ閾値）
    if (_isBombDecelerating) {
      final speed = sqrt(
        _bombVelocity.dx * _bombVelocity.dx +
            _bombVelocity.dy * _bombVelocity.dy,
      );

      if (speed < 6) {
        // HTML版のminSpeed相当
        _stopBomb();
        return;
      }
    }

    notifyListeners();
  }

  // 全敵のHPを保存
  Future<void> _saveAllEnemyHP() async {
    if (_currentUserId == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      for (int i = 0; i < enemies.length; i++) {
        final key = 'enemyHp_${_currentUserId}_quest${_currentQuestIdIndex}_$i';
        await prefs.setInt(key, enemies[i].currentHp);
      }
      if (kDebugMode)
        debugPrint(
          '[HP Save] Saved all enemy HP for quest $_currentQuestIdIndex',
        );
    } catch (e) {
      if (kDebugMode) debugPrint('[HP Save] Error: $e');
    }
  }

  // 読み込み
  Future<void> _loadAllEnemyHP() async {
    if (_currentUserId == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      for (int i = 0; i < enemies.length; i++) {
        final key = 'enemyHp_${_currentUserId}_quest${_currentQuestIdIndex}_$i';
        final savedHp = prefs.getInt(key);

        if (savedHp != null) {
          enemies[i].currentHp = savedHp;
        } else {
          enemies[i].currentHp = enemies[i].maxHp;
        }
      }
      if (kDebugMode)
        debugPrint('[HP Load] Loaded enemy HP for quest $_currentQuestIdIndex');
    } catch (e) {
      if (kDebugMode) debugPrint('[HP Load] Error: $e');
    }
  }

  void _bounceOnEdges(Size screenSize) {
    final minX = 0.0;
    final maxX = screenSize.width - _bombSize;
    final minY = 0.0;
    final maxY = screenSize.height - _bombSize;

    // X方向
    if (_bombPosition.dx <= minX) {
      _bombPosition = Offset(minX, _bombPosition.dy);
      _bombVelocity = Offset(_bombVelocity.dx.abs(), _bombVelocity.dy);
    } else if (_bombPosition.dx >= maxX) {
      _bombPosition = Offset(maxX, _bombPosition.dy);
      _bombVelocity = Offset(-_bombVelocity.dx.abs(), _bombVelocity.dy);
    }

    // Y方向
    if (_bombPosition.dy <= minY) {
      _bombPosition = Offset(_bombPosition.dx, minY);
      _bombVelocity = Offset(_bombVelocity.dx, _bombVelocity.dy.abs());
    } else if (_bombPosition.dy >= maxY) {
      _bombPosition = Offset(_bombPosition.dx, maxY);
      _bombVelocity = Offset(_bombVelocity.dx, -_bombVelocity.dy.abs());
    }

    // 最終的なクランプ
    _bombPosition = Offset(
      _bombPosition.dx.clamp(0, maxX),
      _bombPosition.dy.clamp(0, maxY),
    );
  }

  // ★ 減速処理を改善（HTML版のstartDecelerationに準拠）
  void onBombTapped() {
    if (!_isBombMoving || _isBombDecelerating) return;

    // ★ 追加：タップ時にメッセージを非表示
    hideBombPlacementMessage();

    _isBombDecelerating = true;
    _lastBombUpdate = DateTime.now(); // タイミングをリセット
    notifyListeners();
  }

  // ★ 停止処理を改善
  void _stopBomb() {
    _isBombMoving = false;
    _isBombDecelerating = false;
    _bombAnimationTimer?.cancel();

    _isBombVisible = false;
    notifyListeners();

    _explosionCenter = Offset(
      _bombPosition.dx + _bombSize / 2,
      _bombPosition.dy + _bombSize / 2,
    );

    // ★ 修正: 当たり判定サイズを制限
    const maxCollisionSize = 100.0; // 当たり判定の最大サイズ
    final collisionSize = min(_bombSize, maxCollisionSize);

    // 当たり判定用のRectを中央寄せで作成
    final collisionRect = Rect.fromLTWH(
      _bombPosition.dx + (_bombSize - collisionSize) / 2,
      _bombPosition.dy + (_bombSize - collisionSize) / 2,
      collisionSize,
      collisionSize,
    );

    final enemyRect = _getActualEnemyRect();

    if (kDebugMode)
      debugPrint('==================================================');
    if (kDebugMode) debugPrint('[DAMAGE DEBUG] Bomb Display Size: $_bombSize');
    if (kDebugMode)
      debugPrint('[DAMAGE DEBUG] Bomb Collision Size: $collisionSize');
    if (kDebugMode)
      debugPrint(
        '[DAMAGE DEBUG] Bomb Position: (${_bombPosition.dx}, ${_bombPosition.dy})',
      );
    if (kDebugMode) debugPrint('[DAMAGE DEBUG] Collision Rect: $collisionRect');
    if (kDebugMode) debugPrint('[DAMAGE DEBUG] Enemy Rect: $enemyRect');

    final isOverlapping = _isRectOverlappingHTML(collisionRect, enemyRect);
    if (kDebugMode) debugPrint('[DAMAGE DEBUG] Is Overlapping: $isOverlapping');

    final adjustedDamage = _calculateDamageExactlyLikeHTML(
      collisionRect, // ← 制限されたサイズを使用
      enemyRect,
      _currentAttackPower,
    );

    if (kDebugMode)
      debugPrint('[DAMAGE DEBUG] Original Power: $_currentAttackPower');
    if (kDebugMode)
      debugPrint('[DAMAGE DEBUG] Adjusted Damage: $adjustedDamage');
    if (kDebugMode)
      debugPrint('==================================================');

    // 以下は既存のコードと同じ
    final currentEnemy = enemies[_currentEnemyIndex];
    final newHp = (currentEnemy.currentHp - adjustedDamage).clamp(
      0,
      currentEnemy.maxHp,
    );
    final isEnemyDefeated = newHp <= 0;

    showDamageLabel(
      adjustedDamage,
      Offset(
        collisionRect.left + collisionRect.width / 2,
        collisionRect.top + collisionRect.height / 2,
      ),
    );

    if (adjustedDamage > 0 && _onEnemyHpDecrease != null) {
      _onEnemyHpDecrease!();
    }

    currentEnemy.currentHp = newHp;
    notifyListeners();

    // 爆発音再生
    _playSFX('sounds/explosion.mp3');

    // ★ 追加：敵が倒された場合、爆発の瞬間に最終ボイスを再生
    if (isEnemyDefeated) {
      playEnemyLastVoice(_currentEnemyIndex);
      _isShowingDefeatExplosion = true;
      _defeatExplosionTargets = ['enemy', 'enemyHp'];
    } else if (adjustedDamage > 0 && !_isEnemyTurn) {
      // 倒されていない場合は負傷ボイス
      playEnemyHurtVoice(_currentEnemyIndex);
    }

    _isShowingExplosion = true;
    notifyListeners();

    Timer(const Duration(milliseconds: 1200), () {
      _isShowingExplosion = false;
      _isBombVisible = false;
      notifyListeners();

      Timer(const Duration(milliseconds: 240), () {
        if (isEnemyDefeated) {
          _executeEnemyDefeat();
        } else {
          _executeAttackWithoutHpChange(adjustedDamage);
        }
      });
    });
  }

  // ★ 新規追加: 敵の実際の矩形を取得するメソッド
  Rect _getActualEnemyRect() {
    final RenderBox? renderBox =
        _enemySpriteKey?.currentContext?.findRenderObject() as RenderBox?;

    if (renderBox != null && renderBox.hasSize && renderBox.attached) {
      try {
        // ★ 修正：Transform後の実際の位置を取得
        final Matrix4 transform = renderBox.getTransformTo(null);

        // 4つの角の座標を変換して実際の矩形を計算
        final topLeft = MatrixUtils.transformPoint(transform, Offset.zero);
        final bottomRight = MatrixUtils.transformPoint(
          transform,
          Offset(renderBox.size.width, renderBox.size.height),
        );

        final rect = Rect.fromPoints(topLeft, bottomRight);

        // 妥当性チェック
        if (rect.left < -1000 ||
            rect.top < -1000 ||
            rect.left > _screenSize.width * 2 ||
            rect.top > _screenSize.height * 2 ||
            rect.width > _screenSize.width * 3 ||
            rect.height > _screenSize.height * 3) {
          if (kDebugMode)
            debugPrint('[EnemyRect] ⚠️ Invalid transformed rect: $rect');
          if (kDebugMode)
            debugPrint('[EnemyRect] Transform matrix: $transform');
          return _calculateCorrectFallbackEnemyRect();
        }

        if (kDebugMode)
          debugPrint('[EnemyRect] ✅ Valid transformed rect: $rect');
        return rect;
      } catch (e, stackTrace) {
        if (kDebugMode) debugPrint('[EnemyRect] ❌ Error: $e');
        if (kDebugMode) debugPrint('[EnemyRect] StackTrace: $stackTrace');
        return _calculateCorrectFallbackEnemyRect();
      }
    }

    if (kDebugMode) debugPrint('[EnemyRect] ⚠️ No valid RenderBox');
    return _calculateCorrectFallbackEnemyRect();
  }

  // ★ 新規追加：正確なフォールバック計算
  Rect _calculateCorrectFallbackEnemyRect() {
    double widthRatio;
    double heightRatio;

    if (_currentQuestIdIndex == 2) {
      widthRatio = 0.4;
      heightRatio = 0.48;
    } else {
      widthRatio = 0.4;
      heightRatio = 0.48;
    }

    final screenWidth = _screenSize.width;
    final screenHeight = _screenSize.height;

    final enemyWidth = screenWidth * widthRatio;
    final enemyHeight = screenHeight * heightRatio;

    // ★ 重要：Expanded領域を正確に計算
    final titleHeight = screenHeight * 0.05; // タイトル
    final playerHPHeight = 60.0; // プレイヤーHP
    final enemyInfoHeight = 100.0; // 敵情報
    final buttonAreaHeight = screenHeight * 0.02 + 80.0; // ボタンエリア

    // Expanded領域の実際の高さ
    final expandedTop = titleHeight + playerHPHeight + enemyInfoHeight;
    final expandedHeight = screenHeight - expandedTop - buttonAreaHeight;

    // Expanded領域の中央に敵を配置
    final enemyLeft = (screenWidth - enemyWidth) / 2;
    final enemyTop = expandedTop + (expandedHeight - enemyHeight) / 2;

    final rect = Rect.fromLTWH(enemyLeft, enemyTop, enemyWidth, enemyHeight);

    if (kDebugMode) debugPrint('[EnemyRect] 📐 Fallback calculation:');
    if (kDebugMode) debugPrint('  - Screen: ${screenWidth}x$screenHeight');
    if (kDebugMode)
      debugPrint('  - Expanded top: $expandedTop, height: $expandedHeight');
    if (kDebugMode) debugPrint('  - Enemy rect: $rect');

    return rect;
  }

  // ★ 新規追加：敵撃破後の処理（HPは既に0になっている）
  Future<void> _executeEnemyDefeat() async {
    _isShowingDefeatExplosion = true;
    _defeatExplosionTargets = ['enemy', 'enemyHp'];
    _isAttackBarVisible = false;

    await Future.delayed(const Duration(milliseconds: 1100));

    _isShowingDefeatExplosion = false;
    notifyListeners();

    // ★ 共通処理を呼ぶ
    await _proceedToNextEnemyOrClear();
  }

  // ★ 新規追加：HP減少なしで攻撃処理を実行
  Future<void> _executeAttackWithoutHpChange(int attackPower) async {
    if (attackPower == 0) {
      _isAttackBarVisible = false;
      notifyListeners();

      if (_isEnemyTurn) {
        _endEnemyTurn();
      } else {
        _startEnemyTurn();
      }
      return;
    }

    if (_isEnemyTurn) {
      final oldHP = _playerHP;
      _playerHP -= attackPower;
      await _savePlayerHP();

      if (_playerHP < oldHP && _onPlayerHpDecrease != null) {
        _onPlayerHpDecrease!();
      }

      _isAttackBarVisible = false;
      notifyListeners();

      if (_playerHP <= 0) {
        await _gameOver();
      } else {
        _endEnemyTurn();
      }
    } else {
      // プレイヤーのターン
      if (enemies[_currentEnemyIndex].currentHp <= 0) {
        await _defeatEnemy();
      } else {
        // ★ 削除：音声は既に _stopBomb() で再生済み
        // playEnemyHurtVoice(_currentEnemyIndex);
        _isAttackBarVisible = false;
        notifyListeners();
        _startEnemyTurn();
      }
    }
  }

  // 🔥 HTML版と完全に同じダメージ計算ロジック
  int _calculateDamageExactlyLikeHTML(
    Rect bombRect,
    Rect enemyRect,
    int originalAttackPower,
  ) {
    // 🔥 スケールされた爆炎サイズを取得
    final explosionSizes = getScaledExplosionSizes();
    final innerRadius = explosionSizes['inner']!;
    final midRadius = explosionSizes['mid']!;
    final outerRadius = explosionSizes['outer']!;

    // 🔥 減衰量もスケールに応じて調整（HTML版と同じ）
    final scale = explosionSizes['scale']!;
    final ringReductions = {
      'inner': (40 * scale).round(),
      'mid': (80 * scale).round(),
      'outer': (120 * scale).round(),
    };

    final cmInPx = explosionSizes['cmInPx']!; // ★ これが使われる
    final attenuationStep = explosionSizes['attenuationStep']!; // ★ これも使われる

    int adjustedPower = originalAttackPower;
    double distPx = 0;

    // 爆弾の中心座標を計算（HTML版と同じ）
    final bombCX = bombRect.left + bombRect.width / 2;
    final bombCY = bombRect.top + bombRect.height / 2;

    // 矩形の重複判定（HTML版と同じロジック）
    final isOverlapping = _isRectOverlappingHTML(bombRect, enemyRect);

    if (isOverlapping) {
      // 重なっている場合はダメージ減衰なし
      adjustedPower = originalAttackPower;
      distPx = 0;
      if (kDebugMode)
        debugPrint(
          '[DAMAGE] Overlapping: no attenuation, damage=$adjustedPower',
        );
    } else {
      // 距離を計算（HTML版と同じ）
      distPx = _distanceFromPointToRectHTML(bombCX, bombCY, enemyRect);

      // 距離に応じてダメージを減衰（HTML版と完全に同じロジック）
      if (distPx <= innerRadius) {
        adjustedPower = max(0, adjustedPower - ringReductions['inner']!);
        if (kDebugMode)
          debugPrint(
            '[DAMAGE] Inner ring: distance=$distPx, reduction=${ringReductions['inner']}, final=$adjustedPower',
          );
      } else if (distPx <= midRadius) {
        adjustedPower = max(0, adjustedPower - ringReductions['mid']!);
        if (kDebugMode)
          debugPrint(
            '[DAMAGE] Mid ring: distance=$distPx, reduction=${ringReductions['mid']}, final=$adjustedPower',
          );
      } else if (distPx <= outerRadius) {
        adjustedPower = max(0, adjustedPower - ringReductions['outer']!);
        if (kDebugMode)
          debugPrint(
            '[DAMAGE] Outer ring: distance=$distPx, reduction=${ringReductions['outer']}, final=$adjustedPower',
          );
      } else {
        // 🔥 ここがHTML版と完全一致する重要な部分
        final steps = (distPx / cmInPx).floor();
        final reduction = (steps * attenuationStep).round();
        adjustedPower = max(0, adjustedPower - reduction);
        if (kDebugMode)
          debugPrint(
            '[DAMAGE] Beyond rings: distance=$distPx, steps=$steps, reduction=$reduction, final=$adjustedPower',
          );
      }
    }

    if (kDebugMode)
      debugPrint(
        '[DAMAGE] Final calculation: original=$originalAttackPower, isOverlapping=$isOverlapping, distance=$distPx, scale=$scale, adjusted=$adjustedPower',
      );

    return adjustedPower;
  }

  bool _isRectOverlappingHTML(Rect rect1, Rect rect2) {
    return !(rect1.right < rect2.left ||
        rect1.left > rect2.right ||
        rect1.bottom < rect2.top ||
        rect1.top > rect2.bottom);
  }

  double _distanceFromPointToRectHTML(double px, double py, Rect rect) {
    final cx = max(rect.left, min(px, rect.right));
    final cy = max(rect.top, min(py, rect.bottom));
    return sqrt(pow(px - cx, 2) + pow(py - cy, 2));
  }

  int get flashingLabelIndex => _flashingLabelIndex;

  // インジケーターの定期更新を開始
  void startIndicatorMovement(double containerWidth, double indicatorWidth) {
    // ★ 修正：既存のタイマーがあればキャンセルしてから新規作成
    _indicatorTimer?.cancel();
    _indicatorTimer = null;

    _currentSpeed = _getIndicatorSpeed();
    _isDecelerating = false;
    _indicatorTimer = Timer.periodic(
      const Duration(milliseconds: 16),
      (_) => _updateIndicatorPosition(containerWidth, indicatorWidth),
    );
  }

  // 位置更新（HTML版のintervalId内の処理）
  void _updateIndicatorPosition(double containerWidth, double indicatorWidth) {
    if (_isDecelerating) return; // 減速中は通常移動しない

    // ★ 修正：固定値ではなくクエストIDに応じた速度を使用
    final speed = _getIndicatorSpeed();

    _indicatorPosition += _indicatorDirection * speed;

    final maxPosition = containerWidth - indicatorWidth;

    // 端で反転
    if (_indicatorPosition >= maxPosition) {
      _indicatorPosition = maxPosition;
      _indicatorDirection = -1;
    } else if (_indicatorPosition <= 0) {
      _indicatorPosition = 0;
      _indicatorDirection = 1;
    }

    notifyListeners();
  }

  // ストップボタン押下時（減速開始）
  void stopIndicator(double containerWidth, double indicatorWidth) {
    if (!_isIndicatorMoving || _isDecelerating) return;

    // ★ ここでボタンを無効化（減速開始時点）
    _areButtonsDisabled = true;

    _isIndicatorMoving = false;
    _isDecelerating = true;

    // 通常移動のTimerを停止
    _indicatorTimer?.cancel();
    _indicatorTimer = null;

    // 減速処理を開始
    _startDeceleration(containerWidth, indicatorWidth);

    notifyListeners();
  }

  /// クエストIDに応じたインジケーター速度を取得
  double _getIndicatorSpeed() {
    switch (_currentQuestIdIndex) {
      case 1: // わがままボディーモード
        return 6.0;
      case 2: // ノーマルモード
        return 8.5; // 約1.4倍速
      case 3: // 細マッチョモード
        return 10.0;
      case 4: // マッチョモード
        return 11.5;
      case 5: // ボディービルモード
        return 13.0;
      case 6: // 世紀末モード
        return 15.0;
      default:
        return 6.0;
    }
  }

  /// クエストIDに応じた爆弾の基本速度を取得
  double _getBombBaseSpeed() {
    switch (_currentQuestIdIndex) {
      case 1: // わがままボディーモード
        return 400.0;
      case 2: // ノーマルモード
        return 550.0; // 約1.4倍速
      case 3: // 細マッチョモード
        return 700.0;
      case 4: // マッチョモード
        return 850.0;
      case 5: // ボディービルモード
        return 1000.0;
      case 6: // 世紀末モード
        return 1200.0;
      default:
        return 400.0;
    }
  }

  // 減速処理（HTML版のstartDeceleration）
  void _startDeceleration(double containerWidth, double indicatorWidth) {
    const minSpeed = 0.2; // 停止判定の最小速度
    const speedDecay = 0.95; // 速度減衰率

    _decelerationTimer = Timer.periodic(const Duration(milliseconds: 16), (_) {
      // 位置更新
      _indicatorPosition += _indicatorDirection * _currentSpeed;

      final maxPosition = containerWidth - indicatorWidth;

      // 端でバウンド
      if (_indicatorPosition > maxPosition) {
        _indicatorPosition = maxPosition;
        _currentSpeed *= -1;
      }
      if (_indicatorPosition < 0) {
        _indicatorPosition = 0;
        _currentSpeed *= -1;
      }

      // 速度を減衰
      _currentSpeed *= speedDecay;

      notifyListeners();

      // 停止判定
      if (_currentSpeed.abs() <= minSpeed) {
        _stopDeceleration(containerWidth, indicatorWidth);
      }
    });
  }

  /// ★ Firestoreからクエスト状態を復元
  Future<void> _loadQuestStateFromFirestore() async {
    if (_currentUserId == null) return;

    try {
      final doc = await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(_currentUserId).get();

      if (!doc.exists) return;

      final data = doc.data();
      final questStateKey = 'quest${_currentQuestIdIndex}State';
      final questState = data?[questStateKey] as Map<String, dynamic>?;

      if (questState == null) return;

      // SharedPreferencesに値がない場合のみFirestoreから復元
      final prefs = await SharedPreferences.getInstance();

      if (!prefs.containsKey(
        'currentEnemyIndex_${_currentUserId}_quest$_currentQuestIdIndex',
      )) {
        _currentEnemyIndex = questState['currentEnemyIndex'] ?? 0;
      }

      if (!prefs.containsKey(
        'questPlayerHP_${_currentUserId}_quest$_currentQuestIdIndex',
      )) {
        _playerHP = (questState['playerHP'] as num?)?.toDouble() ?? 0.0;
      }

      final enemyHPs = questState['enemyHPs'] as List?;
      if (enemyHPs != null) {
        for (int i = 0; i < min(enemies.length, enemyHPs.length); i++) {
          if (!prefs.containsKey(
            'enemyHp_${_currentUserId}_quest${_currentQuestIdIndex}_$i',
          )) {
            enemies[i].currentHp = enemyHPs[i];
          }
        }
      }

      if (kDebugMode)
        debugPrint('[Firestore] Loaded quest $_currentQuestIdIndex state');
    } catch (e) {
      if (kDebugMode) debugPrint('[Firestore] Error loading quest state: $e');
    }
  }

  // 減速完了・停止処理（面積ベース）
  void _stopDeceleration(double containerWidth, double indicatorWidth) {
    _decelerationTimer?.cancel();
    _decelerationTimer = null;
    _isDecelerating = false;

    // インジケーターの左端と右端の位置
    final indicatorLeft = _indicatorPosition;
    final indicatorRight = _indicatorPosition + indicatorWidth;

    // 各セグメントとの重なり面積を計算
    final segmentWidth = containerWidth / _shuffledNumbers.length;
    double maxOverlapArea = 0.0;
    int selectedIndex = 0;

    for (int i = 0; i < _shuffledNumbers.length; i++) {
      // このセグメントの左端と右端
      final segmentLeft = i * segmentWidth;
      final segmentRight = (i + 1) * segmentWidth;

      // 重なり部分を計算
      final overlapArea = _calculateOverlapArea(
        segmentLeft,
        segmentRight,
        indicatorLeft,
        indicatorRight,
      );

      // 最大面積を更新
      if (overlapArea > maxOverlapArea) {
        maxOverlapArea = overlapArea;
        selectedIndex = i;
      }
    }

    _flashingLabelIndex = selectedIndex;
    notifyListeners();

    // 数字を光らせる
    _flashLabel(selectedIndex);
  }

  // 重なり面積を計算するヘルパーメソッド
  double _calculateOverlapArea(
    double segmentLeft,
    double segmentRight,
    double indicatorLeft,
    double indicatorRight,
  ) {
    // 重なり部分の左端（大きい方）
    final overlapLeft = segmentLeft > indicatorLeft
        ? segmentLeft
        : indicatorLeft;

    // 重なり部分の右端（小さい方）
    final overlapRight = segmentRight < indicatorRight
        ? segmentRight
        : indicatorRight;

    // 重なりがある場合は面積（幅）を返す
    if (overlapLeft < overlapRight) {
      return overlapRight - overlapLeft;
    }

    // 重なりがない場合は0
    return 0.0;
  }

  // 数字を光らせる（HTML版のflashClosestLabel）
  void _flashLabel(int index) {
    final attackPower = _shuffledNumbers[index];

    if (attackPower == 0) {
      if (_isEnemyTurn) {
        // 敵のターンでは通常の音を再生
        _playSFX('sounds/numberLabelSound.mp3');
      } else {
        // プレイヤーターンでは別の音を再生
        _playSFX('sounds/numberLabelSound2.mp3');
      }
    } else {
      _playSFX('sounds/numberLabelSound.mp3');
    }
    // 点滅アニメーションを開始
    _startFlashAnimation();

    // HTML版と同じ1000ms（1秒）後に停止
    Timer(const Duration(milliseconds: 1000), () {
      _stopFlashAnimation();
      _flashingLabelIndex = -1;
      _isAttackBarVisible = false;
      notifyListeners();

      if (_isEnemyTurn) {
        _showAttackPowerDisplay(attackPower);
      } else {
        if (attackPower > 0) {
          _startBombAnimation(attackPower, _screenSize);
        } else {
          _executeAttack(attackPower);
        }
      }
    });
  }

  // ★ 追加：点滅アニメーション開始
  void _startFlashAnimation() {
    _flashTimer?.cancel();
    _flashIntensity = 0.0;

    // HTML版と同じ周波数で点滅
    _flashTimer = Timer.periodic(const Duration(milliseconds: 50), (timer) {
      // HTML版: sin(timer.tick * 0.5)
      // これにより約2秒で1周期（0.5ラジアン/tick × 50ms/tick）
      _flashIntensity = (sin(timer.tick * 0.5) + 1) / 2;
      notifyListeners();
    });
  }

  // ★ 追加：点滅アニメーション停止
  void _stopFlashAnimation() {
    _flashTimer?.cancel();
    _flashTimer = null;
    _flashIntensity = 0.0;
    notifyListeners();
  }

  // 攻撃力表示を開始
  void _showAttackPowerDisplay(int attackPower) {
    if (attackPower == 0) {
      _executeAttack(0);
      return;
    }

    // ★ 修正：playEnemyAttackVoiceメソッドを使用
    if (_isEnemyTurn) {
      playEnemyAttackVoice(_currentEnemyIndex); // ✅ これで正しいパスが使われる
    }

    _attackPowerDisplayValue = attackPower;
    _isShowingAttackPowerDisplay = true;
    notifyListeners();
  }

  // 攻撃力表示完了後の処理
  void onAttackPowerDisplayComplete() {
    _isShowingAttackPowerDisplay = false;
    notifyListeners();

    // HPを減らす
    _executeAttack(_attackPowerDisplayValue);
  }

  // playSFXメソッドを追加（外部から呼べるように）
  Future<void> playSFX(String soundPath, {double volume = 1.0}) async {
    await _playSFX(soundPath, volume: volume);
  }

  // セッターメソッドを追加
  void setShowingAttackMessage(bool value) {
    _isShowingAttackMessage = value;
    notifyListeners();
  }

  // ★ セッターメソッドを追加
  void setAttackMessageController(AnimationController controller) {
    _attackMessageController = controller;
  }

  // 攻撃開始処理を修正
  Future<void> startAttack() async {
    if (_isEnemyTurn || _playerHP <= 0 || _isShowingAttackMessage) {
      return;
    }

    // ★ 追加：攻撃開始時にボタンを無効化
    _areButtonsDisabled = true;

    _isShowingAttackMessage = true;
    _isAttackBarVisible = false;
    notifyListeners();

    _attackMessageController?.reset();
    _attackMessageController?.forward();

    final completer = Completer<void>();

    _attackMessageTimer = Timer(const Duration(milliseconds: 4000), () {
      if (!completer.isCompleted) {
        completer.complete();
      }
    });

    await completer.future;
    _proceedToAttackBar();
  }

  void skipAttackMessage() {
    if (_attackMessageTimer?.isActive ?? false) {
      _attackMessageTimer?.cancel();
      _attackMessageController?.stop(); // ★ nullチェック追加
      _proceedToAttackBar();
    }
  }

  void _proceedToAttackBar() {
    _isShowingAttackMessage = false;
    _generateShuffledNumbers();
    _isAttackBarVisible = true;
    _isIndicatorMoving = true;
    _indicatorPosition = 0.0;
    _indicatorDirection = 1;
    _saveShuffledNumbers();

    _areButtonsDisabled = false;

    // ★ 修正：保持している実際の寸法を使用
    startIndicatorMovement(_actualContainerWidth, _actualIndicatorWidth);

    notifyListeners();
  }

  // 数字のシャッフル生成
  void _generateShuffledNumbers() {
    final numbers = List.generate(11, (i) => i * 10);
    numbers.shuffle();
    _shuffledNumbers = numbers;
  }

  // シャッフル済み数字の保存
  Future<void> _saveShuffledNumbers() async {
    final prefs = await SharedPreferences.getInstance();
    final key = 'shuffledNumbers_enemy_$_currentEnemyIndex';
    final payload = {
      'arr': _shuffledNumbers,
      'ts': DateTime.now().millisecondsSinceEpoch,
      'enemyIndex': _currentEnemyIndex,
    };
    await prefs.setString(key, jsonEncode(payload));
    await prefs.setBool('shuffledLocked_enemy_$_currentEnemyIndex', true);
  }

  @override
  void dispose() {
    _isDisposed = true;
    _bombPlacementMessageTimer?.cancel();
    _userDataSubscription?.cancel();
    _flashTimer?.cancel();
    _enemyTurnMessageTimer?.cancel();
    _bombAnimationTimer?.cancel();
    _indicatorTimer?.cancel();
    _decelerationTimer?.cancel();
    _attackMessageTimer?.cancel();
    _audioPlayer.dispose();
    _bgmPlayer.dispose();
    super.dispose();
  }

  // 敵登場済みフラグ（questId_enemyIdで管理）
  final Set<String> _enemyEntranceCompleted = {};

  // 敵登場済みかチェック
  bool isEnemyEntranceCompleted(int enemyIndex) {
    final key = '${currentQuestId}_enemy_$enemyIndex';
    return _enemyEntranceCompleted.contains(key);
  }

  // 敵登場を記録
  void markEnemyEntranceCompleted(int enemyIndex) {
    final key = '${currentQuestId}_enemy_$enemyIndex';
    _enemyEntranceCompleted.add(key);
    // SharedPreferencesに保存
    _saveEntranceState();
  }

  // 登場状態をクリア（クエストクリア時など）
  void clearAllEnemyEntrances() {
    _enemyEntranceCompleted.clear();
    _saveEntranceState();
  }

  Future<void> _saveEntranceState() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      // ← await を追加
      'enemy_entrance_$currentQuestId',
      _enemyEntranceCompleted.toList(),
    );
    if (kDebugMode)
      debugPrint(
        '[Entrance] Saved entrance state for $currentQuestId: $_enemyEntranceCompleted',
      );
  }

  Future<void> _loadEntranceState() async {
    final prefs = await SharedPreferences.getInstance();
    final key = 'enemy_entrance_$currentQuestId';
    final saved = prefs.getStringList(key);

    if (kDebugMode)
      debugPrint('[Entrance] Loading entrance state with key: $key');
    if (kDebugMode) debugPrint('[Entrance] Loaded data: $saved');

    if (saved != null) {
      _enemyEntranceCompleted.addAll(saved);
      if (kDebugMode)
        debugPrint(
          '[Entrance] Entrance state loaded: $_enemyEntranceCompleted',
        );
    } else {
      if (kDebugMode) debugPrint('[Entrance] No saved entrance state found');
    }
  }

  // 攻撃バー関連
  double _indicatorPosition = 0.0;
  int _indicatorDirection = 1;
  List<int> _shuffledNumbers = [];
  bool _isIndicatorMoving = false;

  // オーディオプレイヤー
  final AudioPlayer _audioPlayer = AudioPlayer();
  final AudioPlayer _bgmPlayer = AudioPlayer();

  // Getters
  Enemy get currentEnemy => enemies[_currentEnemyIndex];
  int get currentEnemyIndex => _currentEnemyIndex;
  double get playerHP => _playerHP;
  bool get isEnemyTurn => _isEnemyTurn;
  bool get isAttackBarVisible => _isAttackBarVisible;
  bool get isQuestCompleted => _isQuestCompleted;
  double get indicatorPosition => _indicatorPosition;
  List<int> get shuffledNumbers => _shuffledNumbers;
  bool get isIndicatorMoving => _isIndicatorMoving;

  bool _isShowingDefeatExplosion = false;
  List<String> _defeatExplosionTargets = [];

  bool get isShowingDefeatExplosion => _isShowingDefeatExplosion;
  List<String> get defeatExplosionTargets => _defeatExplosionTargets;

  // ★ 追加：SharedPreferencesからスタンプ状態を読み込む
  Future<void> _loadPersistentStamps() async {
    if (_currentUserId == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      final stampList = prefs.getStringList('questStamps_$_currentUserId');

      if (stampList != null) {
        _questsWithStamp.clear();
        _questsWithStamp.addAll(stampList.map((id) => int.parse(id)));
        if (kDebugMode) debugPrint('[Stamp] Loaded stamps: $_questsWithStamp');
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[Stamp] Load failed: $e');
    }
  }

  // 初期化時にユーザーIDを保存
  Future<void> initialize(String uid) async {
    _currentUserId = uid;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('lastPlayedQuestId_$uid', _currentQuestIdIndex);

    // ★ Firestoreから状態を復元（オプション）
    await _loadQuestStateFromFirestore();

    // ★ 累計カロリーはFirestoreから取得（全クエスト共通）
    final doc = await FirebaseFirestore.instanceFor(
      app: Firebase.app('app'),
    ).collection('users').doc(uid).get();

    if (doc.exists) {
      final data = doc.data();
      _totalCalories = (data?['totalCalories'] as num?)?.toDouble() ?? 0.0;
    }

    _skipAutoRecovery = prefs.getBool('skipAutoRecovery_$uid') ?? false;

    await _loadBombMessageFlag();
    await _loadPersistentStamps();
    await _loadGameState(uid); // ★ このメソッド内でクエストごとのHPとインデックスを読み込む

    // ★★★ 修正: HP設定とフラグの初期化 ★★★
    if (_skipAutoRecovery) {
      final savedRemainingCalories = prefs.getDouble('gameOverNegativeHP_$uid');

      if (savedRemainingCalories != null && savedRemainingCalories > 0) {
        _playerHP = -savedRemainingCalories;
        _isInitialHPSet = true;
        await _savePlayerHP();
        debugPrint('[Initialize] HPを設定: $_playerHP');
      }
    } else if (_playerHP == 0.0 && _totalCalories > 0.0) {
      // 既存のトレーニングデータがある場合
      _playerHP = _totalCalories;
      _isInitialHPSet = true;
      await _savePlayerHP();
    } else if (_playerHP != 0.0) {
      // 既にHPが設定されている場合
      _isInitialHPSet = true;
    } else {
      // ★★★ 追加: 完全な初回ログイン時もフラグを立てる ★★★
      _isInitialHPSet = true;
      debugPrint('[Initialize] 初回ログイン - 初期化フラグを設定');
    }

    // ストリームは最後に開始
    _startUserDataStream(uid);

    // 以下は変更なし
    final needsReset =
        prefs.getBool('questNeedsReset_${uid}_quest$_currentQuestIdIndex') ??
        false;
    if (needsReset) {
      await resetQuestCompletely();
      await prefs.remove('questNeedsReset_${uid}_quest$_currentQuestIdIndex');
    }

    await _saveCurrentEnemy();
    await _loadEntranceState();

    if (_playerHP > 0) {
      await _startBGM();
    }

    notifyListeners();
  }

  // ★ 新規追加：フラグを読み込むメソッド
  Future<void> _loadBombMessageFlag() async {
    if (_currentUserId == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      final key =
          'bombMessageShown_${_currentUserId}_quest$_currentQuestIdIndex';
      _hasBombMessageBeenShown = prefs.getBool(key) ?? false;
      if (kDebugMode)
        debugPrint('[BombMessage] Loaded flag: $_hasBombMessageBeenShown');
    } catch (e) {
      if (kDebugMode) debugPrint('[BombMessage] Load flag error: $e');
    }
  }

  // ★ 新規追加：フラグを保存するメソッド
  Future<void> _saveBombMessageFlag() async {
    if (_currentUserId == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      final key =
          'bombMessageShown_${_currentUserId}_quest$_currentQuestIdIndex';
      await prefs.setBool(key, true);
      if (kDebugMode) debugPrint('[BombMessage] Saved flag: true');
    } catch (e) {
      if (kDebugMode) debugPrint('[BombMessage] Save flag error: $e');
    }
  }

  // ★ 追加：dispose済みかどうかを管理するフラグ
  bool _isDisposed = false;

  // ★ 追加：リアルタイム監視
  void _startUserDataStream(String uid) {
    _userDataSubscription?.cancel();

    _userDataSubscription =
        FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(uid).snapshots().listen((doc) async {
          if (!doc.exists || _isDisposed) return;

          final data = doc.data();
          final newTotalCalories =
              (data?['totalCalories'] as num?)?.toDouble() ?? 0.0;

          // ★★★ 追加: 初回でカロリーが検出された場合の処理 ★★★
          if (!_isInitialHPSet && newTotalCalories > 0) {
            debugPrint('[HP Stream] ========================================');
            debugPrint('[HP Stream] 初回カロリー検出: $newTotalCalories kcal');

            _isInitialHPSet = true;
            _totalCalories = newTotalCalories;

            if (_playerHP == 0.0) {
              _playerHP = newTotalCalories;
              await _savePlayerHP();

              if (_onPlayerHpDecrease != null) {
                _onPlayerHpDecrease!();
              }

              notifyListeners();
              debugPrint('[HP Stream] 初回HP設定完了: $_playerHP');
            }

            debugPrint('[HP Stream] ========================================');
            return;
          }

          // ★★★ 既存のコード: 初期化未完了チェック ★★★
          if (!_isInitialHPSet) {
            debugPrint('[HP Stream] 初期化未完了のためスキップ');
            return;
          }

          // 保存中の待機処理（既存のコード）
          int waitCount = 0;
          while (_isSavingHP && waitCount < 10) {
            await Future.delayed(const Duration(milliseconds: 50));
            waitCount++;
          }

          final oldTotalCalories = _totalCalories;
          final caloriesDiff = newTotalCalories - oldTotalCalories;

          // 微小な差分は無視
          if (caloriesDiff.abs() < 0.01) {
            debugPrint('[HP Stream] 差分が微小($caloriesDiff)のためスキップ');
            return;
          }

          debugPrint('[HP Stream] ========================================');
          debugPrint(
            '[HP Stream] カロリー変化検出: ${caloriesDiff > 0 ? '+' : ''}$caloriesDiff kcal',
          );
          debugPrint(
            '[HP Stream] 旧total: $oldTotalCalories, 新total: $newTotalCalories',
          );
          debugPrint(
            '[HP Stream] 現在HP: $_playerHP, skipAutoRecovery: $_skipAutoRecovery',
          );

          // HP < 0の場合の処理
          if (_skipAutoRecovery && _playerHP < 0) {
            if (caloriesDiff > 0) {
              debugPrint('[HP Stream] マイナスHP回復処理: +$caloriesDiff');

              _totalCalories = newTotalCalories;
              await recoverPlayerHP(caloriesDiff);
            } else if (caloriesDiff < 0) {
              // ★★★ 修正：カロリー減少 = 必要カロリー増加 ★★★
              debugPrint('[HP Stream] マイナスHP時のカロリー減少: ${caloriesDiff.abs()}');

              final currentRemaining = _playerHP.abs();
              final newRemaining = currentRemaining + caloriesDiff.abs();
              _playerHP = -newRemaining;
              _totalCalories = newTotalCalories;

              // gameOverNegativeHPも更新
              if (_currentUserId != null) {
                final prefs = await SharedPreferences.getInstance();
                await prefs.setDouble(
                  'gameOverNegativeHP_$_currentUserId',
                  newRemaining,
                );
                debugPrint('[HP Stream] 新しい必要カロリー: $newRemaining');
              }

              await _savePlayerHP();

              if (_onPlayerHpDecrease != null) {
                _onPlayerHpDecrease!();
              }

              notifyListeners();
            }

            debugPrint('[HP Stream] 処理後HP: $_playerHP');
            debugPrint('[HP Stream] ========================================');
            return;
          }
          // 通常のHP増減処理
          if (caloriesDiff != 0) {
            debugPrint(
              '[HP Stream] 通常HP処理: ${caloriesDiff > 0 ? '+' : ''}$caloriesDiff',
            );
            _playerHP += caloriesDiff;
            _totalCalories = newTotalCalories;

            await _savePlayerHP();

            if (_onPlayerHpDecrease != null) {
              _onPlayerHpDecrease!();
            }

            notifyListeners();
          }

          debugPrint('[HP Stream] ========================================');
        });
  }

  // ★新規追加：skipAutoRecoveryフラグをクリアするメソッド
  Future<void> _clearSkipAutoRecoveryFlag() async {
    if (_currentUserId == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('skipAutoRecovery_$_currentUserId');
      if (kDebugMode) debugPrint('[HP Recovery] skipAutoRecoveryフラグをクリアしました');
    } catch (e) {
      if (kDebugMode) debugPrint('[HP Recovery] フラグクリアエラー: $e');
    }
  }

  bool _isSavingHP = false;

  // ★ 新規追加：HPを保存するメソッド
  Future<void> _savePlayerHP() async {
    if (_currentUserId == null) return;

    if (_isSavingHP) {
      debugPrint('[HP Save] ⚠️ Already saving, waiting...');
      int waitCount = 0;
      while (_isSavingHP && waitCount < 10) {
        await Future.delayed(const Duration(milliseconds: 50));
        waitCount++;
      }
    }

    _isSavingHP = true;

    try {
      final prefs = await SharedPreferences.getInstance();
      // ★ questIdを含めたキーで保存
      await prefs.setDouble(
        'questPlayerHP_${_currentUserId}_quest$_currentQuestIdIndex',
        _playerHP,
      );
      debugPrint(
        '[HP Save] ✅ Saved HP: $_playerHP for quest $_currentQuestIdIndex',
      );
    } catch (e) {
      debugPrint('[HP Save] ❌ Error saving HP: $e');
    } finally {
      _isSavingHP = false;
    }
  }

  // プレイヤーHPを読み込み（クエストごと）
  Future<double?> _loadPlayerHP() async {
    if (_currentUserId == null) return null;

    try {
      final prefs = await SharedPreferences.getInstance();
      // ★ questIdを含めたキーから読み込み
      final savedHP = prefs.getDouble(
        'questPlayerHP_${_currentUserId}_quest$_currentQuestIdIndex',
      );
      debugPrint(
        '[HP Load] Loaded HP: $savedHP for quest $_currentQuestIdIndex',
      );
      return savedHP;
    } catch (e) {
      debugPrint('[HP Load] Error loading HP: $e');
      return null;
    }
  }

  // Firestoreにクエスト状態を保存
  Future<void> _saveQuestStateToFirestore() async {
    if (_currentUserId == null) return;

    try {
      final questStateKey = 'quest${_currentQuestIdIndex}State';

      final questState = {
        'currentEnemyIndex': _currentEnemyIndex,
        'playerHP': _playerHP,
        'enemyHPs': enemies.map((e) => e.currentHp).toList(),
        'lastUpdated': FieldValue.serverTimestamp(),
      };

      await FirebaseFirestore.instanceFor(app: Firebase.app('app'))
          .collection('users')
          .doc(_currentUserId)
          .update({questStateKey: questState});

      if (kDebugMode)
        debugPrint('[Firestore] Saved quest $_currentQuestIdIndex state');
    } catch (e) {
      if (kDebugMode) debugPrint('[Firestore] Error saving quest state: $e');
    }
  }

  // ゲーム状態の読み込み
  Future<void> _loadGameState(String uid) async {
    final prefs = await SharedPreferences.getInstance();

    // ★ クエストごとの敵インデックスを読み込み
    final savedIndex = await _loadCurrentEnemyIndex();
    if (savedIndex != null) {
      _currentEnemyIndex = savedIndex;
      if (kDebugMode)
        debugPrint(
          '[Load] Loaded enemy index: $_currentEnemyIndex for quest $_currentQuestIdIndex',
        );
    } else {
      _currentEnemyIndex = 0;
      if (kDebugMode)
        debugPrint(
          '[Load] No saved enemy index for quest $_currentQuestIdIndex, using default: 0',
        );
    }

    // ★ クエストごとのプレイヤーHPを読み込み
    final savedHP = await _loadPlayerHP();

    if (savedHP != null) {
      _playerHP = savedHP;
      _isInitialHPSet = true;
      if (kDebugMode)
        debugPrint(
          '[Load] Loaded HP: $_playerHP for quest $_currentQuestIdIndex',
        );
    } else {
      // 累計カロリーから初期化（初回のみ）
      if (_totalCalories > 0) {
        _playerHP = _totalCalories;
        _isInitialHPSet = true;
        if (kDebugMode)
          debugPrint('[Load] Initialized HP from totalCalories: $_playerHP');
      } else {
        _playerHP = 0.0;
        _isInitialHPSet = false;
        if (kDebugMode)
          debugPrint(
            '[Load] No saved HP for quest $_currentQuestIdIndex, starting from 0',
          );
      }
    }

    // 安全なインデックスチェック
    if (_currentEnemyIndex >= enemies.length) {
      if (kDebugMode)
        debugPrint(
          '[Load] Invalid enemy index $_currentEnemyIndex, resetting to 0',
        );
      _currentEnemyIndex = 0;
    }

    // ★ クエストごとの全敵HPを読み込み
    await _loadAllEnemyHP();
  }

  // BGM再生
  Future<void> _startBGM() async {
    await _bgmPlayer.setReleaseMode(ReleaseMode.loop);
    await _bgmPlayer.setVolume(0.4);
    await _bgmPlayer.play(AssetSource('sounds/battleAreaSounds1.mp3'));
  }

  // 効果音再生
  Future<void> _playSFX(String soundPath, {double volume = 1.0}) async {
    await _audioPlayer.setVolume(volume);
    await _audioPlayer.play(AssetSource(soundPath));
  }

  // 攻撃バーを開始
  void startAttackBar() {
    if (_isEnemyTurn || _playerHP <= 0) return;

    // 数字をシャッフル
    _shuffledNumbers = List.generate(11, (i) => i * 10);
    _shuffledNumbers.shuffle();

    _isAttackBarVisible = true;
    _indicatorPosition = 0.0;
    _indicatorDirection = 1;
    _isIndicatorMoving = true;

    _playSFX('sounds/襲撃開始.mp3');
    notifyListeners();
  }

  // インジケーターの更新（毎フレーム呼ばれる）
  void updateIndicator(double containerWidth, double indicatorWidth) {
    if (!_isIndicatorMoving) return;

    const speed = 6.0;
    _indicatorPosition += _indicatorDirection * speed;

    final maxPosition = containerWidth - indicatorWidth;

    if (_indicatorPosition >= maxPosition) {
      _indicatorPosition = maxPosition;
      _indicatorDirection = -1;
    } else if (_indicatorPosition <= 0) {
      _indicatorPosition = 0;
      _indicatorDirection = 1;
    }

    notifyListeners();
  }

  // 攻撃バーを停止
  int stopAttackBar(double containerWidth) {
    _isIndicatorMoving = false;

    // 最も近い数字を取得
    final segmentWidth = containerWidth / _shuffledNumbers.length;
    final closestIndex = (_indicatorPosition / segmentWidth).round();
    final attackPower =
        _shuffledNumbers[closestIndex.clamp(0, _shuffledNumbers.length - 1)];

    _playSFX('sounds/numberLabelSound.mp3');

    // 攻撃処理
    Future.delayed(const Duration(milliseconds: 500), () {
      _executeAttack(attackPower);
    });

    return attackPower;
  }

  // 攻撃実行
  // ★ 修正：攻撃実行時にHPを保存
  Future<void> _executeAttack(int attackPower) async {
    if (attackPower == 0) {
      showFloatingZero();
      _isAttackBarVisible = false;
      notifyListeners();

      if (_isEnemyTurn) {
        _endEnemyTurn();
      } else {
        _startEnemyTurn();
      }
      return;
    }

    if (_isEnemyTurn) {
      // ★修正：HP更新を確実に完了させる
      final oldHP = _playerHP;
      _playerHP -= attackPower;

      // ★重要：先にnotifyしてUIに反映
      notifyListeners();

      // ★保存を待つ
      await _savePlayerHP();

      // ★少し待機してストリーム処理を安定させる
      await Future.delayed(const Duration(milliseconds: 50));

      if (_playerHP < oldHP && _onPlayerHpDecrease != null) {
        _onPlayerHpDecrease!();
      }

      _isAttackBarVisible = false;
      notifyListeners();

      if (_playerHP <= 0) {
        await _gameOver();
      } else {
        _endEnemyTurn();
      }
    } else {
      // プレイヤーのターン: 敵にダメージ
      final oldEnemyHP = enemies[_currentEnemyIndex].currentHp;
      enemies[_currentEnemyIndex].currentHp -= attackPower;

      if (enemies[_currentEnemyIndex].currentHp < oldEnemyHP &&
          _onEnemyHpDecrease != null) {
        _onEnemyHpDecrease!();
      }

      if (enemies[_currentEnemyIndex].currentHp <= 0) {
        await _defeatEnemy();
      } else {
        playEnemyHurtVoice(_currentEnemyIndex);
        _isAttackBarVisible = false;
        notifyListeners();
        _startEnemyTurn();
      }
    }
  }

  // クラスの先頭に追加
  static const Map<String, double> _volumeMultipliers = {
    'sounds/enemy0.mp3': 2.0,
    'sounds/lastEnemy0.mp3': 1.6,
    'sounds/lastEnemy1.mp3': 1.6,
    // ★ quest2の音声ファイルを追加（例：2.0倍の音量）
    'sounds/quest2_enemy6.mp3': 2.0,
    'sounds/quest2_enemy7.mp3': 3.0,
    'sounds/quest2_enemy8.mp3': 2.0,
    'sounds/quest2_enemy9.mp3': 3.0,
    'sounds/quest2_enemy10.mp3': 2.0,
    'sounds/quest2_enemy11.mp3': 2.0,

    'sounds/quest2_lastEnemy6.mp3': 2.0,
    'sounds/quest2_lastEnemy7.mp3': 2.0,
    'sounds/quest2_lastEnemy8.mp3': 2.0,
    'sounds/quest2_lastEnemy9.mp3': 2.0,
    'sounds/quest2_lastEnemy10.mp3': 2.0,
    'sounds/quest2_lastEnemy11.mp3': 2.0,

    'sounds/quest2_attackEnemy6.mp3': 2.0,
    'sounds/quest2_attackEnemy7.mp3': 2.0,
    'sounds/quest2_attackEnemy8.mp3': 3.0,
    'sounds/quest2_attackEnemy9.mp3': 2.0,
    'sounds/quest2_attackEnemy10.mp3': 2.0,
    'sounds/quest2_attackEnemy11.mp3': 2.0,

    // ★ quest3の音声ファイルを追加（例：2.0倍の音量）
    'sounds/quest3_enemy12.mp3': 2.0,
    'sounds/quest3_enemy13.mp3': 2.0,
    'sounds/quest3_enemy14.mp3': 2.0,
    'sounds/quest3_enemy15.mp3': 2.0,
    'sounds/quest3_enemy16.mp3': 2.0,
    'sounds/quest3_enemy17.mp3': 2.0,

    'sounds/quest3_lastEnemy12.mp3': 2.0,
    'sounds/quest3_lastEnemy13.mp3': 2.0,
    'sounds/quest3_lastEnemy14.mp3': 2.0,
    'sounds/quest3_lastEnemy15.mp3': 2.0,
    'sounds/quest3_lastEnemy16.mp3': 2.0,
    'sounds/quest3_lastEnemy17.mp3': 2.0,

    'sounds/quest3_attackEnemy12.mp3': 2.0,
    'sounds/quest3_attackEnemy13.mp3': 2.0,
    'sounds/quest3_attackEnemy14.mp3': 2.0,
    'sounds/quest3_attackEnemy15.mp3': 2.0,
    'sounds/quest3_attackEnemy16.mp3': 2.0,
    'sounds/quest3_attackEnemy17.mp3': 2.0,

    // ★ quest4の音声ファイルを追加（例：2.0倍の音量）
    'sounds/quest4_enemy18.mp3': 2.0,
    'sounds/quest4_enemy19.mp3': 2.0,
    'sounds/quest4_enemy20.mp3': 2.0,
    'sounds/quest4_enemy21.mp3': 2.0,
    'sounds/quest4_enemy22.mp3': 2.0,
    'sounds/quest4_enemy23.mp3': 3.0,

    'sounds/quest4_lastEnemy18.mp3': 2.0,
    'sounds/quest4_lastEnemy19.mp3': 2.0,
    'sounds/quest4_lastEnemy20.mp3': 2.0,
    'sounds/quest4_lastEnemy21.mp3': 2.0,
    'sounds/quest4_lastEnemy22.mp3': 2.0,
    'sounds/quest4_lastEnemy23.mp3': 2.0,

    'sounds/quest4_attackEnemy18.mp3': 2.0,
    'sounds/quest4_attackEnemy19.mp3': 2.0,
    'sounds/quest4_attackEnemy20.mp3': 2.0,
    'sounds/quest4_attackEnemy21.mp3': 2.0,
    'sounds/quest4_attackEnemy22.mp3': 2.0,
    'sounds/quest4_attackEnemy23.mp3': 2.0,

    // ★ quest5の音声ファイルを追加（例：2.0倍の音量）
    'sounds/quest5_enemy24.mp3': 2.0,
    'sounds/quest5_enemy25.mp3': 2.0,
    'sounds/quest5_enemy26.mp3': 2.0,
    'sounds/quest5_enemy27.mp3': 2.0,
    'sounds/quest5_enemy28.mp3': 3.0,
    'sounds/quest5_enemy29.mp3': 2.0,

    'sounds/quest5_lastEnemy24.mp3': 2.0,
    'sounds/quest5_lastEnemy25.mp3': 2.0,
    'sounds/quest5_lastEnemy26.mp3': 2.0,
    'sounds/quest5_lastEnemy27.mp3': 2.0,
    'sounds/quest5_lastEnemy28.mp3': 2.0,
    'sounds/quest5_lastEnemy29.mp3': 3.0,

    'sounds/quest5_attackEnemy24.mp3': 2.0,
    'sounds/quest5_attackEnemy25.mp3': 2.0,
    'sounds/quest5_attackEnemy26.mp3': 2.0,
    'sounds/quest5_attackEnemy27.mp3': 2.0,
    'sounds/quest5_attackEnemy28.mp3': 2.0,
    'sounds/quest5_attackEnemy29.mp3': 2.0,

    // ★ quest6の音声ファイルを追加（例：2.0倍の音量）
    'sounds/quest6_enemy30.mp3': 2.0,
    'sounds/quest6_enemy31.mp3': 2.0,
    'sounds/quest6_enemy32.mp3': 3.0,
    'sounds/quest6_enemy33.mp3': 2.0,
    'sounds/quest6_enemy34.mp3': 2.0,
    'sounds/quest6_enemy35.mp3': 3.0,

    'sounds/quest6_lastEnemy30.mp3': 2.0,
    'sounds/quest6_lastEnemy31.mp3': 2.0,
    'sounds/quest6_lastEnemy32.mp3': 3.0,
    'sounds/quest6_lastEnemy33.mp3': 2.0,
    'sounds/quest6_lastEnemy34.mp3': 2.0,
    'sounds/quest6_lastEnemy35.mp3': 3.0,

    'sounds/quest6_attackEnemy30.mp3': 2.0,
    'sounds/quest6_attackEnemy31.mp3': 2.0,
    'sounds/quest6_attackEnemy32.mp3': 3.0,
    'sounds/quest6_attackEnemy33.mp3': 2.0,
    'sounds/quest6_attackEnemy34.mp3': 2.0,
    'sounds/quest6_attackEnemy35.mp3': 3.0,
  };

  // ★ 負傷ボイス再生（quest.htmlのplayEnemyHurtVoiceと同じ）
  Future<void> playEnemyHurtVoice(int idx) async {
    final src = _getEnemySound('hurt', idx);

    try {
      // ★ 音量倍率を取得（デフォルトは1.0）
      final volumeMultiplier = _volumeMultipliers[src] ?? 1.0;

      final audio = AudioPlayer();
      await audio.setVolume(volumeMultiplier); // ★ 倍率を適用
      await audio.play(AssetSource(src));
      if (kDebugMode)
        debugPrint('[HURT] Playing: $src at volume: $volumeMultiplier');

      audio.onPlayerComplete.first.then((_) {
        audio.dispose();
      });
    } catch (e) {
      if (kDebugMode) debugPrint('[HURT] Playback failed: $e');
    }
  }

  /// 攻撃ボイス再生
  Future<void> playEnemyAttackVoice(int idx) async {
    final src = _getEnemySound('attack', idx);

    try {
      if (kDebugMode) debugPrint('[ATTACK] Attempting to play: $src');
      if (kDebugMode)
        debugPrint(
          '[ATTACK] Quest ID: $_currentQuestIdIndex, Enemy Index: $idx',
        );

      // ★ 音量倍率を適用
      final volumeMultiplier = _volumeMultipliers[src] ?? 1.0;

      final audio = AudioPlayer();
      await audio.setVolume(volumeMultiplier); // ★ ここで倍率を適用
      await audio.play(AssetSource(src));
      if (kDebugMode)
        debugPrint(
          '[ATTACK] Successfully started playback: $src at volume: $volumeMultiplier',
        );

      audio.onPlayerComplete.first.then((_) {
        audio.dispose();
        if (kDebugMode) debugPrint('[ATTACK] Playback completed: $src');
      });
    } catch (e, stackTrace) {
      if (kDebugMode) debugPrint('[ATTACK] ❌ Playback failed: $e');
      if (kDebugMode) debugPrint('[ATTACK] Stack trace: $stackTrace');
      if (kDebugMode) debugPrint('[ATTACK] Expected file path: assets/$src');
    }
  }

  /// 最終ボイス再生
  Future<void> playEnemyLastVoice(int idx) async {
    final src = _getEnemySound('last', idx);

    // ★ 音量倍率を取得
    final volumeMultiplier = _volumeMultipliers[src] ?? 1.0;

    await playSFX(src, volume: volumeMultiplier); // ★ 倍率を適用
  }

  // 敵ターン終了処理を追加
  void _endEnemyTurn() {
    _isEnemyTurn = false;
    _isAttackBarVisible = false;

    // ★ ここでボタンを有効化（敵ターン終了時）
    _areButtonsDisabled = false; // ← すでに実装済み

    notifyListeners();

    Future.delayed(const Duration(milliseconds: 1000), () {
      notifyListeners();
    });
  }

  // ゲームオーバー処理を追加
  Future<void> _gameOver() async {
    _isAttackBarVisible = false;
    await _bgmPlayer.stop();

    // ★ 修正：ゲームオーバーオーバーレイを表示
    showGameOverOverlay();

    notifyListeners();
  }

  // 敵撃破処理
  Future<void> _defeatEnemy() async {
    await playEnemyLastVoice(_currentEnemyIndex);

    if (_onScreenShake != null) {
      _onScreenShake!();
    }

    // 爆発エフェクト
    _isShowingDefeatExplosion = true;
    _defeatExplosionTargets = ['enemy', 'enemyHp'];
    _isAttackBarVisible = false;
    notifyListeners();

    _playSFX('sounds/explosion$_currentEnemyIndex.mp3');

    await Future.delayed(const Duration(milliseconds: 1060));

    _isShowingDefeatExplosion = false;
    notifyListeners();

    // ★ 共通処理を呼ぶ（ここで次の敵が保存される）
    await _proceedToNextEnemyOrClear();
  }

  // ★ 共通処理として切り出し
  Future<void> _proceedToNextEnemyOrClear() async {
    final isLastEnemy = (_currentEnemyIndex >= enemies.length - 1);

    // ★ 1. まず遷移フラグを立てる（敵を非表示にする）
    _isTransitioningToNextEnemy = true;
    notifyListeners();

    // ★ 2. 呼吸アニメーションを停止
    _onStopBreathing?.call();

    // ★ 3. 爆発フラグを下ろす
    _isShowingDefeatExplosion = false;
    notifyListeners();

    // ★ 4. DefeatOverlayを表示（最後の敵でない場合）
    if (!isLastEnemy) {
      await _showDefeatOverlay(isLastEnemy);
    }

    // ★ 5. 敵インデックスを更新
    _currentEnemyIndex++;

    if (_currentEnemyIndex >= enemies.length) {
      await _questClear();
      return;
    }

    // ★ 6. 次の敵の準備と保存（ここを改善）
    final nextEnemyKey = '${currentQuestId}_enemy_$_currentEnemyIndex';
    _enemyEntranceCompleted.remove(nextEnemyKey);
    await _saveEntranceState();

    // ★★★ 重要：敵インデックスとHPを保存 ★★★
    await _saveCurrentEnemyIndex();
    await _saveAllEnemyHP();

    // ★★★ Firestoreに現在の敵を保存（確実に） ★★★
    await _saveCurrentEnemyToFirestore();

    _enemyEntranceController?.reset();

    // ★ 7. 少し待機してから表示開始
    await Future.delayed(const Duration(milliseconds: 300));

    // ★ 8. 遷移フラグを下げる
    _isTransitioningToNextEnemy = false;
    notifyListeners();

    // ★ 9. 次のフレームでアニメーション開始
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (_onPlayEnemyEntrance != null) {
        await _onPlayEnemyEntrance!();
      }

      await Future.delayed(const Duration(milliseconds: 1200));
      _startEnemyTurn();
    });
  }

  Future<void> _saveCurrentEnemyToFirestore() async {
    if (_currentUserId == null) return;

    try {
      // クエストがクリア済みの場合はスキップ
      final isCleared = await _isQuestCleared(_currentQuestIdIndex);
      if (isCleared) {
        if (kDebugMode)
          debugPrint(
            '[Enemy Save] Quest $_currentQuestIdIndex already cleared, skipping save',
          );
        return;
      }

      // 現在の敵の名前を取得
      final currentEnemyName = enemies[_currentEnemyIndex].name;

      if (kDebugMode)
        debugPrint(
          '[Enemy Save] Saving to Firestore: $currentEnemyName (Quest $_currentQuestIdIndex, Index $_currentEnemyIndex)',
        );

      // Firestoreに保存
      await FirebaseFirestore.instanceFor(
        app: Firebase.app('app'),
      ).collection('users').doc(_currentUserId).update({
        'currentEnemy': currentEnemyName,
        'updatedAt': FieldValue.serverTimestamp(),
      });

      if (kDebugMode)
        debugPrint(
          '[Enemy Save] ✅ Successfully saved currentEnemy: $currentEnemyName',
        );
    } catch (e) {
      if (kDebugMode)
        debugPrint('[Enemy Save] ❌ Error saving to Firestore: $e');
    }
  }

  void clearEnemyEntranceFlag(int enemyIndex) {
    final key = '${currentQuestId}_enemy_$enemyIndex';
    _enemyEntranceCompleted.remove(key);
    if (kDebugMode) debugPrint('[Entrance] Cleared flag for enemy $enemyIndex');
  }

  bool _isShowingDefeatOverlay = false;
  bool get isShowingDefeatOverlay => _isShowingDefeatOverlay;

  Future<void> _showDefeatOverlay(bool isLastEnemy) async {
    // ★ 追加：BGMを一時停止
    await _bgmPlayer.pause();
    if (kDebugMode) debugPrint('[DefeatOverlay] BGM paused');

    final completer = Completer<void>();

    _isShowingDefeatOverlay = true;
    _defeatedEnemyCompleter = completer;
    _isLastEnemyDefeated = isLastEnemy;

    notifyListeners();

    // タイムアウトを設定（10秒で自動完了）
    await completer.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        if (kDebugMode) debugPrint('[DefeatOverlay] Timeout - auto completing');
        if (!completer.isCompleted) {
          completer.complete();
        }
      },
    );

    // オーバーレイ完了後の待機時間
    await Future.delayed(const Duration(milliseconds: 500));
  }

  Completer<void>? _defeatedEnemyCompleter;
  bool _isLastEnemyDefeated = false;
  bool get isLastEnemyDefeated => _isLastEnemyDefeated;

  void onDefeatOverlayComplete() {
    _isShowingDefeatOverlay = false;

    // ★ 追加：最後の敵でない場合のみBGMを再開
    if (!_isLastEnemyDefeated) {
      _bgmPlayer.resume();
      if (kDebugMode) debugPrint('[DefeatOverlay] BGM resumed');
    }

    notifyListeners();

    if (_defeatedEnemyCompleter != null &&
        !_defeatedEnemyCompleter!.isCompleted) {
      _defeatedEnemyCompleter!.complete();
      _defeatedEnemyCompleter = null;
    }
  }

  // クエストクリア
  Future<void> _questClear() async {
    _isQuestCompleted = true;
    _isAttackBarVisible = false;
    await _bgmPlayer.stop();

    _areButtonsDisabled = false;

    // ★ 初回クリアチェック（既存のまま）
    bool isFirstTimeClear = false;
    if (_currentUserId != null) {
      try {
        final doc = await FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(_currentUserId).get();

        if (doc.exists) {
          final data = doc.data();
          isFirstTimeClear =
              !(data?['quest${_currentQuestIdIndex}Cleared'] ?? false);
        }
      } catch (e) {
        if (kDebugMode)
          debugPrint('[Quest Clear] Error checking clear status: $e');
      }
    }

    if (isFirstTimeClear && _currentUserId != null) {
      await saveQuestClearForAnimation(_currentQuestIdIndex);
    }

    // ★ 修正：クエスト名の配列
    const questNames = [
      'わがままボディーモード', // index 0 = quest 1
      'ノーマルモード', // index 1 = quest 2
      '細マッチョモード', // index 2 = quest 3
      'マッチョモード', // index 3 = quest 4
      'ボディービルモード', // index 4 = quest 5
      '世紀末モード', // index 5 = quest 6
    ];

    final nextQuestId = _currentQuestIdIndex + 1;

    // ★ 修正：次のクエスト名を正しく取得
    String nextQuestName;
    String nextQuestFirstEnemyName;

    if (nextQuestId <= 6) {
      // 次のクエストが存在する場合
      nextQuestName =
          questNames[nextQuestId -
              1]; // nextQuestId=2なら questNames[1]="ノーマルモード"
      nextQuestFirstEnemyName = _getNextQuestFirstEnemy(nextQuestId);
    } else {
      // quest6をクリアした場合（完全制覇）
      nextQuestName = '完全制覇';
      nextQuestFirstEnemyName = '完全制覇';
    }

    // Firestoreに保存
    if (_currentUserId != null) {
      try {
        await FirebaseFirestore.instanceFor(
          app: Firebase.app('app'),
        ).collection('users').doc(_currentUserId).update({
          'quest${_currentQuestIdIndex}Cleared': true,
          'questProgress': nextQuestName, // 次に挑戦可能なクエスト名
          'currentEnemy': nextQuestFirstEnemyName, // その最初の敵名
          'lastClearedQuestId': _currentQuestIdIndex,
          'updatedAt': FieldValue.serverTimestamp(),
        });

        // SharedPreferencesにも保存
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('quest${_currentQuestIdIndex}Cleared', true);

        final progressJson = prefs.getString('questProgress_$_currentUserId');
        Map<String, dynamic> progress = {};
        if (progressJson != null) {
          try {
            progress = json.decode(progressJson) as Map<String, dynamic>;
          } catch (e) {
            if (kDebugMode)
              debugPrint('[Quest Clear] Progress parse error: $e');
          }
        }
        progress['$_currentQuestIdIndex'] = true;
        await prefs.setString(
          'questProgress_$_currentUserId',
          json.encode(progress),
        );

        if (kDebugMode)
          debugPrint(
            '[Quest Clear] Saved: questProgress=$nextQuestName, currentEnemy=$nextQuestFirstEnemyName',
          );
      } catch (e) {
        if (kDebugMode)
          debugPrint('[Quest Clear] Error saving clear state: $e');
      }
    }

    await resetQuestCompletely();
    showQuestClearOverlay();
  }

  // ヘルパーメソッドを追加
  String _getNextQuestFirstEnemy(int questId) {
    switch (questId) {
      case 1:
        return '大虎';
      case 2:
        return '虎太';
      case 3:
        return '虎筋';
      case 4:
        return '大虎筋';
      case 5:
        return 'マッスル大虎筋';
      case 6:
        return '世紀末虎之助';
      default:
        return '大虎';
    }
  }

  // 敵ターン開始処理を修正
  Future<void> _startEnemyTurn() async {
    await Future.delayed(const Duration(milliseconds: 1000));

    // ★ まず敵ターンメッセージを表示
    _isEnemyTurn = true;
    _isShowingEnemyTurnMessage = true;
    _isAttackBarVisible = false; // 攻撃バーは非表示
    notifyListeners();

    // アニメーション開始
    _enemyTurnMessageController?.reset();
    _enemyTurnMessageController?.forward();

    // 3秒後または早期スキップ
    final completer = Completer<void>();
    _enemyTurnMessageTimer = Timer(const Duration(milliseconds: 3000), () {
      if (!completer.isCompleted) {
        completer.complete();
      }
    });

    await completer.future;

    // メッセージ表示終了後に攻撃バーを表示
    _proceedToEnemyAttackBar();
  }

  // 敵ターンメッセージのスキップ
  void skipEnemyTurnMessage() {
    if (_enemyTurnMessageTimer?.isActive ?? false) {
      _enemyTurnMessageTimer?.cancel();
      _enemyTurnMessageController?.stop();
      _proceedToEnemyAttackBar();
    }
  }

  // 敵の攻撃バー表示処理
  void _proceedToEnemyAttackBar() {
    _isShowingEnemyTurnMessage = false;
    _generateShuffledNumbers();
    _isAttackBarVisible = true;
    _isIndicatorMoving = true;
    _indicatorPosition = 0.0;
    _indicatorDirection = 1;

    startIndicatorMovement(_actualContainerWidth, _actualIndicatorWidth);

    notifyListeners();

    final random = Random();
    final randomDelayMs = random.nextInt(3001);

    Future.delayed(Duration(milliseconds: randomDelayMs), () {
      if (_isIndicatorMoving && _isEnemyTurn) {
        stopIndicator(_actualContainerWidth, _actualIndicatorWidth);
      }
    });
  }

  // クエスト選択画面に戻る
  // ★ クエスト離脱時の完全なクリーンアップ
  Future<void> cleanupOnExit() async {
    if (kDebugMode)
      debugPrint('[Quest] Cleaning up quest $_currentQuestIdIndex...');

    _resetAttackBarState();
    await _bgmPlayer.stop();

    // ★ 現在のクエストの状態を保存
    await _saveCurrentEnemyIndex();
    await _saveCurrentEnemy();
    await _savePlayerHP();
    await _saveAllEnemyHP();
    await _saveEntranceState();

    // ★ オプション: Firestoreにも保存
    await _saveQuestStateToFirestore();

    _hasBombMessageBeenShown = false;
    await _clearBombMessageFlag();

    if (_currentUserId != null && _playerHP > 0) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('skipAutoRecovery_$_currentUserId');
    }

    if (kDebugMode)
      debugPrint('[Quest] Cleanup completed for quest $_currentQuestIdIndex');
  }

  // ★ 新規追加：フラグをクリアするメソッド
  Future<void> _clearBombMessageFlag() async {
    if (_currentUserId == null) return;

    try {
      final prefs = await SharedPreferences.getInstance();
      final key =
          'bombMessageShown_${_currentUserId}_quest$_currentQuestIdIndex';
      await prefs.remove(key);
      if (kDebugMode) debugPrint('[BombMessage] Cleared flag');
    } catch (e) {
      if (kDebugMode) debugPrint('[BombMessage] Clear flag error: $e');
    }
  }

  // returnToQuestSelect を簡略化
  Future<void> returnToQuestSelect() async {
    await cleanupOnExit();
    await _audioPlayer.play(AssetSource('sounds/returnBtnSound.mp3'));
    await _audioPlayer.onPlayerComplete.first;
  }

  // ★ 新規追加：攻撃バーの状態を完全にリセットするメソッド
  void _resetAttackBarState() {
    // 攻撃バーを非表示
    _isAttackBarVisible = false;

    // インジケーターの移動を停止
    _isIndicatorMoving = false;
    _isDecelerating = false;

    // 全てのTimerを停止
    _indicatorTimer?.cancel();
    _indicatorTimer = null;

    _decelerationTimer?.cancel();
    _decelerationTimer = null;

    _flashTimer?.cancel();
    _flashTimer = null;

    // インジケーター位置をリセット
    _indicatorPosition = 0.0;
    _indicatorDirection = 1;
    _currentSpeed = 6.0;

    // 点滅状態をリセット
    _flashingLabelIndex = -1;
    _flashIntensity = 0.0;

    // 攻撃メッセージ関連もリセット
    _attackMessageTimer?.cancel();
    _attackMessageTimer = null;
    _isShowingAttackMessage = false;

    // 敵ターンメッセージもリセット
    _enemyTurnMessageTimer?.cancel();
    _enemyTurnMessageTimer = null;
    _isShowingEnemyTurnMessage = false;

    // 爆弾アニメーションもリセット
    _isBombVisible = false;
    _isBombMoving = false;
    _isBombDecelerating = false;
    _bombAnimationTimer?.cancel();
    _bombAnimationTimer = null;

    // ボタン状態をリセット
    _areButtonsDisabled = false;

    if (kDebugMode) debugPrint('[Quest] Attack bar state reset');

    notifyListeners();
  }

  // デバッグモードでのみ使用可能なメソッド（開発中に限り）
  void debugChangeEnemy(int newIndex) {
    assert(() {
      if (newIndex < 0 || newIndex >= enemies.length) return false;

      _currentEnemyIndex = newIndex;
      enemies[newIndex].currentHp = enemies[newIndex].maxHp;
      resetButtonState();
      _resetAttackBarState();

      notifyListeners();
      return true;
    }());
  }

  void debugSetEnemyHP(int hp) {
    assert(() {
      currentEnemy.currentHp = hp.clamp(0, currentEnemy.maxHp);
      notifyListeners();
      return true;
    }());
  }
}

class HtmlLikeFriendRequestButton extends StatelessWidget {
  final VoidCallback onPressed;
  const HtmlLikeFriendRequestButton({super.key, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.of(context).size.width;

    final fontSize = w * 0.0308; // 3.08vw
    final height = w * 0.0462; // 4.62vw
    final paddingH = w * 0.0205; // 2.05vw
    final borderW = w * 0.00513; // 0.513vw
    final radius = w * 0.0103; // 1.03vw
    final minWidth = w * 0.20; // 20vw

    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: minWidth, minHeight: height),
      child: SizedBox(
        height: height, // 高さ固定（HTMLと同じ）
        child: OutlinedButton(
          onPressed: onPressed,
          style: OutlinedButton.styleFrom(
            padding: EdgeInsets.symmetric(
              horizontal: paddingH,
              vertical: 0,
            ), // 上下0
            minimumSize: Size(minWidth, height),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact, // 余白を詰める（HTML寄せ）
            side: BorderSide(color: Colors.black, width: borderW),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(radius),
            ),
            backgroundColor: Colors.white, // HTMLは基本透明に近い
            foregroundColor: Colors.black,
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown, // nowrap相当：縮めて1行維持
            child: Text(
              'フレンド申請',
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.visible,
              style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      ),
    );
  }
}

class HtmlLikeFriendRequestPlaceholder extends StatelessWidget {
  const HtmlLikeFriendRequestPlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    final height = w * 0.0462; // 4.62vw
    final minWidth = w * 0.20; // 20vw

    // HTMLの .friend-request-placeholder は「高さを確保」する役
    return SizedBox(
      height: height,
      width: minWidth, // ボタンと同じ幅を確保（ズレ防止）
    );
  }
}

Widget buildUserIcon(String iconUrlOrPath, double size) {
  final isNetwork =
      iconUrlOrPath.startsWith('http://') ||
      iconUrlOrPath.startsWith('https://');

  if (isNetwork) {
    return CachedNetworkImage(
      imageUrl: iconUrlOrPath,
      width: size,
      height: size,
      imageBuilder: (context, imageProvider) => Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          image: DecorationImage(image: imageProvider, fit: BoxFit.cover),
        ),
      ),
      placeholder: (context, url) => const CircularProgressIndicator(),
      errorWidget: (context, url, error) => const Icon(Icons.error),
    );
  }

  // ローカル（asset）扱い
  return ClipOval(
    child: Image.asset(
      iconUrlOrPath, // 例: assets/images/icon1.png
      width: size,
      height: size,
      fit: BoxFit.cover,
    ),
  );
}

class _AnimatedUserDetailOverlay extends StatefulWidget {
  final RankingUser user;
  final Rect? startRect;
  final VoidCallback onClose;
  final String? currentUserId;
  final VoidCallback? onBlocked;
  final ValueChanged<String>? onMessage;

  const _AnimatedUserDetailOverlay({
    required this.user,
    required this.startRect,
    required this.onClose,
    this.currentUserId,
    this.onBlocked,
    this.onMessage,
  });

  @override
  State<_AnimatedUserDetailOverlay> createState() =>
      _AnimatedUserDetailOverlayState();
}

class _AnimatedUserDetailOverlayState extends State<_AnimatedUserDetailOverlay>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _scaleAnimation;
  late Animation<double> _fadeAnimation;
  late Animation<Rect?> _rectAnimation;

  @override
  void initState() {
    super.initState();

    _controller = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    );

    _scaleAnimation = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );

    _fadeAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.5, curve: Curves.easeOut),
      ),
    );

    _controller.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    final screenSize = MediaQuery.of(context).size;
    final targetWidth = screenSize.width * 0.9;
    final targetHeight = screenSize.height * 0.7;

    // ★ 画面中央の目標位置
    final targetRect = Rect.fromCenter(
      center: Offset(screenSize.width / 2, screenSize.height / 2),
      width: targetWidth,
      height: targetHeight,
    );

    // ★ 開始位置から目標位置へのアニメーション
    _rectAnimation = RectTween(
      begin: widget.startRect ?? targetRect,
      end: targetRect,
    ).animate(_scaleAnimation);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _closeWithAnimation() async {
    await _controller.reverse();
    widget.onClose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: _closeWithAnimation,
      child: Stack(
        children: [
          // ★ 背景の暗転
          FadeTransition(
            opacity: _fadeAnimation,
            child: Container(color: Colors.black54),
          ),

          // ★ アニメーションするカード
          AnimatedBuilder(
            animation: _rectAnimation,
            builder: (context, child) {
              final rect = _rectAnimation.value;
              if (rect == null) return const SizedBox.shrink();

              return Positioned(
                left: rect.left,
                top: rect.top,
                width: rect.width,
                height: rect.height,
                child: FadeTransition(
                  opacity: _scaleAnimation,
                  child: GestureDetector(
                    onTap: () {}, // カード自体のタップは閉じない
                    child: Material(
                      color: Colors.transparent,
                      elevation: 8,
                      borderRadius: BorderRadius.circular(
                        MediaQuery.of(context).size.width * 0.0256,
                      ),
                      child: _UserDetailCard(
                        user: widget.user,
                        currentUserId: widget.currentUserId,
                        onBlocked: widget.onBlocked,
                        onMessage: widget.onMessage,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class RankingPage extends StatelessWidget {
  const RankingPage({super.key});

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (_) => RankingProvider(),
      child: const _RankingPageContent(),
    );
  }
}

class _RankingPageContent extends StatefulWidget {
  const _RankingPageContent();

  @override
  State<_RankingPageContent> createState() => _RankingPageContentState();
}

class _RankingPageContentState extends State<_RankingPageContent>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  @override
  bool get wantKeepAlive => true; // ★ページを保持

  // ★ 追加：初回チェック用のフラグ
  bool _isInitialized = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this); // ★追加
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this); // ★追加
    super.dispose();
  }

  // ★追加：アプリがフォアグラウンドに戻ったときに呼ばれる
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final provider = context.read<RankingProvider>();
      provider.onPageResumed();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    // ★ 修正：初回のみ実行するように変更
    if (!_isInitialized) {
      _isInitialized = true;

      WidgetsBinding.instance.addPostFrameCallback((_) {
        final provider = context.read<RankingProvider>();
        if (provider.currentView != RankingType.none) {
          provider.refreshCurrentRanking();
        }
      });
    }
  }

  // ==========================================
  // アカウント削除処理（_IndexPageStateからコピー）
  // ==========================================
  Future<void> _handleDeleteAccount(BuildContext context) async {
    await runDeleteAccountFlow(context: context, showTopPopup: showTopPopup);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context); // ★必須（AutomaticKeepAliveClientMixin用）
    final provider = context.watch<RankingProvider>();

    final headerH = AppNameHeader.calculateHeight(context);

    return Scaffold(
      backgroundColor: Colors.white,
      body: Stack(
        children: [
          // ★ 修正1: メインコンテンツをSafeAreaでラップ
          SafeArea(
            child: Stack(
              children: [
                const Positioned.fill(child: ColoredBox(color: Colors.white)),

                // ランキング表示中のバリア
                if (provider.showRankingList &&
                    provider.currentView != RankingType.none)
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () {
                        if (provider.selectedUser != null) {
                          provider.closeUserDetail();
                        } else {
                          provider.hideRanking();
                        }
                      },
                      child: const SizedBox.expand(),
                    ),
                  ),

                // メインコンテンツ
                Positioned(
                  top: headerH,
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: Column(
                    children: [
                      _buildRankingButtons(context, provider),
                      Expanded(
                        child: provider.isLoading
                            ? const Center(child: CircularProgressIndicator())
                            : provider.errorMessage != null
                            ? Center(child: Text(provider.errorMessage!))
                            : provider.showRankingList
                            ? _buildRankingList(context, provider)
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ),
                ),

                // ヘッダー（SafeArea内の最前面）
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      if (provider.showRankingList &&
                          provider.currentView != RankingType.none) {
                        if (provider.selectedUser != null) {
                          provider.closeUserDetail();
                        } else {
                          provider.hideRanking();
                        }
                      }
                    },
                    child: AppNameHeader(
                      title: 'ランキング',
                      showMenu: false,
                      onTapSettings: provider.toggleSettingsMenu,
                      onTapHowTo: () {
                        provider.closeSettingsMenu(); // ★ 修正
                        Navigator.of(
                          context,
                        ).push(NoAnimPageRoute(page: const HowToPage()));
                      },
                      onTapProfile: () {
                        provider.closeSettingsMenu();
                        Navigator.of(context).push(
                          NoAnimPageRoute(page: const ProfileSettingsPage()),
                        );
                      },
                      onTapLogout: () async {
                        // ★ 修正
                        provider.closeSettingsMenu();
                        await _handleLogout(context); // ★ 追加
                      },
                      onTapDeleteAccount: () async {
                        // ★ 修正
                        provider.closeSettingsMenu();
                        await _handleDeleteAccount(context); // ★ 追加
                      },
                    ),
                  ),
                ),

                // 設定メニュー（SafeArea内の最前面）
                if (provider.showSettingsMenu) ...[
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: provider.closeSettingsMenu,
                      child: const SizedBox.expand(),
                    ),
                  ),
                  Positioned(
                    top: _calculateMenuTop(context),
                    left: _calculateMenuLeft(context),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {},
                      child: _HtmlLikeSettingsMenu(
                        onTapHowTo: () {
                          provider.closeSettingsMenu(); // ★ 修正
                          Navigator.of(
                            context,
                          ).push(NoAnimPageRoute(page: const HowToPage()));
                        },
                        onTapProfile: () {
                          provider.closeSettingsMenu();
                          Navigator.of(context).push(
                            NoAnimPageRoute(page: const ProfileSettingsPage()),
                          );
                        },
                        onTapLogout: () async {
                          // ★ 修正
                          provider.closeSettingsMenu();
                          await _handleLogout(context); // ★ 追加
                        },
                        onTapDeleteAccount: () async {
                          // ★ 修正
                          provider.closeSettingsMenu();
                          await _handleDeleteAccount(context); // ★ 追加
                        },
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),

          // ★ 修正2: 詳細カードのオーバーレイをSafeAreaの外側（画面全体）に配置
          if (provider.selectedUser != null)
            Positioned.fill(
              child: _AnimatedUserDetailOverlay(
                user: provider.selectedUser!,
                startRect: provider.selectedItemRect,
                onClose: provider.closeUserDetail,
                currentUserId: provider.currentUserId,
                onBlocked: () {
                  provider.closeUserDetail();
                  unawaited(provider.refreshCurrentRanking());
                },
                onMessage: (message) => showTopPopup(context, message),
              ),
            ),
        ],
      ),
    );
  }

  // IndexPageと同じ計算式をそのままコピーしてOK
  double _calculateMenuTop(BuildContext context) {
    final h = MediaQuery.of(context).size.height;
    return h * 0.0592 < 40 ? 40 : (h * 0.0592 > 80 ? 80 : h * 0.0592);
  }

  double _calculateMenuLeft(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    return w * 0.0256 < 8 ? 8 : (w * 0.0256 > 40 ? 40 : w * 0.0256);
  }

  Widget _buildRankingButtons(BuildContext context, RankingProvider provider) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: MediaQuery.of(context).size.width * 0.0256,
        vertical: MediaQuery.of(context).size.height * 0.0142,
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: _RankingButton(
                  text: '総累計ランキング',
                  isActive: provider.currentView == RankingType.all,
                  onPressed: () => provider.toggleRanking(RankingType.all),
                ),
              ),
              SizedBox(width: MediaQuery.of(context).size.width * 0.041),
              Expanded(
                child: _RankingButton(
                  text: 'フレンドランキング',
                  isActive: provider.currentView == RankingType.friend,
                  onPressed: () => provider.toggleRanking(RankingType.friend),
                ),
              ),
            ],
          ),
          SizedBox(height: MediaQuery.of(context).size.height * 0.0142),
          Row(
            children: [
              Expanded(
                child: _RankingButton(
                  text: '月間ランキング',
                  isActive: provider.currentView == RankingType.month,
                  onPressed: () => provider.toggleRanking(RankingType.month),
                  fontSize: MediaQuery.of(context).size.width * 0.034,
                ),
              ),
              SizedBox(width: MediaQuery.of(context).size.width * 0.041),
              Expanded(
                child: _RankingButton(
                  text: '週間ランキング',
                  isActive: provider.currentView == RankingType.week,
                  onPressed: () => provider.toggleRanking(RankingType.week),
                  fontSize: MediaQuery.of(context).size.width * 0.034,
                ),
              ),
              SizedBox(width: MediaQuery.of(context).size.width * 0.041),
              Expanded(
                child: _RankingButton(
                  text: '今日のランキング',
                  isActive: provider.currentView == RankingType.daily,
                  onPressed: () => provider.toggleRanking(RankingType.daily),
                  fontSize: MediaQuery.of(context).size.width * 0.034,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRankingList(BuildContext context, RankingProvider provider) {
    // ★ rankingUsers.isEmptyの条件を削除
    if (provider.currentView == RankingType.none) {
      return const SizedBox.shrink();
    }

    final bottomPadding = AppPageInsets.scrollBottomPadding(
      context,
      showBanner: AppBannerVisibility.shouldShowForPageType(RankingPage),
      extra: 30,
    );

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () {
        if (provider.selectedUser != null) {
          provider.closeUserDetail();
        } else {
          provider.hideRanking();
        }
      },
      child: SingleChildScrollView(
        padding: EdgeInsets.only(bottom: bottomPadding),
        child: Column(
          children: [
            // ★ タイトルは常に表示
            Padding(
              padding: EdgeInsets.symmetric(
                vertical: MediaQuery.of(context).size.height * 0.0237,
                horizontal: MediaQuery.of(context).size.width * 0.0256,
              ),
              child: SizedBox(
                width: double.infinity,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.center,
                  child: Text(
                    _getRankingTitle(provider.currentView),
                    style: TextStyle(
                      fontSize: MediaQuery.of(context).size.width * 0.0615,
                      fontWeight: FontWeight.bold,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.visible,
                  ),
                ),
              ),
            ),

            // ★ リストが空の場合のメッセージ（オプション）
            if (provider.rankingUsers.isNotEmpty)
              // ★ リストがある場合のみListViewを表示
              ListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                padding: EdgeInsets.symmetric(
                  horizontal: MediaQuery.of(context).size.width * 0.0256,
                ),
                itemCount: provider.rankingUsers.length,
                itemBuilder: (context, index) {
                  final user = provider.rankingUsers[index];
                  final itemKey = provider.getCardKey(user.uid);
                  final isSelected = provider.selectedUser?.uid == user.uid;

                  return RankingItem(
                    user: user,
                    rank: index + 1,
                    isSelected: isSelected,
                    onTap: () => provider.selectUser(user, itemKey),
                    onFriendRequest: () async {
                      try {
                        await provider.sendFriendRequest(user.uid);
                        if (!mounted) return;

                        await AnalyticsService().logFriendRequestSent();
                        if (!mounted) return;
                        showTopPopup(
                          this.context,
                          '${user.nickname}さんにフレンド申請を送信しました',
                        );
                      } on FirebaseFunctionsException catch (e) {
                        if (!context.mounted) return;

                        // ★★★ エラーメッセージの分岐処理 ★★★
                        if (e.message?.contains('フレンド申請数が上限に達しています') == true ||
                            e.message?.contains('フレンド数が上限に達しています') == true) {
                          showTopPopup(context, '申請できませんでした');
                        } else {
                          showTopPopup(context, 'フレンド申請の送信に失敗しました');
                        }
                      } catch (e) {
                        if (!context.mounted) return;
                        showTopPopup(context, 'フレンド申請の送信に失敗しました');
                      }
                    },
                    itemKey: itemKey,
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  String _getRankingTitle(RankingType type) {
    switch (type) {
      case RankingType.all:
        return '総累計消費カロリーランキング';
      case RankingType.friend:
        return 'フレンド累計消費カロリーランキング';
      case RankingType.month:
        return '月間累計消費カロリーランキング';
      case RankingType.week:
        return '週間累計消費カロリーランキング';
      case RankingType.daily:
        return '今日の累計消費カロリーランキング';
      case RankingType.none:
        return '';
    }
  }
}

class _RankingButton extends StatelessWidget {
  final String text;
  final bool isActive;
  final VoidCallback onPressed;
  final double? fontSize;

  const _RankingButton({
    required this.text,
    required this.isActive,
    required this.onPressed,
    this.fontSize,
  });

  @override
  Widget build(BuildContext context) {
    final textStyle = TextStyle(
      fontSize: fontSize ?? MediaQuery.of(context).size.width * 0.041,
      fontWeight: FontWeight.w500,
    );

    return ElevatedButton(
      onPressed: onPressed,
      style: ElevatedButton.styleFrom(
        backgroundColor: isActive
            ? const Color(0xFFFFF8DC)
            : const Color(0xFFF5F5F5),
        foregroundColor: Colors.black,
        padding: EdgeInsets.symmetric(
          vertical: MediaQuery.of(context).size.height * 0.0095,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(
            MediaQuery.of(context).size.height * 0.0071,
          ),
          side: BorderSide(
            color: isActive ? const Color(0xFFFFD700) : Colors.black,
            width: 2,
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return SizedBox(
            width: constraints.maxWidth,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.center,
              child: Text(
                text,
                maxLines: 1,
                softWrap: false,
                textAlign: TextAlign.center,
                style: textStyle,
              ),
            ),
          );
        },
      ),
    );
  }
}

class RankingItem extends StatelessWidget {
  final RankingUser user;
  final int rank;
  final bool isSelected;
  final VoidCallback onTap;
  final VoidCallback onFriendRequest;
  final GlobalKey itemKey;

  const RankingItem({
    super.key,
    required this.user,
    required this.rank,
    required this.isSelected,
    required this.onTap,
    required this.onFriendRequest,
    required this.itemKey,
  });

  // ★ 追加：clampメソッド
  double _clamp(double min, double value, double max) {
    if (value < min) return min;
    if (value > max) return max;
    return value;
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.read<RankingProvider>();
    final myUid = provider.currentUserId;
    final alreadySent = user.friendRequestsSent.contains(myUid);
    final isRequester = user.friendRequests.contains(myUid);
    final isFriend = user.friends.contains(myUid);
    final showButton =
        !alreadySent && !isRequester && !isFriend && user.uid != myUid;

    final glowClass = user.getGlowClass();
    Color? borderColor;
    Color? backgroundColor;

    if (glowClass == 'gold') {
      borderColor = const Color(0xFFFFD700);
      backgroundColor = const Color(0xFFFFF8DC);
    } else if (glowClass == 'silver') {
      borderColor = const Color(0xFFC0C0C0);
      backgroundColor = const Color(0xFFFFFFFF);
    } else if (glowClass == 'bronze') {
      borderColor = const Color(0xFFCD7F32);
      backgroundColor = const Color(0xFFFDF6E3);
    }

    return GestureDetector(
      key: itemKey,
      onTap: onTap,
      child: Container(
        margin: EdgeInsets.symmetric(
          vertical: MediaQuery.of(context).size.height * 0.0095,
        ),
        padding: EdgeInsets.all(MediaQuery.of(context).size.width * 0.0308),
        decoration: BoxDecoration(
          color: isSelected
              ? const Color(0xFFFFD966)
              : (backgroundColor ?? Colors.grey[300]),
          borderRadius: BorderRadius.circular(
            MediaQuery.of(context).size.width * 0.0205,
          ),
          border: Border.all(
            color: isSelected
                ? const Color(0xFFFFD966)
                : (borderColor ?? Colors.grey[700]!),
            width: 2,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _buildRankBadge(context, rank),
            SizedBox(width: MediaQuery.of(context).size.width * 0.0256),
            Column(
              children: [
                if (showButton)
                  HtmlLikeFriendRequestButton(onPressed: onFriendRequest)
                else
                  const HtmlLikeFriendRequestPlaceholder(),
                SizedBox(height: MediaQuery.of(context).size.height * 0.005),
                buildUserIcon(
                  user.iconURL,
                  MediaQuery.of(context).size.width * 0.2051,
                ),
              ],
            ),
            SizedBox(width: MediaQuery.of(context).size.width * 0.0256),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // ★ 修正: 常にSizedBoxを表示（コメントがある場合のみSpeechBubbleを表示）
                  SizedBox(
                    width: _clamp(
                      150,
                      MediaQuery.of(context).size.width * 0.5128,
                      2000,
                    ),
                    height: _clamp(
                      30,
                      MediaQuery.of(context).size.width * 0.1026,
                      100,
                    ),
                    child: user.comment.isNotEmpty
                        ? SpeechBubble(
                            text: user.comment,
                            maxWidth: _clamp(
                              150,
                              MediaQuery.of(context).size.width * 0.5128,
                              2000,
                            ),
                            bubbleHeight: _clamp(
                              30,
                              MediaQuery.of(context).size.width * 0.1026,
                              100,
                            ),
                            upwardOffset: 0,
                          )
                        : null, // コメントがない場合は空のSizedBox
                  ),
                  // ★ ここに間隔を追加
                  SizedBox(
                    height: MediaQuery.of(context).size.height * 0.02,
                  ), // 値は調整可能
                  // ★ 修正箇所：SizedBoxでSpeechBubbleと同じ幅を指定し、中央揃え
                  SizedBox(
                    width: _clamp(
                      150,
                      MediaQuery.of(context).size.width * 0.5128,
                      2000,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.center, // ★ 中央揃え
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.center, // ★ 中央揃えに変更
                          child: Text(
                            '名前：${user.nickname}',
                            style: TextStyle(
                              fontSize:
                                  MediaQuery.of(context).size.width * 0.0385,
                              fontWeight: FontWeight.bold,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.visible,
                          ),
                        ),
                        SizedBox(
                          height: MediaQuery.of(context).size.height * 0.0047,
                        ),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.center, // ★ 中央揃え
                          child: Text(
                            '${user.totalCalories.toStringAsFixed(2)} kcal',
                            style: TextStyle(
                              fontSize:
                                  MediaQuery.of(context).size.width * 0.0385,
                              fontWeight: FontWeight.bold,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.visible,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRankBadge(BuildContext context, int rank) {
    // ★ rank が 0 の場合は空のSizedBoxを返す
    if (rank == 0) {
      return SizedBox(
        width: MediaQuery.of(context).size.width * 0.0769,
        height: MediaQuery.of(context).size.width * 0.0769,
      );
    }

    String? crownImage;
    if (rank == 1) {
      crownImage = 'assets/images/rankingIcon1.png';
    } else if (rank == 2) {
      crownImage = 'assets/images/rankingIcon2.png';
    } else if (rank == 3) {
      crownImage = 'assets/images/rankingIcon3.png';
    }

    if (crownImage != null) {
      return Image.asset(
        crownImage,
        width: MediaQuery.of(context).size.width * 0.0769,
        height: MediaQuery.of(context).size.width * 0.0769,
      );
    }

    return Container(
      width: MediaQuery.of(context).size.width * 0.0769,
      height: MediaQuery.of(context).size.width * 0.0769,
      alignment: Alignment.center,
      child: Text(
        '$rank',
        style: TextStyle(
          fontSize: MediaQuery.of(context).size.width * 0.046,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

class _UserDetailCard extends StatefulWidget {
  final RankingUser user;
  final String? currentUserId;
  final VoidCallback? onBlocked;
  final ValueChanged<String>? onMessage;

  const _UserDetailCard({
    required this.user,
    this.currentUserId,
    this.onBlocked,
    this.onMessage,
  });

  @override
  State<_UserDetailCard> createState() => _UserDetailCardState();
}

class _UserDetailCardState extends State<_UserDetailCard> {
  int? _actualFriendCount;
  bool _isLoadingCount = false;

  @override
  void initState() {
    super.initState();
    _loadActualFriendCount();
  }

  // ★ 追加：バッジ画像取得メソッド
  String _getBadgeImage(int days) {
    if (days >= 500) return 'images/redDiamondBadge.png';
    if (days >= 400) return 'images/blueDiamondBadge.png';
    if (days >= 300) return 'images/diamondBadge.png';
    if (days >= 200) return 'images/emeraldBadge.png';
    if (days >= 100) return 'images/rainbowBadge.png';
    if (days >= 50) return 'images/goldBadge.png';
    if (days >= 10) return 'images/silverBadge.png';
    if (days >= 1) return 'images/bronzeBadge.png';
    return '';
  }

  bool _isCompleteStatus(String? questProgress, String? currentEnemy) {
    return questProgress == '完全制覇' || currentEnemy == '完全制覇';
  }

  Future<void> _loadActualFriendCount() async {
    setState(() => _isLoadingCount = true);

    try {
      final firestore = FirebaseFirestore.instanceFor(app: Firebase.app('app'));
      int count = 0;

      for (final friendUid in widget.user.friends) {
        try {
          final friendDoc = await firestore
              .collection('users')
              .doc(friendUid)
              .get();

          if (friendDoc.exists) {
            count++;
          }
        } catch (e) {
          debugPrint('フレンド確認エラー: $e');
        }
      }

      if (mounted) {
        setState(() {
          _actualFriendCount = count;
          _isLoadingCount = false;
        });
      }
    } catch (e) {
      debugPrint('フレンド数取得エラー: $e');
      if (mounted) {
        setState(() => _isLoadingCount = false);
      }
    }
  }

  String _getQuestProgressDisplay(String? questProgress) {
    if (questProgress == '完全制覇') {
      return '完全制覇';
    }
    if (questProgress == null || questProgress.isEmpty) {
      return 'わがままボディーモード';
    }
    return questProgress;
  }

  String _getCurrentEnemyDisplay(String? currentEnemy) {
    if (currentEnemy == '完全制覇') {
      return '完全制覇';
    }
    if (currentEnemy == null || currentEnemy.isEmpty) {
      return '大虎';
    }
    return currentEnemy;
  }

  double _clamp(double min, double value, double max) {
    if (value < min) return min;
    if (value > max) return max;
    return value;
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final itemSpacing = MediaQuery.of(context).size.height * 0.015;
    final showSafetyActions =
        widget.currentUserId != null && widget.user.uid != widget.currentUserId;

    final displayCount = _actualFriendCount ?? widget.user.friends.length;
    final showButton = (_actualFriendCount ?? 0) > 0;

    final isComplete = _isCompleteStatus(
      widget.user.questProgress,
      widget.user.currentEnemy,
    );

    return Container(
      margin: EdgeInsets.all(width * 0.041),
      padding: EdgeInsets.only(
        top: width * 0.001,
        left: width * 0.041,
        right: width * 0.041,
        bottom: width * 0.08,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFFC9C4C4),
        borderRadius: BorderRadius.circular(width * 0.0256),
        border: Border.all(color: Colors.grey),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // アイコンと吹き出し
                    Row(
                      children: [
                        Padding(
                          padding: EdgeInsets.only(top: width * 0.14),
                          child: ClipOval(
                            child: Image.asset(
                              widget.user.iconURL,
                              width: width * 0.2051,
                              height: width * 0.2051,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => Container(
                                width: width * 0.2051,
                                height: width * 0.2051,
                                color: Colors.grey[300],
                                child: const Icon(Icons.person, size: 40),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(width: width * 0.0256),
                        if (widget.user.comment.isNotEmpty)
                          Expanded(
                            child: SizedBox(
                              width: _clamp(150, width * 0.5128, 2000),
                              height: _clamp(30, width * 0.1026, 100),
                              child: SpeechBubble(
                                text: widget.user.comment,
                                maxWidth: _clamp(150, width * 0.5128, 2000),
                                bubbleHeight: _clamp(30, width * 0.1026, 100),
                                upwardOffset: 0,
                              ),
                            ),
                          ),
                      ],
                    ),
                    SizedBox(height: itemSpacing),

                    // タイトル
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: SizedBox(
                            width: double.infinity,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                '${widget.user.nickname} さんの詳細',
                                style: TextStyle(
                                  fontSize: width * 0.0492,
                                  fontWeight: FontWeight.bold,
                                ),
                                maxLines: 1,
                              ),
                            ),
                          ),
                        ),
                        if (showSafetyActions) ...[
                          SizedBox(width: width * 0.0205),
                          UserSafetyActions(
                            targetUid: widget.user.uid,
                            targetDisplayName: widget.user.nickname,
                            onBlocked: widget.onBlocked,
                            onMessage: widget.onMessage,
                          ),
                        ],
                      ],
                    ),
                    SizedBox(height: itemSpacing * 2),

                    // フレンドID
                    Text(
                      'フレンドID：${widget.user.friendId}',
                      style: TextStyle(
                        fontSize: width * 0.040,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    SizedBox(height: itemSpacing),
                    const Divider(),
                    SizedBox(height: itemSpacing),

                    // 詳細情報
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('レベル：Lv.${widget.user.level}'),
                          Text(
                            '累計消費カロリー：${widget.user.totalCalories.toStringAsFixed(2)} kcal',
                          ),

                          _buildStatusText(
                            'クエスト戦闘状況：',
                            _getQuestProgressDisplay(widget.user.questProgress),
                            isComplete,
                          ),

                          _buildStatusText(
                            '現在戦っている敵：',
                            _getCurrentEnemyDisplay(widget.user.currentEnemy),
                            isComplete,
                          ),

                          // ★ 修正：継続日数 + バッジ画像
                          Row(
                            children: [
                              Text('筋トレ継続日数：${widget.user.trainingDays} 日'),
                              if (_getBadgeImage(
                                widget.user.trainingDays,
                              ).isNotEmpty) ...[
                                SizedBox(width: width * 0.0256),
                                Image.asset(
                                  'assets/${_getBadgeImage(widget.user.trainingDays)}',
                                  width: width * 0.0821,
                                  height: width * 0.0821,
                                  errorBuilder: (_, _, _) =>
                                      const SizedBox.shrink(),
                                ),
                              ],
                            ],
                          ),

                          // フレンド数表示
                          SizedBox(
                            width: double.infinity,
                            child: _isLoadingCount
                                ? const Center(
                                    child: Padding(
                                      padding: EdgeInsets.all(8.0),
                                      child: CircularProgressIndicator(),
                                    ),
                                  )
                                : showButton
                                ? ElevatedButton(
                                    onPressed: () {
                                      Navigator.of(context).push(
                                        NoAnimPageRoute(
                                          page: UserFriendsDetailPage(
                                            targetUserId: widget.user.uid,
                                            targetNickname:
                                                widget.user.nickname,
                                          ),
                                        ),
                                      );
                                    },
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: Colors.white,
                                      foregroundColor: Colors.black,
                                      side: const BorderSide(
                                        color: Colors.black,
                                        width: 2.0,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(
                                          8.0,
                                        ),
                                      ),
                                    ),
                                    child: Text('フレンド数：$displayCount 人'),
                                  )
                                : const Text('フレンド数：0 人'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildStatusText(String label, String value, bool isSpecial) {
    return RichText(
      text: TextSpan(
        style: DefaultTextStyle.of(context).style,
        children: [
          TextSpan(text: label),
          TextSpan(
            text: value,
            style: isSpecial
                ? TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize:
                        DefaultTextStyle.of(context).style.fontSize! * 1.2,
                    foreground: Paint()
                      ..shader = const LinearGradient(
                        colors: [
                          Color(0xFFFFF6C9),
                          Color(0xFFFFD44D),
                          Color(0xFFC78C00),
                        ],
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                      ).createShader(const Rect.fromLTWH(0, 0, 200, 70)),
                    shadows: [
                      Shadow(
                        color: Colors.yellow.withValues(alpha: 0.8),
                        blurRadius: 8,
                      ),
                    ],
                  )
                : null,
          ),
        ],
      ),
    );
  }
}

/*↓開発中に限り*/
class DebugPanel extends StatefulWidget {
  const DebugPanel({super.key});

  @override
  State<DebugPanel> createState() => _DebugPanelState();
}

class _DebugPanelState extends State<DebugPanel> {
  bool _isMinimized = false;

  @override
  Widget build(BuildContext context) {
    final gameState = Provider.of<QuestGameState>(context, listen: false);

    return Positioned(
      top: 60,
      right: 10,
      child: Material(
        color: Colors.black.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(8),
        elevation: 8,
        child: Container(
          constraints: const BoxConstraints(minWidth: 200, maxWidth: 300),
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(),
              if (!_isMinimized) ...[
                const SizedBox(height: 10),
                _buildCurrentEnemyInfo(gameState),
                const SizedBox(height: 10),
                _buildEnemyNavigation(gameState),
                const SizedBox(height: 10),
                _buildQuickSelect(gameState),
                const SizedBox(height: 10),
                _buildHPControls(gameState),
                const SizedBox(height: 10),
                _buildTestButtons(gameState),
                const SizedBox(height: 10),
                _buildStateButtons(gameState),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        const Text(
          '🛠️ 開発ツール',
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: 14,
          ),
        ),
        IconButton(
          icon: Icon(
            _isMinimized ? Icons.add : Icons.remove,
            color: Colors.white,
            size: 20,
          ),
          onPressed: () => setState(() => _isMinimized = !_isMinimized),
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(),
        ),
      ],
    );
  }

  Widget _buildCurrentEnemyInfo(QuestGameState gameState) {
    final enemy = gameState.currentEnemy;
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '現在の敵: ${gameState.currentEnemyIndex} / ${gameState.enemies.length}',
            style: const TextStyle(color: Colors.white70, fontSize: 11),
          ),
          Text(
            '${enemy.name} (${enemy.currentHp}/${enemy.maxHp})',
            style: const TextStyle(color: Colors.white, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _buildEnemyNavigation(QuestGameState gameState) {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '敵選択:',
            style: TextStyle(color: Colors.white70, fontSize: 11),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: _buildSmallButton(
                  '◀ 前',
                  () =>
                      _changeEnemy(gameState, gameState.currentEnemyIndex - 1),
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: _buildSmallButton(
                  '次 ▶',
                  () =>
                      _changeEnemy(gameState, gameState.currentEnemyIndex + 1),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: _buildSmallButton(
                  '最初',
                  () => _changeEnemy(gameState, 0),
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: _buildSmallButton(
                  '最後',
                  () => _changeEnemy(gameState, gameState.enemies.length - 1),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildQuickSelect(QuestGameState gameState) {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'クイック選択:',
            style: TextStyle(color: Colors.white70, fontSize: 11),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: List.generate(
              gameState.enemies.length,
              (index) => _buildTinyButton(
                '$index: ${gameState.enemies[index].name}',
                () => _changeEnemy(gameState, index),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHPControls(QuestGameState gameState) {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '敵HP操作:',
            style: TextStyle(color: Colors.white70, fontSize: 11),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: _buildSmallButton(
                  'フル',
                  () => _setEnemyHP(gameState, gameState.currentEnemy.maxHp),
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: _buildSmallButton(
                  '低(100)',
                  () => _setEnemyHP(gameState, 100),
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: _buildSmallButton(
                  '危機(1)',
                  () => _setEnemyHP(gameState, 1),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildTestButtons(QuestGameState gameState) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildButton(
          '💣 爆弾オーバーレイ表示',
          () => gameState.showBombPlacementMessage(),
        ),
        _buildButton('💀 ゲームオーバー表示', () => gameState.showGameOverOverlay()),
        _buildButton(
          '🎯 Floating Zero (中央)',
          () => _showFloatingZero(gameState),
        ),
        _buildButton('🎊 クエストクリア表示', () => gameState.showQuestClearOverlay()),
      ],
    );
  }

  Widget _buildStateButtons(QuestGameState gameState) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildButton('🔄 状態リセット', () => _resetState(gameState)),
        _buildButton('📊 状態ログ出力', () => _logState(gameState)),
        _buildButton('🗑️ LocalStorage削除', () => _clearStorage()),
      ],
    );
  }

  Widget _buildButton(String text, VoidCallback onPressed) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFF4a5568),
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
          minimumSize: const Size(0, 0),
        ),
        child: Text(
          text,
          style: const TextStyle(fontSize: 11, color: Colors.white),
        ),
      ),
    );
  }

  Widget _buildSmallButton(String text, VoidCallback onPressed) {
    return ElevatedButton(
      onPressed: onPressed,
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF4a5568),
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 6),
        minimumSize: const Size(0, 0),
      ),
      child: Text(
        text,
        style: const TextStyle(fontSize: 10, color: Colors.white),
      ),
    );
  }

  Widget _buildTinyButton(String text, VoidCallback onPressed) {
    return ElevatedButton(
      onPressed: onPressed,
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFF4a5568),
        padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 4),
        minimumSize: const Size(0, 0),
      ),
      child: Text(
        text,
        style: const TextStyle(fontSize: 9, color: Colors.white),
      ),
    );
  }

  void _changeEnemy(QuestGameState gameState, int newIndex) {
    if (newIndex < 0 || newIndex >= gameState.enemies.length) return;
    gameState.debugChangeEnemy(newIndex);
    setState(() {});
  }

  void _setEnemyHP(QuestGameState gameState, int hp) {
    gameState.currentEnemy.currentHp = hp;
    setState(() {});
    if (kDebugMode) debugPrint('[DEBUG] 敵HP変更: $hp');
  }

  void _showFloatingZero(QuestGameState gameState) {
    // ★ 修正：showFloatingZero()を呼び出す
    gameState.showFloatingZero();
    if (kDebugMode) debugPrint('[DEBUG] Floating Zero表示');
  }

  void _resetState(QuestGameState gameState) {
    gameState.resetButtonState();
    gameState._resetAttackBarState();
    setState(() {});
    if (kDebugMode) debugPrint('[DEBUG] 状態リセット完了');
  }

  void _logState(QuestGameState gameState) {
    if (kDebugMode) debugPrint('=== DEBUG STATE ===');
    if (kDebugMode)
      debugPrint('currentEnemyIndex: ${gameState.currentEnemyIndex}');
    if (kDebugMode) debugPrint('playerHP: ${gameState.playerHP}');
    if (kDebugMode) debugPrint('isEnemyTurn: ${gameState.isEnemyTurn}');
    if (kDebugMode)
      debugPrint('isAttackBarVisible: ${gameState.isAttackBarVisible}');
    if (kDebugMode)
      debugPrint(
        'currentEnemy: ${gameState.currentEnemy.name} (${gameState.currentEnemy.currentHp}/${gameState.currentEnemy.maxHp})',
      );
  }

  void _clearStorage() async {
    // SharedPreferencesのクリア処理
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    if (kDebugMode) debugPrint('[DEBUG] LocalStorageクリア完了');
  }
}
