// Giving a caretaker their buildings, for agencies with a handful of buildings
// or hundreds. No Firebase here, so it can be tested and previewed.
//
// - "All buildings" (new ones included) for a caretaker who covers the agency.
//   Stored as ['*'] in their sign-in token.
// - "Chosen buildings": chips when the agency has few; otherwise a summary and
//   a picker with search, landlord groups, select all shown, and a count.
//   Chosen ids travel in the sign-in token, which has a size limit (about 30
//   buildings), so the picker says when a list is too long to pick one by one.
import 'package:flutter/material.dart';

import 'ui/theme.dart';
import 'ui/widgets.dart';

/// Every building, new ones included (the server's ALL_BUILDINGS).
const allBuildingsId = '*';

/// Above this many buildings the chips give way to a picker.
const inlineBuildingChips = 8;

/// Mirrors the server's MAX_BUILDING_IDS_BYTES: chosen ids as JSON.
const maxBuildingIdsBytes = 800;

class BuildingOption {
  const BuildingOption({required this.id, required this.name, this.landlord = ''});
  final String id, name, landlord;
}

/// The chosen ids still fit in the sign-in token.
bool buildingIdsFit(Iterable<String> ids) {
  final list = ids.toList();
  if (list.isEmpty) return true;
  // ["a","b"]: 2 quotes per id, commas between, brackets.
  return list.fold<int>(0, (s, id) => s + id.length + 2) + list.length - 1 + 2 <= maxBuildingIdsBytes;
}

/// "Sunrise Court, Kilima Shops and 12 more" for a user card.
String buildingsLine(List<String> names, {int show = 3}) {
  if (names.contains('All buildings') || names.contains(allBuildingsId)) return 'All buildings';
  if (names.isEmpty) return 'No buildings';
  if (names.length <= show + 1) {
    return names.length == 1 ? names.first : '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
  }
  return '${names.take(show).join(', ')} and ${names.length - show} more';
}

/// The Buildings part of the Add or Edit user form for a caretaker.
class CaretakerBuildingsField extends StatelessWidget {
  const CaretakerBuildingsField({super.key, required this.options, required this.selected, required this.onChanged});
  final List<BuildingOption> options;

  /// Chosen ids, or {'*'} for all buildings.
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final all = selected.contains(allBuildingsId);
    final sorted = [...options]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final chosen = sorted.where((o) => selected.contains(o.id)).toList();
    final fits = buildingIdsFit(selected.where((id) => id != allBuildingsId));
    Future<void> pick() async {
      final got = await pickBuildings(context, sorted, all ? <String>{} : selected);
      if (got != null) onChanged(got);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Buildings they look after', style: t.labelLarge),
        const SizedBox(height: 6),
        if (options.isEmpty)
          Text('No buildings yet. Add them on Properties and units first.', style: t.bodyMedium)
        else ...[
          RadioGroup<bool>(
            groupValue: all,
            onChanged: (v) {
              if (v == true) onChanged({allBuildingsId});
              if (v == false) onChanged({});
            },
            child: Column(
              children: [
                RadioListTile<bool>(
                  key: const Key('buildings-all'),
                  value: true,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('All buildings', style: t.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
                  subtitle: Text('All ${options.length} now, and any the office adds later.'),
                ),
                RadioListTile<bool>(
                  key: const Key('buildings-chosen'),
                  value: false,
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('Chosen buildings', style: t.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
                  subtitle: const Text('Only the ones you pick.'),
                ),
              ],
            ),
          ),
          if (!all) ...[
            const SizedBox(height: 4),
            if (options.length <= inlineBuildingChips)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final o in sorted)
                    FilterChip(
                      key: Key('building-${o.id}'),
                      label: Text(o.name),
                      selected: selected.contains(o.id),
                      onSelected: (on) {
                        final next = {...selected}..remove(allBuildingsId);
                        on ? next.add(o.id) : next.remove(o.id);
                        onChanged(next);
                      },
                    ),
                ],
              )
            else
              Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusMd)),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            chosen.isEmpty ? 'None chosen yet' : '${chosen.length} of ${options.length} chosen',
                            style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          if (chosen.isNotEmpty)
                            Text(
                              buildingsLine([for (final o in chosen) o.name]),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: t.bodySmall,
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      key: const Key('choose-buildings'),
                      onPressed: pick,
                      icon: const Icon(Icons.checklist_rounded, size: 18),
                      label: Text(chosen.isEmpty ? 'Choose' : 'Change'),
                    ),
                  ],
                ),
              ),
            if (!fits) ...[
              const SizedBox(height: 8),
              _TooMany(onAll: () => onChanged({allBuildingsId})),
            ],
          ],
        ],
      ],
    );
  }
}

class _TooMany extends StatelessWidget {
  const _TooMany({required this.onAll});
  final VoidCallback onAll;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(color: b.warning.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(b.radiusMd)),
      child: Row(
        children: [
          Icon(Icons.info_outline, size: 18, color: b.warning),
          const SizedBox(width: 8),
          Expanded(child: Text('Too many to pick one by one (the limit is about 30). Use All buildings instead.', style: t.bodySmall)),
          TextButton(key: const Key('use-all-buildings'), onPressed: onAll, child: const Text('Use All buildings')),
        ],
      ),
    );
  }
}

/// Chooses several buildings: search, landlord groups with "all of theirs",
/// select all shown, clear. Returns the chosen ids, or null when dismissed.
Future<Set<String>?> pickBuildings(BuildContext context, List<BuildingOption> options, Set<String> selected) {
  final body = _MultiBuildingPicker(options: options, selected: selected);
  if (isPhone(context)) {
    return showAppSheet<Set<String>>(context, heightFactor: 0.9, builder: (_) => body);
  }
  return showDialog<Set<String>>(
    context: context,
    builder: (_) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 600, maxHeight: 680), child: body),
    ),
  );
}

