// Properties and units: the office adds landlords, buildings and units, edits
// them, and takes them out of use. Units can be added one at a time, as a range
// (B1 to B10) or from an Excel/CSV sheet.
// Server side: functions/src/property.ts (callables saveAgencyLandlord,
// saveAgencyProperty, archiveAgencyProperty, addPropertyUnits, editUnit, removeAgencyUnit).
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'models.dart';
import 'statements.dart' show functions;
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'unit_sheet.dart';
import 'web_files.dart';

typedef Doc = QueryDocumentSnapshot<Map<String, dynamic>>;

String _message(Object e) => switch (e) {
      FirebaseFunctionsException(:final message?) => message.replaceFirst(RegExp(r'\s*\[\d+\]$'), ''),
      _ => 'Something went wrong. Check your connection and try again.',
    };

const useLabels = <String, String>{
  'residential': 'Residential',
  'commercial': 'Commercial',
  'staff': 'Staff',
  'unknown': 'Not sure',
};
const unitTypes = ['Single room', 'Bedsitter', 'Studio', '1 bedroom', '2 bedroom', '3 bedroom', 'Shop', 'Office', 'Store'];

String _kes(TextEditingController c) => c.text.trim().replaceAll(',', '');
String _shillings(num? cents) => cents == null ? '' : (cents ~/ 100).toString();

class PropertiesScreen extends StatefulWidget {
  const PropertiesScreen({super.key, required this.agency, required this.isAdmin});
  final DocumentReference agency;

  /// Office admins add landlords and buildings; office accounts add and edit units.
  final bool isAdmin;
  @override
  State<PropertiesScreen> createState() => _PropertiesScreenState();
}

class _PropertiesScreenState extends State<PropertiesScreen> {
  late final _props = widget.agency.collection('properties').snapshots();
  late final _landlords = widget.agency.collection('landlords').orderBy('name').snapshots();
  late final _units = widget.agency.collection('units').snapshots();
  bool _showArchived = false;
  String _query = '';

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _landlords,
      builder: (context, ls) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _props,
        builder: (context, ps) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: _units,
          builder: (context, us) {
            final err = ls.error ?? ps.error ?? us.error;
            if (err != null) return Center(child: Text('Could not load: $err'));
            if (!ls.hasData || !ps.hasData || !us.hasData) return const Center(child: CircularProgressIndicator());
            return _body(context, ls.data!.docs, ps.data!.docs, us.data!.docs);
          },
        ),
      ),
    );
  }

  Widget _body(BuildContext context, List<Doc> landlords, List<Doc> props, List<Doc> units) {
    final byProperty = <String, List<Doc>>{};
    for (final u in units) {
      byProperty.putIfAbsent(u.data()['propertyId'] as String? ?? '', () => []).add(u);
    }
    final landlordById = {for (final l in landlords) l.id: l};
    final q = _query.toLowerCase();
    final archivedCount = props.where((p) => p.data()['archived'] == true).length;
    final shown = props.where((p) {
      if (p.data()['archived'] == true && !_showArchived) return false;
      if (q.isEmpty) return true;
      final l = landlordById[p.data()['landlordId']]?.data()['name'] as String? ?? '';
      return '${p.data()['name']} $l ${p.data()['prefix'] ?? ''}'.toLowerCase().contains(q) ||
          (byProperty[p.id] ?? []).any((u) => u.id.toLowerCase().contains(q));
    }).toList()
      ..sort((a, b) => (a.data()['name'] as String? ?? '').compareTo(b.data()['name'] as String? ?? ''));
    final live = units.where((u) => u.data()['status'] != 'archived').length;
    final phone = isPhone(context);

    return ListView(padding: pagePadding(context), children: [
      PageHeader(
        title: 'Properties and units',
        leading: StatusPill(label: '${props.length - archivedCount} buildings · $live units', color: Theme.of(context).colorScheme.primary),
        subtitle: 'Add buildings and their units, set the asking rent and deposit, and take units out of use. '
            'A unit\'s code is the account tenants type at M-Pesa.',
        actions: [
          if (widget.isAdmin)
            OutlinedButton.icon(
              key: const Key('add-landlord'),
              icon: const Icon(Icons.person_add_alt_outlined, size: 18),
              label: const Text('Add landlord'),
              onPressed: () => showDialog(context: context, builder: (_) => LandlordDialog(agency: widget.agency)),
            ),
          if (widget.isAdmin)
            FilledButton.icon(
              key: const Key('add-property'),
              icon: const Icon(Icons.add_business_outlined, size: 18),
              label: const Text('Add building'),
              onPressed: () => showDialog(context: context, builder: (_) => PropertyDialog(agency: widget.agency, landlords: landlords)),
            ),
        ],
      ),
      if (landlords.isEmpty)
        Panel(
          child: EmptyState(
            icon: Icons.person_add_alt_outlined,
            line: widget.isAdmin
                ? 'Start by adding a landlord (the owner, with their paybill), then their building, then its units.'
                : 'No landlords yet. An office admin adds landlords and buildings.',
          ),
        )
      else ...[
        Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
          SizedBox(
            width: phone ? double.infinity : 320,
            child: TextField(
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search, size: 20), hintText: 'Search building, landlord or unit'),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          if (archivedCount > 0)
            FilterChip(
              label: Text('Show $archivedCount no longer managed'),
              selected: _showArchived,
              onSelected: (v) => setState(() => _showArchived = v),
            ),
        ]),
        const SizedBox(height: 16),
        if (props.isEmpty)
          Panel(
            child: EmptyState(
              icon: Icons.apartment_outlined,
              line: widget.isAdmin ? 'No buildings yet. Add building to start.' : 'No buildings yet. An office admin adds them.',
            ),
          ),
        for (final p in shown)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: PropertyCard(
              agency: widget.agency,
              property: p,
              landlord: landlordById[p.data()['landlordId']],
              landlords: landlords,
              units: byProperty[p.id] ?? const [],
              allUnits: units,
              isAdmin: widget.isAdmin,
            ),
          ),
      ],
    ]);
  }
}

