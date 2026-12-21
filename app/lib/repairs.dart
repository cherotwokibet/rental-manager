import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'models.dart' show kes;
import 'ui/date_picker.dart';
import 'ui/format.dart';
import 'ui/pager.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'statements.dart' show functions;
import 'ui/live.dart';

const repairStatusLabel = {'open': 'Reported', 'in_progress': 'Being fixed', 'done': 'Fixed', 'cancelled': 'Cancelled'};

Color repairColor(String s) => switch (s) {
  'open' => const Color(0xFFC2410C),
  'in_progress' => const Color(0xFF1D5FBF),
  'done' => const Color(0xFF28622A),
  _ => Colors.grey,
};

/// List of repair tickets. [canUpdate]: caretakers and office staff move tickets along.
class RepairList extends StatefulWidget {
  final DocumentReference agency;
  final Query<Map<String, dynamic>> query;
  final bool canUpdate;

  /// See and add charges on repairs: the landlord pays (on their statement) or the tenant does.
  final bool canCost;

  /// Caretaker's view: charges go on this month, no month to pick.
  final bool caretaker;
  final String empty;

  /// Shown instead of [empty] when there are no repairs at all.
  final Widget? emptyWidget;

  /// Only tickets in these statuses (null: all).
  final Set<String>? statuses;
  const RepairList({
    super.key,
    required this.agency,
    required this.query,
    this.canUpdate = false,
    this.canCost = false,
    this.caretaker = false,
    this.empty = 'No repairs.',
    this.emptyWidget,
    this.statuses,
  });

  @override
  State<RepairList> createState() => _RepairListState();
}

class _RepairListState extends State<RepairList> {
  // Kept across rebuilds (filters, tab changes) so the list does not reload.
  late Stream<QuerySnapshot<Map<String, dynamic>>> _stream = widget.query.liveSnapshots();

  @override
  void didUpdateWidget(RepairList old) {
    super.didUpdateWidget(old);
    if (old.query != widget.query) _stream = widget.query.liveSnapshots();
  }

  DocumentReference get agency => widget.agency;
  bool get canUpdate => widget.canUpdate;
  bool get canCost => widget.canCost;
  Set<String>? get statuses => widget.statuses;

  Future<void> _set(BuildContext context, String id, String status) async {
    try {
      await functions.httpsCallable('updateRepairTicket').call({'agencyId': agency.id, 'repairId': id, 'status': status});
    } on FirebaseFunctionsException catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message ?? e.code)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _stream,
      builder: (context, snap) {
        if (snap.hasError) return Text('${snap.error}');
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final docs = snap.data!.docs.where((d) => statuses == null || statuses!.contains(d['status'])).toList();
        if (docs.isEmpty)
          return widget.emptyWidget ??
              Panel(
                child: EmptyState(icon: Icons.handyman_outlined, line: widget.empty),
              );
        return PagedColumn(
          id: 'repairs-${statuses?.join(',') ?? 'all'}',
          items: docs,
          noun: 'repairs',
          itemBuilder: (context, d, i) =>
              Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CodeBadge('${d['unitId']}'),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text('${d['title']}', style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                          ),
                          StatusPill(label: repairStatusLabel[d['status']] ?? d['status'], color: repairColor(d['status'])),
                        ],
                      ),
                      if ((d.data()['description'] ?? '').toString().isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(d['description'], style: t.bodyMedium),
                      ],
                      const SizedBox(height: 12),
                      RepairProgress(data: d.data()),
                      const SizedBox(height: 8),
                      Text(
                        'Reported ${_lower(friendlyDay(d['createdAt'] as String))} by ${_who(d['reportedByRole'])}'
                        '${(d.data()['photoPaths'] as List?)?.isNotEmpty == true ? ' · ${(d['photoPaths'] as List).length} photo(s)' : ''}',
                        style: t.labelSmall?.copyWith(color: context.brand.textMuted),
                      ),
                      if ((d.data()['photoPaths'] as List?)?.isNotEmpty == true) _Photos(paths: (d['photoPaths'] as List).cast<String>()),
                      if (canCost && ((d.data()['costs'] as List?) ?? []).isNotEmpty) ...[
                        const SizedBox(height: 8),
                        for (final c in ((d.data()['costs'] as List?) ?? []).cast<Map>())
                          Padding(
                            padding: const EdgeInsets.only(bottom: 2),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  c['payer'] == 'tenant' ? Icons.person_outline : Icons.receipt_long_outlined,
                                  size: 16,
                                  color: context.brand.textMuted,
                                ),
                                const SizedBox(width: 6),
                                Expanded(child: Text(chargeLine(c, showWho: !widget.caretaker), style: t.bodySmall)),
                              ],
                            ),
                          ),
                      ],
                      if ((canUpdate && d['status'] != 'done' && d['status'] != 'cancelled') ||
                          (canCost && d['status'] != 'cancelled')) ...[
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (canUpdate && d['status'] == 'open')
                              OutlinedButton.icon(
                                icon: const Icon(Icons.construction_outlined, size: 18),
                                onPressed: () => _set(context, d.id, 'in_progress'),
                                label: const Text('Start fixing'),
                              ),
                            if (canUpdate && d['status'] != 'done' && d['status'] != 'cancelled')
                              FilledButton.tonalIcon(
                                icon: const Icon(Icons.check_rounded, size: 18),
                                onPressed: () => _set(context, d.id, 'done'),
                                label: const Text('Mark fixed'),
                              ),
                            if (canCost && d['status'] != 'cancelled')
                              TextButton.icon(
                                icon: const Icon(Icons.receipt_long_outlined, size: 18),
                                label: const Text('Add charge'),
                                onPressed: () => showDialog(
                                  context: context,
                                  builder: (_) => _CostDialog(agency: agency, repair: d, caretaker: widget.caretaker),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),

        );
      },
    );
  }
}

