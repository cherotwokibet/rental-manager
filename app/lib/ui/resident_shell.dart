import 'package:flutter/material.dart';

import 'theme.dart';
import 'widgets.dart';

/// One place in the tenant or caretaker app.
class ResidentPlace {
  const ResidentPlace({required this.icon, required this.selectedIcon, required this.label, this.badge = 0});
  final IconData icon, selectedIcon;
  final String label;

  /// A count shown on the icon (open repairs), hidden at 0.
  final int badge;
}

/// The frame of the tenant and caretaker apps.
///
/// Phones (under [Breakpoints.phone]) get an app bar and a bottom bar, as
/// people use them in the hand. Laptops and tablets get a left side menu like
/// the office app, and the page uses the width: two columns where it helps,
/// grids of units, and dialogs in place of bottom sheets.
class ResidentShell extends StatelessWidget {
  const ResidentShell({
    super.key,
    required this.title,
    required this.subtitle,
    required this.roleLabel,
    required this.places,
    required this.selected,
    required this.onSelect,
    required this.body,
    required this.onSignOut,
    this.phoneBottom,
    this.sideExtra,
    this.footerName,
    this.footerLine,
  });

  final String title;
  final Widget subtitle;

  /// Small tag beside the title in the side menu: Tenant, Caretaker.
  final String roleLabel;
  final List<ResidentPlace> places;
  final int selected;
  final ValueChanged<int> onSelect;
  final Widget body;
  final VoidCallback onSignOut;

  /// Under the app bar on phones only (the caretaker's building chips).
  final PreferredSizeWidget? phoneBottom;

  /// Extra side menu section on wide screens (the caretaker's buildings).
  final Widget? sideExtra;
  final String? footerName, footerLine;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    if (isPhone(context)) {
      return Scaffold(
        appBar: AppBar(
          titleSpacing: 12,
          title: Row(
            children: [
              const AppMark(size: 28),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title, overflow: TextOverflow.ellipsis),
                    DefaultTextStyle.merge(
                      style: t.labelSmall?.copyWith(color: context.brand.textMuted),
                      overflow: TextOverflow.ellipsis,
                      child: subtitle,
                    ),
                  ],
                ),
              ),
            ],
          ),
          actions: [IconButton(tooltip: 'Sign out', icon: const Icon(Icons.logout), onPressed: onSignOut)],
          bottom: phoneBottom,
        ),
        body: body,
        bottomNavigationBar: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: scheme.outlineVariant)),
          ),
          child: NavigationBar(
            selectedIndex: selected,
            onDestinationSelected: onSelect,
            destinations: [
              for (final p in places)
                NavigationDestination(
                  icon: Badge(isLabelVisible: p.badge > 0, label: Text('${p.badge}'), child: Icon(p.icon)),
                  selectedIcon: Badge(isLabelVisible: p.badge > 0, label: Text('${p.badge}'), child: Icon(p.selectedIcon)),
                  label: p.label,
                ),
            ],
          ),
        ),
      );
    }
    return Scaffold(
      body: Row(
        children: [
          SizedBox(width: 248, child: _SideMenu(shell: this)),
          VerticalDivider(width: 1, color: scheme.outlineVariant),
          Expanded(child: body),
        ],
      ),
    );
  }
}

class _SideMenu extends StatelessWidget {
  const _SideMenu({required this.shell});
  final ResidentShell shell;