/// One building: who owns it, its units, and what can be done with them.
class PropertyCard extends StatefulWidget {
  const PropertyCard({
    super.key,
    required this.agency,
    required this.property,
    required this.landlord,
    required this.landlords,
    required this.units,
    required this.allUnits,
    required this.isAdmin,
  });
  final DocumentReference agency;
  final Doc property;
  final Doc? landlord;
  final List<Doc> landlords, units, allUnits;
  final bool isAdmin;
  @override
  State<PropertyCard> createState() => _PropertyCardState();
}

class _PropertyCardState extends State<PropertyCard> {
  bool _open = false;
  bool _showArchivedUnits = false;

  /// Codes in use anywhere in the agency (a code is a unit's id, and M-Pesa ignores dashes).
  Set<String> get _takenKeys => {for (final u in widget.allUnits) accountKey(u.id)};

  /// The building's code prefix; for imported buildings without one, the part before
  /// the dash that all its units share (JF in JF-101).
  String? get _prefix {
    final set = widget.property.data()['prefix'] as String?;
    if (set != null && set.isNotEmpty) return set;
    final heads = {for (final u in widget.units) u.id.contains('-') ? u.id.split('-').first : ''};
    return heads.length == 1 && heads.first.isNotEmpty ? heads.first : null;
  }

  Future<void> _archive(bool restore) async {
    final name = widget.property.data()['name'];
    final ok = restore ||
        await showDialog<bool>(
              context: context,
              builder: (c) => AlertDialog(
                title: Text('Stop managing $name?'),
                content: const SizedBox(
                  width: 420,
                  child: Text('Every unit must be empty. Units that were never let are deleted; the others are kept, '
                      'with their history, as no longer in use. You can bring the building back later.'),
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                  FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Stop managing')),
                ],
              ),
            ) ==
            true;
    if (!ok || !mounted) return;
    await _call(context, 'archiveAgencyProperty', {
      'agencyId': widget.agency.id,
      'propertyId': widget.property.id,
      'restore': restore,
    }, restore ? '$name is back in use.' : '$name is no longer managed.');
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.property.data();
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final archived = p['archived'] == true;
    final live = widget.units.where((u) => u.data()['status'] != 'archived').toList()..sort(_byCode);
    final gone = widget.units.where((u) => u.data()['status'] == 'archived').toList()..sort(_byCode);
    final occupied = live.where((u) => ['occupied', 'notice'].contains(u.data()['status'])).length;
    final vacant = live.where((u) => u.data()['status'] == 'vacant').length;
    final l = widget.landlord?.data();
    final paybill = (l?['paybill'] as Map?)?['shortcode'];
    final phone = isPhone(context);
    final details = [
      l?['name'] ?? 'No landlord',
      paybill == null ? 'no paybill yet' : 'paybill $paybill',
      if (p['location'] != null) p['location'],
      if (p['prefix'] != null) 'codes ${p['prefix']}-…',
    ].join(' · ');

    final actions = <Widget>[
      if (!archived)
        FilledButton.tonalIcon(
          key: Key('add-units-${widget.property.id}'),
          icon: const Icon(Icons.add, size: 18),
          label: const Text('Add units'),
          onPressed: () => showDialog(
              context: context,
              builder: (_) => AddUnitsDialog(agency: widget.agency, property: widget.property, prefix: _prefix, takenKeys: _takenKeys)),
        ),
      if (!archived)
        OutlinedButton.icon(
          key: Key('upload-units-${widget.property.id}'),
          icon: const Icon(Icons.upload_file_outlined, size: 18),
          label: const Text('Upload sheet'),
          onPressed: () => showDialog(
              context: context,
              builder: (_) => UploadUnitsDialog(agency: widget.agency, property: widget.property, prefix: _prefix, takenKeys: _takenKeys)),
        ),
      if (widget.isAdmin)
        PopupMenuButton<String>(
          tooltip: 'More',
          onSelected: (v) => switch (v) {
            'edit' => showDialog(
                context: context,
                builder: (_) => PropertyDialog(agency: widget.agency, landlords: widget.landlords, existing: widget.property)),
            'landlord' when widget.landlord != null =>
              showDialog(context: context, builder: (_) => LandlordDialog(agency: widget.agency, existing: widget.landlord)),
            'archive' => _archive(false),
            'restore' => _archive(true),
            _ => null,
          },
          itemBuilder: (_) => [
            const PopupMenuItem(value: 'edit', child: Text('Edit building')),
            if (widget.landlord != null) const PopupMenuItem(value: 'landlord', child: Text('Edit landlord and paybill')),
            if (archived)
              const PopupMenuItem(value: 'restore', child: Text('Manage again'))
            else
              const PopupMenuItem(value: 'archive', child: Text('Stop managing this building')),
          ],
        ),
    ];

    return Panel(
      padding: EdgeInsets.all(phone ? 14 : 18),
      color: archived ? b.surfaceAlt : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 10,
          children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              CircleAvatar(
                radius: 20,
                backgroundColor: b.primarySoft,
                child: Icon(Icons.apartment_rounded, color: Theme.of(context).colorScheme.primary, size: 22),
              ),
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: phone ? 240 : 460),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(p['name'] ?? widget.property.id, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                  Text(details, style: t.bodySmall),
                ]),
              ),
            ]),
            Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: actions),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 6, children: [
          if (archived) StatusPill(label: 'No longer managed', color: b.textMuted, icon: Icons.inventory_2_outlined),
          StatusPill(label: '${live.length} units', color: Theme.of(context).colorScheme.primary),
          StatusPill(label: '$occupied let', color: b.success),
          StatusPill(label: '$vacant vacant', color: b.warning),
          if (gone.isNotEmpty) StatusPill(label: '${gone.length} out of use', color: b.textMuted),
        ]),
        if (live.isNotEmpty || gone.isNotEmpty) ...[
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: Key('toggle-units-${widget.property.id}'),
              icon: Icon(_open ? Icons.expand_less : Icons.expand_more),
              label: Text(_open ? 'Hide units' : 'Show units'),
              onPressed: () => setState(() => _open = !_open),
            ),
          ),
        ] else if (!archived)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text('No units yet. Use Add units for one or a range (B1 to B10), or Upload sheet for an Excel list.',
                style: t.bodySmall),
          ),
        if (_open) ...[
          const Divider(),
          for (final u in live) _UnitRow(agency: widget.agency, unit: u),
          if (gone.isNotEmpty) ...[
            TextButton(
              onPressed: () => setState(() => _showArchivedUnits = !_showArchivedUnits),
              child: Text(_showArchivedUnits ? 'Hide units out of use' : 'Show ${gone.length} units out of use'),
            ),
            if (_showArchivedUnits)
              for (final u in gone) _UnitRow(agency: widget.agency, unit: u, buildingArchived: archived),
          ],
        ],
      ]),
    );
  }

  static int _byCode(Doc a, Doc b) {
    final la = a.id.replaceAll(RegExp(r'\d'), ''), lb = b.id.replaceAll(RegExp(r'\d'), '');
    if (la != lb) return la.compareTo(lb);
    final na = int.tryParse(a.id.replaceAll(RegExp(r'\D'), '')) ?? 0;
    final nb = int.tryParse(b.id.replaceAll(RegExp(r'\D'), '')) ?? 0;
    return na.compareTo(nb);
  }
}