/// One charge on a repair, e.g. "Landlord pays KES 1,500 (glass), December statement".
String chargeLine(Map c, {bool showWho = true}) {
  final amount = kes((c['amountCents'] as num).toInt());
  final what = c['what'] != null ? ' (${c['what']})' : '';
  final who = showWho && c['byRole'] == 'caretaker' ? ' · added by the caretaker' : '';
  return c['payer'] == 'tenant'
      ? 'Tenant pays $amount$what, billed with their next rent$who'
      : 'Landlord pays $amount$what, ${formatMonth('${c['period']}')} statement$who';
}

String _lower(String day) => day == 'Today' || day == 'Yesterday' ? day.toLowerCase() : 'on $day';

String _who(Object? role) => switch (role) {
  'tenant' => 'the tenant',
  'caretaker' => 'the caretaker',
  'admin' || 'accounts' => 'the office',
  _ => '$role',
};

/// Reported → Being fixed → Fixed, with the day each step happened.
class RepairProgress extends StatelessWidget {
  const RepairProgress({super.key, required this.data});
  final Map<String, dynamic> data;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final status = data['status'] as String? ?? 'open';
    if (status == 'cancelled') return Text('Cancelled by the office.', style: t.bodySmall);
    final history = ((data['history'] as List?) ?? []).cast<Map>();
    String? when(String s) {
      final h = history.where((e) => e['status'] == s).lastOrNull;
      if (h != null) return friendlyDay('${h['at']}');
      return s == 'open' ? friendlyDay('${data['createdAt']}') : null;
    }

