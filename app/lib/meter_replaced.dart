// The office types that a unit's water meter was replaced: the old meter's last number and the
// new one's first, so the next bill adds the units on both. Without it the new meter's lower
// numbers wait as "look wrong" and are never billed. The server does the sums (replaceMeter in
// functions/src/water.ts); this pop-up asks and shows.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import 'call_error.dart';
import 'models.dart';
import 'payments.dart' show callFunction, CallFunction, callSure, meterBefore, parseAmount;
import 'ui/date_picker.dart';
import 'ui/format.dart' show onDay;
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'water.dart';

/// A monthly reading that waits because its number looks wrong.
typedef HeldReading = ({String period, int number, String readAt});

Future<void> openMeterReplaced(BuildContext context, DocumentReference agency, Unit unit) => showDialog(
      context: context,
      builder: (_) => MeterReplacedDialog(
        agencyId: agency.id,
        unitId: unit.code,
        swaps: unit.meterSwaps,
        loadHeld: () async {
          final q = await agency.collection('meterReadings').where('unitId', isEqualTo: unit.code).where('status', isEqualTo: 'check').get();
          return [
            for (final d in q.docs) (period: d['period'] as String, number: wholeUnits(d['readingM3'] as num), readAt: d['readAt'] as String? ?? '${d['period']}-28'),
          ]..sort((a, b) => a.period.compareTo(b.period));
        },
        loadBefore: (day, withoutSwap) => meterBefore(agency.id, unit.code, day: day, withoutSwap: withoutSwap),
      ),
    );

/// What the old meter had counted since its last known number, and what happens to it.
({String text, bool warn, bool wrong})? oldMeterLine(MeterBefore? b, num? typed, {required bool unread}) {
  final last = b?.last;
  if (b == null || last == null) return null;
  final since = '$last${b.day == null ? '' : ' ${onDay(b.day!)}'}';
  if (unread) return (text: 'Nothing is billed for the old meter after its last known number, $since.', warn: false, wrong: false);
  if (typed == null) return (text: 'The old meter was at $since.', warn: false, wrong: false);
  if (typed < last) return (text: 'Lower than the old meter\'s last known number, $since. Check it.', warn: true, wrong: true);
  // Replaced once before since the last reading: that meter's units wait too.
  final used = wholeUnits(typed) - last + (b.swap?.units ?? 0);
  if (used == 0) return (text: 'Nothing used on the old meter since its last known number, $since.', warn: false, wrong: false);
  final high = tooManyUnits(used, b.recent);
  final amount = b.rateCents == null ? '' : ', ${kes((used * b.rateCents! / 100).round() * 100)}';
  return (
    text: '${unitsText(used)} on the old meter since its last known number, $since$amount. Added to the units on the new one.'
        '${high ? ' That is a lot: were the red numbers typed too?' : ''}',
    warn: high,
    wrong: false,
  );
}

/// Numbers read before the day chosen stay unbilled: most likely the day is wrong.
String? readTooEarly(List<HeldReading> held, String? day) {
  if (day == null) return null;
  // Read times are stored in UTC; the days are Kenyan.
  String dayOf(String iso) => (DateTime.tryParse(iso)?.toUtc().add(const Duration(hours: 3)).toIso8601String() ?? iso).substring(0, 10);
  final early = held.where((h) => dayOf(h.readAt).compareTo(day) < 0).toList();
  if (early.isEmpty) return null;
  final h = early.first;
  return 'The number ${h.number} was read ${onDay(h.readAt)}, before this day, so it will not be billed. '
      'If it was read on the new meter, choose an earlier day.';
}

/// What was done, in words, from the answer of `recordMeterReplacement`.
List<String> replacedSummary(Map<String, dynamic> a, {bool removed = false}) {
  final billed = (a['billedCents'] as num? ?? 0).toInt(), off = (a['cancelledCents'] as num? ?? 0).toInt();
  return [
    removed ? 'Taken off.' : 'Saved.',
    if (off > 0) 'Water bills of ${kes(off)} made from the wrong numbers are cancelled.',
    if (billed > 0) off > 0 ? 'Billed again from the right ones: ${kes(billed)}.' : 'Water that was waiting is now billed: ${kes(billed)}.',
    if (!removed && billed == 0) 'The next water bill counts both meters.',
    for (final h in (a['stillHeld'] as List? ?? const []).whereType<Map>())
      'The ${formatMonth('${h['period']}')} number, ${h['readingM3']}, is not billed: ${_lowerFirst('${h['reason']}')}. '
          'Check the day and the numbers here, or ask the caretaker to read the meter again.',
  ];
}

