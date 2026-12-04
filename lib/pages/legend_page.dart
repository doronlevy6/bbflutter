import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../config/legend_config.dart';
import '../config/theme.dart';

class Legend extends StatefulWidget {
  final bool showTeamAverage;
  Legend({Key? key, this.showTeamAverage = true}) : super(key: key);

  @override
  _LegendState createState() => _LegendState();
}

class _LegendState extends State<Legend> {
  bool _isHebrew = false;
  String _sport = 'bb'; // ערך ברירת מחדל

  @override
  void initState() {
    super.initState();
    _loadPreferences();
  }

  // טעינת הבחירה בשפה ובסוג הספורט מ־SharedPreferences
  Future<void> _loadPreferences() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _isHebrew = prefs.getBool('isHebrew') ?? false;
      _sport = prefs.getString('team_type') ?? 'bb';
    });
  }

  Widget _buildChip(Map<String, dynamic> item) {
    final label = (_isHebrew ? item['label_he'] : item['label_en']) as String;
    return Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: AppTheme.mintTint,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppTheme.outlineSoft),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            item['icon'] as IconData,
            color: AppTheme.primaryGreen,
            size: 20,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label.trim(),
              style: const TextStyle(
                color: AppTheme.primaryDark,
                fontWeight: FontWeight.w700,
                fontSize: 15,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // משיכת ההגדרות מתוך הקובץ המשותף לפי סוג הספורט
    final definitions = getLegendDefinitions(_sport);
    final legendItems = definitions.entries.where((entry) {
      if (!widget.showTeamAverage && entry.key == 'teamAverage') {
        return false;
      }
      return true;
    }).map((entry) => entry.value).toList();

    return Directionality(
      textDirection: _isHebrew ? TextDirection.rtl : TextDirection.ltr,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: AppTheme.cardDecoration(radius: 18),
        child: Wrap(
          spacing: 10,
          runSpacing: 10,
          children: legendItems.map(_buildChip).toList(),
        ),
      ),
    );
  }
}
