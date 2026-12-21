import 'package:flutter/material.dart';

/// Brand tokens, in the same shape and with the same names as the Realtor
/// Platform's tenant config (tenants/<id>.json → packages/tokens → packages/ui),
/// so both products look like one family and an agency's brand can be swapped
/// in one place. Default: the Realtime Estates palette, Poppins + Inter.
class BrandTokens {
  const BrandTokens({
    this.primary = 0xFF5E0202,
    this.onPrimary = 0xFFFFFFFF,
    this.primarySoft = 0xFFEFE6E6,
    this.accent = 0xFFD1992A,
    this.onAccent = 0xFF000000,
    this.accentText = 0xFF8A6418,
    this.ink = 0xFF1A1A1A,
    this.text = 0xFF4D4D4D,
    this.textMuted = 0xFF717171,
    this.border = 0xFFE3E3E3,
    this.borderStrong = 0xFFCECECE,
    this.surface = 0xFFFFFFFF,
    this.background = 0xFFF5F5F6,
    this.surfaceAlt = 0xFFF3F3F3,
    this.info = 0xFF0055FF,
    this.success = 0xFF28622A,
    this.error = 0xFFC62828,
    this.displayFont = 'Poppins',
    this.bodyFont = 'Inter',
    this.radiusSm = 6,
    this.radiusMd = 12,
    this.radiusPill = 999,
  });

  final int primary, onPrimary, primarySoft, accent, onAccent, accentText, ink, text, textMuted;
  final int border, borderStrong, surface, background, surfaceAlt, info, success, error;
  final String displayFont, bodyFont;
  final double radiusSm, radiusMd, radiusPill;
}

const brandTokens = BrandTokens();

/// Colours Material's ColorScheme has no slot for, plus the money/ageing
/// palette this product needs. Read with `context.brand`.
@immutable
class BrandExtension extends ThemeExtension<BrandExtension> {
  const BrandExtension({
    required this.primarySoft,
    required this.accent,
    required this.onAccent,
    required this.accentText,
    required this.textMuted,
    required this.borderStrong,
    required this.surfaceAlt,
    required this.info,
    required this.success,
    required this.warning,
    required this.danger,
    required this.radiusSm,
    required this.radiusMd,
  });

  final Color primarySoft, accent, onAccent, accentText, textMuted, borderStrong, surfaceAlt;
  final Color info, success, warning, danger;
  final double radiusSm, radiusMd;

  /// Panels and stat cards: a little rounder than inputs, as in the Realtor admin.
  double get radiusCard => radiusMd + 4;

  @override
  BrandExtension copyWith() => this;

  @override
  BrandExtension lerp(BrandExtension? other, double t) {
    if (other == null) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return BrandExtension(
      primarySoft: l(primarySoft, other.primarySoft),
      accent: l(accent, other.accent),
      onAccent: l(onAccent, other.onAccent),
      accentText: l(accentText, other.accentText),
      textMuted: l(textMuted, other.textMuted),
      borderStrong: l(borderStrong, other.borderStrong),
      surfaceAlt: l(surfaceAlt, other.surfaceAlt),
      info: l(info, other.info),
      success: l(success, other.success),
      warning: l(warning, other.warning),
      danger: l(danger, other.danger),
      radiusSm: radiusSm,
      radiusMd: radiusMd,
    );
  }
}

extension BrandContext on BuildContext {
  BrandExtension get brand => Theme.of(this).extension<BrandExtension>()!;
}

