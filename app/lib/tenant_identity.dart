// One person, one tenant record: a phone, email or ID number belongs to one
// tenant. When the office types details that another tenant already has, the
// server says who (FirebaseFunctionsException code already-exists, details
// {clashes, canTakeFromFormer}); these widgets show it and offer the way out.
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import 'call_error.dart';
import 'statements.dart' show functions;
import 'ui/theme.dart';

/// Another tenant record that has one of the details typed.
class Clash {
  final String tenantId, name;
  final List<String> fields, units, formerUnits;
  /// The name matches: only then may it be "Same person".
  final bool sameName;
  Clash(Map m)
      : tenantId = m['tenantId'] as String,
        name = (m['name'] as String?) ?? 'A tenant',
        fields = ((m['fields'] as List?) ?? []).cast<String>(),
        units = ((m['units'] as List?) ?? []).cast<String>(),
        formerUnits = ((m['formerUnits'] as List?) ?? []).cast<String>(),
        sameName = m['sameName'] == true;

  bool get former => units.isEmpty;
  String get where => units.isNotEmpty
      ? units.join(', ')
      : formerUnits.isEmpty
          ? 'former tenant'
          : 'moved out of ${formerUnits.join(', ')}';
}

/// What the server said about details that are someone else's.
class ClashInfo {
  final String message;
  final List<Clash> clashes;
  final bool canTakeFromFormer;
  ClashInfo(this.message, this.clashes, this.canTakeFromFormer);

  /// The clash in [e], or null for any other error.
  static ClashInfo? from(FirebaseFunctionsException e) {
    if (e.code != 'already-exists' || e.details is! Map) return null;
    final d = e.details as Map;
    return ClashInfo(e.plainOr('These details belong to another tenant.'),
        ((d['clashes'] as List?) ?? []).map((c) => Clash(c as Map)).toList(), d['canTakeFromFormer'] == true);
  }

  Clash? get single => clashes.length == 1 ? clashes.first : null;
}

/// The warning: whose details these are, and buttons for "Same person" and
/// (for a former tenant's old phone or email) "Different person".
class ClashPanel extends StatelessWidget {
  final ClashInfo info;
  /// Null hides the button (e.g. when the clash is with several people).
  final void Function(Clash)? onSamePerson;
  final VoidCallback? onDifferentPerson;
  final bool busy;
  /// The dialog's button that stays off until the details change, e.g. "Save".
  final String actionLabel;
  const ClashPanel(
      {super.key, required this.info, this.onSamePerson, this.onDifferentPerson, this.busy = false, this.actionLabel = 'Save'});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final one = info.single;
    final canBeSame = one != null && one.sameName;
    return Container(
      key: const Key('clash-panel'),
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: b.danger.withValues(alpha: 0.06),
        border: Border.all(color: b.danger.withValues(alpha: 0.35)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.person_search_outlined, size: 20, color: b.danger),
          const SizedBox(width: 8),
          Expanded(child: Text('Already another tenant\'s details', style: t.titleSmall?.copyWith(color: b.danger))),
        ]),
        const SizedBox(height: 6),
        for (final c in info.clashes)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text.rich(TextSpan(children: [
              TextSpan(text: c.name, style: const TextStyle(fontWeight: FontWeight.w600)),
              TextSpan(text: ' (${c.where}) has this ${_fields(c.fields)}.'),
            ]), style: t.bodyMedium),
          ),
        Text(
          canBeSame
              ? 'A phone, email or ID number can belong to only one tenant. Same name: is this ${one.name}?'
              : one != null
                  ? 'The names are different, so this is a different person. A phone, email or ID number can belong to only one tenant: enter this tenant\'s own details.'
                  : 'A phone, email or ID number can belong to only one tenant. Enter this tenant\'s own details.',
          key: const Key('clash-advice'),
          style: t.bodySmall,
        ),
        const SizedBox(height: 4),
        Text('$actionLabel stays off until you change these details.',
            key: const Key('clash-blocked'), style: t.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
        if (one != null && ((canBeSame && onSamePerson != null) || (info.canTakeFromFormer && onDifferentPerson != null))) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (canBeSame && onSamePerson != null)
              FilledButton.icon(
                key: const Key('same-person'),
                onPressed: busy ? null : () => onSamePerson!(one),
                icon: const Icon(Icons.how_to_reg_outlined, size: 18),
                label: Text(one.former ? 'Yes, ${_first(one.name)} is back' : 'Yes, same person'),
              ),
            if (info.canTakeFromFormer && onDifferentPerson != null)
              OutlinedButton(
                key: const Key('different-person'),
                onPressed: busy ? null : onDifferentPerson,
                child: Text('No, the ${_fields(one.fields)} is now this tenant\'s'),
              ),
          ]),
          if (info.canTakeFromFormer)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Safaricom gives unused numbers to new customers, so a former tenant\'s old number can be someone else\'s now. '
                  'Choosing "No" takes it off ${one.name}\'s record.', style: t.bodySmall),
            ),
        ],
      ]),
    );
  }
}