String _lowerFirst(String s) => s.isEmpty ? s : s[0].toLowerCase() + s.substring(1);

class MeterReplacedDialog extends StatefulWidget {
  const MeterReplacedDialog({
    super.key,
    required this.agencyId,
    required this.unitId,
    required this.swaps,
    required this.loadHeld,
    required this.loadBefore,
    this.call = callFunction,
  });
  final String agencyId, unitId;

  /// Replacements already typed, oldest first (units/{u}.meterSwaps).
  final List<Map<String, dynamic>> swaps;
  final Future<List<HeldReading>> Function() loadHeld;

  /// The meter's last number by a day; as if one replacement had not been typed, when correcting it.
  final Future<MeterBefore?> Function(String day, String? withoutSwap) loadBefore;
  final CallFunction call;

  @override
  State<MeterReplacedDialog> createState() => _MeterReplacedDialogState();
}

class _MeterReplacedDialogState extends State<MeterReplacedDialog> {
  final _old = TextEditingController(), _new = TextEditingController(text: '0');
  /// Null: not chosen yet. Today unless numbers are waiting, since those were read after the day.
  String? _day = isoDay(DateTime.now());
  bool _unread = false, _busy = false, _typing = false;

  /// The replacement being corrected.
  String? _fixing;
  MeterBefore? _before;
  List<HeldReading> _held = const [];
  String? _problem;
  List<String>? _done;

  @override
  void initState() {
    super.initState();
    _typing = widget.swaps.isEmpty;
    _loadBefore();
    widget.loadHeld().then((h) {
      if (!mounted || h.isEmpty) return;
      setState(() {
        _held = h;
        if (_fixing == null && _old.text.isEmpty) _day = null;
      });
    }, onError: (_) {});
  }

  @override
  void dispose() {
    _old.dispose();
    _new.dispose();
    super.dispose();
  }

  Future<void> _loadBefore() async {
    final day = _day, fixing = _fixing;
    final b = await widget.loadBefore(day ?? isoDay(DateTime.now()), fixing);
    // An answer for a day no longer chosen is dropped.
    if (mounted && day == _day && fixing == _fixing) setState(() => _before = b);
  }

  void _start([Map<String, dynamic>? wrong]) {
    setState(() {
      _typing = true;
      _problem = null;
      _before = null;
      _fixing = wrong?['id'] as String?;
      _day = wrong?['day'] as String? ?? (_held.isEmpty ? isoDay(DateTime.now()) : null);
      _unread = wrong != null && wrong['oldRead'] == false;
      _old.text = wrong == null || _unread ? '' : '${wrong['oldM3']}';
      _new.text = '${wrong?['newM3'] ?? 0}';
    });
    _loadBefore();
  }