  @override
  Widget build(BuildContext context) {
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final s = shell;

    Widget item(int i) {
      final p = s.places[i];
      final on = i == s.selected;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
        child: Material(
          color: on ? b.primarySoft : Colors.transparent,
          borderRadius: BorderRadius.circular(b.radiusMd),
          child: InkWell(
            borderRadius: BorderRadius.circular(b.radiusMd),
            onTap: () => s.onSelect(i),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              child: Row(
                children: [
                  Icon(on ? p.selectedIcon : p.icon, size: 20, color: on ? scheme.primary : b.textMuted),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      p.label,
                      style: t.bodyMedium?.copyWith(
                        color: on ? scheme.primary : scheme.onSurface,
                        fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ),
                  if (p.badge > 0)
                    DecoratedBox(
                      decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(999)),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                        child: Text(
                          '${p.badge}',
                          style: t.labelSmall?.copyWith(color: scheme.onPrimary, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final name = s.footerName ?? '';
    return Material(
      color: scheme.surface,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 16, 16),
              child: Row(
                children: [
                  const AppMark(size: 38),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        DefaultTextStyle.merge(style: t.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis, child: s.subtitle),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 16, 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: b.primarySoft, borderRadius: BorderRadius.circular(b.radiusSm)),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    child: Text(
                      s.roleLabel,
                      style: t.labelSmall?.copyWith(color: scheme.primary, fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 12),
                children: [for (var i = 0; i < s.places.length; i++) item(i), if (s.sideExtra != null) s.sideExtra!],
              ),
            ),
            Divider(height: 1, color: scheme.outlineVariant),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 18,
                    backgroundColor: b.primarySoft,
                    child: Icon(Icons.person_outline, size: 20, color: scheme.primary),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name.isEmpty ? s.roleLabel : name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                        ),
                        if (s.footerLine != null) Text(s.footerLine!, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
                      ],
                    ),
                  ),
                  IconButton(tooltip: 'Sign out', icon: const Icon(Icons.logout), onPressed: s.onSignOut),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A side menu group heading, for [ResidentShell.sideExtra].
class SideMenuHeading extends StatelessWidget {
  const SideMenuHeading(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 18, 16, 6),
    child: Text(
      text.toUpperCase(),
      style: Theme.of(context).textTheme.labelSmall
          ?.copyWith(color: context.brand.textMuted, letterSpacing: 0.8, fontWeight: FontWeight.w700),
    ),
  );
}

/// The scrolling page inside the shell: phone padding on phones; on wide
/// screens a page heading and content held to [maxWidth] so lines stay short.
class ResidentPage extends StatelessWidget {
  const ResidentPage({super.key, required this.children, this.title, this.subtitle, this.maxWidth = 1080, this.actions = const []});
  final String? title, subtitle;
  final List<Widget> children;
  final double maxWidth;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final phone = isPhone(context);
    final t = Theme.of(context).textTheme;
    final heading = title == null
        ? null
        : Padding(
            padding: EdgeInsets.only(bottom: phone ? 12 : 20),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title!, style: (phone ? t.headlineSmall : t.headlineMedium)?.copyWith(fontWeight: FontWeight.w700)),
                      if (subtitle != null) ...[
                        const SizedBox(height: 4),
                        Text(subtitle!, style: phone ? t.bodySmall : t.bodyMedium?.copyWith(color: context.brand.textMuted)),
                      ],
                    ],
                  ),
                ),
                ...actions,
              ],
            ),
          );
    return ListView(
      padding: phone ? const EdgeInsets.fromLTRB(16, 16, 16, 24) : const EdgeInsets.fromLTRB(32, 28, 32, 40),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: phone ? double.infinity : maxWidth),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [if (heading != null) heading, ...children]),
          ),
        ),
      ],
    );
  }
}

/// A grid of cards that uses the width: one column on phones, up to [maxColumns]
/// columns of at least [minTileWidth] on wide screens. Rows size to their content.
class ResponsiveTiles extends StatelessWidget {
  const ResponsiveTiles({super.key, required this.children, this.minTileWidth = 320, this.maxColumns = 3, this.gap = 10});
  final List<Widget> children;
  final double minTileWidth, gap;
  final int maxColumns;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final cols = ((c.maxWidth + gap) / (minTileWidth + gap)).floor().clamp(1, maxColumns);
        if (cols == 1) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < children.length; i++) ...[if (i > 0) SizedBox(height: gap), children[i]],
            ],
          );
        }
        final rows = <Widget>[];
        for (var i = 0; i < children.length; i += cols) {
          if (i > 0) rows.add(SizedBox(height: gap));
          rows.add(
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var j = 0; j < cols; j++) ...[
                    if (j > 0) SizedBox(width: gap),
                    Expanded(child: i + j < children.length ? children[i + j] : const SizedBox()),
                  ],
                ],
              ),
            ),
          );
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
      },
    );
  }
}

/// Opens [builder] as a bottom sheet on phones and as a centred dialog with a
/// close button on wide screens, so a form never stretches across a laptop.
Future<T?> showAdaptiveSheet<T>(BuildContext context, {required WidgetBuilder builder, double maxWidth = 540}) {
  if (isPhone(context)) {
    return showAppSheet<T>(context, builder: builder);
  }
  return showDialog<T>(
    context: context,
    builder: (c) => Dialog(
      insetPadding: const EdgeInsets.all(24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: EdgeInsets.fromLTRB(0, 8, PopupGeometry.closeInset, 0),
                child: PopupCloseButton(),
              ),
            ),
            // The sheet's scrollbar runs in a lane straight under the X; the left
            // inset matches the gutter the lane leaves on the right.
            Flexible(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(PopupGeometry.gutter + PopupGeometry.closeInset, 0, PopupGeometry.closeInset, 0),
                child: PopupBody(child: builder(c)),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
