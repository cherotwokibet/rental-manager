// Statements office staff and caretakers can print, save or send: one tenant
// (current or moved out) or everyone a unit has had, for any months. The file
// (PDF, Excel or CSV) is made by generateTenantStatement and saved to the browser's downloads.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import 'call_error.dart';
import 'models.dart';
import 'statement_format.dart';
import 'statements.dart' show functions;
import 'ui/date_picker.dart';
import 'ui/format.dart' show dayInLine;
import 'ui/pager.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'web_files.dart';
import 'tenant_statement_choice.dart';
import 'ui/live.dart';

export 'tenant_statement_choice.dart';

/// Opens the statement maker for a unit. [leaseId] picks a tenancy to start with;
/// [wholeUnit] starts on "everyone who has rented this unit".
Future<void> showStatementMaker(
  BuildContext context, {
  required String agencyId,
  required String unitId,
  String? leaseId,
  bool wholeUnit = false,
}) {
  final body = StatementMaker(agencyId: agencyId, unitId: unitId, leaseId: leaseId, wholeUnit: wholeUnit);
  if (isPhone(context)) {
    return showAppSheet(context, builder: (_) => SingleChildScrollView(child: body));
  }
  return showDialog(
    context: context,
    builder: (_) => Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(child: body),
      ),
    ),
  );
}

class StatementMaker extends StatefulWidget {
  const StatementMaker({super.key, required this.agencyId, required this.unitId, this.leaseId, this.wholeUnit = false});
  final String agencyId, unitId;
  final String? leaseId;
  final bool wholeUnit;
  @override
  State<StatementMaker> createState() => _StatementMakerState();
}

/// The "whole unit" choice in the tenancy list.
const _unit = '*unit';

class _StatementMakerState extends State<StatementMaker> {
  List<TenancyChoice>? _tenancies;
  String? _error;
  String? _who;
  String _period = 'all';
  String _from = '', _to = '';
  bool _busy = false;
  String? _done;
  StatementFormat _format = StatementFormat.pdf;

