import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import '../../services/chart_data_service.dart';
import 'dart:async'; // ★ StreamSubscription用に追加
import 'package:cloud_firestore/cloud_firestore.dart'; // ★ QuerySnapshot用に追加
import 'package:firebase_auth/firebase_auth.dart'; // ★ FirebaseAuth用に追加
import 'package:firebase_core/firebase_core.dart';

class CalorieChartsWidget extends StatefulWidget {
  const CalorieChartsWidget({super.key});

  @override
  State<CalorieChartsWidget> createState() => _CalorieChartsWidgetState();
}

class _CalorieChartsWidgetState extends State<CalorieChartsWidget> {
  final ChartDataService _chartService = ChartDataService();
  Map<String, double> _dailyData = {};
  Map<String, double> _monthlyData = {};
  bool _isLoading = true;

  StreamSubscription<QuerySnapshot>? _dailySummariesSubscription;

  @override
  void initState() {
    super.initState();
    _loadData();
    _setupRealtimeListener();
  }

  void _setupRealtimeListener() {
    final user = FirebaseAuth.instanceFor(app: Firebase.app('app')).currentUser;
    if (user == null) return;

    _dailySummariesSubscription =
        FirebaseFirestore.instanceFor(app: Firebase.app('app'))
            .collection('users')
            .doc(user.uid)
            .collection('dailySummaries')
            .snapshots()
            .listen((snapshot) {
              if (kDebugMode)
                debugPrint('📊 dailySummaries変更検知: ${snapshot.docs.length}件');
              for (var doc in snapshot.docs) {
                final data = doc.data();
                if (kDebugMode)
                  debugPrint(
                    '  - ${data['date']}: ${data['totalCalories']}kcal',
                  );
              }
              _loadData(); // データを再読み込み
            });
  }

  Future<void> _loadData() async {
    if (kDebugMode) debugPrint('🔄 チャートデータ読み込み開始');
    setState(() => _isLoading = true);

    final daily = await _chartService.getDailyCalories();
    final monthly = await _chartService.getMonthlyCalories();

    if (kDebugMode) debugPrint('📈 日別データ: $daily');
    if (kDebugMode) debugPrint('📈 月別データ: $monthly');

    setState(() {
      _dailyData = daily;
      _monthlyData = monthly;
      _isLoading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 15),
      child: Column(
        children: [
          _buildChartContainer(title: '日別消費カロリー', chart: _buildDailyChart()),
          const SizedBox(height: 20),
          _buildChartContainer(title: '月別消費カロリー', chart: _buildMonthlyChart()),
        ],
      ),
    );
  }