  Future<void> _send({Map<String, dynamic>? remove}) async {
    if (remove != null) {
      final yes = await showDialog<bool>(
        context: context,
        builder: (context) => AppDialog(
          title: const Text('Take this replacement off?'),
          content: const SizedBox(
            width: 380,
            child: Text('Use this only if the meter was not replaced. Water bills made with it are cancelled, and the numbers read since wait to be checked.'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep it')),
            FilledButton(key: const Key('swap-remove-yes'), onPressed: () => Navigator.pop(context, true), child: const Text('Take it off')),
          ],
        ),
      );
      if (yes != true || !mounted) return;
    }
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final a = await callSure(context, 'recordMeterReplacement', {
        'agencyId': widget.agencyId,
        'unitId': widget.unitId,
        if (remove != null) ...{'remove': true, 'replaces': remove['id']} else ...{
          'day': _day,
          'oldM3': _unread ? null : wholeUnits(parseAmount(_old.text)!),
          'newM3': wholeUnits(parseAmount(_new.text)!),
          'replaces': ?_fixing,
        },
      }, 'sure', call: widget.call);
      if (a != null && mounted) setState(() => _done = replacedSummary(a, removed: remove != null));
    } on FirebaseFunctionsException catch (e) {
      if (mounted) setState(() => _problem = e.code == 'unavailable' || e.code == 'internal' ? 'Could not save. Check your internet and try again.' : e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final oldNumber = parseAmount(_old.text), newNumber = parseAmount(_new.text);
    final line = oldMeterLine(_before, oldNumber, unread: _unread);
    final ready = !_busy && _day != null && (_unread || (oldNumber != null && oldNumber >= 0)) && newNumber != null && newNumber >= 0 && line?.wrong != true;
    final early = readTooEarly(_held, _day);
    final done = _done;
    return AppDialog(
      title: Text('Water meter replaced: ${widget.unitId}'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (done != null)
              for (final (i, s) in done.indexed)
                Padding(padding: EdgeInsets.only(top: i == 0 ? 0 : 8), child: Text(s, style: i == 0 ? t.titleMedium : t.bodyMedium))
            else ...[
              for (final (i, s) in widget.swaps.indexed)
                if (s['id'] != _fixing) _typed(context, s, last: i == widget.swaps.length - 1),
              if (_typing) ...[
                Text(
                  _fixing != null
                      ? 'Type the right numbers. A water bill made from the wrong ones is cancelled and made again.'
                      : 'The next water bill adds the units on the old meter, up to its last number, to the units on the new one. $meterHelp',
                  style: t.bodySmall,
                ),
                if (_held.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Waiting, not billed: ${_held.map((h) => '${formatMonth(h.period)}, meter ${h.number}').join('; ')}. '
                    'Choose the day the meter was replaced, before these were read. Past months are billed as soon as you save.',
                    key: const Key('swap-held'),
                    style: t.bodyMedium?.copyWith(color: b.warning, fontWeight: FontWeight.w600),
                  ),
                ],
                const SizedBox(height: 14),
                DateField(
                  key: const Key('swap-day'),
                  label: 'Day it was replaced',
                  value: _day,
                  last: DateTime.now(),
                  enabled: !_busy,
                  onChanged: (v) {
                    setState(() {
                      _day = v;
                      _before = null;
                    });
                    _loadBefore();
                  },
                ),
                if (early != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(early,
                        key: const Key('swap-early'), style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: b.warning)),
                  ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('swap-old'),
                  controller: _old,
                  enabled: !_unread && !_busy,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Last number on the old meter'),
                  onChanged: (_) => setState(() {}),
                ),
                if (line != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(line.text,
                        key: const Key('swap-old-line'),
                        style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: line.warn ? b.warning : null)),
                  ),
                CheckboxListTile(
                  key: const Key('swap-unread'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  dense: true,
                  value: _unread,
                  onChanged: _busy ? null : (v) => setState(() => _unread = v == true),
                  title: Text('The old meter could not be read', style: t.bodyMedium),
                ),
                const SizedBox(height: 4),
                TextField(
                  key: const Key('swap-new'),
                  controller: _new,
                  enabled: !_busy,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'First number on the new meter', helperText: 'Usually 0. A used meter starts higher.'),
                  onChanged: (_) => setState(() {}),
                ),
              ],
              if (_problem != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(_problem!, key: const Key('swap-problem'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
            ],
          ]),
        ),
      ),
      actions: [
        if (done == null && _typing) ...[
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const Key('swap-save'), onPressed: ready ? _send : null, child: Text(_busy ? 'Saving…' : 'Save')),
        ] else ...[
          if (done == null) TextButton(key: const Key('swap-again'), onPressed: _busy ? null : _start, child: const Text('Replaced again')),
          FilledButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Close')),
        ],
      ],
    );
  }

  /// One replacement already typed. Only the last can be corrected or taken off.
  Widget _typed(BuildContext context, Map<String, dynamic> s, {required bool last}) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Replaced ${onDay('${s['day']}')}', style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 2),
        Text(
          s['oldRead'] == false
              ? 'The old meter could not be read; its last known number was ${s['oldM3']}. The new one started from ${s['newM3']}.'
              : 'The old meter stopped at ${s['oldM3']}. The new one started from ${s['newM3']}.',
          style: t.bodyMedium,
        ),
        if (last && !_typing)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              OutlinedButton.icon(
                  key: const Key('swap-fix'),
                  onPressed: _busy ? null : () => _start(s),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('Correct it')),
              OutlinedButton.icon(
                  key: const Key('swap-remove'),
                  onPressed: _busy ? null : () => _send(remove: s),
                  icon: const Icon(Icons.undo, size: 18),
                  label: const Text('It was not replaced')),
            ]),
          ),
      ]),
    );
  }
}