class _UnitRow extends StatelessWidget {
  const _UnitRow({required this.agency, required this.unit, this.buildingArchived = false});
  final DocumentReference agency;
  final Doc unit;
  final bool buildingArchived;

  @override
  Widget build(BuildContext context) {
    final u = Unit.fromDoc(unit);
    final d = unit.data();
    final b = context.brand;
    final archived = u.status == 'archived';
    final let = u.occupied;
    final deposit = d['depositCents'] as num?;
    return ListRow(
      leading: CodeBadge(u.code, width: 86),
      title: [
        if (u.label != u.code) u.label,
        if (d['unitType'] != null) d['unitType'],
        if (u.floor != null) u.floor!.toLowerCase().contains('floor') ? u.floor! : 'floor ${u.floor}',
        if (u.label == u.code && d['unitType'] == null && u.floor == null) useLabels[u.use] ?? u.use,
      ].join(' · '),
      subtitle: [
        '${kes(u.baseRentCents)} / month',
        if (deposit != null) 'deposit ${kes(deposit.toInt())}',
        if (u.tenantName != null) u.tenantName!,
      ].join(' · '),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        StatusPill(
          label: archived ? 'Out of use' : u.statusLabel,
          color: archived ? b.textMuted : (let ? b.success : (u.status == 'vacant' ? b.warning : b.textMuted)),
        ),
        if (!archived)
          IconButton(
            tooltip: 'Edit ${u.code}',
            icon: const Icon(Icons.edit_outlined, size: 20),
            onPressed: () => showDialog(context: context, builder: (_) => EditUnitDialog(agency: agency, unit: unit)),
          ),
        if (!archived && !let)
          IconButton(
            key: Key('remove-${u.code}'),
            tooltip: 'Remove ${u.code}',
            icon: const Icon(Icons.delete_outline, size: 20),
            onPressed: () => _remove(context, u),
          ),
        if (archived && !buildingArchived)
          TextButton(
            onPressed: () => _call(context, 'removeAgencyUnit', {'agencyId': agency.id, 'unitId': u.code, 'restore': true},
                '${u.code} is back in use, as vacant.'),
            child: const Text('Use again'),
          ),
      ]),
    );
  }

  Future<void> _remove(BuildContext context, Unit u) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Remove ${u.code}?'),
        content: const SizedBox(
          width: 400,
          child: Text('If it was never let, it is deleted (for a unit added by mistake). '
              'If it has history, it is kept as out of use, so past bills and statements stay as they were.'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    await _call(context, 'removeAgencyUnit', {'agencyId': agency.id, 'unitId': u.code}, null, done: (r) {
      final deleted = (r['deleted'] as List?)?.isNotEmpty == true;
      return deleted ? '${u.code} deleted.' : '${u.code} is now out of use (kept for its history).';
    });
  }
}

/// Calls a function and shows the outcome (or the reason it was refused) at the bottom.
Future<Map<String, dynamic>?> _call(BuildContext context, String fn, Map<String, dynamic> data, String? ok,
    {String Function(Map<String, dynamic>)? done}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    final r = await functions.httpsCallable(fn).call(data);
    final m = Map<String, dynamic>.from(r.data as Map? ?? {});
    final text = done?.call(m) ?? ok;
    if (text != null) messenger.showSnackBar(SnackBar(content: Text(text)));
    return m;
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(_message(e))));
    return null;
  }
}