/// The app theme. The only place colours enter Flutter.
ThemeData buildBrandTheme([BrandTokens b = brandTokens]) {
  Color c(int v) => Color(v);
  final scheme = ColorScheme.light(
    primary: c(b.primary),
    onPrimary: c(b.onPrimary),
    primaryContainer: c(b.primarySoft),
    onPrimaryContainer: c(b.primary),
    secondary: c(b.accent),
    onSecondary: c(b.onAccent),
    secondaryContainer: c(b.primarySoft),
    onSecondaryContainer: c(b.primary),
    tertiary: c(b.accentText),
    surface: c(b.surface),
    onSurface: c(b.ink),
    onSurfaceVariant: c(b.textMuted),
    surfaceContainerLowest: c(b.surface),
    surfaceContainerLow: c(b.surface),
    surfaceContainer: c(b.surface),
    surfaceContainerHigh: c(b.surface),
    surfaceContainerHighest: c(b.surfaceAlt),
    outline: c(b.borderStrong),
    outlineVariant: c(b.border),
    error: c(b.error),
    onError: c(b.onPrimary),
    errorContainer: const Color(0xFFFDECEC),
    onErrorContainer: const Color(0xFF8C1D1D),
  );

  TextStyle s(double size, FontWeight w, {String? font, int? color, double? spacing}) => TextStyle(
        fontFamily: font ?? b.bodyFont,
        fontSize: size,
        fontWeight: w,
        color: c(color ?? b.text),
        height: 1.4,
        letterSpacing: spacing,
      );

  final text = TextTheme(
    displaySmall: s(32, FontWeight.w700, font: b.displayFont, color: b.ink),
    headlineMedium: s(24, FontWeight.w700, font: b.displayFont, color: b.ink),
    headlineSmall: s(22, FontWeight.w700, font: b.displayFont, color: b.ink),
    titleLarge: s(20, FontWeight.w600, font: b.displayFont, color: b.ink),
    titleMedium: s(16, FontWeight.w600, color: b.ink),
    titleSmall: s(14, FontWeight.w600, color: b.ink),
    bodyLarge: s(16, FontWeight.w400),
    bodyMedium: s(14, FontWeight.w400),
    bodySmall: s(12, FontWeight.w400, color: b.textMuted),
    labelLarge: s(14, FontWeight.w600, color: b.ink),
    labelMedium: s(13, FontWeight.w500, color: b.textMuted),
    labelSmall: s(12, FontWeight.w500, color: b.textMuted),
  );

  final md = BorderRadius.circular(b.radiusMd);
  final sm = BorderRadius.circular(b.radiusSm);
  final border = BorderSide(color: c(b.border));

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: c(b.background),
    canvasColor: c(b.surface),
    fontFamily: b.bodyFont,
    textTheme: text,
    visualDensity: VisualDensity.standard,
    appBarTheme: AppBarTheme(
      backgroundColor: c(b.surface),
      foregroundColor: c(b.ink),
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0.5,
      shape: Border(bottom: border),
      titleTextStyle: text.titleLarge?.copyWith(fontSize: 18),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 44),
        padding: const EdgeInsets.symmetric(horizontal: 18),
        shape: RoundedRectangleBorder(borderRadius: sm),
        textStyle: text.labelLarge,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 44),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        shape: RoundedRectangleBorder(borderRadius: sm),
        side: BorderSide(color: c(b.borderStrong)),
        foregroundColor: c(b.ink),
        textStyle: text.labelLarge,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: c(b.primary),
        shape: RoundedRectangleBorder(borderRadius: sm),
        textStyle: text.labelLarge,
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        elevation: 0,
        backgroundColor: c(b.primarySoft),
        foregroundColor: c(b.primary),
        minimumSize: const Size(64, 44),
        shape: RoundedRectangleBorder(borderRadius: sm),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        selectedBackgroundColor: c(b.primarySoft),
        selectedForegroundColor: c(b.primary),
        side: BorderSide(color: c(b.borderStrong)),
        shape: RoundedRectangleBorder(borderRadius: sm),
      ),
    ),
    // Labels inside the top of the box (FieldBoxBorder), not cut by its edge,
    // and an even gap between fields: text fields, dropdowns, date fields.
    inputDecorationTheme: _inputTheme(b, text),
    dropdownMenuTheme: DropdownMenuThemeData(inputDecorationTheme: _inputTheme(b, text)),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(b.radiusPill)),
      side: BorderSide(color: c(b.borderStrong)),
      backgroundColor: c(b.surface),
      selectedColor: c(b.primarySoft),
      checkmarkColor: c(b.primary),
      labelStyle: text.bodyMedium?.copyWith(color: c(b.ink)),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
    ),
    cardTheme: CardThemeData(
      color: c(b.surface),
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(b.radiusMd + 4), side: border),
      margin: EdgeInsets.zero,
    ),
    listTileTheme: ListTileThemeData(
      iconColor: c(b.textMuted),
      titleTextStyle: text.bodyMedium?.copyWith(color: c(b.ink), fontWeight: FontWeight.w600),
      subtitleTextStyle: text.bodySmall,
      shape: RoundedRectangleBorder(borderRadius: md),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c(b.surface),
      // Narrow side margins so forms keep their width on phones.
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      surfaceTintColor: Colors.transparent,
      // Every pop-up: soft rounded corners, content clipped to them.
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(b.radiusMd + 8)),
      clipBehavior: Clip.antiAlias,
      titleTextStyle: text.titleLarge,
    ),
    // The calendar inside pickDate (ui/date_picker.dart), and any stray showDatePicker.
    datePickerTheme: DatePickerThemeData(
      backgroundColor: c(b.surface),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(b.radiusMd + 8)),
      headerBackgroundColor: c(b.surface),
      headerForegroundColor: c(b.ink),
      headerHeadlineStyle: text.titleLarge,
      headerHelpStyle: text.labelSmall,
      weekdayStyle: text.labelSmall?.copyWith(fontWeight: FontWeight.w600),
      dayStyle: text.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
      dayShape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(b.radiusMd - 2))),
      dayForegroundColor: WidgetStateProperty.resolveWith((st) {
        if (st.contains(WidgetState.disabled)) return c(b.borderStrong);
        if (st.contains(WidgetState.selected)) return c(b.onPrimary);
        return c(b.ink);
      }),
      dayBackgroundColor: WidgetStateProperty.resolveWith(
          (st) => st.contains(WidgetState.selected) ? c(b.primary) : Colors.transparent),
      dayOverlayColor: WidgetStatePropertyAll(c(b.primary).withValues(alpha: 0.08)),
      todayForegroundColor: WidgetStateProperty.resolveWith((st) {
        if (st.contains(WidgetState.selected)) return c(b.onPrimary);
        if (st.contains(WidgetState.disabled)) return c(b.borderStrong);
        return c(b.primary);
      }),
      todayBackgroundColor: WidgetStateProperty.resolveWith(
          (st) => st.contains(WidgetState.selected) ? c(b.primary) : c(b.primarySoft)),
      todayBorder: BorderSide.none,
      yearStyle: text.bodyMedium?.copyWith(fontWeight: FontWeight.w500),
      yearForegroundColor: WidgetStateProperty.resolveWith(
          (st) => st.contains(WidgetState.selected) ? c(b.onPrimary) : c(b.ink)),
      yearBackgroundColor: WidgetStateProperty.resolveWith(
          (st) => st.contains(WidgetState.selected) ? c(b.primary) : Colors.transparent),
      dividerColor: c(b.border),
      confirmButtonStyle: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: sm)),
      cancelButtonStyle: TextButton.styleFrom(foregroundColor: c(b.text)),
    ),
    // Slim scrollbars with rounded ends everywhere (pop-ups also give theirs a lane: PopupBody).
    scrollbarTheme: ScrollbarThemeData(
      radius: const Radius.circular(3),
      thickness: const WidgetStatePropertyAll(6),
      thumbColor: WidgetStatePropertyAll(c(b.textMuted).withValues(alpha: 0.45)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c(b.surface),
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(b.radiusMd + 8))),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c(b.surface),
      surfaceTintColor: Colors.transparent,
      indicatorColor: c(b.primarySoft),
      height: 66,
      elevation: 0,
      iconTheme: WidgetStateProperty.resolveWith(
          (st) => IconThemeData(color: st.contains(WidgetState.selected) ? c(b.primary) : c(b.textMuted), size: 22)),
      labelTextStyle: WidgetStateProperty.resolveWith((st) => text.labelSmall?.copyWith(
          color: st.contains(WidgetState.selected) ? c(b.primary) : c(b.textMuted),
          fontWeight: st.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500)),
    ),
    drawerTheme: DrawerThemeData(backgroundColor: c(b.surface), surfaceTintColor: Colors.transparent),
    popupMenuTheme: PopupMenuThemeData(
      color: c(b.surface),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: md, side: border),
    ),
    dataTableTheme: DataTableThemeData(
      headingTextStyle: text.labelMedium?.copyWith(fontWeight: FontWeight.w600),
      dataTextStyle: text.bodyMedium?.copyWith(color: c(b.ink)),
      dividerThickness: 0.6,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: c(b.primary), linearTrackColor: c(b.primarySoft)),
    dividerTheme: DividerThemeData(color: c(b.border), space: 1),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: c(b.ink), borderRadius: sm),
      textStyle: text.bodySmall?.copyWith(color: Colors.white),
    ),
    snackBarTheme: SnackBarThemeData(
      showCloseIcon: true,
      behavior: SnackBarBehavior.floating,
      backgroundColor: c(b.ink),
      shape: RoundedRectangleBorder(borderRadius: md),
    ),
    extensions: [
      BrandExtension(
        primarySoft: c(b.primarySoft),
        accent: c(b.accent),
        onAccent: c(b.onAccent),
        accentText: c(b.accentText),
        textMuted: c(b.textMuted),
        borderStrong: c(b.borderStrong),
        surfaceAlt: c(b.surfaceAlt),
        info: c(b.info),
        success: c(b.success),
        warning: const Color(0xFFB45309),
        danger: c(b.error),
        radiusSm: b.radiusSm,
        radiusMd: b.radiusMd,
      ),
    ],
  );
}