class _MultiBuildingPicker extends StatefulWidget {
  const _MultiBuildingPicker({required this.options, required this.selected});
  final List<BuildingOption> options;
  final Set<String> selected;
  @override
  State<_MultiBuildingPicker> createState() => _MultiBuildingPickerState();
}

class _MultiBuildingPickerState extends State<_MultiBuildingPicker> {
  late final Set<String> _on = {...widget.selected}..remove(allBuildingsId);
  String _q = '';
  bool _onlyChosen = false;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final q = _q.trim().toLowerCase();
    final shown =
        widget.options
            .where((o) => (!_onlyChosen || _on.contains(o.id)) && (q.isEmpty || '${o.name} ${o.landlord}'.toLowerCase().contains(q)))
            .toList()
          ..sort((a, b) {
            final l = a.landlord.toLowerCase().compareTo(b.landlord.toLowerCase());
            return l != 0 ? l : a.name.toLowerCase().compareTo(b.name.toLowerCase());
          });
    final grouped = widget.options.any((o) => o.landlord.isNotEmpty);
    // Rows: a landlord heading where a landlord's buildings start, then buildings.
    final rows = <Object>[];
    for (final o in shown) {
      final last = rows.isEmpty ? null : rows.last as BuildingOption;
      if (grouped && (last == null || last.landlord != o.landlord)) rows.add(o.landlord);
      rows.add(o);
    }
    final allShownOn = shown.isNotEmpty && shown.every((o) => _on.contains(o.id));
    final fits = buildingIdsFit(_on);
    // On a computer: an X in the corner and the list's scrollbar in a lane under it.
    final phone = isPhone(context);
    final edge = EdgeInsets.only(right: phone ? 0 : PopupGeometry.gutter);
    return Padding(
      padding: EdgeInsets.fromLTRB(16, phone ? 0 : 14, phone ? 16 : PopupGeometry.closeInset, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Expanded(child: Text('Choose buildings', style: t.titleLarge)),
            if (!phone) const PopupCloseButton(),
          ]),
          const SizedBox(height: 12),
          Padding(padding: edge, child: TextField(
            key: const Key('buildings-search'),
            autofocus: !isPhone(context),
            decoration: toolbarInput(context, icon: Icons.search, hint: 'Building or landlord'),
            onChanged: (v) => setState(() => _q = v),
          )),
          const SizedBox(height: 8),
          Padding(padding: edge, child: Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilterChip(
                label: Text('Chosen only (${_on.length})'),
                selected: _onlyChosen,
                onSelected: (v) => setState(() => _onlyChosen = v),
              ),
              TextButton(
                key: const Key('select-shown'),
                onPressed: shown.isEmpty
                    ? null
                    : () => setState(() => allShownOn ? _on.removeAll(shown.map((o) => o.id)) : _on.addAll(shown.map((o) => o.id))),
                child: Text(allShownOn ? 'Unselect ${shown.length} shown' : 'Select ${shown.length} shown'),
              ),
              if (_on.isNotEmpty) TextButton(onPressed: () => setState(_on.clear), child: const Text('Clear')),
            ],
          )),
          const Divider(height: 12),
          Expanded(
            child: shown.isEmpty
                ? Center(child: Text('No building matches.', style: t.bodyMedium))
                : popupLane(phone, ListView.builder(
                    itemCount: rows.length,
                    itemBuilder: (context, i) {
                      final r = rows[i];
                      if (r is String) {
                        final mine = shown.where((o) => o.landlord == r).toList();
                        final allOn = mine.every((o) => _on.contains(o.id));
                        return Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  r.isEmpty ? 'No landlord set' : r,
                                  style: t.labelLarge?.copyWith(fontWeight: FontWeight.w700, color: b.textMuted),
                                ),
                              ),
                              TextButton(
                                onPressed: () =>
                                    setState(() => allOn ? _on.removeAll(mine.map((o) => o.id)) : _on.addAll(mine.map((o) => o.id))),
                                child: Text(allOn ? 'None of theirs' : 'All ${mine.length} of theirs'),
                              ),
                            ],
                          ),
                        );
                      }
                      final o = r as BuildingOption;
                      return CheckboxListTile(
                        key: Key('pick-${o.id}'),
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                        controlAffinity: ListTileControlAffinity.leading,
                        value: _on.contains(o.id),
                        title: Text(o.name, style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                        subtitle: grouped || o.landlord.isEmpty ? null : Text(o.landlord),
                        onChanged: (v) => setState(() => v == true ? _on.add(o.id) : _on.remove(o.id)),
                      );
                    },
                  )),
          ),
          const Divider(height: 12),
          if (!fits)
            Padding(
              padding: const EdgeInsets.only(bottom: 6).add(edge),
              child: Text(
                '${_on.length} is too many to pick one by one. Choose fewer, or close this and use All buildings.',
                style: t.bodySmall?.copyWith(color: b.danger),
              ),
            ),
          Padding(padding: edge, child: Row(
            children: [
              Expanded(
                child: Text(
                  '${_on.length} of ${widget.options.length} chosen',
                  style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w700, color: scheme.primary),
                ),
              ),
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              const SizedBox(width: 8),
              FilledButton(key: const Key('buildings-done'), onPressed: () => Navigator.pop(context, {..._on}), child: const Text('Done')),
            ],
          )),
        ],
      ),
    );
  }
}