String _fields(List<String> f) {
  final words = f.map((x) => switch (x) { 'idNumber' => 'ID number', _ => x }).toList();
  return words.length <= 1 ? words.join() : '${words.sublist(0, words.length - 1).join(', ')} and ${words.last}';
}

String _first(String name) {
  final f = name.trim().split(RegExp(r'\s+')).first;
  return f.isEmpty ? 'they' : f;
}

/// A tenant found by the "Same person" search.
class TenantMatch {
  final String tenantId, name;
  final String? phone, email, idNumber;
  final List<String> units, formerUnits;
  TenantMatch(Map m)
      : tenantId = m['tenantId'] as String,
        name = (m['name'] as String?) ?? 'Tenant',
        phone = m['phone'] as String?,
        email = m['email'] as String?,
        idNumber = m['idNumber'] as String?,
        units = ((m['units'] as List?) ?? []).cast<String>(),
        formerUnits = ((m['formerUnits'] as List?) ?? []).cast<String>();

  String get localPhone => phone == null ? '' : (phone!.startsWith('254') ? '0${phone!.substring(3)}' : phone!);
  String get where => units.isNotEmpty
      ? 'Rents ${units.join(', ')}'
      : formerUnits.isEmpty
          ? 'No units now'
          : 'Former tenant of ${formerUnits.join(', ')}';
}

Future<List<TenantMatch>> findTenants(String agencyId, String q) async {
  final r = await functions.httpsCallable('findTenants').call({'agencyId': agencyId, 'q': q});
  return ((r.data['tenants'] as List?) ?? []).map((m) => TenantMatch(m as Map)).toList();
}

/// "Already rents with us?": search by name, phone or ID and pick the person.
class SamePersonSearch extends StatefulWidget {
  final String agencyId;
  final ValueChanged<TenantMatch> onPick;
  const SamePersonSearch({super.key, required this.agencyId, required this.onPick});
  @override
  State<SamePersonSearch> createState() => _SamePersonSearchState();
}

class _SamePersonSearchState extends State<SamePersonSearch> {
  final _q = TextEditingController();
  List<TenantMatch>? _found;
  bool _busy = false;
  String? _error;
  int _seq = 0;

  Future<void> _search(String q) async {
    final mine = ++_seq;
    if (q.trim().length < 2) return setState(() => _found = null);
    setState(() => _busy = true);
    try {
      final r = await findTenants(widget.agencyId, q);
      if (mine == _seq && mounted) setState(() => (_found = r, _error = null));
    } on FirebaseFunctionsException catch (e) {
      if (mounted) setState(() => _error = e.plain);
    } finally {
      if (mine == _seq && mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TextField(
        key: const Key('same-person-search'),
        controller: _q,
        autofocus: true,
        decoration: InputDecoration(
          labelText: 'Find the tenant',
          hintText: 'Name, phone or ID number',
          prefixIcon: const Icon(Icons.search, size: 20),
          suffixIcon: _busy ? const Padding(padding: EdgeInsets.all(12), child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))) : null,
        ),
        onChanged: _search,
        onSubmitted: _search,
      ),
      if (_error != null) Text(_error!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
      if (_found != null && _found!.isEmpty)
        Padding(padding: const EdgeInsets.only(top: 8), child: Text('No tenant matches "${_q.text.trim()}".', style: t.bodySmall)),
      for (final m in _found ?? const <TenantMatch>[])
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: const Icon(Icons.person_outline),
          title: Text(m.name),
          subtitle: Text([m.where, if (m.phone != null) m.localPhone].join(' · ')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => widget.onPick(m),
        ),
    ]);
  }
}