InputDecorationTheme _inputTheme(BrandTokens b, TextTheme text) {
  Color c(int v) => Color(v);
  final r = BorderRadius.circular(b.radiusSm + 2);
  FieldBoxBorder box(Color color, [double w = 1]) =>
      FieldBoxBorder(borderRadius: r, borderSide: BorderSide(color: color, width: w));
  return InputDecorationTheme(
    filled: true,
    fillColor: c(b.surface),
    isDense: true,
    floatingLabelBehavior: FloatingLabelBehavior.always,
    // Top padding = gap above the box + room inside it.
    contentPadding: const EdgeInsets.fromLTRB(14, fieldGap + 11, 14, 11),
    border: box(c(b.borderStrong)),
    enabledBorder: box(c(b.borderStrong)),
    disabledBorder: box(c(b.border)),
    focusedBorder: box(c(b.primary), 1.6),
    errorBorder: box(c(b.error)),
    focusedErrorBorder: box(c(b.error), 1.6),
    hintStyle: text.bodyMedium?.copyWith(color: c(b.textMuted)),
    labelStyle: text.bodyMedium?.copyWith(color: c(b.ink), fontWeight: FontWeight.w600),
    // Flutter shrinks a floating label to 75%; 18 * 0.75 ≈ 13.5px on screen.
    floatingLabelStyle: WidgetStateTextStyle.resolveWith((st) => TextStyle(
          fontFamily: b.bodyFont,
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: st.contains(WidgetState.error)
              ? c(b.error)
              : st.contains(WidgetState.focused)
                  ? c(b.primary)
                  : c(b.ink),
        )),
    helperStyle: text.bodySmall,
    helperMaxLines: 2,
    errorMaxLines: 2,
    prefixIconConstraints: const BoxConstraints(minWidth: 40, minHeight: 40),
    suffixIconConstraints: const BoxConstraints(minWidth: 40, minHeight: 40),
    errorStyle: text.bodySmall?.copyWith(color: c(b.error)),
    counterStyle: text.bodySmall,
    prefixIconColor: c(b.textMuted),
    suffixIconColor: c(b.textMuted),
  );
}

