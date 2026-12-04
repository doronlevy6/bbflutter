import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';

/// מערכת העיצוב של Baller: הירוק של האפליקציה (Material green), פונט Heebo (עברית + לטינית),
/// כרטיסים מעוגלים, מרווחים נדיבים ויעדי מגע של 48 פיקסלים לפחות.
class AppTheme {
  // ---- צבעים ----
  static const Color primaryGreen = Color(0xFF2E7D32); // green[800]: כפתורים וטקסט
  static const Color appBarGreen = Color(0xFF388E3C); // green[700]: סרגל עליון
  static const Color primaryDark = Color(0xFF1B5E20); // green[900]
  static const Color accentGreen = Color(0xFFA5D6A7); // green[200]
  static const Color backgroundLight = Color(0xFFF3F7F4);
  static const Color surfaceWhite = Colors.white;
  static const Color surfaceMuted = Color(0xFFEDF2EE);
  static const Color mintTint = Color(0xFFE8F5E9); // green[50]
  static const Color textPrimary = Color(0xFF12251C);
  static const Color textSecondary = Color(0xFF55645B);
  static const Color outlineSoft = Color(0xFFDDE5E0);
  static const Color danger = Color(0xFFC62828);
  static const Color warning = Color(0xFFEF8A00);

  // ---- רדיוסים ומרווחים ----
  static const double radiusSm = 12;
  static const double radiusMd = 16;
  static const double radiusLg = 22;
  static const double pagePadding = 16;
  static const double minTap = 48;

  /// צל עדין לכרטיסים (במקום elevation כבד).
  static List<BoxShadow> get softShadow => [
        BoxShadow(
          color: const Color(0xFF0C3D26).withOpacity(0.07),
          blurRadius: 18,
          offset: const Offset(0, 6),
        ),
      ];

