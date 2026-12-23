import 'package:flutter/material.dart';

import 'theme.dart';

/// Screen widths. Below [phone] the admin gets a bottom bar and one column.
abstract final class Breakpoints {
  static const phone = 700.0;
  static const wide = 1100.0;
}

bool isPhone(BuildContext context) => MediaQuery.sizeOf(context).width < Breakpoints.phone;

/// Side padding for a page: tighter on phones.
EdgeInsets pagePadding(BuildContext context) =>
    isPhone(context) ? const EdgeInsets.fromLTRB(16, 16, 16, 24) : const EdgeInsets.fromLTRB(28, 24, 28, 32);

/// The product mark: a maroon tile with a building, beside the agency name.
class AppMark extends StatelessWidget {
  const AppMark({super.key, this.size = 36, this.onDark = false});
  final double size;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final b = context.brand;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: onDark ? scheme.onPrimary.withValues(alpha: 0.14) : scheme.primary,
        borderRadius: BorderRadius.circular(size * 0.28),
      ),
      child: Stack(alignment: Alignment.center, children: [
        Icon(Icons.apartment_rounded, size: size * 0.6, color: onDark ? scheme.onPrimary : scheme.onPrimary),
        Positioned(
          right: size * 0.14,
          top: size * 0.14,
          child: Container(
            width: size * 0.18,
            height: size * 0.18,
            decoration: BoxDecoration(color: b.accent, shape: BoxShape.circle),
          ),
        ),
      ]),
    );
  }
}

/// Page title, one line on what the page is for, and the page's actions.
class PageHeader extends StatelessWidget {
  const PageHeader({super.key, required this.title, this.subtitle, this.actions = const [], this.leading, this.inAppBar = true});
  final String title;

  /// The page sits under an app bar that shows its title on phones.
  final bool inAppBar;
  final String? subtitle;
  final List<Widget> actions;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final phone = isPhone(context);
    // On phones the app bar already names the page; keep only the line under it.
    final showTitle = !phone || !inAppBar;
    final heading = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      if (showTitle) Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(child: Text(title, style: phone ? t.headlineSmall?.copyWith(fontSize: 20) : t.headlineSmall)),
        if (leading != null) ...[const SizedBox(width: 12), leading!],
      ]),
      if (subtitle != null) ...[
        if (showTitle) const SizedBox(height: 2),
        Text(subtitle!, style: t.bodyMedium?.copyWith(color: context.brand.textMuted)),
      ],
    ]);
    return Padding(
      padding: EdgeInsets.only(bottom: phone ? 14 : 20),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 16,
        runSpacing: 12,
        children: [heading, if (actions.isNotEmpty) Wrap(spacing: 8, runSpacing: 8, children: actions)],
      ),
    );
  }
}

/// A white card with a hairline border and an optional heading row.
class Panel extends StatelessWidget {
  const Panel({super.key, this.title, this.subtitle, this.action, this.padding, this.color, required this.child});
  final String? title, subtitle;
  final Widget? action;
  final EdgeInsetsGeometry? padding;
  final Color? color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color ?? scheme.surface,
        borderRadius: BorderRadius.circular(b.radiusCard),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: padding ?? EdgeInsets.all(isPhone(context) ? 16 : 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          if (title != null) ...[
            Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(title!, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                  if (subtitle != null) Text(subtitle!, style: t.bodySmall),
                ]),
              ),
              if (action != null) action!,
            ]),
            const SizedBox(height: 12),
          ],
          child,
        ]),
      ),
    );
  }
}

enum StatTone { normal, attention, bad, good }