/// Input border for every field in the app. It is not an "outline" border to
/// Flutter, so the label sits whole inside the top of the box (never cut by
/// the border line), and it paints the box (and its fill) [topGap] below the
/// field's top, so fields stacked in a Column get an even gap without each
/// form adding spacers.
class FieldBoxBorder extends InputBorder {
  const FieldBoxBorder({
    super.borderSide = const BorderSide(),
    this.borderRadius = const BorderRadius.all(Radius.circular(6)),
    this.topGap = fieldGap,
  });

  final BorderRadius borderRadius;
  final double topGap;

  @override
  bool get isOutline => false;

  @override
  FieldBoxBorder copyWith({BorderSide? borderSide, BorderRadius? borderRadius, double? topGap}) =>
      FieldBoxBorder(
        borderSide: borderSide ?? this.borderSide,
        borderRadius: borderRadius ?? this.borderRadius,
        topGap: topGap ?? this.topGap,
      );

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.all(borderSide.width);

  @override
  FieldBoxBorder scale(double t) => FieldBoxBorder(
      borderSide: borderSide.scale(t), borderRadius: borderRadius * t, topGap: topGap * t);

  Rect _box(Rect rect) => Rect.fromLTRB(rect.left, rect.top + topGap, rect.right, rect.bottom);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => Path()
    ..addRRect(borderRadius.resolve(textDirection).toRRect(_box(rect)).deflate(borderSide.width));

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(borderRadius.resolve(textDirection).toRRect(_box(rect)));