/// Shared look of the add/edit dialogs: fields, an error line, Cancel and a main button.
class _FormDialog extends StatelessWidget {
  const _FormDialog({
    required this.title,
    required this.children,
    required this.busy,
    required this.error,
    required this.submit,
    required this.onSubmit,
    this.width = 440,
    this.submitKey,
  });
  final String title, submit;
  final List<Widget> children;
  final bool busy;
  final String? error;
  final VoidCallback? onSubmit;
  final double width;
  final Key? submitKey;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(title),
      scrollable: true,
      content: SizedBox(
        width: width,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          ...children,
          if (error != null) ...[
            const SizedBox(height: 12),
            DecoratedBox(
              decoration: BoxDecoration(color: scheme.errorContainer, borderRadius: BorderRadius.circular(context.brand.radiusSm)),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Text(error!, style: TextStyle(color: scheme.onErrorContainer)),
              ),
            ),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: submitKey,
          onPressed: busy ? null : onSubmit,
          child: busy
              ? SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: scheme.onPrimary))
              : Text(submit),
        ),
      ],
    );
  }
}

const _gap = SizedBox(height: 12);
final _digits = [FilteringTextInputFormatter.allow(RegExp(r'[0-9,.]'))];

/// Add a landlord (owner of one or more buildings) or edit one.
class LandlordDialog extends StatefulWidget {
  const LandlordDialog({super.key, required this.agency, this.existing});
  final DocumentReference agency;
  final Doc? existing;
  @override
  State<LandlordDialog> createState() => _LandlordDialogState();
}

class _LandlordDialogState extends State<LandlordDialog> {
  late final Map<String, dynamic> _d = widget.existing?.data() ?? {};
  late final _name = TextEditingController(text: _d['name'] as String? ?? '');
  late final _paybill = TextEditingController(text: ((_d['paybill'] as Map?)?['shortcode'] ?? '').toString());
  late final _phone = TextEditingController(text: _d['phone'] as String? ?? '');
  final _commission = TextEditingController();
  late bool _nonResident = _d['residency'] == 'non_resident';
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await functions.httpsCallable('saveAgencyLandlord').call({
        'agencyId': widget.agency.id,
        if (widget.existing != null) 'landlordId': widget.existing!.id,
        'name': _name.text,
        'paybill': _paybill.text,
        'phone': _phone.text,
        'residency': _nonResident ? 'non_resident' : 'resident',
        if (widget.existing == null) 'commissionPercent': _commission.text.trim(),
      });
      if (mounted) Navigator.pop(context, (r.data as Map)['landlordId'] as String);
    } catch (e) {
      setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final adding = widget.existing == null;
    return _FormDialog(
      title: adding ? 'Add landlord' : 'Edit ${_d['name']}',
      busy: _busy,
      error: _error,
      submit: adding ? 'Add landlord' : 'Save',
      submitKey: const Key('landlord-save'),
      onSubmit: _save,
      children: [
        TextField(
          key: const Key('landlord-name'),
          controller: _name,
          autofocus: adding,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Landlord\'s name', hintText: 'e.g. Mary Wanjiru or Graneko Ltd'),
        ),
        _gap,
        TextField(
          key: const Key('landlord-paybill'),
          controller: _paybill,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(
            labelText: 'M-Pesa paybill',
            helperText: 'The landlord\'s own paybill. Tenants pay here with their unit code as the account.',
            helperMaxLines: 2,
          ),
        ),
        _gap,
        TextField(
          controller: _phone,
          keyboardType: TextInputType.phone,
          decoration: const InputDecoration(labelText: 'Phone (optional)'),
        ),
        if (adding) ...[
          _gap,
          TextField(
            key: const Key('landlord-commission'),
            controller: _commission,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Agreed commission (optional)',
              suffixText: '% of rent',
              helperText: 'Leave blank if not agreed yet: statements show a 10% placeholder until you set it on Landlords.',
              helperMaxLines: 2,
            ),
          ),
        ],
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Lives outside Kenya'),
          subtitle: Text('For rental income tax on statements', style: t.bodySmall),
          value: _nonResident,
          onChanged: (v) => setState(() => _nonResident = v),
        ),
      ],
    );
  }
}

/// Add a building or edit one: name, owner, unit code prefix, where it is, water rate.
class PropertyDialog extends StatefulWidget {
  const PropertyDialog({super.key, required this.agency, required this.landlords, this.existing});
  final DocumentReference agency;
  final List<Doc> landlords;
  final Doc? existing;
  @override
  State<PropertyDialog> createState() => _PropertyDialogState();
}

class _PropertyDialogState extends State<PropertyDialog> {
  late final Map<String, dynamic> _d = widget.existing?.data() ?? {};
  late final _name = TextEditingController(text: _d['name'] as String? ?? '');
  late final _prefix = TextEditingController(text: _d['prefix'] as String? ?? '');
  late final _location = TextEditingController(text: _d['location'] as String? ?? '');
  late final _water = TextEditingController(text: _shillings(_d['waterRateCents'] as num?));
  late String? _landlordId = _d['landlordId'] as String? ?? (widget.landlords.length == 1 ? widget.landlords.first.id : null);
  late final Map<String, String> _names = {for (final l in widget.landlords) l.id: l.data()['name'] as String? ?? l.id};
  bool _busy = false;
  bool _prefixTouched = false;
  String? _error;