/// One headline number: what it is, the number, what it means.
class StatCard extends StatelessWidget {
  const StatCard({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    this.caption,
    this.tone = StatTone.normal,
    this.onTap,
  });
  final IconData icon;
  final String label, value;
  final String? caption;
  final StatTone tone;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final phone = isPhone(context);
    final (bubble, onBubble, valueColor) = switch (tone) {
      StatTone.attention => (b.accent, b.onAccent, scheme.onSurface),
      StatTone.bad => (const Color(0xFFFBE9E7), b.danger, b.danger),
      StatTone.good => (const Color(0xFFE6F0E6), b.success, scheme.onSurface),
      StatTone.normal => (b.primarySoft, scheme.primary, scheme.onSurface),
    };
    final r = BorderRadius.circular(b.radiusCard);
    Widget card(bool showIcon) => Material(
      color: scheme.surface,
      borderRadius: r,
      child: InkWell(
        onTap: onTap,
        borderRadius: r,
        child: Ink(
          decoration: BoxDecoration(borderRadius: r, border: Border.all(color: scheme.outlineVariant)),
          padding: EdgeInsets.all(phone ? 14 : 20),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.bodyMedium?.copyWith(color: b.textMuted, fontWeight: FontWeight.w600, fontSize: phone ? 12.5 : 14)),
                SizedBox(height: phone ? 4 : 8),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(value,
                      style: (phone ? t.titleLarge : t.headlineMedium)
                          ?.copyWith(fontWeight: FontWeight.w800, color: valueColor, fontFeatures: const [FontFeature.tabularFigures()])),
                ),
                if (caption != null) ...[
                  const SizedBox(height: 2),
                  Text(caption!, style: t.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
                ],
              ]),
            ),
            if (showIcon) ...[
              const SizedBox(width: 8),
              DecoratedBox(
                decoration: BoxDecoration(color: bubble, shape: BoxShape.circle),
                child: Padding(padding: const EdgeInsets.all(10), child: Icon(icon, size: 22, color: onBubble)),
              ),
            ] else if (!phone)
              Icon(icon, size: 20, color: onBubble == b.onAccent ? b.accentText : onBubble),
          ]),
        ),
      ),
    );
    // Phones lay the cards out in a sideways row sized by IntrinsicHeight, which a
    // LayoutBuilder cannot answer (the cards used to vanish there); phones never show the icon anyway.
    if (phone) return card(false);
    // Narrow tiles drop the icon so the label and number keep their room.
    return LayoutBuilder(builder: (context, box) => card(box.maxWidth >= 250));
  }
}

/// Stat cards in an even grid: 2 across on phones, up to [maxAcross] on wide screens.
class StatGrid extends StatelessWidget {
  const StatGrid({super.key, required this.children, this.maxAcross = 4});
  final List<Widget> children;
  final int maxAcross;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      // Phones: one row that scrolls sideways, so the page's own content starts above the fold.
      if (w < Breakpoints.phone && children.length > 3) {
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          child: IntrinsicHeight(
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final (i, c) in children.indexed) ...[
                if (i > 0) const SizedBox(width: 10),
                SizedBox(width: (w - 10) / 2.15, child: c),
              ],
            ]),
          ),
        );
      }
      var across = w >= 1040 ? maxAcross : (w >= 760 ? 3 : 2);
      if (across > children.length) across = children.length;
      final gap = w < Breakpoints.phone ? 10.0 : 16.0;
      final tile = (w - gap * (across - 1)) / across;
      // An odd one out on the last row of a two-across grid takes the full width.
      final lastFull = across == 2 && children.length.isOdd;
      return Wrap(spacing: gap, runSpacing: gap, children: [
        for (final (i, c) in children.indexed) SizedBox(width: lastFull && i == children.length - 1 ? w : tile, child: c),
      ]);
    });
  }
}

/// Two panels side by side on wide screens, stacked on narrow ones.
class TwoUp extends StatelessWidget {
  const TwoUp({super.key, required this.left, required this.right, this.flexLeft = 1, this.flexRight = 1, this.breakAt = 900});
  final Widget left, right;
  final int flexLeft, flexRight;
  final double breakAt;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
        const gap = 16.0;
        if (box.maxWidth < breakAt) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [left, const SizedBox(height: gap), right]);
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(flex: flexLeft, child: left),
          const SizedBox(width: gap),
          Expanded(flex: flexRight, child: right),
        ]);
      });
}

/// A small rounded label: status, ageing, flags.
class StatusPill extends StatelessWidget {
  const StatusPill({super.key, required this.label, required this.color, this.icon, this.filled = false});
  final String label;
  final Color color;
  final IconData? icon;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: filled ? color : color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null) ...[Icon(icon, size: 13, color: filled ? Colors.white : color), const SizedBox(width: 4)],
          Text(label, style: t.labelSmall?.copyWith(color: filled ? Colors.white : color, fontWeight: FontWeight.w700)),
        ]),
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.line});
  final IconData icon;
  final String line;

  @override
  Widget build(BuildContext context) {
    final b = context.brand;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28),
      child: Column(children: [
        Icon(icon, color: b.textMuted, size: 30),
        const SizedBox(height: 8),
        Text(line, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: b.textMuted)),
      ]),
    );
  }
}