  Widget _buildChartContainer({required String title, required Widget chart}) {
    final screenWidth = MediaQuery.of(context).size.width;
    final chartWidth = (screenWidth * 0.8974).clamp(280.0, 1000.0);

    return Container(
      width: chartWidth,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.1),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w900,
              fontFamily: 'M PLUS Rounded 1c',
              color: Colors.black,
            ),
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: chartWidth / 2, // 2:1のアスペクト比
            child: chart,
          ),
        ],
      ),
    );
  }

  Widget _buildDailyChart() {
    if (_dailyData.isEmpty) {
      return const Center(child: Text('データがありません'));
    }

    final entries = _dailyData.entries.toList();
    final maxY = entries.map((e) => e.value).reduce((a, b) => a > b ? a : b);
    final adjustedMaxY = (maxY * 1.2).ceilToDouble();

    return BarChart(
      BarChartData(
        alignment: BarChartAlignment.spaceAround,
        maxY: adjustedMaxY,
        minY: 0,
        barTouchData: BarTouchData(
          enabled: true,
          touchTooltipData: BarTouchTooltipData(
            tooltipBgColor: Colors.black87,
            tooltipPadding: const EdgeInsets.all(8),
            tooltipMargin: 8,
            getTooltipItem: (group, groupIndex, rod, rodIndex) {
              final date = entries[groupIndex].key;
              final calories = entries[groupIndex].value;
              return BarTooltipItem(
                '$date\n${calories.toStringAsFixed(2)} kcal',
                const TextStyle(color: Colors.white, fontSize: 12),
              );
            },
          ),
        ),
        titlesData: FlTitlesData(
          show: true,
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              getTitlesWidget: (value, meta) {
                final index = value.toInt();
                if (index < 0 || index >= entries.length) return const Text('');
                final date = entries[index].key;
                return Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _chartService.formatShortDate(date),
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                );
              },
              reservedSize: 30,
            ),
          ),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              getTitlesWidget: (value, meta) {
                return Text(
                  '${value.toInt()} kcal',
                  style: const TextStyle(fontSize: 10),
                );
              },
              reservedSize: 60,
            ),
          ),
          topTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: false),
          ),
          rightTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: false),
          ),
        ),
        gridData: FlGridData(show: false),
        borderData: FlBorderData(show: false),
        barGroups: List.generate(entries.length, (index) {
          final calories = entries[index].value;
          return BarChartGroupData(
            x: index,
            barRods: [
              BarChartRodData(
                toY: calories,
                color: _getBarColor(calories, isMonthly: false),
                width: 36,
                borderRadius: BorderRadius.circular(6),
                gradient: _getBarGradient(calories, isMonthly: false),
              ),
            ],
          );
        }),
      ),
    );
  }

  Widget _buildMonthlyChart() {
    if (_monthlyData.isEmpty) {
      return const Center(child: Text('データがありません'));
    }

    final entries = _monthlyData.entries.toList();
    final maxY = entries.map((e) => e.value).reduce((a, b) => a > b ? a : b);
    final adjustedMaxY = (maxY * 1.2).ceilToDouble();

    return BarChart(
      BarChartData(
        alignment: BarChartAlignment.spaceAround,
        maxY: adjustedMaxY,
        minY: 0,
        barTouchData: BarTouchData(
          enabled: true,
          touchTooltipData: BarTouchTooltipData(
            tooltipBgColor: Colors.black87,
            tooltipPadding: const EdgeInsets.all(8),
            tooltipMargin: 8,
            getTooltipItem: (group, groupIndex, rod, rodIndex) {
              final month = entries[groupIndex].key;
              final calories = entries[groupIndex].value;
              return BarTooltipItem(
                '$month\n${calories.toStringAsFixed(2)} kcal',
                const TextStyle(color: Colors.white, fontSize: 12),
              );
            },
          ),
        ),
        titlesData: FlTitlesData(
          show: true,
          bottomTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              getTitlesWidget: (value, meta) {
                final index = value.toInt();
                if (index < 0 || index >= entries.length) return const Text('');
                final month = entries[index].key;
                return Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _chartService.formatJapaneseMonth(month),
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                );
              },
              reservedSize: 30,
            ),
          ),
          leftTitles: AxisTitles(
            sideTitles: SideTitles(
              showTitles: true,
              getTitlesWidget: (value, meta) {
                return Text(
                  '${value.toInt()} kcal',
                  style: const TextStyle(fontSize: 10),
                );
              },
              reservedSize: 60,
            ),
          ),
          topTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: false),
          ),
          rightTitles: const AxisTitles(
            sideTitles: SideTitles(showTitles: false),
          ),
        ),
        gridData: FlGridData(show: false),
        borderData: FlBorderData(show: false),
        barGroups: List.generate(entries.length, (index) {
          final calories = entries[index].value;
          return BarChartGroupData(
            x: index,
            barRods: [
              BarChartRodData(
                toY: calories,
                color: _getBarColor(calories, isMonthly: true),
                width: 36,
                borderRadius: BorderRadius.circular(6),
                gradient: _getBarGradient(calories, isMonthly: true),
              ),
            ],
          );
        }),
      ),
    );
  }

  // 棒の色を決定（メタリック風）
  Color _getBarColor(double calories, {required bool isMonthly}) {
    if (isMonthly) {
      // 月別の閾値
      if (calories < 7000) return const Color(0xFFB87333); // Copper
      if (calories < 10000) return const Color(0xFFC0C0C0); // Silver
      return const Color(0xFFD4AF37); // Gold
    } else {
      // 日別の閾値
      if (calories < 500) return const Color(0xFFB87333); // Copper
      if (calories < 1000) return const Color(0xFFC0C0C0); // Silver
      return const Color(0xFFD4AF37); // Gold
    }
  }

  // グラデーション効果
  LinearGradient _getBarGradient(double calories, {required bool isMonthly}) {
    final color = _getBarColor(calories, isMonthly: isMonthly);
    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        color.withValues(alpha: 0.8),
        color,
        color.withValues(alpha: 0.6),
      ],
      stops: const [0.0, 0.5, 1.0],
    );
  }

  @override
  void dispose() {
    _dailySummariesSubscription?.cancel();
    super.dispose();
  }
}