  /// "Kilimani Heights" -> KH, "Kongonyot" -> KON: a suggestion until the user types their own.
  void _suggestPrefix(String name) {
    if (_prefixTouched || widget.existing != null) return;
    final words = name.trim().split(RegExp(r'\s+')).where((w) => RegExp(r'[A-Za-z0-9]').hasMatch(w)).toList();
    final s = words.length > 1
        ? words.take(3).map((w) => w[0]).join()
        : (words.isEmpty ? '' : words.first.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').substring(0, words.first.length.clamp(0, 3)));
    _prefix.text = s.toUpperCase();
  }

  Future<void> _newLandlord() async {
    final id = await showDialog<String>(context: context, builder: (_) => LandlordDialog(agency: widget.agency));
    if (id == null) return;
    final doc = await widget.agency.collection('landlords').doc(id).get();
    setState(() {
      _names[id] = doc.data()?['name'] as String? ?? id;
      _landlordId = id;
    });
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await functions.httpsCallable('saveAgencyProperty').call({
        'agencyId': widget.agency.id,
        if (widget.existing != null) 'propertyId': widget.existing!.id,
        'name': _name.text,
        'landlordId': _landlordId,
        'prefix': _prefix.text,
        'location': _location.text,
        'waterRateKes': _kes(_water),
      });
      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        messenger.showSnackBar(SnackBar(
            content: Text(widget.existing == null ? '${_name.text.trim()} added. Now add its units.' : 'Saved.')));
      }
    } catch (e) {
      setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final adding = widget.existing == null;
    return _FormDialog(
      title: adding ? 'Add building' : 'Edit ${_d['name']}',
      busy: _busy,
      error: _error,
      submit: adding ? 'Add building' : 'Save',
      submitKey: const Key('property-save'),
      onSubmit: _save,
      children: [
        TextField(
          key: const Key('property-name'),
          controller: _name,
          autofocus: adding,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Building name', hintText: 'e.g. Kilimani Heights'),
          onChanged: _suggestPrefix,
        ),
        _gap,
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: DropdownButtonFormField<String>(
              key: const Key('property-landlord'),
              initialValue: _landlordId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Landlord (owner)'),
              items: [for (final e in _names.entries) DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis))],
              onChanged: (v) => setState(() => _landlordId = v),
            ),
          ),
          const SizedBox(width: 8),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: TextButton.icon(icon: const Icon(Icons.add, size: 18), label: const Text('New'), onPressed: _newLandlord),
          ),
        ]),
        if (!adding)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('The landlord can change only while no unit has been let.', style: Theme.of(context).textTheme.bodySmall),
          ),
        _gap,
        TextField(
          key: const Key('property-prefix'),
          controller: _prefix,
          textCapitalization: TextCapitalization.characters,
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]')), LengthLimitingTextInputFormatter(8)],
          decoration: const InputDecoration(
            labelText: 'Unit code prefix',
            hintText: 'e.g. KIL',
            helperText: 'Starts every unit code in this building: KIL-B4. Keeps codes unique across buildings.',
            helperMaxLines: 2,
          ),
          onChanged: (_) => _prefixTouched = true,
        ),
        _gap,
        TextField(controller: _location, decoration: const InputDecoration(labelText: 'Where (optional)', hintText: 'e.g. Argwings Kodhek Rd, Kilimani')),
        _gap,
        TextField(
          controller: _water,
          keyboardType: TextInputType.number,
          inputFormatters: _digits,
          decoration: const InputDecoration(
            labelText: 'Water rate per m³ (optional)',
            prefixText: 'KES ',
            helperText: 'Only if water is billed from meter readings in this building.',
          ),
        ),
      ],
    );
  }
}

/// Fields every new unit in a batch shares: type, use, rent, deposit, floor, status.
class _UnitFields {
  final type = TextEditingController();
  final floor = TextEditingController();
  final rent = TextEditingController();
  final deposit = TextEditingController();
  String use = 'residential';
  String status = 'vacant';
  bool depositSameAsRent = true;

  Map<String, dynamic> row(String code) => {
        'code': code,
        'unitType': type.text.trim(),
        'floor': floor.text.trim(),
        'use': use,
        'rentKes': _kes(rent),
        'depositKes': depositSameAsRent ? _kes(rent) : _kes(deposit),
        'status': status,
      };
}

/// Add one unit or a numbered range (B1 to B10) to a building.
class AddUnitsDialog extends StatefulWidget {
  const AddUnitsDialog({super.key, required this.agency, required this.property, required this.takenKeys, this.prefix});
  final DocumentReference agency;
  final Doc property;
  final String? prefix;
  final Set<String> takenKeys;
  @override
  State<AddUnitsDialog> createState() => _AddUnitsDialogState();
}

class _AddUnitsDialogState extends State<AddUnitsDialog> {
  late final String? _prefix = widget.prefix;
  bool _range = true;
  bool _usePrefix = true;
  final _code = TextEditingController();
  final _stem = TextEditingController(text: 'A');
  final _from = TextEditingController(text: '1');
  final _to = TextEditingController(text: '10');
  bool _pad = false;
  final _f = _UnitFields();
  bool _busy = false;
  String? _error;

  List<String> get _codes {
    final p = _usePrefix ? _prefix : null;
    if (!_range) return _code.text.trim().isEmpty ? [] : [withPrefix(_code.text, p)];
    final from = int.tryParse(_from.text), to = int.tryParse(_to.text);
    if (from == null || to == null || to < from || to - from >= 400) return [];
    final width = _pad ? to.toString().length : 0;
    return [for (final c in codeRange(_stem.text.trim(), from, to, pad: width)) withPrefix(c, p)];
  }