/// A row in a panel list: a leading label, the main text, and a trailing value.
class ListRow extends StatelessWidget {
  const ListRow({super.key, this.leading, required this.title, this.subtitle, this.subtitleLines = 1, this.trailing, this.onTap});
  final Widget? leading;
  final String title;
  final String? subtitle;
  final int subtitleLines;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(context.brand.radiusSm),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
        child: Row(children: [
          if (leading != null) ...[leading!, const SizedBox(width: 12)],
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w600)),
              if (subtitle != null) Text(subtitle!, maxLines: subtitleLines, overflow: TextOverflow.ellipsis, style: t.bodySmall),
            ]),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
        ]),
      ),
    );
  }
}

/// A unit code in a soft rounded box, e.g. KS-3.
class CodeBadge extends StatelessWidget {
  const CodeBadge(this.code, {super.key, this.width = 64});
  final String code;
  final double width;

  @override
  Widget build(BuildContext context) {
    final b = context.brand;
    return Container(
      width: width,
      padding: const EdgeInsets.symmetric(vertical: 5),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusSm)),
      child: Text(code, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w700)),
    );
  }
}

/// Filter chips in a row that scrolls sideways on phones instead of wrapping.
class ChipRow<T> extends StatelessWidget {
  const ChipRow({super.key, required this.options, required this.selected, required this.onSelected});
  final Map<T, String> options;
  final T selected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final chips = [
      for (final e in options.entries)
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: FilterChip(
            label: Text(e.value),
            selected: e.key == selected,
            showCheckmark: true,
            onSelected: (_) => onSelected(e.key),
          ),
        ),
    ];
    return SingleChildScrollView(scrollDirection: Axis.horizontal, child: Row(children: chips));
  }
}

/// Two or more form fields side by side; stacked on phones so none is cut short.
class FieldRow extends StatelessWidget {
  const FieldRow({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    if (isPhone(context)) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: children);
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (var i = 0; i < children.length; i++) ...[
        if (i > 0) const SizedBox(width: 12),
        Expanded(child: children[i]),
      ],
    ]);
  }
}

/// The tenant and caretaker apps are phone apps. On a wide screen they sit in
/// a centred phone-width column instead of stretching across the window, and
/// everything inside lays out as it would on a phone.
class PhoneColumn extends StatelessWidget {
  const PhoneColumn({super.key, required this.child, this.maxWidth = 520});
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      if (c.maxWidth <= maxWidth + 40) return child;
      final b = context.brand;
      final mq = MediaQuery.of(context);
      return ColoredBox(
        color: Color.lerp(b.surfaceAlt, Theme.of(context).colorScheme.primary, 0.04)!,
        child: Center(
          child: Container(
            width: maxWidth,
            decoration: BoxDecoration(
              border: Border.symmetric(vertical: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
              boxShadow: const [BoxShadow(color: Color(0x14000000), blurRadius: 24, offset: Offset(0, 4))],
            ),
            clipBehavior: Clip.hardEdge,
            child: MediaQuery(data: mq.copyWith(size: Size(maxWidth, mq.size.height)), child: child),
          ),
        ),
      );
    });
  }
}

/// A friendlier empty state: a tinted icon, a short heading, one line on what
/// will show here, and an optional action.
class FriendlyEmpty extends StatelessWidget {
  const FriendlyEmpty({super.key, required this.icon, required this.title, required this.line, this.action});
  final IconData icon;
  final String title, line;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 12),
      child: Column(children: [
        Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(color: scheme.primary.withValues(alpha: 0.08), shape: BoxShape.circle),
          child: Icon(icon, color: scheme.primary, size: 30),
        ),
        const SizedBox(height: 14),
        Text(title, textAlign: TextAlign.center, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 6),
        Text(line, textAlign: TextAlign.center, style: t.bodyMedium?.copyWith(color: context.brand.textMuted)),
        if (action != null) ...[const SizedBox(height: 16), action!],
      ]),
    );
  }
}