  /// קישוט כרטיס סטנדרטי לשימוש ב-Container.
  static BoxDecoration cardDecoration({Color? color, double radius = radiusLg}) {
    return BoxDecoration(
      color: color ?? surfaceWhite,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: outlineSoft.withOpacity(0.7)),
      boxShadow: softShadow,
    );
  }

  /// גרדיאנט הירוק של כותרות וכרטיסי הדגשה.
  static const String backgroundImage = 'assets/images/reka.webp';

  /// רקע תמונת המגרש, עדין מאחורי התוכן (כמו במסך הבית הקודם).
  static Widget background({double opacity = 0.2}) {
    return Positioned.fill(
      child: IgnorePointer(
        child: Opacity(
          opacity: opacity,
          child: Image.asset(backgroundImage, fit: BoxFit.cover),
        ),
      ),
    );
  }

  /// Load the bundled Heebo weights before the first frame, so Hebrew never
  /// flashes as empty boxes on the first load. Call once before runApp.
  static Future<void> preloadFonts() async {
    try {
      GoogleFonts.heebo(fontWeight: FontWeight.w400);
      GoogleFonts.heebo(fontWeight: FontWeight.w500);
      GoogleFonts.heebo(fontWeight: FontWeight.w600);
      GoogleFonts.heebo(fontWeight: FontWeight.w700);
      GoogleFonts.heebo(fontWeight: FontWeight.w800);
      await GoogleFonts.pendingFonts()
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      // Fonts still load on their own; never block the app on this.
    }
  }

  static TextStyle _heebo(double size, FontWeight weight, Color color,
          {double? height}) =>
      GoogleFonts.heebo(
        fontSize: size,
        fontWeight: weight,
        color: color,
        height: height,
      );

  static TextTheme get _textTheme {
    final base = GoogleFonts.heeboTextTheme();
    return base.copyWith(
      displayLarge: _heebo(34, FontWeight.w800, textPrimary),
      displayMedium: _heebo(30, FontWeight.w800, textPrimary),
      headlineLarge: _heebo(28, FontWeight.w700, textPrimary),
      headlineMedium: _heebo(24, FontWeight.w700, textPrimary),
      headlineSmall: _heebo(22, FontWeight.w700, textPrimary),
      titleLarge: _heebo(21, FontWeight.w700, textPrimary),
      titleMedium: _heebo(18, FontWeight.w600, textPrimary),
      titleSmall: _heebo(16, FontWeight.w600, textPrimary),
      bodyLarge: _heebo(18, FontWeight.w400, textPrimary, height: 1.4),
      bodyMedium: _heebo(16, FontWeight.w400, textPrimary, height: 1.4),
      bodySmall: _heebo(14, FontWeight.w400, textSecondary, height: 1.35),
      labelLarge: _heebo(17, FontWeight.w600, textPrimary),
      labelMedium: _heebo(15, FontWeight.w600, textPrimary),
      labelSmall: _heebo(13, FontWeight.w600, textSecondary),
    );
  }

  static ThemeData get lightTheme {
    final scheme = ColorScheme.fromSeed(
      seedColor: primaryGreen,
      primary: primaryGreen,
      secondary: accentGreen,
      tertiary: const Color(0xFF0F5132),
      surface: surfaceWhite,
      surfaceContainerHighest: surfaceMuted,
      outline: outlineSoft,
      error: danger,
      onPrimary: Colors.white,
      onSecondary: Colors.black,
    );

    final roundedMd = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radiusMd),
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: backgroundLight,
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      textTheme: _textTheme,
      primaryTextTheme: _textTheme,
      splashFactory: InkRipple.splashFactory,

      // מעברי מסך חלקים בסגנון iOS (כולל החלקה לאחור)
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: CupertinoPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.macOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.windows: CupertinoPageTransitionsBuilder(),
          TargetPlatform.linux: CupertinoPageTransitionsBuilder(),
          TargetPlatform.fuchsia: CupertinoPageTransitionsBuilder(),
        },
      ),

      appBarTheme: AppBarTheme(
        backgroundColor: appBarGreen,
        foregroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        toolbarHeight: 60,
        iconTheme: const IconThemeData(color: Colors.white, size: 26),
        actionsIconTheme: const IconThemeData(color: Colors.white, size: 26),
        titleTextStyle: _heebo(22, FontWeight.w700, Colors.white),
        systemOverlayStyle: SystemUiOverlayStyle.light,
      ),

      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: primaryGreen,
          foregroundColor: Colors.white,
          elevation: 0,
          minimumSize: const Size(64, 52),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
          shape: roundedMd,
          textStyle: _heebo(17, FontWeight.w700, Colors.white),
        ),
      ),

      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: primaryGreen,
          foregroundColor: Colors.white,
          minimumSize: const Size(64, 52),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
          shape: roundedMd,
          textStyle: _heebo(17, FontWeight.w700, Colors.white),
        ),
      ),

      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: primaryGreen,
          minimumSize: const Size(56, minTap),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          textStyle: _heebo(16, FontWeight.w700, primaryGreen),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusSm),
          ),
        ),
      ),

      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: primaryGreen,
          minimumSize: const Size(64, 52),
          side: const BorderSide(color: outlineSoft, width: 1.4),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          shape: roundedMd,
          textStyle: _heebo(16, FontWeight.w700, primaryGreen),
        ),
      ),

      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(minTap, minTap),
          iconSize: 26,
        ),
      ),

      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: primaryGreen,
        foregroundColor: Colors.white,
        elevation: 4,
        extendedTextStyle: _heebo(17, FontWeight.w700, Colors.white),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
        ),
      ),

      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        isDense: false,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: const BorderSide(color: outlineSoft),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: const BorderSide(color: outlineSoft),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: const BorderSide(color: primaryGreen, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: const BorderSide(color: danger),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: const BorderSide(color: danger, width: 2),
        ),
        labelStyle: _heebo(16, FontWeight.w500, textSecondary),
        floatingLabelStyle: _heebo(16, FontWeight.w600, primaryGreen),
        hintStyle: _heebo(16, FontWeight.w400, textSecondary.withOpacity(0.7)),
        prefixIconColor: primaryGreen,
        suffixIconColor: textSecondary,
      ),

      cardTheme: CardThemeData(
        color: surfaceWhite,
        elevation: 0,
        shadowColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusLg),
          side: BorderSide(color: outlineSoft.withOpacity(0.8)),
        ),
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      ),

      iconTheme: const IconThemeData(color: primaryGreen, size: 24),

      listTileTheme: ListTileThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
        ),
        minVerticalPadding: 10,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        selectedTileColor: primaryGreen.withOpacity(0.10),
        selectedColor: primaryGreen,
        iconColor: primaryGreen,
        textColor: textPrimary,
        titleTextStyle: _heebo(17, FontWeight.w600, textPrimary),
        subtitleTextStyle: _heebo(15, FontWeight.w400, textSecondary),
      ),

      chipTheme: ChipThemeData(
        backgroundColor: surfaceMuted,
        disabledColor: surfaceMuted,
        selectedColor: primaryGreen.withOpacity(0.14),
        secondarySelectedColor: primaryGreen.withOpacity(0.2),
        checkmarkColor: primaryGreen,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        labelStyle: _heebo(15, FontWeight.w600, textPrimary),
        secondaryLabelStyle: _heebo(15, FontWeight.w600, textPrimary),
        brightness: Brightness.light,
        side: const BorderSide(color: outlineSoft),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusSm),
        ),
      ),

      dialogTheme: DialogThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(26),
        ),
        titleTextStyle: _heebo(21, FontWeight.w700, textPrimary),
        contentTextStyle: _heebo(16, FontWeight.w400, textPrimary, height: 1.45),
      ),

      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),

      drawerTheme: const DrawerThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.horizontal(left: Radius.circular(28)),
        ),
      ),

      tabBarTheme: TabBarThemeData(
        labelColor: primaryGreen,
        unselectedLabelColor: textSecondary,
        indicatorColor: primaryGreen,
        labelStyle: _heebo(16, FontWeight.w700, primaryGreen),
        unselectedLabelStyle: _heebo(16, FontWeight.w500, textSecondary),
      ),

      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? Colors.white : Colors.white,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected)
              ? primaryGreen
              : const Color(0xFFB9C4BE),
        ),
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),

      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        side: const BorderSide(color: Color(0xFF8A9A91), width: 1.6),
        fillColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? primaryGreen : null,
        ),
      ),

      popupMenuTheme: PopupMenuThemeData(
        color: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: roundedMd,
        textStyle: _heebo(16, FontWeight.w500, textPrimary),
      ),

      dropdownMenuTheme: DropdownMenuThemeData(
        textStyle: _heebo(16, FontWeight.w500, textPrimary),
      ),

      dividerTheme: const DividerThemeData(
        color: outlineSoft,
        thickness: 1,
        space: 24,
      ),

      progressIndicatorTheme:
          const ProgressIndicatorThemeData(color: primaryGreen),

      snackBarTheme: SnackBarThemeData(
        backgroundColor: const Color(0xFF14261D),
        contentTextStyle: _heebo(16, FontWeight.w600, Colors.white),
        behavior: SnackBarBehavior.floating,
        insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
        ),
      ),

      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: Colors.black.withOpacity(0.85),
          borderRadius: BorderRadius.circular(10),
        ),
        textStyle: _heebo(14, FontWeight.w500, Colors.white),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      ),
    );
  }
}