  @override
  void initState() {
    super.initState();
    _who = widget.wholeUnit ? _unit : widget.leaseId;
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await functions.httpsCallable('listUnitTenancies').call({'agencyId': widget.agencyId, 'unitId': widget.unitId});
      final list = [for (final m in (r.data['tenancies'] as List)) TenancyChoice.fromMap(m as Map)];
      setState(() {
        _tenancies = list;
        if (_who == null || (_who != _unit && !list.any((t) => t.leaseId == _who))) {
          _who = list.isEmpty ? null : list.first.leaseId;
        }
      });
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.plain);
    }
  }

  Future<void> _make() async {
    final (from, to) = statementRange(_period, DateTime.now(), from: _from.isEmpty ? null : _from, to: _to.isEmpty ? null : _to);
    setState(() {
      _busy = true;
      _error = null;
      _done = null;
    });
    try {
      final r = await functions.httpsCallable('generateTenantStatement').call({
        'agencyId': widget.agencyId,
        'unitId': widget.unitId,
        'scope': _who == _unit ? 'unit' : 'tenancy',
        if (_who != _unit) 'leaseId': _who,
        'from': from,
        'to': to,
        'format': _format.name,
      });
      final file = statementFile(r.data as Map);
      final name = file.name;
      downloadBytes(name, file.bytes, type: file.type);
      final sections = (r.data['sections'] as List).cast<Map>();
      final end = sections.length == 1 ? (sections.first['closingCents'] as num).toInt() : null;
      setState(
        () => _done = [
          'Saved $name',
          if (sections.length > 1) '${sections.length} tenants',
          if (end != null) end > 0 ? 'owed ${kes(end)} at the end' : (end < 0 ? 'in credit ${kes(-end)}' : 'paid up'),
        ].join(' · '),
      );
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final list = _tenancies;
    final ready = _who != null && !(_period == 'pick' && _from.isEmpty && _to.isEmpty);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, PopupGeometry.closeInset, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Statement for ${widget.unitId}', style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
              ),
              if (!isPhone(context)) const PopupCloseButton(),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Text(
              'To print, save or send: every charge and payment with the balance after each.',
              style: t.bodySmall?.copyWith(color: b.textMuted),
            ),
          ),
          const SizedBox(height: 14),
          Text('Whose statement', style: t.labelLarge),
          const SizedBox(height: 4),
          if (list == null && _error == null) const Padding(padding: EdgeInsets.all(12), child: LinearProgressIndicator()),
          if (list != null && list.isEmpty) Text('Nobody has rented this unit yet.', style: t.bodyMedium?.copyWith(color: b.textMuted)),
          if (list != null && list.isNotEmpty)
            RadioGroup<String>(
              groupValue: _who,
              onChanged: (v) => setState(() {
                _who = v;
                _done = null;
              }),
              child: Column(
                children: [
                  for (final c in list)
                    RadioListTile<String>(
                      key: Key('stmt-${c.leaseId}'),
                      value: c.leaseId,
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: c.tenantName,
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            TextSpan(
                              text: c.current ? '  · current' : '  · moved out',
                              style: t.bodySmall?.copyWith(color: b.textMuted),
                            ),
                          ],
                        ),
                      ),
                      subtitle: Text(
                        [
                          c.when,
                          if (c.balanceCents > 0) 'owes ${kes(c.balanceCents)}',
                          if (c.balanceCents < 0) 'in credit ${kes(-c.balanceCents)}',
                        ].join(' · '),
                      ),
                    ),
                  if (list.length > 1 || widget.wholeUnit)
                    RadioListTile<String>(
                      key: const Key('stmt-unit'),
                      value: _unit,
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text('Everyone who has rented ${widget.unitId}', style: const TextStyle(fontWeight: FontWeight.w600)),
                      subtitle: Text(
                        '${list.length} tenanc${list.length == 1 ? 'y' : 'ies'}, oldest first, each with its own lines and totals',
                      ),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 12),
          Text('Months', style: t.labelLarge),
          const SizedBox(height: 6),
          // Wrapped, not scrolled sideways: all five choices stay in sight.
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final e in {...statementPeriods, if (_who == _unit) 'all': 'Whole history'}.entries)
                FilterChip(
                  key: Key('stmt-period-${e.key}'),
                  label: Text(e.value),
                  selected: _period == e.key,
                  onSelected: (_) => setState(() {
                    _period = e.key;
                    _done = null;
                  }),
                ),
            ],
          ),
          if (_period == 'pick') ...[
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FieldRow(
                children: [
                  MonthField(label: 'From', value: _from, onChanged: (v) => setState(() => _from = v), pickerTitle: 'First month'),
                  MonthField(label: 'To', value: _to, onChanged: (v) => setState(() => _to = v), pickerTitle: 'Last month'),
                ],
              ),
            ),
            if (_from.isNotEmpty && _to.isNotEmpty && _from.compareTo(_to) > 0)
              Text('"From" is after "To".', style: t.bodySmall?.copyWith(color: b.danger)),
          ],
          if (_period != 'all' && _period != 'pick')
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Builder(
                builder: (context) {
                  final (f, to) = statementRange(_period, DateTime.now());
                  return Text(
                    f == to ? formatMonth(f!) : '${formatMonth(f!)} to ${formatMonth(to!)}, with what was owed before',
                    style: t.bodySmall?.copyWith(color: b.textMuted),
                  );
                },
              ),
            ),
          const SizedBox(height: 16),
          StatementFormatPicker(
            value: _format,
            onChanged: _busy
                ? null
                : (f) => setState(() {
                    _format = f;
                    _done = null;
                  }),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                key: const Key('stmt-make'),
                onPressed: _busy || !ready ? null : _make,
                icon: _busy
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(_format.icon, size: 18),
                label: Text(_busy ? 'Making the ${_format.label} file…' : 'Download ${_format.label}'),
              ),
            ],
          ),
          if (_done != null)
            Padding(
              padding: const EdgeInsets.only(top: 10, right: 8),
              child: Row(
                children: [
                  Icon(Icons.check_circle, size: 18, color: b.success),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _done!,
                      key: const Key('stmt-done'),
                      style: t.bodySmall?.copyWith(color: b.success),
                    ),
                  ),
                ],
              ),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 10, right: 8),
              child: Text(_error!, style: t.bodySmall?.copyWith(color: b.danger)),
            ),
        ],
      ),
    );
  }
}

/// A small button that opens the statement maker.
class StatementButton extends StatelessWidget {
  const StatementButton({
    super.key,
    required this.agencyId,
    required this.unitId,
    this.leaseId,
    this.label = 'Download statement',
    this.outlined = false,
  });
  final String agencyId, unitId;
  final String? leaseId;
  final String label;
  final bool outlined;
  @override
  Widget build(BuildContext context) {
    void open() => showStatementMaker(context, agencyId: agencyId, unitId: unitId, leaseId: leaseId);
    const icon = Icon(Icons.picture_as_pdf_outlined, size: 18);
    return outlined
        ? OutlinedButton.icon(key: const Key('open-statement'), onPressed: open, icon: icon, label: Text(label))
        : TextButton.icon(key: const Key('open-statement'), onPressed: open, icon: icon, label: Text(label));
  }
}

// ---------------------------------------------------------------------------
// Office page: find any tenant, current or past, or any unit
// ---------------------------------------------------------------------------
class TenantStatementsScreen extends StatefulWidget {
  const TenantStatementsScreen({super.key, required this.agency});
  final DocumentReference agency;
  @override
  State<TenantStatementsScreen> createState() => _TenantStatementsScreenState();
}