/// The close (X) button every pop-up shows in its top corner.
///
/// Put it [PopupGeometry.closeInset] from the pop-up's right edge: its centre
/// then lines up with the scrollbar of a [PopupBody] below it.
class PopupCloseButton extends StatelessWidget {
  const PopupCloseButton({super.key});

  @override
  Widget build(BuildContext context) => IconButton(
        key: const Key('popup-close'),
        tooltip: 'Close',
        // Always 40px, whatever the screen's density, so it lines up with the scrollbar.
        visualDensity: VisualDensity.standard,
        constraints: const BoxConstraints.tightFor(width: 40, height: 40),
        padding: EdgeInsets.zero,
        icon: const Icon(Icons.close_rounded),
        onPressed: () => Navigator.maybePop(context),
      );
}

/// How a pop-up lines up its close (X) button and scrollbar.
///
/// The X is a 40px button [closeInset] from the pop-up's right edge, so its
/// centre is 28px in. A [PopupBody] ends [closeInset] from the edge too, and
/// runs its scrollbar in a lane whose centre is [thumbCentre] in from the body's
/// edge: the same 28px. Content keeps [gutter] clear of the body's edge (24px from
/// the pop-up's edge, as on the left), or [lane] when there is a scrollbar.
abstract final class PopupGeometry {
  static const closeInset = 8.0;
  static const thumbCentre = 20.0;
  static const thickness = 6.0;
  static const gutter = 16.0;
  static const lane = 36.0;
  /// Corner radius of every dialog.
  static const radius = 20.0;
}

/// The scrolling part of a pop-up. Any vertical scroll view inside it gets a
/// slim, rounded scrollbar in its own lane, straight under the close (X) button,
/// and content never runs under the scrollbar. Without a scroll view, content
/// keeps the usual 24px from the pop-up's right edge.
///
/// Place it so its right edge is [PopupGeometry.closeInset] from the pop-up's edge.
class PopupBody extends StatefulWidget {
  const PopupBody({super.key, required this.child});
  final Widget child;

  @override
  State<PopupBody> createState() => _PopupBodyState();
}

class _PopupBodyState extends State<PopupBody> {
  final _lane = _PopupLane();

  @override
  void dispose() {
    _lane.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ScrollConfiguration(
        behavior: const PopupScrollBehavior(),
        child: _PopupLaneScope(
          lane: _lane,
          child: ListenableBuilder(
            listenable: _lane,
            // The scroll view in the lane makes its own gutter; anything else gets one here.
            builder: (context, child) => Padding(
              padding: EdgeInsets.only(right: _lane.taken ? 0 : PopupGeometry.gutter),
              child: child,
            ),
            child: widget.child,
          ),
        ),
      );
}

/// Which scroll view in a [PopupBody] owns the scrollbar lane (the outermost one).
class _PopupLane extends ChangeNotifier {
  Object? owner;
  bool taken = false;

  bool claim(Object who) {
    if (owner != null) return false;
    owner = who;
    _set(true);
    return true;
  }

  void release(Object who) {
    if (owner != who) return;
    owner = null;
    _set(false);
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _set(bool v) {
    if (taken == v) return;
    // Claimed while building: change the padding just after this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_disposed && taken != v && (v ? owner != null : owner == null)) {
        taken = v;
        notifyListeners();
      }
    });
  }
}

class _PopupLaneScope extends InheritedWidget {
  const _PopupLaneScope({required this.lane, required super.child});
  final _PopupLane lane;

  static _PopupLane? of(BuildContext context) => context.getInheritedWidgetOfExactType<_PopupLaneScope>()?.lane;

  @override
  bool updateShouldNotify(_PopupLaneScope old) => old.lane != lane;
}

/// A pop-up's list in [PopupBody] on a computer, so its scrollbar runs under
/// the X; on phones (bottom sheets) as it is.
Widget popupLane(bool phone, Widget child) => phone ? child : PopupBody(child: child);

/// Scrolling inside pop-ups: on a computer, a slim rounded scrollbar in its own
/// lane (see [PopupBody]); on phones, the usual scrolling with no lane.
class PopupScrollBehavior extends MaterialScrollBehavior {
  const PopupScrollBehavior();

