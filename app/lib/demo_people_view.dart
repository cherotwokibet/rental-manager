// Demo controls: pick whose app to open. Built for big portfolios: no list
// inside a list, a search that finds any unit or tenant, a building filter
// that is a search too, and only the first few matches shown, so the page
// is the same length with 60 tenants or 6,000.
// Pure view, no Firebase, so it can be previewed and tested.
import 'package:flutter/material.dart';

import 'models.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'units_board_view.dart' show ageingColor;

/// How many tenants are listed before "type to find the others".
const demoPeopleShown = 8;

/// Up to this many buildings get a caretaker row each; above it, a building search.
const demoCaretakerRowsUpTo = 6;

typedef DemoOpen = void Function(String key, {required String as, String? leaseId, List<String>? propertyIds});

enum DemoTenantFilter { all, arrears, credit }

/// Tenants matching a search over unit code, tenant name and building, in one building or all.
List<Unit> matchTenants(List<Unit> units, {String query = '', String? propertyId, DemoTenantFilter filter = DemoTenantFilter.all}) {
  final words = query.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  final out = units.where((u) {
    if (u.leaseId == null) return false;
    if (propertyId != null && u.propertyId != propertyId) return false;
    if (filter == DemoTenantFilter.arrears && u.balance.totalCents <= 0) return false;
    if (filter == DemoTenantFilter.credit && u.balance.totalCents >= 0) return false;
    final hay = '${u.code} ${u.label} ${u.tenantName ?? ''} ${u.propertyName}'.toLowerCase();
    return words.every(hay.contains);
  }).toList();
  // Exact unit code first ("ks-6" finds KS-6 before KS-60), then by building and code.
  final q = query.trim().toUpperCase();
  int rank(Unit u) => u.code == q ? 0 : (u.code.startsWith(q) && q.isNotEmpty ? 1 : 2);
  out.sort((a, b) {
    final r = rank(a).compareTo(rank(b));
    if (r != 0) return r;
    final p = a.propertyName.compareTo(b.propertyName);
    return p != 0 ? p : _natural(a.code, b.code);
  });
  return out;
}

/// KS-2 before KS-10.
int _natural(String a, String b) {
  final re = RegExp(r'(\d+)|(\D+)');
  final x = re.allMatches(a).toList(), y = re.allMatches(b).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final m = x[i][0]!, n = y[i][0]!;
    final c = (int.tryParse(m) != null && int.tryParse(n) != null) ? int.parse(m).compareTo(int.parse(n)) : m.compareTo(n);
    if (c != 0) return c;
  }
  return x.length.compareTo(y.length);
}

class DemoPeopleView extends StatefulWidget {
  const DemoPeopleView({super.key, required this.units, required this.onOpen, this.busyKey});
  /// Every unit (vacant ones are skipped for tenants but give the buildings).
  final List<Unit> units;
  final DemoOpen onOpen;
  /// The row being opened, which shows a spinner; every other Open waits.
  final String? busyKey;
  @override
  State<DemoPeopleView> createState() => _DemoPeopleViewState();
}

class _DemoPeopleViewState extends State<DemoPeopleView> {
  String _q = '';
  String? _property;
  String? _caretakerProperty;
  DemoTenantFilter _filter = DemoTenantFilter.all;
  bool _more = false;