class _TenantStatementsScreenState extends State<TenantStatementsScreen> {
  late final _stream = widget.agency.collection('leases').liveSnapshots();
  // Tenancies loaded from a spreadsheet have no name of their own; the unit has it.
  late final _units = widget.agency.collection('units').liveSnapshots();
  String _filter = 'all';
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    const header = PageHeader(
      title: 'Tenant statements',
      subtitle: 'A statement (PDF, Excel or CSV) for any tenant, current or moved out, or for everyone a unit has had. Pick the months you need.',
    );
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _units,
      builder: (context, units) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _stream,
      builder: (context, snap) {
        if (snap.hasError) return ListView(padding: pagePadding(context), children: [header, Text('${snap.error}')]);
        if (!snap.hasData || (!units.hasData && !units.hasError)) return ListView(padding: pagePadding(context), children: [header, const LinearProgressIndicator()]);
        final names = tenantNamesByLease([for (final u in units.data?.docs ?? const []) u.data() as Map<String, dynamic>]);
        final all = [
          for (final d in snap.data!.docs) (d, {...d.data(), 'tenantName': d.data()['tenantName'] ?? names[d.id]}),
        ]
          ..sort((x, y) {
            final c = (x.$2['unitId'] ?? '').toString().compareTo((y.$2['unitId'] ?? '').toString());
            return c != 0 ? c : (y.$2['startDate'] ?? '').toString().compareTo((x.$2['startDate'] ?? '').toString());
          });
        final q = _search.trim().toLowerCase();
        final shown = all.where((e) {
          final ended = e.$2['status'] == 'ended';
          if (_filter == 'current' && ended) return false;
          if (_filter == 'past' && !ended) return false;
          if (q.isEmpty) return true;
          return '${e.$2['unitId']} ${e.$2['tenantName'] ?? ''} ${e.$2['propertyName'] ?? ''} ${e.$1.id}'.toLowerCase().contains(q);
        }).toList();
        final past = all.where((e) => e.$2['status'] == 'ended').length;
        return ListView(
          padding: pagePadding(context),
          children: [
            header,
            Align(
              alignment: Alignment.centerLeft,
              child: SizedBox(
                width: 360,
                child: TextField(
                  key: const Key('stmt-search'),
                  decoration: const InputDecoration(labelText: 'Search tenant, unit or building', prefixIcon: Icon(Icons.search, size: 20)),
                  onChanged: (v) => setState(() => _search = v),
                ),
              ),
            ),
            const SizedBox(height: 10),
            ChipRow<String>(
              options: {'all': 'Everyone ${all.length}', 'current': 'Current ${all.length - past}', 'past': 'Moved out $past'},
              selected: _filter,
              onSelected: (v) => setState(() => _filter = v),
            ),
            const SizedBox(height: 10),
            if (shown.isEmpty)
              const Panel(
                child: EmptyState(icon: Icons.search_off, line: 'No tenant matches. Try a unit code or part of a name.'),
              )
            else
              PagedColumn(
                id: 'tenant-statements',
                items: shown,
                noun: 'tenancies',
                signature: (_filter, _search),
                itemBuilder: (context, e, i) {
                  final (d, m) = e;
                  final ended = m['status'] == 'ended';
                  final owes = ((m['balance'] as Map?)?['totalCents'] as num?)?.toInt() ?? 0;
                  final unitId = (m['unitId'] ?? '') as String;
                  final phone = isPhone(context);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Card(
                      child: ListTile(
                        key: Key('stmt-row-${d.id}'),
                        leading: phone ? null : CodeBadge(unitId, width: 76),
                        title: Text([if (phone) unitId, (m['tenantName'] as String?) ?? 'Tenant'].join(' · '), style: t.titleSmall),
                        subtitle: Text(
                          [
                            m['propertyName'],
                            ended
                                ? 'moved out ${m['endedAt'] == null ? '' : dayInLine(m['endedAt'])}'
                                : (m['startDate'] == null ? 'current' : 'since ${dayInLine(m['startDate'])}'),
                            if (owes > 0) 'owes ${kes(owes)}',
                          ].whereType<String>().join(' · '),
                          style: t.bodySmall,
                        ),
                        onTap: () => showStatementMaker(context, agencyId: widget.agency.id, unitId: unitId, leaseId: d.id),
                        trailing: Wrap(
                          spacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (!phone) StatusPill(label: ended ? 'Moved out' : 'Current', color: ended ? b.textMuted : b.success),
                            IconButton(
                              tooltip: 'Statement for everyone in $unitId',
                              icon: const Icon(Icons.apartment_outlined),
                              onPressed: () => showStatementMaker(context, agencyId: widget.agency.id, unitId: unitId, wholeUnit: true),
                            ),
                            IconButton(
                              tooltip: 'Statement',
                              icon: const Icon(Icons.picture_as_pdf_outlined),
                              onPressed: () => showStatementMaker(context, agencyId: widget.agency.id, unitId: unitId, leaseId: d.id),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
          ],
        );
      },
    ));
  }
}

// ---------------------------------------------------------------------------
// Tenant app: the tenant's own statement. The server takes the tenancy from
// their sign-in (myTenantStatement), so they can only ever get their own.
// ---------------------------------------------------------------------------
class MyStatementSheet extends StatefulWidget {
  const MyStatementSheet({super.key, required this.agencyId, required this.unitId});
  final String agencyId, unitId;
  @override
  State<MyStatementSheet> createState() => _MyStatementSheetState();
}

class _MyStatementSheetState extends State<MyStatementSheet> {
  String _period = 'all';
  String _from = '', _to = '';
  bool _busy = false;
  String? _done, _error;
  StatementFormat _format = StatementFormat.pdf;

  Future<void> _make() async {
    final (from, to) = statementRange(_period, DateTime.now(), from: _from.isEmpty ? null : _from, to: _to.isEmpty ? null : _to);
    setState(() {
      _busy = true;
      _error = null;
      _done = null;
    });
    try {
      final r = await functions.httpsCallable('myTenantStatement').call({'agencyId': widget.agencyId, 'from': from, 'to': to, 'format': _format.name});
      final file = statementFile(r.data as Map);
      final name = file.name;
      downloadBytes(name, file.bytes, type: file.type);
      final s = (r.data['sections'] as List).cast<Map>().firstOrNull;
      final end = (s?['closingCents'] as num?)?.toInt();
      setState(
        () => _done = [
          'Saved $name to your downloads',
          if (end != null) end > 0 ? 'balance ${kes(end)}' : (end < 0 ? 'paid ahead ${kes(-end)}' : 'all paid up'),
        ].join(' · '),
      );
    } on FirebaseFunctionsException catch (e) {
      setState(() => _error = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final ready = !(_period == 'pick' && (_from.isEmpty || _to.isEmpty || _from.compareTo(_to) > 0));
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Download your statement', style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(
              'Every bill and payment for ${widget.unitId}, with the balance after each. '
              'Use it for your records, a bank or a new landlord.',
              style: t.bodySmall?.copyWith(color: b.textMuted),
            ),
            const SizedBox(height: 14),
            Text('Which months?', style: t.labelLarge),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in {...statementPeriods, 'all': 'Since I moved in'}.entries)
                  ChoiceChip(
                    key: Key('my-stmt-${e.key}'),
                    label: Text(e.value),
                    selected: _period == e.key,
                    onSelected: (_) => setState(() {
                      _period = e.key;
                      _done = null;
                    }),
                  ),
              ],
            ),
            if (_period == 'pick') ...[
              const SizedBox(height: 10),
              FieldRow(
                children: [
                  MonthField(label: 'From', value: _from, onChanged: (v) => setState(() => _from = v), pickerTitle: 'First month'),
                  MonthField(label: 'To', value: _to, onChanged: (v) => setState(() => _to = v), pickerTitle: 'Last month'),
                ],
              ),
              if (_from.isNotEmpty && _to.isNotEmpty && _from.compareTo(_to) > 0)
                Text('"From" is after "To".', style: t.bodySmall?.copyWith(color: b.danger)),
            ],
            if (_period != 'all' && _period != 'pick')
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Builder(
                  builder: (context) {
                    final (f, to) = statementRange(_period, DateTime.now());
                    return Text(
                      f == to ? formatMonth(f!) : '${formatMonth(f!)} to ${formatMonth(to!)}, starting with what you owed before',
                      style: t.bodySmall?.copyWith(color: b.textMuted),
                    );
                  },
                ),
              ),
            const SizedBox(height: 16),
            StatementFormatPicker(
              value: _format,
              onChanged: _busy
                  ? null
                  : (f) => setState(() {
                      _format = f;
                      _done = null;
                    }),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const Key('my-stmt-make'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
              onPressed: _busy || !ready ? null : _make,
              icon: _busy
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.download_rounded),
              label: Text(_busy ? 'Making the ${_format.label} file…' : 'Download ${_format.label}'),
            ),
            if (_done != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Row(
                  children: [
                    Icon(Icons.check_circle, size: 18, color: b.success),
                    const SizedBox(width: 6),
                    Expanded(child: Text(_done!, key: const Key('my-stmt-done'), style: t.bodySmall?.copyWith(color: b.success))),
                  ],
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(_error!, style: t.bodySmall?.copyWith(color: b.danger)),
              ),
          ],
        ),
      ),
    );
  }
}