  @override
  Widget buildScrollbar(BuildContext context, Widget child, ScrollableDetails details) {
    final desktop = switch (getPlatform(context)) {
      TargetPlatform.linux || TargetPlatform.macOS || TargetPlatform.windows => true,
      _ => false,
    };
    if (!desktop || axisDirectionToAxis(details.direction) != Axis.vertical) {
      return super.buildScrollbar(context, child, details);
    }
    return _LaneScrollbar(controller: details.controller, child: child);
  }
}

class _LaneScrollbar extends StatefulWidget {
  const _LaneScrollbar({required this.controller, required this.child});
  final ScrollController? controller;
  final Widget child;

  @override
  State<_LaneScrollbar> createState() => _LaneScrollbarState();
}

class _LaneScrollbarState extends State<_LaneScrollbar> {
  _PopupLane? _lane;
  bool _inLane = false;
  bool _overflows = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_lane == null) {
      _lane = _PopupLaneScope.of(context);
      _inLane = _lane?.claim(this) ?? false;
    }
  }

  @override
  void dispose() {
    _lane?.release(this);
    super.dispose();
  }

  bool _onMetrics(ScrollMetricsNotification n) {
    if (n.depth != 0) return false;
    final over = n.metrics.maxScrollExtent > 0.5;
    if (over != _overflows) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && over != _overflows) setState(() => _overflows = over);
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (!_inLane) {
      return Scrollbar(controller: widget.controller, radius: const Radius.circular(PopupGeometry.thickness / 2), child: widget.child);
    }
    const margin = PopupGeometry.thumbCentre - PopupGeometry.thickness / 2;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: _onMetrics,
      // The thumb's centre sits under the X; it stops short of the rounded corners.
      child: ScrollbarTheme(
        data: ScrollbarTheme.of(context).copyWith(crossAxisMargin: margin, mainAxisMargin: 4),
        child: Scrollbar(
          controller: widget.controller,
          thumbVisibility: _overflows,
          thickness: PopupGeometry.thickness,
          radius: const Radius.circular(PopupGeometry.thickness / 2),
          child: Padding(
            padding: EdgeInsets.only(right: _overflows ? PopupGeometry.lane : PopupGeometry.gutter),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// A dialog with a title, content and buttons, and a close (X) button beside
/// the title. Use it instead of [AlertDialog] so every dialog can be closed the
/// same way.
///
/// The title, X and buttons stay put; only the content scrolls, with its
/// scrollbar straight under the X ([PopupBody]). [scrollable] puts the content
/// in a scroll view; content with its own scroll view leaves it off.
class AppDialog extends StatelessWidget {
  const AppDialog({super.key, this.title, this.content, this.actions, this.scrollable = false});
  final Widget? title;
  final Widget? content;
  final List<Widget>? actions;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final body = content == null ? null : (scrollable ? SingleChildScrollView(child: content) : content!);
    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(24, 14, PopupGeometry.closeInset, 0),
      title: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
        Expanded(child: title ?? const SizedBox.shrink()),
        const SizedBox(width: 8),
        const PopupCloseButton(),
      ]),
      contentPadding: const EdgeInsets.fromLTRB(24, 12, PopupGeometry.closeInset, 8),
      content: body == null ? null : PopupBody(child: body),
      actionsPadding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
      actions: actions,
    );
  }
}

/// Opens a bottom sheet with a drag handle and a close (X) button in the top
/// corner. Every bottom sheet in the app opens through this.
///
/// [heightFactor] gives the sheet a fixed share of the screen height, for
/// sheets whose content scrolls on its own.
Future<T?> showAppSheet<T>(BuildContext context, {required WidgetBuilder builder, double? heightFactor}) =>
    showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: false,
      builder: (c) {
        Widget body = builder(c);
        if (heightFactor != null) {
          body = SizedBox(height: MediaQuery.sizeOf(c).height * heightFactor - 48, child: body);
        }
        return SheetFrame(child: body);
      },
    );

/// A bottom sheet's top bar (drag handle and close button) above its content.
class SheetFrame extends StatelessWidget {
  const SheetFrame({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
        height: 48,
        child: Stack(children: [
          Align(
            alignment: const Alignment(0, -0.3),
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(color: scheme.onSurfaceVariant.withValues(alpha: 0.4), borderRadius: BorderRadius.circular(2)),
            ),
          ),
          const Positioned(right: 6, top: 4, child: PopupCloseButton()),
        ]),
      ),
      Flexible(child: child),
    ]);
  }
}
