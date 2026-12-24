import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import 'call_error.dart';
import 'statements.dart' show functions;
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// Office pages a check can send you to (indexes in BoardScreen's sections).
const checkPages = {'units': 1, 'unmatched': 2, 'statements': 6, 'messages': 7, 'landlords': 8, 'vacancies': 4};

/// Things to fix before statements and payouts go out, worked out live.
class ChecksScreen extends StatefulWidget {
  final DocumentReference agency;
  final ValueChanged<int>? onOpen;
  const ChecksScreen({super.key, required this.agency, this.onOpen});
  @override
  State<ChecksScreen> createState() => _ChecksScreenState();
}

class _ChecksScreenState extends State<ChecksScreen> {
  late Future<Map> _data = _load();

  Future<Map> _load() async {
    final r = await functions.httpsCallable('getMonthChecks').call({'agencyId': widget.agency.id});
    return Map.from(r.data as Map);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return FutureBuilder<Map>(
      future: _data,
      builder: (context, snap) {
        final header = PageHeader(
          title: 'Month-end checks',
          subtitle: 'What to put right before statements and payouts go out.',
          actions: [
            OutlinedButton.icon(
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Check again'),
              onPressed: () => setState(() => _data = _load()),
            ),
          ],
        );
        if (snap.hasError) {
          final e = snap.error;
          return ListView(padding: pagePadding(context), children: [header, Text(e is FirebaseFunctionsException ? (e.plain) : '$e')]);
        }
        if (!snap.hasData) return ListView(padding: pagePadding(context), children: [header, const LinearProgressIndicator()]);
        final checks = (snap.data!['checks'] as List).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        final open = checks.where((c) => (c['items'] as List).isNotEmpty).toList();
        final fix = open.where((c) => c['severity'] == 'fix').length;
        final clear = checks.where((c) => (c['items'] as List).isEmpty).toList();
        return ListView(padding: pagePadding(context), children: [
          header,
          StatGrid(maxAcross: 3, children: [
            StatCard(
              icon: Icons.error_outline,
              label: 'To fix',
              value: '$fix',
              caption: fix == 0 ? 'Nothing blocking statements' : 'Fix before month-end',
              tone: fix == 0 ? StatTone.good : StatTone.bad,
            ),
            StatCard(icon: Icons.visibility_outlined, label: 'To look at', value: '${open.length - fix}'),
            StatCard(icon: Icons.task_alt, label: 'All clear', value: '${clear.length} of ${checks.length}', tone: StatTone.good),
          ]),
          const SizedBox(height: 16),
          for (final c in open) ...[
            Panel(
              title: '${c['title']} (${(c['items'] as List).length})',
              subtitle: c['why'] as String,
              action: Row(mainAxisSize: MainAxisSize.min, children: [
                StatusPill(label: c['severity'] == 'fix' ? 'fix' : 'look', color: c['severity'] == 'fix' ? b.danger : b.warning),
                if (widget.onOpen != null && checkPages[c['page']] != null)
                  TextButton(onPressed: () => widget.onOpen!(checkPages[c['page']]!), child: const Text('Open')),
              ]),
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(children: [
                for (final (i, it) in (c['items'] as List).take(12).indexed) ...[
                  if (i > 0) const Divider(height: 1),
                  ListRow(title: '${it['label']}', subtitle: '${it['detail']}'),
                ],
                if ((c['items'] as List).length > 12)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text('and ${(c['items'] as List).length - 12} more', style: t.bodySmall),
                  ),
              ]),
            ),
            const SizedBox(height: 12),
          ],
          if (clear.isNotEmpty)
            Panel(
              title: 'All clear',
              child: Wrap(spacing: 8, runSpacing: 8, children: [
                for (final c in clear) Chip(avatar: Icon(Icons.check_circle, size: 18, color: b.success), label: Text('${c['title']}')),
              ]),
            ),
        ]);
      },
    );
  }
}
