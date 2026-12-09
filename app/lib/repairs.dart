import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'models.dart' show kes;
import 'statements.dart' show functions;

const repairStatusLabel = {'open': 'Reported', 'in_progress': 'Being fixed', 'done': 'Fixed', 'cancelled': 'Cancelled'};

Color repairColor(String s) => switch (s) {
      'open' => const Color(0xFFC2410C),
      'in_progress' => const Color(0xFF1D5FBF),
      'done' => const Color(0xFF28622A),
      _ => Colors.grey,
    };

/// List of repair tickets. [canUpdate]: caretakers and office staff move tickets along.
class RepairList extends StatelessWidget {
  final DocumentReference agency;
  final Query<Map<String, dynamic>> query;
  final bool canUpdate;

  /// Office staff: see and add what repairs cost (charged to the landlord's statement).
  final bool canCost;
  final String empty;
  const RepairList(
      {super.key,
      required this.agency,
      required this.query,
      this.canUpdate = false,
      this.canCost = false,
      this.empty = 'No repairs.'});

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
      stream: query.snapshots(),
      builder: (context, snap) {
        if (snap.hasError) return Text('${snap.error}');
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final docs = snap.data!.docs;
        if (docs.isEmpty) return Padding(padding: const EdgeInsets.all(8), child: Text(empty, style: t.bodyMedium));
        return Column(children: [
          for (final d in docs)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text('${d['unitId']} · ${d['title']}', style: t.titleSmall)),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                          color: repairColor(d['status']).withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
                      child: Text(repairStatusLabel[d['status']] ?? d['status'],
                          style: t.labelSmall?.copyWith(color: repairColor(d['status']))),
                    ),
                  ]),
                  if ((d.data()['description'] ?? '').toString().isNotEmpty) Text(d['description'], style: t.bodySmall),
                  Text('Reported ${(d['createdAt'] as String).substring(0, 10)} by ${d['reportedByRole']}'
                      '${(d.data()['photoPaths'] as List?)?.isNotEmpty == true ? ' · ${(d['photoPaths'] as List).length} photo(s)' : ''}',
                      style: t.labelSmall),
                  if ((d.data()['photoPaths'] as List?)?.isNotEmpty == true) _Photos(paths: (d['photoPaths'] as List).cast<String>()),
                  if (canCost)
                    for (final c in ((d.data()['costs'] as List?) ?? []).cast<Map>())
                      Text('Cost${c['what'] != null ? ' (${c['what']})' : ''}: ${kes((c['amountCents'] as num).toInt())} on the ${c['period']} statement',
                          style: t.bodySmall),
                  Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                    if (canUpdate && d['status'] == 'open')
                      TextButton(onPressed: () => _set(context, d.id, 'in_progress'), child: const Text('Being fixed')),
                    if (canUpdate && d['status'] != 'done' && d['status'] != 'cancelled')
                      TextButton(onPressed: () => _set(context, d.id, 'done'), child: const Text('Mark fixed')),
                    if (canCost && d['status'] != 'cancelled')
                      TextButton.icon(
                        icon: const Icon(Icons.receipt_long_outlined, size: 18),
                        label: Text(d.data()['totalCostCents'] == null
                            ? 'Add cost'
                            : 'Add cost (so far ${kes((d['totalCostCents'] as num).toInt())})'),
                        onPressed: () => showDialog(
                            context: context, builder: (_) => _CostDialog(agency: agency, repair: d)),
                      ),
                  ]),
                ]),
              ),
            ),
        ]);
      },
    );
  }
}

class _Photos extends StatelessWidget {
  final List<String> paths;
  const _Photos({required this.paths});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Wrap(spacing: 6, children: [
          for (final p in paths)
            FutureBuilder<String>(
              future: FirebaseStorage.instance.ref(p).getDownloadURL(),
              builder: (context, s) => s.hasData
                  ? ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: Image.network(s.data!, width: 64, height: 64, fit: BoxFit.cover))
                  : const SizedBox(width: 64, height: 64),
            ),
        ]),
      );
}

