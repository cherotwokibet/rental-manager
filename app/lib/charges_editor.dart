// Monthly charges besides rent (service charge, garbage, and any type the
// agency adds: security, parking, internet…). Used when adding or editing a
// unit (its usual charges), letting it (copied to the lease, can change) and
// on a tenant's "Monthly charges".
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'call_error.dart';
import 'statements.dart' show functions;
import 'ui/live.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// A kind of monthly charge: built in, or one the agency added.
class ChargeType {
  const ChargeType(this.id, this.name);
  final String id, name;
}

/// Always offered; the agency's own types (agency doc `chargeTypes`) come after.
const builtInChargeTypes = [ChargeType('service', 'Service charge'), ChargeType('garbage', 'Garbage collection')];

/// Ideas offered when adding a new type (only those the agency doesn't have yet).
const chargeTypeIdeas = ['Security', 'Parking', 'Internet', 'Cleaning', 'Water (fixed)'];

/// Built-in types, then the agency's own, from the agency doc.
List<ChargeType> chargeTypesOf(Map<String, dynamic>? agency) => [
      ...builtInChargeTypes,
      for (final t in (agency?['chargeTypes'] as List?) ?? const [])
        if (t is Map && t['id'] is String && t['name'] is String) ChargeType(t['id'] as String, t['name'] as String),
    ];

String _shillings(int cents) => cents % 100 == 0 ? '${cents ~/ 100}' : (cents / 100).toStringAsFixed(2);

/// One charge in the list: its type and the amount typed.
class ChargeLine {
  ChargeLine(this.kind, this.name, [int? cents]) : amount = TextEditingController(text: cents == null ? '' : _shillings(cents));
  final String kind, name;
  final TextEditingController amount;
}

/// The charges being edited, and what to send to the server.
class ChargesController extends ChangeNotifier {
  ChargesController([List<ChargeLine>? lines]) : lines = lines ?? [];

  /// From a stored list (unit or lease `charges`: kind, name, amountCents).
  factory ChargesController.from(Object? stored) {
    final out = <ChargeLine>[];
    for (final c in (stored as List?) ?? const []) {
      if (c is! Map || c['kind'] is! String) continue;
      final kind = c['kind'] as String;
      final name = (c['name'] as String?) ?? builtInChargeTypes.where((t) => t.id == kind).firstOrNull?.name ?? kind;
      out.add(ChargeLine(kind, name, (c['amountCents'] as num?)?.toInt()));
    }
    return ChargesController(out);
  }

  final List<ChargeLine> lines;

  /// Swap in a stored list (unit or lease `charges`) once it has loaded.
  void load(Object? stored) {
    for (final l in lines) {
      l.amount.dispose();
    }
    lines
      ..clear()
      ..addAll(ChargesController.from(stored).lines);
    notifyListeners();
  }

  bool has(String kind) => lines.any((l) => l.kind == kind);

  ChargeLine add(ChargeType t) {
    final l = ChargeLine(t.id, t.name);
    lines.add(l);
    notifyListeners();
    return l;
  }

  void remove(ChargeLine l) {
    lines.remove(l);
    l.amount.dispose();
    notifyListeners();
  }

  /// Total a month, in cents, of the amounts typed so far.
  int get totalCents => lines.fold(0, (s, l) => s + ((num.tryParse(l.amount.text.replaceAll(',', '')) ?? 0) * 100).round());

  /// What the server takes: [{kind, name, amountKes}].
  List<Map<String, dynamic>> toPayload() => [
        for (final l in lines) {'kind': l.kind, 'name': l.name, 'amountKes': num.tryParse(l.amount.text.replaceAll(',', '')) ?? 0},
      ];

  @override
  void dispose() {
    for (final l in lines) {
      l.amount.dispose();
    }
    super.dispose();
  }
}

/// The list of monthly charges with an amount each, chips to add any type the
/// agency uses, and "New charge type" to make one (security, parking…).
class ChargesEditor extends StatefulWidget {
  const ChargesEditor({super.key, required this.agency, required this.controller, this.title = 'Monthly charges besides rent', this.note});
  final DocumentReference agency;
  final ChargesController controller;
  final String title;
  final String? note;

  @override
  State<ChargesEditor> createState() => _ChargesEditorState();
}

class _ChargesEditorState extends State<ChargesEditor> {
  late final _agency = widget.agency.liveSnapshots();

  Future<ChargeType?> _newType(List<ChargeType> types) => showDialog<ChargeType>(
        context: context,
        builder: (_) => NewChargeTypeDialog(agency: widget.agency, existing: types),
      );

  @override
  Widget build(BuildContext context) => StreamBuilder<DocumentSnapshot>(
        stream: _agency,
        builder: (context, snap) {
          final types = chargeTypesOf(snap.data?.data() as Map<String, dynamic>?);
          return ChargesList(
            types: types,
            controller: widget.controller,
            title: widget.title,
            note: widget.note,
            onNewType: () => _newType(types),
          );
        },
      );
}