  Map<String, String> get _buildings {
    final m = <String, String>{};
    for (final u in widget.units) {
      if (u.propertyId.isNotEmpty && u.status != 'archived') m[u.propertyId] = u.propertyName.isEmpty ? u.propertyId : u.propertyName;
    }
    return Map.fromEntries(m.entries.toList()..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase())));
  }

  Widget _open(String key, VoidCallback onPressed, {bool filled = false}) {
    final busy = widget.busyKey;
    if (busy == key) {
      return const SizedBox(width: 88, height: 36, child: Center(child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))));
    }
    final tap = busy != null ? null : onPressed;
    final child = const Text('Open');
    return SizedBox(
      width: 88,
      child: filled
          ? FilledButton(key: Key('demo-as-$key'), onPressed: tap, child: child)
          : OutlinedButton(key: Key('demo-as-$key'), onPressed: tap, child: child),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final buildings = _buildings;
    final tenants = widget.units.where((u) => u.leaseId != null).length;
    final found = matchTenants(widget.units, query: _q, propertyId: _property, filter: _filter);
    final shown = _more ? found.take(demoPeopleShown * 5).toList() : found.take(demoPeopleShown).toList();

    // Caretakers: every building in one tap, or one building (rows when few, a search when many).
    final caretakers = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Heading('Caretaker app', '${buildings.length} building${buildings.length == 1 ? '' : 's'}'),
      ListRow(
        leading: const _Round(Icons.domain),
        title: 'Caretaker of every building',
        subtitle: 'Sees all ${buildings.length} buildings',
        trailing: _open('caretaker-all', () => widget.onOpen('caretaker-all', as: 'caretaker', propertyIds: const [])),
      ),
      if (buildings.length <= demoCaretakerRowsUpTo)
        for (final e in buildings.entries)
          ListRow(
            leading: const _Round(Icons.apartment_outlined),
            title: 'Caretaker of ${e.value}',
            subtitle: 'One building',
            trailing: _open('caretaker-${e.key}', () => widget.onOpen('caretaker-${e.key}', as: 'caretaker', propertyIds: [e.key])),
          )
      else
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(children: [
            Expanded(
              child: _BuildingField(
                key: const Key('demo-caretaker-building'),
                buildings: buildings,
                value: _caretakerProperty,
                emptyLabel: 'Caretaker of one building…',
                onChanged: (v) => setState(() => _caretakerProperty = v),
              ),
            ),
            const SizedBox(width: 8),
            if (_caretakerProperty case final p?)
              _open('caretaker-$p', () => widget.onOpen('caretaker-$p', as: 'caretaker', propertyIds: [p]), filled: true)
            else
              const SizedBox(width: 88, child: OutlinedButton(onPressed: null, child: Text('Open'))),
          ]),
        ),
    ]);

    final filters = Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      SizedBox(
        width: isPhone(context) ? double.infinity : 300,
        child: TextField(
          key: const Key('demo-tenant-search'),
          decoration: toolbarInput(context, icon: Icons.search, hint: 'Unit code, tenant or building'),
          onChanged: (v) => setState(() {
            _q = v;
            _more = false;
          }),
        ),
      ),
      SizedBox(
        width: isPhone(context) ? double.infinity : 240,
        child: _BuildingField(
          buildings: buildings,
          value: _property,
          emptyLabel: 'All buildings',
          allowAll: true,
          onChanged: (v) => setState(() {
            _property = v;
            _more = false;
          }),
        ),
      ),
      ChipRow<DemoTenantFilter>(
        options: const {DemoTenantFilter.all: 'All', DemoTenantFilter.arrears: 'Owe money', DemoTenantFilter.credit: 'In credit'},
        selected: _filter,
        onSelected: (f) => setState(() {
          _filter = f;
          _more = false;
        }),
      ),
    ]);

    Widget tenantRow(Unit u) {
      final owed = u.balance.totalCents;
      final color = owed > 0 ? ageingColor(u.balance.ageing(DateTime.now())) : (owed < 0 ? b.info : b.success);
      final money = owed > 0 ? 'Owes ${kes(owed)}' : (owed < 0 ? '${kes(-owed)} credit' : 'Paid up');
      return ListRow(
        leading: CodeBadge(u.code, width: 72),
        title: u.tenantName ?? 'Tenant',
        subtitle: [u.propertyName, if (u.status == 'notice') 'Notice given'].join(' · '),
        onTap: widget.busyKey != null ? null : () => widget.onOpen('tenant-${u.leaseId}', as: 'tenant', leaseId: u.leaseId),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(money, style: t.bodySmall?.copyWith(color: color, fontWeight: FontWeight.w700)),
          const SizedBox(width: 10),
          _open('tenant-${u.leaseId}', () => widget.onOpen('tenant-${u.leaseId}', as: 'tenant', leaseId: u.leaseId)),
        ]),
      );
    }

    final rest = found.length - shown.length;
    final tenantsCol = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Heading('Tenant app', '$tenants tenant${tenants == 1 ? '' : 's'}'),
      filters,
      const SizedBox(height: 8),
      if (found.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Text('No tenant matches. Try a unit code like KS-6, or part of a name.', style: t.bodyMedium?.copyWith(color: b.textMuted)),
        )
      else
        LayoutBuilder(builder: (context, c) {
          // Two columns of rows on wide screens, so 8 results take 4 lines.
          final cols = c.maxWidth >= 900 ? 2 : 1;
          final w = (c.maxWidth - (cols - 1) * 24) / cols;
          return Wrap(spacing: 24, children: [for (final u in shown) SizedBox(width: w, child: tenantRow(u))]);
        }),
      if (rest > 0)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
            Text('Showing ${shown.length} of ${found.length}. Search to find the others.',
                key: const Key('demo-tenant-count'), style: t.bodySmall?.copyWith(color: b.textMuted)),
            if (!_more && found.length > demoPeopleShown)
              TextButton(onPressed: () => setState(() => _more = true), child: Text('Show ${(found.length - shown.length).clamp(0, demoPeopleShown * 4)} more')),
          ]),
        ),
    ]);

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      tenantsCol,
      const Divider(height: 28),
      caretakers,
    ]);
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.title, this.count);
  final String title, count;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(children: [
        Text(title, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(width: 8),
        Text(count, style: t.bodySmall?.copyWith(color: context.brand.textMuted)),
      ]),
    );
  }
}

class _Round extends StatelessWidget {
  const _Round(this.icon);
  final IconData icon;
  @override
  Widget build(BuildContext context) => CircleAvatar(
        radius: 18,
        backgroundColor: context.brand.primarySoft,
        child: Icon(icon, size: 18, color: Theme.of(context).colorScheme.primary),
      );
}

/// A building chooser that stays usable with hundreds of buildings: type to filter.
class _BuildingField extends StatelessWidget {
  const _BuildingField({super.key, required this.buildings, required this.value, required this.onChanged, required this.emptyLabel, this.allowAll = false});
  final Map<String, String> buildings;
  final String? value;
  final ValueChanged<String?> onChanged;
  final String emptyLabel;
  final bool allowAll;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, c) => DropdownMenu<String>(
          key: ValueKey('building-$value'),
          width: c.maxWidth,
          initialSelection: value ?? (allowAll ? '' : null),
          hintText: emptyLabel,
          enableFilter: true,
          requestFocusOnTap: true,
          menuHeight: 320,
          leadingIcon: const Icon(Icons.apartment_outlined, size: 20),
          inputDecorationTheme: InputDecorationThemeData(
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(context.brand.radiusMd)),
          ),
          dropdownMenuEntries: [
            if (allowAll) const DropdownMenuEntry(value: '', label: 'All buildings'),
            for (final e in buildings.entries) DropdownMenuEntry(value: e.key, label: e.value),
          ],
          onSelected: (v) => onChanged(v == null || v.isEmpty ? null : v),
        ),
      );
}