  Future<void> _save(List<String> codes) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await functions.httpsCallable('addPropertyUnits').call({
        'agencyId': widget.agency.id,
        'propertyId': widget.property.id,
        'units': [for (final c in codes) _f.row(c)],
      });
      if (mounted) {
        final n = ((r.data as Map)['added'] as List).length;
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        messenger.showSnackBar(SnackBar(content: Text('$n unit${n == 1 ? '' : 's'} added to ${widget.property.data()['name']}.')));
      }
    } catch (e) {
      setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final codes = _codes;
    final problems = checkCodes(codes, widget.takenKeys);
    final rangeBad = _range && codes.isEmpty;
    final numField = [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(4)];
    return _FormDialog(
      title: 'Add units to ${widget.property.data()['name']}',
      width: 500,
      busy: _busy,
      error: _error,
      submit: codes.length > 1 ? 'Add ${codes.length} units' : 'Add unit',
      submitKey: const Key('units-save'),
      onSubmit: codes.isEmpty || problems.isNotEmpty ? null : () => _save(codes),
      children: [
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: true, label: Text('A numbered range'), icon: Icon(Icons.format_list_numbered, size: 18)),
            ButtonSegment(value: false, label: Text('One unit'), icon: Icon(Icons.crop_square, size: 18)),
          ],
          selected: {_range},
          onSelectionChanged: (s) => setState(() => _range = s.first),
        ),
        const SizedBox(height: 16),
        if (_range)
          Row(children: [
            Expanded(
              flex: 3,
              child: TextField(
                key: const Key('range-stem'),
                controller: _stem,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(labelText: 'Letters before', hintText: 'e.g. B, or blank'),
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 2,
              child: TextField(
                key: const Key('range-from'),
                controller: _from,
                keyboardType: TextInputType.number,
                inputFormatters: numField,
                decoration: const InputDecoration(labelText: 'From'),
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 2,
              child: TextField(
                key: const Key('range-to'),
                controller: _to,
                keyboardType: TextInputType.number,
                inputFormatters: numField,
                decoration: const InputDecoration(labelText: 'To'),
                onChanged: (_) => setState(() {}),
              ),
            ),
          ])
        else
          TextField(
            key: const Key('unit-code'),
            controller: _code,
            autofocus: true,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(labelText: 'Unit code', hintText: 'e.g. B4'),
            onChanged: (_) => setState(() {}),
          ),
        Wrap(spacing: 4, children: [
          if (_prefix != null)
            FilterChip(
              label: Text('Start codes with $_prefix-'),
              selected: _usePrefix,
              onSelected: (v) => setState(() => _usePrefix = v),
            ),
          if (_range)
            FilterChip(
              label: const Text('Same width (01, 02 … 10)'),
              selected: _pad,
              onSelected: (v) => setState(() => _pad = v),
            ),
        ].map((w) => Padding(padding: const EdgeInsets.only(top: 8), child: w)).toList()),
        const SizedBox(height: 8),
        _CodePreview(codes: codes, problems: problems, empty: rangeBad ? 'Type a range, e.g. B from 1 to 10 (at most 400).' : null),
        const SizedBox(height: 16),
        Text(codes.length > 1 ? 'The same for every unit (edit any one afterwards)' : 'Details', style: t.labelLarge),
        const SizedBox(height: 10),
        _UnitFieldsForm(f: _f, onChanged: () => setState(() {})),
      ],
    );
  }
}

class _CodePreview extends StatelessWidget {
  const _CodePreview({required this.codes, required this.problems, this.empty});
  final List<String> codes, problems;
  final String? empty;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    if (codes.isEmpty) return Text(empty ?? '', style: t.bodySmall);
    final shown = codes.length <= 12 ? codes : [...codes.take(6), '…', ...codes.skip(codes.length - 3)];
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusMd)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${codes.length} code${codes.length == 1 ? '' : 's'} tenants will type at M-Pesa', style: t.labelMedium),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final c in shown) c == '…' ? const Text('…') : CodeBadge(c, width: 80),
        ]),
        for (final p in problems.take(5))
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(p, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
          ),
      ]),
    );
  }
}

