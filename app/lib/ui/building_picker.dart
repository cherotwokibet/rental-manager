import 'package:flutter/material.dart';

import 'theme.dart';
import 'widgets.dart';

/// One building in [pickBuilding]'s list.
class BuildingChoice {
  const BuildingChoice({required this.id, required this.name, this.landlord = '', required this.detail, this.trailing});
  final String id, name, landlord;

  /// Under the name, e.g. "36 units" or "4 empty".
  final String detail;

  /// On the right, e.g. what the building owes or has lost.
  final String? trailing;
  String get label => landlord.isEmpty ? name : '$name · $landlord';
}

/// Picks one building, with a search, so it still works with hundreds of buildings.
/// Returns the building's id, '' for all buildings, or null when dismissed.
Future<String?> pickBuilding(BuildContext context, List<BuildingChoice> buildings, String? current, {required String allDetail}) {
  final sorted = [...buildings]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  final body = _BuildingPicker(buildings: sorted, current: current, allDetail: allDetail);
  if (isPhone(context)) {
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => SizedBox(height: MediaQuery.sizeOf(context).height * 0.8, child: body),
    );
  }
  return showDialog<String>(
    context: context,
    builder: (_) => Dialog(
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560, maxHeight: 620), child: body),
    ),
  );
}

class _BuildingPicker extends StatefulWidget {
  const _BuildingPicker({required this.buildings, required this.current, required this.allDetail});
  final List<BuildingChoice> buildings;
  final String? current;
  final String allDetail;
  @override
  State<_BuildingPicker> createState() => _BuildingPickerState();
}

class _BuildingPickerState extends State<_BuildingPicker> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final q = _q.trim().toLowerCase();
    final list = widget.buildings.where((x) => q.isEmpty || x.label.toLowerCase().contains(q)).toList();
    Widget tile({required String? id, required String title, String? subtitle, String? trailing}) {
      final on = id == widget.current;
      return ListTile(
        selected: on,
        selectedTileColor: b.primarySoft,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(b.radiusMd)),
        leading: Icon(id == null ? Icons.domain : Icons.apartment_outlined, color: on ? scheme.primary : b.textMuted),
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
        subtitle: subtitle == null ? null : Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: trailing == null
            ? null
            : Text(trailing, style: t.bodySmall?.copyWith(fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()])),
        onTap: () => Navigator.pop(context, id ?? ''),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Choose a building', style: t.titleLarge),
        const SizedBox(height: 12),
        TextField(
          autofocus: !isPhone(context),
          decoration: toolbarInput(context, icon: Icons.search, hint: 'Building or landlord'),
          onChanged: (v) => setState(() => _q = v),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView.builder(
            itemCount: list.length + 1,
            itemBuilder: (_, i) {
              if (i == 0) return tile(id: null, title: 'All buildings', subtitle: widget.allDetail);
              final x = list[i - 1];
              return tile(
                id: x.id,
                title: x.name,
                subtitle: [x.landlord, x.detail].where((s) => s.isNotEmpty).join(' · '),
                trailing: x.trailing,
              );
            },
          ),
        ),
      ]),
    );
  }
}

/// Keeps a page's toolbar (search, filters, sort) pinned at the top while a long list scrolls under it.
class PinnedToolbar extends SliverPersistentHeaderDelegate {
  PinnedToolbar(this.child, this.side, {this.height = 140});
  final Widget child;
  final double side, height;

  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) => Container(
        color: Theme.of(context).scaffoldBackgroundColor,
        padding: EdgeInsets.fromLTRB(side, 8, side, 8),
        alignment: Alignment.topCenter,
        child: child,
      );

  @override
  bool shouldRebuild(PinnedToolbar old) => true;
}
