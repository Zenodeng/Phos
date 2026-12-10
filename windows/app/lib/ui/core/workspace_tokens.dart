import 'package:flutter/material.dart';

class WorkspaceTokens {
  // Brand champagne gold #C9A876 — sole accent color across Phos
  static const Color gold = Color(0xFFC9A876);
  static const Color goldBright = Color(0xFFDFC191);
  static const Color goldMuted = Color(0x4DC9A876);

  static const double panelRadius = 18.0;
  static const double capsuleRadius = 18.0;
  static const double railRadius = 15.0;
  static const double controlRadius = 6.0;
  static const double toolHeight = 36.0;
  static const double buttonSide = 28.0;
  static const double statusHeight = 26.0;

  static const double textMeta = 10.5;
  static const double textParam = 12.0;
  static const double textGroup = 12.5;
  static const double textPanel = 14.0;
  static const double textDialog = 18.0;

  // Dynamic colors for dark (default) and light modes
  static Color canvasBg(bool dark) =>
      dark ? const Color(0xFF0E0E0F) : const Color(0xFFE3E3E5);
  static Color chrome(bool dark) =>
      dark ? const Color(0xFF1A1A1C) : const Color(0xFFF2F2F4);
  static Color statusBarBg(bool dark) =>
      dark ? const Color(0xE6111113) : const Color(0xE6F2F2F5);
  static Color primaryText(bool dark) =>
      dark ? const Color(0xFFF5F5F7) : const Color(0xFF1A1A1C);
  static Color secondaryText(bool dark) =>
      dark ? const Color(0xFFA8A8B0) : const Color(0xFF3C3C43);
  static Color tertiaryText(bool dark) =>
      dark ? const Color(0xFF72727B) : const Color(0xFF5A5A64);
  static Color hairline(bool dark) =>
      dark ? const Color(0x22FFFFFF) : const Color(0x26000000);
  static Color readoutFill(bool dark) =>
      dark ? const Color(0xA6232327) : const Color(0xE0FFFFFF);
  static Color wellFill(bool dark) =>
      dark ? const Color(0xC80D0D10) : const Color(0xCCFFFFFF);
  static Color cardFill(bool dark) =>
      dark ? const Color(0x521E1E22) : const Color(0x99FFFFFF);
  static Color error(bool dark) =>
      dark ? const Color(0xFFFF8A8E) : const Color(0xFFB81822);
  static Color success(bool dark) =>
      dark ? const Color(0xFF5DD88B) : const Color(0xFF1F7A46);
  static Color sliderTrack(bool dark) =>
      dark ? const Color(0x3DFFFFFF) : const Color(0x33000000);
  static Color sliderThumb(bool dark) =>
      dark ? const Color(0xFFF2F2F5) : const Color(0xFFFFFFFF);
}

class PhosTheme {
  static ThemeData build({required bool dark}) {
    final base = dark ? ThemeData.dark(useMaterial3: true) : ThemeData.light(useMaterial3: true);
    return base.copyWith(
      scaffoldBackgroundColor: WorkspaceTokens.canvasBg(dark),
      colorScheme: (dark ? const ColorScheme.dark() : const ColorScheme.light())
          .copyWith(
            primary: WorkspaceTokens.gold,
            onPrimary: const Color(0xFF201810),
            secondary: WorkspaceTokens.gold,
            surface: dark ? const Color(0xFF171719) : const Color(0xFFF5F5F7),
          ),
      textTheme: base.textTheme.apply(
        fontFamily: 'Segoe UI Variable',
        fontFamilyFallback: const ['Microsoft YaHei UI', 'PingFang SC', 'Segoe UI', 'sans-serif'],
        bodyColor: WorkspaceTokens.primaryText(dark),
        displayColor: WorkspaceTokens.primaryText(dark),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 500),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: dark ? const Color(0xE81A1A1E) : const Color(0xF0FFFFFF),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: dark ? const Color(0x2EFFFFFF) : const Color(0x22000000),
            width: 0.7,
          ),
          boxShadow: const [
            BoxShadow(color: Color(0x55000000), blurRadius: 14, offset: Offset(0, 6)),
          ],
        ),
        textStyle: TextStyle(
          fontSize: 11,
          color: WorkspaceTokens.primaryText(dark),
          fontWeight: FontWeight.w500,
        ),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thickness: WidgetStateProperty.all(5),
        radius: const Radius.circular(3),
        thumbColor: WidgetStateProperty.all(
          dark ? const Color(0x40FFFFFF) : const Color(0x38000000),
        ),
      ),
    );
  }
}
