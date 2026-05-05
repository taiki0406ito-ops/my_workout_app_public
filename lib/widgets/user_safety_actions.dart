import 'package:flutter/material.dart';

import '../services/user_safety_service.dart';

class UserSafetyActions extends StatefulWidget {
  const UserSafetyActions({
    super.key,
    required this.targetUid,
    required this.targetDisplayName,
    this.service,
    this.onReported,
    this.onBlocked,
    this.onMessage,
    this.child,
  });

  final String targetUid;
  final String targetDisplayName;
  final UserSafetyService? service;
  final ValueChanged<String?>? onReported;
  final VoidCallback? onBlocked;
  final ValueChanged<String>? onMessage;
  final Widget? child;

  @override
  State<UserSafetyActions> createState() => _UserSafetyActionsState();
}

class _UserSafetyActionsState extends State<UserSafetyActions> {
  bool _isSubmitting = false;

  UserSafetyService get _service => widget.service ?? UserSafetyService();

  Future<void> _handleSelected(_UserSafetyAction action) async {
    switch (action) {
      case _UserSafetyAction.report:
        await _handleReport();
        return;
      case _UserSafetyAction.block:
        await _handleBlock();
        return;
    }
  }

  Future<void> _handleReport() async {
    final result = await showDialog<_ReportUserDialogResult>(
      context: context,
      builder: (context) =>
          _ReportUserDialog(targetDisplayName: widget.targetDisplayName),
    );

    if (result == null || _isSubmitting) {
      return;
    }

    setState(() {
      _isSubmitting = true;
    });

    try {
      final reportId = await _service.submitUserReport(
        targetUid: widget.targetUid,
        reason: result.reason,
        details: result.details,
      );

      if (!mounted) return;

      _notifyMessage('通報を送信しました');
      widget.onReported?.call(reportId);
    } on UserSafetyException catch (e) {
      if (!mounted) return;
      _notifyMessage(e.message);
    } catch (_) {
      if (!mounted) return;
      _notifyMessage('通報に失敗しました');
    } finally {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
        });
      }
    }
  }

  Future<void> _handleBlock() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) =>
          _ConfirmBlockDialog(targetDisplayName: widget.targetDisplayName),
    );

    if (confirmed != true || _isSubmitting) {
      return;
    }

    setState(() {
      _isSubmitting = true;
    });

    try {
      await _service.blockUser(targetUid: widget.targetUid);

      if (!mounted) return;

      _notifyMessage('${widget.targetDisplayName}さんをブロックしました');
      widget.onBlocked?.call();
    } on UserSafetyException catch (e) {
      if (!mounted) return;
      _notifyMessage(e.message);
    } catch (_) {
      if (!mounted) return;
      _notifyMessage('ブロックに失敗しました');
    } finally {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
        });
      }
    }
  }

  void _notifyMessage(String message) {
    if (widget.onMessage != null) {
      widget.onMessage!(message);
      return;
    }

    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(SnackBar(content: Text(message)));
  }

@override
Widget build(BuildContext context) {
  return Theme(
    data: Theme.of(context).copyWith(
      popupMenuTheme: PopupMenuThemeData(
        // 背景を白に
        color: Colors.white,
        // 外枠を黒太枠に
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8.0),
          side: const BorderSide(
            color: Colors.black,
            width: 2.0,
          ),
        ),
        // 影をなくしてすっきり見せる（任意）
        elevation: 4,
      ),
    ),
    child: PopupMenuButton<_UserSafetyAction>(
      enabled: !_isSubmitting,
      tooltip: '安全対策',
      onSelected: _handleSelected,
      itemBuilder: (context) => const [
        PopupMenuItem<_UserSafetyAction>(
          value: _UserSafetyAction.report,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.flag_outlined),
            title: Text('通報する'),
          ),
        ),
        PopupMenuItem<_UserSafetyAction>(
          value: _UserSafetyAction.block,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.block),
            title: Text('ブロックする'),
          ),
        ),
      ],
      icon: _isSubmitting
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.more_horiz),
      child: widget.child,
    ),
  );
}
}

enum _UserSafetyAction { report, block }

class _ReportUserDialogResult {
  const _ReportUserDialogResult({required this.reason, required this.details});

  final String reason;
  final String details;
}

class _ReportReasonOption {
  const _ReportReasonOption({required this.value, required this.label});

  final String value;
  final String label;
}

const List<_ReportReasonOption> _reportReasonOptions = [
  _ReportReasonOption(value: 'harassment', label: '暴言・嫌がらせ'),
  _ReportReasonOption(value: 'inappropriate_content', label: '不適切な内容'),
  _ReportReasonOption(value: 'other', label: 'その他'),
];

class _ReportUserDialog extends StatefulWidget {
  const _ReportUserDialog({required this.targetDisplayName});

  final String targetDisplayName;

  @override
  State<_ReportUserDialog> createState() => _ReportUserDialogState();
}

class _ReportUserDialogState extends State<_ReportUserDialog> {
  final TextEditingController _memoController = TextEditingController();
  String _selectedReason = _reportReasonOptions.first.value;

