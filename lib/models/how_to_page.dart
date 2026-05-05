import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/privacy_flow_service.dart';
import '../main.dart';

const String _contactUrl = 'mailto:supportmadoguch@gmail.com';

class HowToPage extends StatelessWidget {
  final bool isGuestPreview;
  const HowToPage({super.key, this.isGuestPreview = false});

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;

    return Scaffold(
      backgroundColor: Colors.white,
      body: SafeArea(
        child: Column(
          children: [
            AppNameHeader(
              title: '使い方',
              showMenu: false,
              showSettings: false,
              showBack: isGuestPreview,
              onTapBack: () => Navigator.of(context).pop(),
              onTapSettings: () {},
              onTapHowTo: () {},
              onTapProfile: () {},
              onTapLogout: () async {},
              onTapDeleteAccount: () {},
            ),

            Expanded(
              child: SingleChildScrollView(
                padding: EdgeInsets.only(
                  bottom: isGuestPreview
                      ? size.height *
                            0.04 // ★ゲスト時は底に固定余白だけ
                      : AppPageInsets.scrollBottomPadding(
                          context,
                          showBanner: AppBannerVisibility.shouldShowForPageType(
                            HowToPage,
                          ),
                          extra: size.height * 0.02,
                        ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildAutoSaveSection(size),
                    _buildNewImageComparisonSection(size),
                    _buildImageComparisonSection3(
                      size,
                    ), // ★ 新規追加：sample7.png と sample8.png
                    _buildImageComparisonSection(size),
                    _buildImageComparisonSection2(size),
                    _buildSpecialBenefitsSection(size),
                    _buildLevelGraphSection(size),
                    _buildCalendarStampSection(size),
                    _buildIconUnlockSection(size),
                    _buildBadgeSection(size),
                    _buildPrivacySection(context, size),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: isGuestPreview
          ? null
          : AppBottomBarArea(
              currentIndex: -1,
              onTap: (i) {
                Navigator.of(context).pushAndRemoveUntil(
                  NoAnimPageRoute(page: MainNavigationPage(initialIndex: i)),
                  (route) => false,
                );
              },
              showBanner: AppBannerVisibility.shouldShowForPageType(HowToPage),
              fixedButtonsBarKey: const ValueKey('howto_fixed_buttons'),
            ),
    );
  }

  Widget _buildAutoSaveSection(Size size) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: size.width * 0.02),
      child: Column(
        children: [
          SizedBox(height: size.height * 0.02),

          Text(
            '記録は自動保存!　画面タップで即保存!',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: size.width * 0.05,
              fontWeight: FontWeight.bold,
            ),
          ),

          SizedBox(height: size.height * 0.015),

          Text(
            'トレーニング種目とトレーニング時間(回数)が入力されてから５秒後に自動保存',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: size.width * 0.026,
              fontWeight: FontWeight.bold,
            ),
          ),

          SizedBox(height: size.height * 0.01),

          Text(
            '５秒経過前に画面タップで即保存されます',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: size.width * 0.026,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSpecialBenefitsSection(Size size) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(height: size.height * 0.02),

        // サンプル画像とオーバーレイテキスト
        Stack(
          clipBehavior: Clip.none, // Stackの外にはみ出すことを許可
          children: [
            // 画像
            Padding(
              padding: EdgeInsets.only(
                left: size.width * 0.02,
                right: size.width * 0.02,
                top: size.height * 0.03, // タイトル分のスペースを確保
              ),
              child: Image.asset(
                'assets/images/samplePro.png',
                width: size.width * 0.8,
                fit: BoxFit.contain,
              ),
            ),

            // タイトル（画像の上、デフォルトラベルのすぐ上）
            Positioned(
              top: size.height * 0.035,
              left: size.width * 0.02,
              child: Text(
                '＜筋トレ継続日数別スペシャル特典＞',
                style: TextStyle(
                  fontSize: size.width * 0.045,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF333333),
                ),
              ),
            ),

            // デフォルトラベル
            Positioned(
              top: size.height * 0.10,
              left: size.width * 0.02,
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: size.width * 0.02,
                  vertical: size.height * 0.005,
                ),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(size.width * 0.01),
                ),
                child: Text(
                  '＜デフォルト＞',
                  style: TextStyle(
                    fontSize: size.width * 0.036,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFF333333),
                  ),
                ),
              ),
            ),
          ],
        ),

        // 以下、プロフィール解放条件は変更なし
        Transform.translate(
          offset: Offset(0, -size.height * 0.10), // 必要に応じて調整
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _buildProfileUnlockItem(
                size,
                'assets/images/profile.png',
                '600日で解放!',
                showArrow: true,
              ),
              _buildProfileUnlockItem(
                size,
                'assets/images/profile.png',
                '700日で解放!',
                showArrow: true,
              ),
              _buildProfileUnlockItem(
                size,
                'assets/images/profile.png',
                '?日で解放!',
                isQuestion: true,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildProfileUnlockItem(
    Size size,
    String imagePath,
    String label, {
    bool showArrow = false,
    bool isQuestion = false,
  }) {
    return Row(
      children: [
        Column(
          children: [
            Image.asset(
              imagePath,
              width: size.width * 0.22,
              height: size.width * 0.22,
              fit: BoxFit.cover,
            ),
            SizedBox(height: size.height * 0.01),
            Text(
              label,
              style: TextStyle(
                fontSize: isQuestion ? size.width * 0.037 : size.width * 0.03,
                fontWeight: FontWeight.bold,
                color: isQuestion ? Colors.red : const Color(0xFF333333),
              ),
            ),
          ],
        ),
        if (showArrow)
          Transform.translate(
            offset: Offset(0, -size.height * 0.01), // 負の値で上に移動
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: size.width * 0.02),
              child: Text(
                '→',
                style: TextStyle(
                  fontSize: size.width * 0.08,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFFe60000),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildPrivacySection(BuildContext context, Size size) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        size.width * 0.04,
        size.height * 0.01,
        size.width * 0.04,
        size.height * 0.03,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'プライバシー',
            style: TextStyle(
              fontSize: size.width * 0.05,
              fontWeight: FontWeight.bold,
              color: const Color(0xFF333333),
            ),
          ),
          SizedBox(height: size.height * 0.012),
          Container(
            width: double.infinity,
            padding: EdgeInsets.all(size.width * 0.04),
            decoration: BoxDecoration(
              color: const Color(0xFFF7F7F7),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFE0E0E0)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'プライバシーポリシーや広告のプライバシー設定は、こちらから確認できます。',
                  style: TextStyle(
                    fontSize: size.width * 0.032,
                    fontWeight: FontWeight.w600,
                    color: const Color(0xFF555555),
                  ),
                ),
                SizedBox(height: size.height * 0.015),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () => _openPrivacyPolicy(context),
                    icon: const Icon(Icons.privacy_tip_outlined),
                    label: const Text('プライバシーポリシー'),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.only(top: size.height * 0.01),
                  child: SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: () => _openContactPage(context),
                      icon: const Icon(Icons.mail_outline),
                      label: const Text('お問い合わせ'),
                    ),
                  ),
                ),
                ValueListenableBuilder<IosPrivacyFlowState>(
                  valueListenable: PrivacyFlowService.instance.stateListenable,
                  builder: (context, privacyState, _) {
                    if (!privacyState.canOpenPrivacyOptions) {
                      return const SizedBox.shrink();
                    }

                    return Padding(
                      padding: EdgeInsets.only(top: size.height * 0.01),
                      child: SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final updated = await PrivacyFlowService.instance
                                .showPrivacyOptionsFormIfRequired();
                            if (!context.mounted) {
                              return;
                            }

                            showTopPopup(
                              context,
                              updated
                                  ? '広告のプライバシー設定を更新しました'
                                  : '広告のプライバシー設定を開けませんでした',
                              duration: const Duration(milliseconds: 2500),
                            );
                          },
                          icon: const Icon(Icons.tune),
                          label: const Text('広告のプライバシー設定'),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openPrivacyPolicy(BuildContext context) async {
    final rawUrl = PrivacyFlowService.privacyPolicyUrl.trim();
    if (rawUrl.isEmpty) {
      showTopPopup(context, 'PRIVACY_POLICY_URL が未設定です');
      return;
    }

    final uri = Uri.tryParse(rawUrl);
    if (uri == null || !uri.hasScheme) {
      showTopPopup(context, 'プライバシーポリシーURLが不正です');
      return;
    }

    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!context.mounted || launched) {
      return;
    }

    showTopPopup(context, 'プライバシーポリシーを開けませんでした');
  }

  Future<void> _openContactPage(BuildContext context) async {
    final rawUrl = _contactUrl.trim();
    if (rawUrl.isEmpty) {
      showTopPopup(context, 'CONTACT_URL が未設定です');
      return;
    }

    final uri = Uri.tryParse(rawUrl);
    if (uri == null || !uri.hasScheme) {
      showTopPopup(context, 'お問い合わせURLが不正です');
      return;
    }

    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!context.mounted || launched) {
      return;
    }

    showTopPopup(context, 'お問い合わせページを開けませんでした');
  }

  // レベル変化グラフセクション - 修正版
  Widget _buildLevelGraphSection(Size size) {
    return Transform.translate(
      offset: Offset(0, -size.height * 0.04),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: size.width * 0.02),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '＜あなたのレベル変化グラフ＞',
              style: TextStyle(
                fontSize: size.width * 0.045,
                fontWeight: FontWeight.bold,
                color: const Color(0xFF333333),
              ),
            ),
            SizedBox(height: size.height * 0.02), // テキストと画像の間隔
            // 画像を追加
            Image.asset(
              'assets/images/bougurahu.png',
              width: size.width * 0.96, // 画像の幅を調整
              fit: BoxFit.contain, // 画像のフィット方法
            ),

            SizedBox(height: size.height * 0.055), // 下の余白
          ],
        ),
      ),
    );
  }

  Widget _buildCalendarStampSection(Size size) {
    return Transform.translate(
      offset: Offset(0, -size.height * 0.1), // 上に移動（値を調整可能）
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: size.width * 0.02),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(height: size.height * 0.01),

            Text(
              '＜カレンダースタンプ＞',
              style: TextStyle(
                fontSize: size.width * 0.045,
                fontWeight: FontWeight.bold,
                color: const Color(0xFF333333),
              ),
            ),

            SizedBox(height: size.height * 0.045),

            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  // Flexible → Expanded に変更
                  child: _buildCalendarStampItem(
                    size,
                    'assets/images/ryou.png',
                    '1000kcal未満',
                    fontSize: size.width * 0.037,
                  ),
                ),
                _buildArrow(size),
                Expanded(
                  // Flexible → Expanded に変更
                  child: _buildCalendarStampItem(
                    size,
                    'assets/images/hatena.png',
                    '?kcal',
                    fontSize: size.width * 0.045,
                  ),
                ),
                _buildArrow(size),
                Expanded(
                  // Flexible → Expanded に変更
                  child: _buildCalendarStampItem(
                    size,
                    'assets/images/hatena.png',
                    '?kcal',
                    fontSize: size.width * 0.045,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCalendarStampItem(
    Size size,
    String imagePath,
    String label, {
    required double fontSize,
  }) {
    return Column(
      children: [
        Image.asset(imagePath, width: size.width * 0.20, fit: BoxFit.contain),
        SizedBox(height: size.height * 0.01),
        Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: FontWeight.bold,
            color: const Color(0xFF333333),
          ),
        ),
      ],
    );
  }

  Widget _buildArrow(Size size) {
    return Padding(
      padding: EdgeInsets.only(
        top: size.width * 0.06, // 画像の高さの半分程度を上部パディングに
        left: size.width * 0.02,
        right: size.width * 0.02,
      ),
      child: Text(
        '→',
        style: TextStyle(
          fontSize: size.width * 0.06,
          fontWeight: FontWeight.w900,
          color: const Color(0xFFe60000),
        ),
      ),
    );
  }

  Widget _buildIconUnlockSection(Size size) {
    return Transform.translate(
      offset: Offset(0, -size.height * 0.05), // 上に移動（値を調整可能）
      child: Padding(
        padding: EdgeInsets.only(left: size.width * 0.04),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(height: size.height * 0.02),

            Padding(
              padding: EdgeInsets.only(left: size.width * 0.02),
              child: Text(
                '＜アイコン解放条件＞',
                style: TextStyle(
                  fontSize: size.width * 0.045,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF333333),
                ),
              ),
            ),

            SizedBox(height: size.height * 0.025),

            _buildIconUnlockItem(size, 'assets/images/icon3.png', 'フレンド数1人で解放'),
            _buildIconUnlockItem(size, 'assets/images/icon4.png', 'レベル4到達で解放'),
            _buildIconUnlockItem(
              size,
              'assets/images/icon5.png',
              '「細マッチョモード」クリアで解放',
            ),
            _buildIconUnlockItem(
              size,
              'assets/images/icon6.png',
              'フレンド数20人で解放',
            ),
            _buildIconUnlockItem(
              size,
              'assets/images/icon7.png',
              'フレンド数40人で解放',
            ),
            _buildIconUnlockItem(
              size,
              'assets/images/icon8.png',
              'フレンド数60人で解放',
            ),
            _buildIconUnlockItem(size, 'assets/images/icon9.png', 'レベル10到達で解放'),
            _buildIconUnlockItem(
              size,
              'assets/images/icon13.png',
              'すべてのクエストクリアで解放',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildIconUnlockItem(Size size, String iconPath, String text) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: size.height * 0.01),
      child: Row(
        children: [
          ClipOval(
            child: Image.asset(
              iconPath,
              width: size.width * 0.2564,
              height: size.width * 0.2564,
              fit: BoxFit.cover,
            ),
          ),
          SizedBox(width: size.width * 0.06),
          Text(
            '→',
            style: TextStyle(
              fontSize: size.width * 0.05,
              fontWeight: FontWeight.bold,
              color: const Color(0xFF333333),
            ),
          ),
          SizedBox(width: size.width * 0.06),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: size.width * 0.032,
                fontWeight: FontWeight.bold,
                color: const Color(0xFF333333),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBadgeSection(Size size) {
    return Padding(
      padding: EdgeInsets.only(left: size.width * 0.04),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(height: size.height * 0.02),

          Padding(
            padding: EdgeInsets.only(left: size.width * 0.02),
            child: Text(
              '＜筋トレ継続日数別バッジ特典＞',
              style: TextStyle(
                fontSize: size.width * 0.045,
                fontWeight: FontWeight.bold,
                color: const Color(0xFF333333),
              ),
            ),
          ),

          SizedBox(height: size.height * 0.025),

          _buildBadgeItem(
            size,
            'assets/images/bronzeBadge.png',
            '筋トレ継続日数１日で付与',
          ),
          _buildBadgeItem(size, 'assets/images/silverBadge.png', '筋トレ継続１０日で付与'),
          _buildBadgeItem(size, 'assets/images/goldBadge.png', '筋トレ継続５０日で付与'),
          _buildBadgeItem(
            size,
            'assets/images/rainbowBadge.png',
            '筋トレ継続１００日で付与',
          ),
          _buildBadgeItem(
            size,
            'assets/images/emeraldBadge.png',
            '筋トレ継続２００日で付与',
          ),
          _buildBadgeItem(
            size,
            'assets/images/diamondBadge.png',
            '筋トレ継続３００日で付与',
          ),
          _buildBadgeItemWithQuestion(
            size,
            'assets/images/secretBadge.png',
            '筋トレ継続',
            '日で付与',
          ),
          _buildBadgeItemWithQuestion(
            size,
            'assets/images/secretBadge.png',
            '筋トレ継続',
            '日で付与',
          ),
        ],
      ),
    );
  }

  Widget _buildBadgeItem(Size size, String badgePath, String text) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: size.height * 0.01),
      child: Row(
        children: [
          Image.asset(
            badgePath,
            width: size.width * 0.20,
            height: size.width * 0.20,
            fit: BoxFit.cover,
          ),
          SizedBox(width: size.width * 0.06),
          Text(
            '→',
            style: TextStyle(
              fontSize: size.width * 0.05,
              fontWeight: FontWeight.bold,
              color: const Color(0xFF333333),
            ),
          ),
          SizedBox(width: size.width * 0.06),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: size.width * 0.04,
                fontWeight: FontWeight.bold,
                color: const Color(0xFF333333),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBadgeItemWithQuestion(
    Size size,
    String badgePath,
    String textBefore,
    String textAfter,
  ) {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: size.height * 0.01),
      child: Row(
        children: [
          Image.asset(
            badgePath,
            width: size.width * 0.20,
            height: size.width * 0.20,
            fit: BoxFit.cover,
          ),
          SizedBox(width: size.width * 0.06),
          Text(
            '→',
            style: TextStyle(
              fontSize: size.width * 0.05,
              fontWeight: FontWeight.bold,
              color: const Color(0xFF333333),
            ),
          ),
          SizedBox(width: size.width * 0.06),
          Expanded(
            child: RichText(
              text: TextSpan(
                style: TextStyle(
                  fontSize: size.width * 0.04,
                  fontWeight: FontWeight.bold,
                  color: const Color(0xFF333333),
                ),
                children: [
                  TextSpan(text: textBefore),
                  TextSpan(text: ' '), // スペース追加
                  TextSpan(
                    text: '?',
                    style: TextStyle(
                      fontSize: size.width * 0.04 * 1.5,
                      color: Colors.red,
                    ),
                  ),
                  TextSpan(text: ' '), // スペース追加
                  TextSpan(text: textAfter),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildImageComparisonSection(Size size) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: size.width * 0.02),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(height: size.height * 0.10),

          // セクションタイトル
          Text(
            '＜記録を細かく見たい！＞',
            style: TextStyle(
              fontSize: size.width * 0.045,
              fontWeight: FontWeight.bold,
              color: const Color(0xFF333333),
            ),
          ),

          SizedBox(height: size.height * 0.025),

          // 画像比較部分
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // 左側の画像
              Image.asset(
                'assets/images/sample.png',
                width: size.width * 0.35,
                fit: BoxFit.contain,
              ),

              // 中央の矢印
              Padding(
                padding: EdgeInsets.symmetric(horizontal: size.width * 0.05),
                child: Text(
                  '→',
                  style: TextStyle(
                    fontSize: size.width * 0.08,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFFe60000),
                  ),
                ),
              ),

              // 右側の画像
              Image.asset(
                'assets/images/sample2.png',
                width: size.width * 0.35,
                fit: BoxFit.contain,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildImageComparisonSection2(Size size) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: size.width * 0.02),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(height: size.height * 0.07),

          // セクションタイトル
          Text(
            '＜みんなのこともっと知りたい！＞',
            style: TextStyle(
              fontSize: size.width * 0.045,
              fontWeight: FontWeight.bold,
              color: const Color(0xFF333333),
            ),
          ),

          SizedBox(height: size.height * 0.025),

          // 画像比較部分
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // 左側の画像
              Image.asset(
                'assets/images/sample3.png',
                width: size.width * 0.35,
                fit: BoxFit.contain,
              ),

              // 中央の矢印
              Padding(
                padding: EdgeInsets.symmetric(horizontal: size.width * 0.05),
                child: Text(
                  '→',
                  style: TextStyle(
                    fontSize: size.width * 0.08,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFFe60000),
                  ),
                ),
              ),

              // 右側の画像
              Image.asset(
                'assets/images/sample4.png',
                width: size.width * 0.35,
                fit: BoxFit.contain,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildNewImageComparisonSection(Size size) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: size.width * 0.02),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(height: size.height * 0.05),

          // セクションタイトル
          Text(
            '＜重量を設定したい！＞',
            style: TextStyle(
              fontSize: size.width * 0.045,
              fontWeight: FontWeight.bold,
              color: const Color(0xFF333333),
            ),
          ),

          SizedBox(height: size.height * 0.025),

          // 画像比較部分
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // 左側の画像
              Image.asset(
                'assets/images/sample5.png',
                width: size.width * 0.35,
                fit: BoxFit.contain,
              ),

              // 中央の矢印
              Padding(
                padding: EdgeInsets.symmetric(horizontal: size.width * 0.05),
                child: Text(
                  '→',
                  style: TextStyle(
                    fontSize: size.width * 0.08,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFFe60000),
                  ),
                ),
              ),

              // 右側の画像
              Image.asset(
                'assets/images/sample6.png',
                width: size.width * 0.35,
                fit: BoxFit.contain,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildImageComparisonSection3(Size size) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: size.width * 0.02),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(height: size.height * 0.07),

          // セクションタイトル（必要に応じて変更してください）
          Text(
            '＜タイマーから自動入力！＞',
            style: TextStyle(
              fontSize: size.width * 0.045,
              fontWeight: FontWeight.bold,
              color: const Color(0xFF333333),
            ),
          ),

          SizedBox(height: size.height * 0.025),

          // 画像比較部分
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              // 左側の画像（sample7.png）
              Image.asset(
                'assets/images/sample7.png',
                width: size.width * 0.35,
                fit: BoxFit.contain,
              ),

              // 中央の矢印
              Padding(
                padding: EdgeInsets.symmetric(horizontal: size.width * 0.05),
                child: Text(
                  '→',
                  style: TextStyle(
                    fontSize: size.width * 0.08,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFFe60000),
                  ),
                ),
              ),

              // 右側の画像（sample8.png）
              Image.asset(
                'assets/images/sample8.png',
                width: size.width * 0.35,
                fit: BoxFit.contain,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