/// Report a repair, with optional photos. Tenants: [unitId] is their own unit.
class ReportRepairSheet extends StatefulWidget {
  final DocumentReference agency;
  final String unitId;
  const ReportRepairSheet({super.key, required this.agency, required this.unitId});
  @override
  State<ReportRepairSheet> createState() => _ReportRepairSheetState();
}

class _ReportRepairSheetState extends State<ReportRepairSheet> {
  final _title = TextEditingController();
  final _desc = TextEditingController();
  final _photos = <XFile>[];
  bool _busy = false;
  String? _error;

  Future<void> _pick() async {
    final f = await ImagePicker().pickImage(source: ImageSource.camera, maxWidth: 1600, imageQuality: 80);
    if (f != null) setState(() => _photos.add(f));
  }

  Future<void> _send() async {
    if (_title.text.trim().isEmpty) {
      setState(() => _error = 'Say what needs fixing');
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
        await FirebaseStorage.instance.ref(path).putData(await f.readAsBytes(), SettableMetadata(contentType: 'image/jpeg'));
        paths.add(path);
      }
      await functions.httpsCallable('reportRepairTicket').call({
        'agencyId': widget.agency.id,
        'unitId': widget.unitId,
        'title': _title.text.trim(),
        'description': _desc.text.trim(),
        'photoPaths': paths,
      });
      if (mounted) Navigator.pop(context, true);
    } on FirebaseException catch (e) {
      setState(() => _error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Report a repair · ${widget.unitId}', style: t.titleLarge),
        const SizedBox(height: 12),
        TextField(controller: _title, decoration: const InputDecoration(labelText: 'What needs fixing?', hintText: 'e.g. Kitchen tap leaking')),
        const SizedBox(height: 12),
        TextField(controller: _desc, maxLines: 3, decoration: const InputDecoration(labelText: 'Details (optional)')),
        const SizedBox(height: 12),
        Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          OutlinedButton.icon(onPressed: _busy ? null : _pick, icon: const Icon(Icons.photo_camera_outlined), label: const Text('Add photo')),
          if (_photos.isNotEmpty) Text('${_photos.length} photo(s)'),
        ]),
        if (_error != null) Text(_error!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: FilledButton(onPressed: _busy ? null : _send, child: Text(_busy ? 'Sending…' : 'Send')),
        ),
      ]),
    );
  }
}


class _CostDialog extends StatefulWidget {
  final DocumentReference agency;
  final QueryDocumentSnapshot<Map<String, dynamic>> repair;
  const _CostDialog({required this.agency, required this.repair});
  @override
  State<_CostDialog> createState() => _CostDialogState();
}

class _CostDialogState extends State<_CostDialog> {
  final _amount = TextEditingController();
  final _what = TextEditingController();
  late final _period = TextEditingController(text: () {
    final n = DateTime.now();
    return '${n.year}-${n.month.toString().padLeft(2, '0')}';
  }());
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    final amount = num.tryParse(_amount.text.trim().replaceAll(',', ''));
    if (amount == null) {
      setState(() => _error = 'Enter the cost in shillings');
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
        'period': _period.text.trim(),
      });
      if (mounted) Navigator.pop(context);
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.message ?? e.code);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Cost: ${widget.repair['unitId']} · ${widget.repair['title']}'),
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Paid by the landlord: deducted on their statement for the month below.',
              style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 12),
          TextField(
            controller: _amount,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Cost', prefixText: 'KES '),
          ),
          const SizedBox(height: 12),
          TextField(controller: _what, decoration: const InputDecoration(labelText: 'What for (e.g. parts, labour)')),
          const SizedBox(height: 12),
          TextField(controller: _period, decoration: const InputDecoration(labelText: 'Statement month (YYYY-MM)')),
          if (_error != null) Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('Save')),
      ],
    );
  }
}