  @override
  void paint(Canvas canvas, Rect rect,
      {double? gapStart, double gapExtent = 0.0, double gapPercentage = 0.0, TextDirection? textDirection}) {
    final rrect = borderRadius.resolve(textDirection).toRRect(_box(rect));
    canvas.drawRRect(rrect.deflate(borderSide.strokeInset), borderSide.toPaint());
  }

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) => a is FieldBoxBorder
      ? FieldBoxBorder(
          borderSide: BorderSide.lerp(a.borderSide, borderSide, t),
          borderRadius: BorderRadius.lerp(a.borderRadius, borderRadius, t)!,
          topGap: topGap)
      : super.lerpFrom(a, t);

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) => b is FieldBoxBorder
      ? FieldBoxBorder(
          borderSide: BorderSide.lerp(borderSide, b.borderSide, t),
          borderRadius: BorderRadius.lerp(borderRadius, b.borderRadius, t)!,
          topGap: topGap)
      : super.lerpTo(b, t);

  @override
  bool operator ==(Object other) =>
      other is FieldBoxBorder &&
      other.borderSide == borderSide &&
      other.borderRadius == borderRadius &&
      other.topGap == topGap;

  @override
  int get hashCode => Object.hash(borderSide, borderRadius, topGap);
}

/// Gap above each input box, so stacked fields never touch.
const double fieldGap = 14;

/// For an unlabelled field in a toolbar (search, filter): same box, but no
/// gap above it, so it lines up with the buttons and chips beside it.
InputDecoration toolbarInput(BuildContext context, {String? hint, IconData? icon}) {
  final t = Theme.of(context).inputDecorationTheme;
  FieldBoxBorder flat(InputBorder? b) => (b as FieldBoxBorder).copyWith(topGap: 0);
  return InputDecoration(
    hintText: hint,
    prefixIcon: icon == null ? null : Icon(icon, size: 20),
    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    border: flat(t.border),
    enabledBorder: flat(t.enabledBorder),
    focusedBorder: flat(t.focusedBorder),
    disabledBorder: flat(t.disabledBorder),
  );
}