    final reached = switch (status) {
      'done' => 2,
      'in_progress' => 1,
      _ => 0,
    };
    final steps = [('open', 'Reported'), ('in_progress', 'Being fixed'), ('done', 'Fixed')];
    final scheme = Theme.of(context).colorScheme;
    final done = repairColor(status);
    return Row(
      children: [
        for (var i = 0; i < steps.length; i++) ...[
          if (i > 0)
            Expanded(
              child: Container(height: 2, margin: const EdgeInsets.only(bottom: 26), color: i <= reached ? done : scheme.outlineVariant),
            ),
          Column(
            children: [
              Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i <= reached ? done : scheme.surface,
                  border: Border.all(color: i <= reached ? done : scheme.outlineVariant, width: 2),
                ),
                child: i <= reached ? const Icon(Icons.check, size: 14, color: Colors.white) : null,
              ),
              const SizedBox(height: 4),
              Text(steps[i].$2, style: t.labelSmall?.copyWith(fontWeight: i == reached ? FontWeight.w700 : null)),
              Text(
                i <= reached ? (when(steps[i].$1) ?? '') : '',
                style: t.labelSmall?.copyWith(color: context.brand.textMuted, fontSize: 10),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _Photos extends StatelessWidget {
  final List<String> paths;
  const _Photos({required this.paths});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Wrap(
      spacing: 6,
      children: [
        for (final p in paths)
          FutureBuilder<String>(
            future: FirebaseStorage.instance.ref(p).getDownloadURL(),
            builder: (context, s) => s.hasData
                ? ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: Image.network(s.data!, width: 64, height: 64, fit: BoxFit.cover),
                  )
                : const SizedBox(width: 64, height: 64),
          ),
      ],
    ),
  );
}

/// Report a repair, with optional photos. Tenants: [unitId] is their own unit.
class ReportRepairSheet extends StatefulWidget {
  final DocumentReference agency;
  final String unitId;

  /// A caretaker or office person reporting it, not the tenant: the words change.
  final bool byStaff;
  const ReportRepairSheet({super.key, required this.agency, required this.unitId, this.byStaff = false});
  @override
  State<ReportRepairSheet> createState() => _ReportRepairSheetState();
}

class _ReportRepairSheetState extends State<ReportRepairSheet> {
  final _title = TextEditingController();
  final _desc = TextEditingController();
  final _photos = <XFile>[];
  final _previews = <XFile, Uint8List>{};
  String? _kind;
  bool _busy = false;
  String? _error;

  static const _kinds = [
    ('Plumbing', Icons.water_drop_outlined, 'e.g. Kitchen tap leaking'),
    ('Electrical', Icons.electrical_services_outlined, 'e.g. Bedroom socket not working'),
    ('Doors & locks', Icons.lock_outline, 'e.g. Front door lock stuck'),
    ('Water supply', Icons.shower_outlined, 'e.g. No water since morning'),
    ('Walls & roof', Icons.roofing_outlined, 'e.g. Ceiling leaking when it rains'),
    ('Other', Icons.more_horiz, 'Say what needs fixing'),
  ];

  Future<void> _pick(ImageSource source) async {
    final f = await ImagePicker().pickImage(source: source, maxWidth: 1600, imageQuality: 80);
    if (f == null) return;
    final bytes = await f.readAsBytes();
    setState(() {
      _photos.add(f);
      _previews[f] = bytes;
    });
  }

  Future<void> _send() async {
    final what = _title.text.trim();
    if (what.isEmpty && _kind == null) {
      setState(() => _error = 'Pick what kind of problem it is, or say what needs fixing');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final uid = FirebaseAuth.instance.currentUser!.uid;
      final paths = <String>[];
      for (final f in _photos) {
        final path = 'repairs/${widget.agency.id}/$uid/${DateTime.now().millisecondsSinceEpoch}-${paths.length}.jpg';
        await FirebaseStorage.instance
            .ref(path)
            .putData(_previews[f] ?? await f.readAsBytes(), SettableMetadata(contentType: 'image/jpeg'));
        paths.add(path);
      }
      await functions.httpsCallable('reportRepairTicket').call({
        'agencyId': widget.agency.id,
        'unitId': widget.unitId,
        'title': what.isEmpty ? _kind : (_kind == null || _kind == 'Other' ? what : '$_kind: $what'),
        'description': _desc.text.trim(),
        'photoPaths': paths,
      });
      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context, true);
        messenger.showSnackBar(
          SnackBar(content: Text(widget.byStaff ? 'Logged. It is on the Repairs list.' : 'Sent. You can follow it under Repairs.')),
        );
      }
    } on FirebaseException catch (e) {
      setState(() => _error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final hint = _kinds.where((k) => k.$1 == _kind).firstOrNull?.$3 ?? 'e.g. Kitchen tap leaking';
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 8, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Report a repair', style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
            Text('Unit ${widget.unitId}', style: t.bodySmall),
            const SizedBox(height: 14),
            Text('What kind of problem?', style: t.labelLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (label, icon, _) in _kinds)
                  ChoiceChip(
                    avatar: Icon(icon, size: 18),
                    label: Text(label),
                    selected: _kind == label,
                    onSelected: (on) => setState(() => _kind = on ? label : null),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _title,
              decoration: InputDecoration(labelText: 'What needs fixing?', hintText: hint),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _desc,
              maxLines: 3,
              decoration: const InputDecoration(labelText: 'Details (optional)', hintText: 'Where it is, since when, best time to come in'),
            ),
            const SizedBox(height: 14),
            Text(
              widget.byStaff ? 'Photos help whoever fixes it bring the right tools' : 'Photos help the caretaker bring the right tools',
              style: t.labelLarge,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final f in _photos)
                  Stack(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.memory(_previews[f]!, width: 72, height: 72, fit: BoxFit.cover),
                      ),
                      Positioned(
                        right: 0,
                        top: 0,
                        child: InkWell(
                          onTap: () => setState(() {
                            _photos.remove(f);
                            _previews.remove(f);
                          }),
                          child: const CircleAvatar(
                            radius: 11,
                            backgroundColor: Colors.black54,
                            child: Icon(Icons.close, size: 14, color: Colors.white),
                          ),
                        ),
                      ),
                    ],
                  ),
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _pick(ImageSource.camera),
                  icon: const Icon(Icons.photo_camera_outlined),
                  label: const Text('Take photo'),
                ),
                TextButton.icon(
                  onPressed: _busy ? null : () => _pick(ImageSource.gallery),
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const Text('From gallery'),
                ),
              ],
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(_error!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
              ),
            const SizedBox(height: 16),
            FilledButton.icon(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
              onPressed: _busy ? null : _send,
              icon: _busy
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.send_rounded),
              label: Text(_busy ? 'Sending…' : (widget.byStaff ? 'Log the repair' : 'Send to the caretaker')),
            ),
          ],
        ),
      ),
    );
  }
}