/// What [ChargesEditor] shows, given the agency's charge types.
class ChargesList extends StatefulWidget {
  const ChargesList({
    super.key,
    required this.types,
    required this.controller,
    required this.onNewType,
    this.title = 'Monthly charges besides rent',
    this.note,
  });
  final List<ChargeType> types;
  final ChargesController controller;
  final Future<ChargeType?> Function() onNewType;
  final String title;
  final String? note;

  @override
  State<ChargesList> createState() => _ChargesListState();
}

class _ChargesListState extends State<ChargesList> {
  final _focus = <ChargeLine, FocusNode>{};

  @override
  void dispose() {
    for (final f in _focus.values) {
      f.dispose();
    }
    super.dispose();
  }

  void _addLine(ChargeType t) {
    final l = widget.controller.add(t);
    final f = _focus[l] = FocusNode();
    WidgetsBinding.instance.addPostFrameCallback((_) => f.requestFocus());
  }

  Future<void> _newType() async {
    final t = await widget.onNewType();
    if (t != null && mounted && !widget.controller.has(t.id)) _addLine(t);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final c = widget.controller;
        final free = widget.types.where((x) => !c.has(x.id)).toList();
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Row(children: [
              Expanded(child: Text(widget.title, style: t.labelLarge)),
              if (c.lines.isNotEmpty)
                Text('KES ${_comma(c.totalCents ~/ 100)} a month',
                    key: const Key('charges-total'), style: t.labelMedium?.copyWith(color: b.textMuted)),
            ]),
          ),
          for (final l in c.lines)
            Row(key: ObjectKey(l), crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: TextField(
                  key: Key('charge-${l.kind}'),
                  controller: l.amount,
                  focusNode: _focus[l],
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9,.]'))],
                  decoration: InputDecoration(labelText: '${l.name} a month', prefixText: 'KES ', hintText: '0'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 22, left: 4),
                child: IconButton(
                  key: Key('charge-remove-${l.kind}'),
                  tooltip: 'Remove ${l.name}',
                  icon: const Icon(Icons.remove_circle_outline),
                  onPressed: () {
                    _focus.remove(l)?.dispose();
                    c.remove(l);
                  },
                ),
              ),
            ]),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final x in free)
              ActionChip(
                key: Key('charge-add-${x.id}'),
                avatar: const Icon(Icons.add, size: 16),
                label: Text(x.name),
                onPressed: () => _addLine(x),
              ),
            ActionChip(
              key: const Key('charge-new-type'),
              avatar: Icon(Icons.playlist_add, size: 18, color: Theme.of(context).colorScheme.primary),
              label: const Text('New charge type'),
              onPressed: _newType,
            ),
          ]),
          const SizedBox(height: 8),
          Text(
            widget.note ?? 'Billed with rent every month and passed to the landlord. No commission is taken on them.',
            style: t.bodySmall,
          ),
        ]);
      },
    );
  }
}

String _comma(int n) => n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');

/// Name a new kind of monthly charge; it is kept for the whole agency.
class NewChargeTypeDialog extends StatefulWidget {
  const NewChargeTypeDialog({super.key, required this.agency, required this.existing});
  final DocumentReference agency;
  final List<ChargeType> existing;

  @override
  State<NewChargeTypeDialog> createState() => _NewChargeTypeDialogState();
}

class _NewChargeTypeDialogState extends State<NewChargeTypeDialog> {
  final _name = TextEditingController();
  bool _busy = false;
  String? _error;

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.length < 2) return setState(() => _error = 'Type a name for the charge, e.g. Security');
    final same = widget.existing.where((t) => t.name.toLowerCase() == name.toLowerCase()).firstOrNull;
    if (same != null) return Navigator.pop(context, same);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await functions.httpsCallable('addAgencyChargeType').call({'agencyId': widget.agency.id, 'name': name});
      final d = Map<String, dynamic>.from(r.data as Map);
      if (mounted) Navigator.pop(context, ChargeType(d['id'] as String, d['name'] as String));
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final have = widget.existing.map((e) => e.name.toLowerCase()).toSet();
    final ideas = chargeTypeIdeas.where((i) => !have.contains(i.toLowerCase())).toList();
    return AppDialog(
      title: const Text('New charge type'),
      scrollable: true,
      content: SizedBox(
        width: 380,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            key: const Key('charge-type-name'),
            controller: _name,
            autofocus: true,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Name on the bill', hintText: 'e.g. Security'),
            onSubmitted: (_) => _busy ? null : _save(),
          ),
          if (ideas.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final i in ideas) ActionChip(label: Text(i), onPressed: () => setState(() => _name.text = i)),
            ]),
          ],
          const SizedBox(height: 10),
          Text('Saved for the whole agency, so it is offered on every unit from now on. Water by meter reading and late fees have their own places.',
              style: t.bodySmall),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
            ),
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const Key('charge-type-save'), onPressed: _busy ? null : _save, child: const Text('Add charge type')),
      ],
    );
  }
}