class _UnitFieldsForm extends StatelessWidget {
  const _UnitFieldsForm({required this.f, required this.onChanged});
  final _UnitFields f;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final rentNeeded = f.status != 'not_rented';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) => DropdownMenu<String>(
              key: const Key('unit-type'),
              controller: f.type,
              width: box.maxWidth,
              enableFilter: false,
              requestFocusOnTap: true,
              label: const Text('Type'),
              hintText: 'e.g. Bedsitter',
              dropdownMenuEntries: [for (final s in unitTypes) DropdownMenuEntry(value: s, label: s)],
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: DropdownButtonFormField<String>(
            initialValue: f.use,
            decoration: const InputDecoration(labelText: 'Use'),
            items: [
              for (final e in useLabels.entries.where((e) => e.key != 'unknown')) DropdownMenuItem(value: e.key, child: Text(e.value)),
            ],
            onChanged: (v) {
              f.use = v ?? 'residential';
              onChanged();
            },
          ),
        ),
      ]),
      _gap,
      Row(children: [
        Expanded(
          child: TextField(
            key: const Key('unit-rent'),
            controller: f.rent,
            keyboardType: TextInputType.number,
            inputFormatters: _digits,
            decoration: InputDecoration(labelText: rentNeeded ? 'Monthly rent' : 'Monthly rent (optional)', prefixText: 'KES '),
            onChanged: (_) => onChanged(),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: TextField(
            key: const Key('unit-deposit'),
            controller: f.depositSameAsRent ? f.rent : f.deposit,
            enabled: !f.depositSameAsRent,
            keyboardType: TextInputType.number,
            inputFormatters: _digits,
            decoration: const InputDecoration(labelText: 'Deposit', prefixText: 'KES '),
          ),
        ),
      ]),
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        controlAffinity: ListTileControlAffinity.leading,
        title: const Text('Deposit is one month\'s rent'),
        value: f.depositSameAsRent,
        onChanged: (v) {
          f.depositSameAsRent = v ?? true;
          onChanged();
        },
      ),
      Row(children: [
        Expanded(child: TextField(controller: f.floor, decoration: const InputDecoration(labelText: 'Floor (optional)'))),
        const SizedBox(width: 10),
        Expanded(
          child: DropdownButtonFormField<String>(
            initialValue: f.status,
            decoration: const InputDecoration(labelText: 'Starts as'),
            items: const [
              DropdownMenuItem(value: 'vacant', child: Text('Vacant')),
              DropdownMenuItem(value: 'not_rented', child: Text('Not rented (store, staff room)')),
            ],
            onChanged: (v) {
              f.status = v ?? 'vacant';
              onChanged();
            },
          ),
        ),
      ]),
      const SizedBox(height: 8),
      Text('Units with tenants already in them: add them here as vacant, then use "Let this unit" on each.',
          style: Theme.of(context).textTheme.bodySmall),
    ]);
  }
}

/// Add units from an Excel or CSV sheet: download the template, choose the file, check, add.
class UploadUnitsDialog extends StatefulWidget {
  const UploadUnitsDialog({super.key, required this.agency, required this.property, required this.takenKeys, this.prefix});
  final DocumentReference agency;
  final Doc property;
  final String? prefix;
  final Set<String> takenKeys;
  @override
  State<UploadUnitsDialog> createState() => _UploadUnitsDialogState();
}

class _UploadUnitsDialogState extends State<UploadUnitsDialog> {
  late final String? _prefix = widget.prefix;
  bool _usePrefix = true;
  String? _file;
  SheetResult? _sheet;
  bool _busy = false;
  String? _error;

  Future<void> _choose() async {
    final f = await pickFile();
    if (f == null) return;
    try {
      final s = readUnitSheet(f.name, f.bytes);
      setState(() {
        _file = f.name;
        _sheet = s;
        _error = null;
      });
    } catch (e) {
      setState(() => _error = 'Could not read ${f.name}. Save it as .xlsx or CSV and try again.');
    }
  }

  List<Map<String, dynamic>> get _rows => [
        for (final r in _sheet?.rows ?? <SheetRow>[])
          {
            'code': withPrefix(r.values['code'] ?? '', _usePrefix ? _prefix : null),
            'label': r.values['label'] ?? '',
            'floor': r.values['floor'] ?? '',
            'unitType': r.values['type'] ?? '',
            'use': (r.values['use'] ?? '').toLowerCase().trim().isEmpty ? 'residential' : r.values['use']!.toLowerCase().trim(),
            'rentKes': r.values['rent'] ?? '',
            'depositKes': r.values['deposit'] ?? '',
            'status': (r.values['status'] ?? '').trim().isEmpty ? 'vacant' : r.values['status']!.toLowerCase().trim(),
          },
      ];

