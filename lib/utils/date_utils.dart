class DateUtils {
  /// 週開始日（月曜日）を YYYY-MM-DD 形式で取得
  static String getWeekStartString(DateTime date) {
    final day = date.weekday; // 1=月曜, 7=日曜
    final diff = 1 - day; // 月曜日への差分
    final weekStart = DateTime(date.year, date.month, date.day)
        .add(Duration(days: diff));
    
    return '${weekStart.year}-'
           '${weekStart.month.toString().padLeft(2, '0')}-'
           '${weekStart.day.toString().padLeft(2, '0')}';
  }
}