class _CostDialog extends StatefulWidget {
  final DocumentReference agency;
  final QueryDocumentSnapshot<Map<String, dynamic>> repair;
  final bool caretaker;
  const _CostDialog({required this.agency, required this.repair, this.caretaker = false});
  @override
  State<_CostDialog> createState() => _CostDialogState();
}

class _CostDialogState extends State<_CostDialog> {
  final _amount = TextEditingController();
  final _what = TextEditingController();
  late final _period = TextEditingController(
    text: () {
      final n = DateTime.now();
      return '${n.year}-${n.month.toString().padLeft(2, '0')}';
    }(),
  );
  String _payer = 'landlord';
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    final amount = num.tryParse(_amount.text.trim().replaceAll(',', ''));
    if (amount == null || amount <= 0) {
      setState(() => _error = 'Enter the amount in shillings');
      return;
    }
    if (_payer == 'tenant' && _what.text.trim().isEmpty) {
      setState(() => _error = 'Say what the tenant is paying for');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await functions.httpsCallable('addRepairCost').call({
        'agencyId': widget.agency.id,
        'repairId': widget.repair.id,
        'amountKes': amount,
        'description': _what.text.trim(),
        'payer': _payer,
        if (!widget.caretaker) 'period': _period.text.trim(),
      });
      if (mounted) {
        final messenger = ScaffoldMessenger.of(context);
        Navigator.pop(context);
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              _payer == 'tenant'
                  ? 'Added: the tenant is billed ${kes((amount * 100).round())} with their next rent.'
                  : 'Added: ${kes((amount * 100).round())} for the landlord.',
            ),
          ),
        );
      }
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final r = widget.repair.data();
    final costs = ((r['costs'] as List?) ?? []).cast<Map>();
    final note = switch ((_payer, widget.caretaker)) {
      ('tenant', _) => 'Billed to the tenant now, due with their next rent. They see it on their statement.',
      ('landlord', true) => 'Deducted from what the landlord gets for this month. The office sees it on the repair.',
      _ => 'Deducted on the landlord\'s statement for the month below.',
    };
    return AppDialog(
      title: const Text('Add a charge'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CodeBadge('${r['unitId']}'),
                  const SizedBox(width: 10),
                  Expanded(child: Text('${r['title']}', style: t.titleSmall)),
                ],
              ),
              if (costs.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text('Already added', style: t.labelMedium),
                for (final c in costs) Text(chargeLine(c, showWho: !widget.caretaker), style: t.bodySmall),
              ],
              const SizedBox(height: 14),
              Text('Who pays?', style: t.labelLarge),
              const SizedBox(height: 6),
              ChipRow<String>(
                options: const {'landlord': 'Landlord', 'tenant': 'Tenant'},
                selected: _payer,
                onSelected: (v) => setState(() {
                  _payer = v;
                  _error = null;
                }),
              ),
              const SizedBox(height: 6),
              Text(note, style: t.bodySmall?.copyWith(color: context.brand.textMuted)),
              const SizedBox(height: 8),
              TextField(
                controller: _amount,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Amount', prefixText: 'KES '),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _what,
                decoration: InputDecoration(
                  labelText: _payer == 'tenant' ? 'What for' : 'What for (optional)',
                  hintText: _payer == 'tenant' ? 'e.g. broken window pane' : 'e.g. parts, labour, plumber',
                ),
              ),
              if (!widget.caretaker && _payer == 'landlord') ...[
                const SizedBox(height: 8),
                MonthField(label: 'Statement month', value: _period.text, onChanged: (v) => setState(() => _period.text = v)),
              ],
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _save, child: Text(_busy ? 'Adding…' : 'Add charge')),
      ],
    );
  }
}