  Future<void> _save(List<Map<String, dynamic>> rows) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await functions.httpsCallable('addPropertyUnits').call({
        'agencyId': widget.agency.id,
        'propertyId': widget.property.id,
        'units': rows,
      });
      if (mounted) {
        final n = ((r.data as Map)['added'] as List).length;
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        messenger.showSnackBar(SnackBar(content: Text('$n units added to ${widget.property.data()['name']} from $_file.')));
      }
    } catch (e) {
      setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final rows = _rows;
    final problems = [
      ...?_sheet?.problems,
      ...checkCodes([for (final r in rows) r['code'] as String], widget.takenKeys),
      for (final r in rows)
        if (r['status'] != 'not rented' && r['status'] != 'not_rented' && (r['rentKes'] as String).isEmpty) '${r['code']}: no rent',
    ];
    final name = widget.property.data()['name'] as String? ?? '';
    return _FormDialog(
      title: 'Upload units for $name',
      width: 620,
      busy: _busy,
      error: _error,
      submit: rows.isEmpty ? 'Add units' : 'Add ${rows.length} units',
      submitKey: const Key('upload-save'),
      onSubmit: rows.isEmpty || problems.isNotEmpty ? null : () => _save(rows),
      children: [
        Text('One row per unit. Columns: ${unitSheetColumns.keys.join(', ')}. Only code and rent are needed.', style: t.bodyMedium),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(
            icon: const Icon(Icons.download_outlined, size: 18),
            label: const Text('Download template'),
            onPressed: () => downloadText('units-template-${_prefix ?? 'building'}.csv', unitTemplateCsv(_prefix)),
          ),
          FilledButton.tonalIcon(
            key: const Key('choose-sheet'),
            icon: const Icon(Icons.upload_file_outlined, size: 18),
            label: Text(_file == null ? 'Choose Excel or CSV file' : 'Choose another file'),
            onPressed: _busy ? null : _choose,
          ),
        ]),
        if (_prefix != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilterChip(
                label: Text('Add $_prefix- to codes that don\'t start with it'),
                selected: _usePrefix,
                onSelected: (v) => setState(() => _usePrefix = v),
              ),
            ),
          ),
        if (_sheet != null) ...[
          const SizedBox(height: 14),
          Text('$_file: ${rows.length} unit${rows.length == 1 ? '' : 's'}'
              '${_sheet!.ignoredColumns.isEmpty ? '' : ' (ignored columns: ${_sheet!.ignoredColumns.join(', ')})'}',
              style: t.labelLarge),
          const SizedBox(height: 8),
          if (rows.isNotEmpty)
            Container(
              constraints: const BoxConstraints(maxHeight: 260),
              decoration: BoxDecoration(border: Border.all(color: Theme.of(context).colorScheme.outlineVariant), borderRadius: BorderRadius.circular(b.radiusMd)),
              child: SingleChildScrollView(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    headingRowHeight: 36,
                    dataRowMinHeight: 32,
                    dataRowMaxHeight: 36,
                    columnSpacing: 18,
                    columns: const [
                      DataColumn(label: Text('Code')),
                      DataColumn(label: Text('Type')),
                      DataColumn(label: Text('Floor')),
                      DataColumn(label: Text('Rent'), numeric: true),
                      DataColumn(label: Text('Deposit'), numeric: true),
                      DataColumn(label: Text('Status')),
                    ],
                    rows: [
                      for (final r in rows.take(100))
                        DataRow(cells: [
                          DataCell(Text(r['code'] as String, style: const TextStyle(fontWeight: FontWeight.w700))),
                          DataCell(Text(r['unitType'] as String)),
                          DataCell(Text(r['floor'] as String)),
                          DataCell(Text(r['rentKes'] as String)),
                          DataCell(Text(r['depositKes'] as String)),
                          DataCell(Text(r['status'] as String)),
                        ]),
                    ],
                  ),
                ),
              ),
            ),
          if (rows.length > 100) Text('…and ${rows.length - 100} more', style: t.bodySmall),
          for (final p in problems.take(8))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(p, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
            ),
          if (problems.length > 8) Text('…and ${problems.length - 8} more problems', style: t.bodySmall),
          if (problems.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Fix these in the sheet and choose it again.', style: t.bodySmall),
            ),
        ],
      ],
    );
  }
}

/// Edit a unit: name on the door, type, floor, use, asking rent and deposit. The code stays.
class EditUnitDialog extends StatefulWidget {
  const EditUnitDialog({super.key, required this.agency, required this.unit});
  final DocumentReference agency;
  final DocumentSnapshot<Map<String, dynamic>> unit;
  @override
  State<EditUnitDialog> createState() => _EditUnitDialogState();
}

class _EditUnitDialogState extends State<EditUnitDialog> {
  late final Map<String, dynamic> _d = widget.unit.data() ?? {};
  late final _label = TextEditingController(text: _d['label'] as String? ?? '');
  late final _type = TextEditingController(text: _d['unitType'] as String? ?? '');
  late final _floor = TextEditingController(text: _d['floor'] as String? ?? '');
  late final _rent = TextEditingController(text: _shillings(_d['baseRentCents'] as num?));
  late final _deposit = TextEditingController(text: _shillings(_d['depositCents'] as num?));
  late String _use = useLabels.containsKey(_d['use']) ? _d['use'] as String : 'unknown';
  late final bool _let = _d['currentLeaseId'] != null;
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await functions.httpsCallable('editUnit').call({
        'agencyId': widget.agency.id,
        'unitId': widget.unit.id,
        'label': _label.text,
        'unitType': _type.text,
        'floor': _floor.text,
        'use': _use,
        if (!_let) 'rentKes': _kes(_rent),
        'depositKes': _kes(_deposit),
      });
      if (mounted) Navigator.pop(context);
    } catch (e) {
      setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _FormDialog(
      title: 'Edit ${widget.unit.id}',
      busy: _busy,
      error: _error,
      submit: 'Save',
      submitKey: const Key('unit-edit-save'),
      onSubmit: _save,
      children: [
        Text('The code stays ${widget.unit.id}: tenants pay with it at M-Pesa.', style: Theme.of(context).textTheme.bodySmall),
        _gap,
        TextField(controller: _label, decoration: const InputDecoration(labelText: 'Name on the door', hintText: 'e.g. B4 or Shop 2')),
        _gap,
        Row(children: [
          Expanded(child: TextField(controller: _type, decoration: const InputDecoration(labelText: 'Type', hintText: 'e.g. 1 bedroom'))),
          const SizedBox(width: 10),
          Expanded(child: TextField(controller: _floor, decoration: const InputDecoration(labelText: 'Floor'))),
        ]),
        _gap,
        DropdownButtonFormField<String>(
          initialValue: _use,
          decoration: const InputDecoration(labelText: 'Use'),
          items: [for (final e in useLabels.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
          onChanged: (v) => setState(() => _use = v ?? 'residential'),
        ),
        _gap,
        Row(children: [
          Expanded(
            child: TextField(
              key: const Key('edit-rent'),
              controller: _rent,
              enabled: !_let,
              keyboardType: TextInputType.number,
              inputFormatters: _digits,
              decoration: InputDecoration(
                labelText: 'Asking rent',
                prefixText: 'KES ',
                helperText: _let ? 'Let: the tenant\'s rent is on their lease' : null,
                helperMaxLines: 2,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: _deposit,
              keyboardType: TextInputType.number,
              inputFormatters: _digits,
              decoration: const InputDecoration(labelText: 'Deposit', prefixText: 'KES '),
            ),
          ),
        ]),
      ],
    );
  }
}