  @override
  void dispose() {
    _memoController.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop(
      _ReportUserDialogResult(
        reason: _selectedReason,
        details: _memoController.text.trim(),
      ),
    );
  }

@override
Widget build(BuildContext context) {
  Widget _buildChoiceChip(String label, String value) {
  final isSelected = _selectedReason == value;
  return ChoiceChip(
    label: Center(
      child: Text(
        label,
        style: TextStyle(
          color: isSelected ? Colors.white : Colors.black, // 文字色の切り替え
          fontWeight: FontWeight.bold,
          overflow: TextOverflow.ellipsis, // はみ出し防止
        ),
        maxLines: 1,
      ),
    ),
    selected: isSelected,
    // チェックマークを非表示
    showCheckmark: false,
    // 未選択時の背景：白
    backgroundColor: Colors.white,
    // 選択時の背景：黒
    selectedColor: Colors.black,
    // 外枠：細黒枠
    side: const BorderSide(
      color: Colors.black,
      width: 1.0,
    ),
    // labelPaddingで左右の余白を調整しテキストを収めやすくする
    labelPadding: const EdgeInsets.symmetric(horizontal: 4.0),
    onSelected: (_) {
      setState(() {
        _selectedReason = value;
      });
    },
  );
}
  return AlertDialog(
    backgroundColor: Colors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8.0),
      side: const BorderSide(
        color: Colors.black,
        width: 2.0,
      ),
    ),
    // タイトルを中央揃え
    title: const Text(
      'ユーザーを通報',
      textAlign: TextAlign.center, // ← 中央揃え
    ),
    content: SingleChildScrollView(
  child: Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.center,
    children: [
      Text(
        '${widget.targetDisplayName}さんを通報しますか？',
        textAlign: TextAlign.center,
      ),
      const SizedBox(height: 12),

      // 1行目：暴言・嫌がらせ ｜ 不適切な内容
Row(
  children: [
    Expanded(child: _buildChoiceChip('暴言・嫌がらせ', 'harassment')),
    const SizedBox(width: 8),
    Expanded(child: _buildChoiceChip('不適切な内容', 'inappropriate_content')),
  ],
),
const SizedBox(height: 8),
      // 2行目：その他（横幅いっぱい）
Row(
  children: [
    Expanded(child: _buildChoiceChip('その他', 'other')),
  ],
),
      const SizedBox(height: 8),
      TextField(
        controller: _memoController,
        minLines: 3,
        maxLines: 5,
        decoration: const InputDecoration(
          labelText: 'メモ（任意）',
          alignLabelWithHint: true,
          border: OutlineInputBorder(),
        ),
      ),
    ],
  ),
),
actionsAlignment: MainAxisAlignment.center,
actions: [
  TextButton(
    onPressed: () => Navigator.of(context).pop(),
    style: TextButton.styleFrom(
      // 文字を黒に
      foregroundColor: Colors.black,
      // 角丸の黒太枠
      side: const BorderSide(
        color: Colors.black,
        width: 2.0,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8.0),
      ),
      // ボタン内の余白
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
    ),
    child: const Text(
      'キャンセル',
      style: TextStyle(
        fontWeight: FontWeight.bold,
      ),
    ),
  ),
  TextButton(
    onPressed: _submit,
    style: TextButton.styleFrom(
      foregroundColor: Colors.black,
      side: const BorderSide(
        color: Colors.black,
        width: 2.0,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8.0),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
    ),
    child: const Text(
      '送信',
      style: TextStyle(
        fontWeight: FontWeight.bold,
      ),
    ),
  ),
],
  );
}
}

class _ConfirmBlockDialog extends StatelessWidget {
  const _ConfirmBlockDialog({required this.targetDisplayName});

  final String targetDisplayName;
  @override
Widget build(BuildContext context) {
  return AlertDialog(
    backgroundColor: Colors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8.0),
      side: const BorderSide(
        color: Colors.black,
        width: 2.0,
      ),
    ),
    // タイトルを中央揃え
    titleTextStyle: Theme.of(context).textTheme.titleLarge?.copyWith(
      fontWeight: FontWeight.bold,
    ),
    title: const Text(
      'ユーザーをブロック',
      textAlign: TextAlign.center, // ← 中央揃え
    ),
    // コンテンツを中央揃え
    content: Text(
      '$targetDisplayNameさんをブロックしますか？\n\n'
      'ブロックすると、フレンド関係や申請中の関係は解除されます。',
      textAlign: TextAlign.center, // ← 中央揃え
    ),
    // actionsも中央揃え（任意）
    actionsAlignment: MainAxisAlignment.center,
    actions: [
  TextButton(
    onPressed: () => Navigator.of(context).pop(false),
    style: TextButton.styleFrom(
      // 文字を黒に
      foregroundColor: Colors.black,
      // 角丸の黒太枠
      side: const BorderSide(
        color: Colors.black,
        width: 2.0,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8.0),
      ),
      // ボタン内の余白（任意）
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
    ),
    child: const Text(
  'キャンセル',
  style: TextStyle(
    fontWeight: FontWeight.bold, // TextStyle内に渡す
  ),
),
  ),
  TextButton(
    onPressed: () => Navigator.of(context).pop(true),
    style: TextButton.styleFrom(
      foregroundColor: Colors.black,
      side: const BorderSide(
        color: Colors.black,
        width: 2.0,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8.0),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
    ),
    child: const Text(
      'ブロック',
      style: TextStyle(
        fontWeight: FontWeight.bold, // 太文字
      ),
    ),
  ),
],
  );
}
}
