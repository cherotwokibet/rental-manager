// Agreements on file: the tenancy agreement (landlord and tenant), the landlord's
// management agreement with the agency, the caretaker's agreement, and a building's
// house rules. The office uploads signed copies (or drafts a tenancy agreement from
// the tenancy's figures); tenants and caretakers open theirs from their app.
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'call_error.dart';
import 'statements.dart' show functions;
import 'ui/date_picker.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'web_files.dart';
import 'ui/live.dart';

const agreementKinds = {
  'tenancy': 'Tenancy agreement',
  'management': "Landlord's management agreement",
  'caretaker': "Caretaker's agreement",
  'house_rules': 'House rules',
};

const _kindIcons = {
  'tenancy': Icons.handshake_outlined,
  'management': Icons.business_center_outlined,
  'caretaker': Icons.badge_outlined,
  'house_rules': Icons.rule_folder_outlined,
};

IconData agreementIcon(String kind) => _kindIcons[kind] ?? Icons.description_outlined;

String _mime(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.pdf')) return 'application/pdf';
  if (n.endsWith('.png')) return 'image/png';
  if (n.endsWith('.webp')) return 'image/webp';
  return 'image/jpeg';
}

void _toast(BuildContext context, String text) =>
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));

/// Downloads (and on phones, opens) an agreement the caller may see.
Future<void> openAgreement(BuildContext context, String agencyId, String id) async {
  try {
    final r = await functions.httpsCallable('openAgreementFile').call({'agencyId': agencyId, 'id': id});
    final d = (r.data as Map).cast<String, dynamic>();
    downloadBytes(d['fileName'] as String, base64Decode(d['base64'] as String), type: d['contentType'] as String);
  } on FirebaseFunctionsException catch (e) {
    if (context.mounted) _toast(context, e.plainOr('Could not open the agreement'));
  }
}

/// Picks a PDF or photo, uploads it and files it as an agreement. Returns true when filed.
Future<bool> uploadAgreement(BuildContext context, DocumentReference agency, Map<String, dynamic> party) async {
  final f = await pickFile(accept: '.pdf,.jpg,.jpeg,.png,.webp');
  if (f == null) return false;
  if (f.bytes.length > 8 * 1024 * 1024) {
    if (context.mounted) _toast(context, 'The file must be under 8 MB. Scan at a lower resolution, or save as PDF.');
    return false;
  }
  final id = agency.collection('agreements').doc().id;
  final name = f.name.replaceAll(RegExp(r'[^\w.\- ]+'), '_');
  final type = _mime(name);
  try {
    await FirebaseStorage.instance.ref('agreements/${agency.id}/$id/$name').putData(f.bytes, SettableMetadata(contentType: type));
    await functions.httpsCallable('saveAgreementFile').call({
      'agencyId': agency.id, 'id': id, 'fileName': name, 'contentType': type, 'size': f.bytes.length, ...party,
    });
    if (context.mounted) _toast(context, 'Filed ${agreementKinds[party['kind']]?.toLowerCase() ?? 'agreement'}.');
    return true;
  } on FirebaseFunctionsException catch (e) {
    if (context.mounted) _toast(context, e.plainOr('Could not file it'));
  } on FirebaseException catch (e) {
    if (context.mounted) _toast(context, e.plainOr('Upload failed'));
  }
  return false;
}

String _agreementSubtitle(Map<String, dynamic> d) => [
      if (d['signed'] == false) 'Draft, not signed yet' else if (d['signedOn'] != null) 'Signed ${formatDay(DateTime.parse(d['signedOn']))}' else 'Signed copy',
      if (d['source'] == 'template') 'from template',
      if (d['kind'] != 'tenancy' && d['kind'] != 'house_rules') d['sharedWithTenants'] == true ? 'tenants can see it' : 'office only',
      if (d['status'] == 'replaced') 'replaced',
    ].join(' · ');

/// One agreement row with Open (and for the office, share/replace actions).
class AgreementTile extends StatelessWidget {
  const AgreementTile({super.key, required this.agencyId, required this.data, this.office = false, this.showParty = false});
  final String agencyId;
  final Map<String, dynamic> data;
  final bool office, showParty;

  @override
  Widget build(BuildContext context) {
    final kind = data['kind'] as String? ?? '';
    final b = context.brand;
    final shareable = office && (kind == 'management' || kind == 'caretaker') && data['status'] == 'active';
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: CircleAvatar(
        backgroundColor: b.surfaceAlt,
        child: Icon(agreementIcon(kind), size: 20, color: Theme.of(context).colorScheme.primary),
      ),
      title: Text(
        [data['title'] ?? agreementKinds[kind] ?? 'Agreement', if (showParty && data['partyName'] != null) data['partyName']].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(data['label'] != null ? (data['signed'] == false ? 'Draft, not signed yet' : (data['partyName'] ?? '')) : _agreementSubtitle(data),
          maxLines: 2),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (shareable)
          Tooltip(
            message: data['sharedWithTenants'] == true ? 'Tenants can see it' : 'Office only',
            child: Switch(
              value: data['sharedWithTenants'] == true,
              onChanged: (v) async {
                if (v && !await _confirmShare(context, kind)) return;
                try {
                  await functions.httpsCallable('updateAgreementFile').call({'agencyId': agencyId, 'id': data['id'], 'sharedWithTenants': v});
                } on FirebaseFunctionsException catch (e) {
                  if (context.mounted) _toast(context, e.plainOr('Could not change it'));
                }
              },
            ),
          ),
        TextButton.icon(
          key: Key('open-agreement-${data['id']}'),
          icon: const Icon(Icons.open_in_new, size: 18),
          label: const Text('Open'),
          onPressed: () => openAgreement(context, agencyId, data['id'] as String),
        ),
      ]),
    );
  }
}

Future<bool> _confirmShare(BuildContext context, String kind) async {
  final who = kind == 'management' ? "landlord's" : "caretaker's";
  return await showDialog<bool>(
        context: context,
        builder: (c) => AppDialog(
          title: Text('Let tenants see the $who agreement?'),
          content: SizedBox(
            width: 420,
            child: Text(
              'Every tenant in the building will be able to open it. It may show commission, pay or ID numbers. '
              'Share it only if the ${kind == 'management' ? 'landlord' : 'caretaker'} has agreed (Data Protection Act, 2019). '
              'Tenants already see who manages the building and the caretaker\'s phone number without it.',
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Share with tenants')),
          ],
        ),
      ) ==
      true;
}

/// Unit page: the tenancy agreement for this tenancy. Upload the signed copy, or draft one.
class LeaseAgreementDialog extends StatefulWidget {
  const LeaseAgreementDialog({super.key, required this.agency, required this.leaseId, required this.unitId});
  final DocumentReference agency;
  final String leaseId, unitId;
  @override
  State<LeaseAgreementDialog> createState() => _LeaseAgreementDialogState();
}

class _LeaseAgreementDialogState extends State<LeaseAgreementDialog> {
  late final _stream = widget.agency.collection('agreements').where('leaseId', isEqualTo: widget.leaseId).liveSnapshots();
  bool _busy = false;

  Future<void> _draft() async {
    setState(() => _busy = true);
    try {
      final r = await functions.httpsCallable('makeTenancyAgreementDraft').call({'agencyId': widget.agency.id, 'leaseId': widget.leaseId});
      final d = (r.data as Map).cast<String, dynamic>();
      downloadBytes(d['fileName'] as String, base64Decode(d['pdfBase64'] as String));
      if (mounted) _toast(context, 'Draft made. Print it, have it signed, then upload the signed copy.');
    } on FirebaseFunctionsException catch (e) {
      if (mounted) _toast(context, e.plainOr('Could not make the draft'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return AppDialog(
      title: Text('Tenancy agreement: ${widget.unitId}'),
      content: SizedBox(
        width: 520,
        child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: _stream,
          builder: (context, snap) {
            final docs = [...?snap.data?.docs]..sort((a, b) => '${b.data()['createdAt']}'.compareTo('${a.data()['createdAt']}'));
            return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('The tenant sees the agreement in their app. A breach notice names its clauses.', style: t.bodySmall),
              const SizedBox(height: 8),
              if (!snap.hasData)
                const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))
              else if (docs.isEmpty)
                const EmptyState(icon: Icons.description_outlined, line: 'No agreement on file for this tenancy yet.')
              else
                for (final d in docs) AgreementTile(agencyId: widget.agency.id, data: d.data(), office: true),
            ]);
          },
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
        OutlinedButton.icon(
          icon: const Icon(Icons.auto_awesome_outlined, size: 18),
          label: const Text('Draft from tenancy'),
          onPressed: _busy ? null : _draft,
        ),
        FilledButton.icon(
          key: const Key('upload-tenancy-agreement'),
          icon: const Icon(Icons.upload_file, size: 18),
          label: const Text('Upload signed copy'),
          onPressed: _busy ? null : () => uploadAgreement(context, widget.agency, {'kind': 'tenancy', 'leaseId': widget.leaseId}),
        ),
      ],
    );
  }
}

/// Office page tab: every agreement on file, by kind, with Add.
class AgreementsList extends StatefulWidget {
  const AgreementsList({super.key, required this.agency, required this.isAdmin});
  final DocumentReference agency;
  final bool isAdmin;
  @override
  State<AgreementsList> createState() => _AgreementsListState();
}

class _AgreementsListState extends State<AgreementsList> {
  late final _stream = widget.agency.collection('agreements').where('status', isEqualTo: 'active').liveSnapshots();
  String _kind = 'all';
  String _q = '';

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _stream,
      builder: (context, snap) {
        if (snap.hasError) return Text('${snap.error}');
        final all = [...?snap.data?.docs.map((d) => d.data())]..sort((a, b) => '${b['createdAt']}'.compareTo('${a['createdAt']}'));
        final count = {for (final k in agreementKinds.keys) k: all.where((d) => d['kind'] == k).length};
        final q = _q.trim().toLowerCase();
        final shown = all
            .where((d) => _kind == 'all' || d['kind'] == _kind)
            .where((d) => q.isEmpty || '${d['partyName']} ${d['unitId'] ?? ''}'.toLowerCase().contains(q))
            .toList();
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SizedBox(
              width: 280,
              child: TextField(
                decoration: toolbarInput(context, hint: 'Find a tenant, unit, landlord', icon: Icons.search),
                onChanged: (v) => setState(() => _q = v),
              ),
            ),
            FilledButton.icon(
              key: const Key('add-agreement'),
              icon: const Icon(Icons.upload_file, size: 18),
              label: const Text('Add agreement'),
              onPressed: () => showDialog(context: context, builder: (_) => AddAgreementDialog(agency: widget.agency, isAdmin: widget.isAdmin)),
            ),
          ]),
          const SizedBox(height: 10),
          ChipRow<String>(
            options: {
              'all': 'All ${all.length}',
              for (final e in agreementKinds.entries) e.key: '${e.value} ${count[e.key]}',
            },
            selected: _kind,
            onSelected: (v) => setState(() => _kind = v),
          ),
          const SizedBox(height: 10),
          Panel(
            child: !snap.hasData
                ? const Center(child: CircularProgressIndicator())
                : shown.isEmpty
                ? const FriendlyEmpty(
                    icon: Icons.description_outlined,
                    title: 'No agreements here yet',
                    line: 'Upload signed tenancy, landlord and caretaker agreements and house rules. Tenancy agreements can also be drafted from a unit page.',
                  )
                : Column(children: [
                    for (final d in shown.take(200))
                      AgreementTile(agencyId: widget.agency.id, data: {...d, 'id': d['id']}, office: true, showParty: true),
                  ]),
          ),
        ]);
      },
    );
  }
}

/// Office: file a signed agreement of any kind.
class AddAgreementDialog extends StatefulWidget {
  const AddAgreementDialog({super.key, required this.agency, required this.isAdmin});
  final DocumentReference agency;
  final bool isAdmin;
  @override
  State<AddAgreementDialog> createState() => _AddAgreementDialogState();
}

class _AddAgreementDialogState extends State<AddAgreementDialog> {
  String _kind = 'tenancy';
  String? _party; // leaseId, landlordId, member uid or propertyId
  String? _signedOn;
  bool _share = false, _busy = false;
  final _unit = TextEditingController();
  String? _unitNote;

  Future<void> _findLease() async {
    final code = _unit.text.trim().toUpperCase();
    if (code.isEmpty) return;
    final u = await widget.agency.collection('units').doc(code).get();
    setState(() {
      _party = u.data()?['currentLeaseId'] as String?;
      _unitNote = !u.exists ? 'No unit $code' : (_party == null ? '$code has no tenant' : 'Tenant: ${u.data()?['tenantName'] ?? 'Tenant'}');
    });
  }

  Map<String, dynamic> get _payload => {
        'kind': _kind,
        if (_kind == 'tenancy') 'leaseId': _party,
        if (_kind == 'management') 'landlordId': _party,
        if (_kind == 'caretaker') 'memberUid': _party,
        if (_kind == 'house_rules') 'propertyIds': [_party],
        'signedOn': _signedOn,
        'sharedWithTenants': _share,
      };

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final kinds = {for (final e in agreementKinds.entries) if (widget.isAdmin || e.key == 'tenancy' || e.key == 'house_rules') e.key: e.value};
    Widget picker;
    if (_kind == 'tenancy') {
      picker = TextField(
        controller: _unit,
        decoration: InputDecoration(labelText: 'Unit code', helperText: _unitNote, suffixIcon: IconButton(icon: const Icon(Icons.search), onPressed: _findLease)),
        onSubmitted: (_) => _findLease(),
        onChanged: (_) => setState(() => _party = null),
      );
    } else {
      final (col, label, where) = switch (_kind) {
        'management' => ('landlords', 'Landlord', null),
        'caretaker' => ('members', 'Caretaker', 'caretaker'),
        _ => ('properties', 'Building', null),
      };
      Query<Map<String, dynamic>> q = widget.agency.collection(col);
      if (where != null) q = q.where('role', isEqualTo: where);
      picker = StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: q.snapshots(),
        builder: (context, s) {
          final docs = [...?s.data?.docs.where((d) => d.data()['archived'] != true)]
            ..sort((a, b) => '${a.data()['name']}'.compareTo('${b.data()['name']}'));
          return DropdownButtonFormField<String>(
            key: ValueKey(_kind),
            initialValue: docs.any((d) => d.id == _party) ? _party : null,
            isExpanded: true,
            decoration: InputDecoration(labelText: label),
            items: [for (final d in docs) DropdownMenuItem(value: d.id, child: Text('${d.data()['name'] ?? d.id}', overflow: TextOverflow.ellipsis))],
            onChanged: (v) => setState(() => _party = v),
          );
        },
      );
    }
    return AppDialog(
      title: const Text('Add an agreement'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            DropdownButtonFormField<String>(
              initialValue: _kind,
              decoration: const InputDecoration(labelText: 'Kind'),
              items: [for (final e in kinds.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
              onChanged: (v) => setState(() {
                _kind = v!;
                _party = null;
                _share = false;
              }),
            ),
            const SizedBox(height: 4),
            Text(switch (_kind) {
              'tenancy' => 'The tenant sees it in their app.',
              'management' => 'Office only, unless you share it with the building\'s tenants.',
              'caretaker' => 'The caretaker sees it in their app. Tenants only if you share it.',
              _ => 'Every tenant in the building sees it in their app.',
            }, style: t.bodySmall),
            const SizedBox(height: 12),
            picker,
            const SizedBox(height: 12),
            DateField(label: 'Signed on', value: _signedOn, onChanged: (v) => setState(() => _signedOn = v), last: DateTime.now(), emptyText: 'Choose a date (optional)'),
            if (_kind == 'management' || _kind == 'caretaker')
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _share,
                title: const Text('Tenants of the building can see it'),
                subtitle: const Text('Only with their agreement: it may show commission or pay.'),
                onChanged: (v) => setState(() => _share = v),
              ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton.icon(
          icon: const Icon(Icons.upload_file, size: 18),
          label: const Text('Choose file and upload'),
          onPressed: _busy || _party == null
              ? null
              : () async {
                  setState(() => _busy = true);
                  final ok = await uploadAgreement(context, widget.agency, _payload);
                  if (!mounted) return;
                  setState(() => _busy = false);
                  if (ok) Navigator.pop(context);
                },
        ),
      ],
    );
  }
}

/// Tenant and caretaker apps: their agreements, and (tenants) who looks after the building.
class MyAgreementsCard extends StatefulWidget {
  const MyAgreementsCard({super.key, required this.agencyId, this.tenant = true});
  final String agencyId;
  final bool tenant;
  @override
  State<MyAgreementsCard> createState() => _MyAgreementsCardState();
}

class _MyAgreementsCardState extends State<MyAgreementsCard> {
  late final Future<Map<String, dynamic>> _data = functions
      .httpsCallable('listMyAgreements')
      .call({'agencyId': widget.agencyId})
      .then((r) => (r.data as Map).cast<String, dynamic>());

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Panel(
      key: const Key('my-agreements'),
      title: widget.tenant ? 'Agreements and contacts' : 'My agreement and house rules',
      subtitle: widget.tenant ? 'Your tenancy agreement and the building\'s documents' : null,
      child: FutureBuilder<Map<String, dynamic>>(
        future: _data,
        builder: (context, s) {
          if (s.hasError) return Text('Could not load them. ${s.error is FirebaseFunctionsException ? (s.error as FirebaseFunctionsException).plain : ''}');
          if (!s.hasData) return const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator()));
          final list = ((s.data!['agreements'] as List?) ?? []).map((e) => (e as Map).cast<String, dynamic>()).toList();
          final c = (s.data!['contacts'] as Map?)?.cast<String, dynamic>();
          final caretakers = ((c?['caretakers'] as List?) ?? []).map((e) => (e as Map).cast<String, dynamic>()).toList();
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (list.isEmpty)
              Text(widget.tenant ? 'No agreement has been uploaded yet. Ask the office for a copy.' : 'Nothing uploaded yet. Ask the office for a copy.',
                  style: t.bodyMedium?.copyWith(color: context.brand.textMuted)),
            for (final a in list) AgreementTile(agencyId: widget.agencyId, data: a),
            if (c != null) ...[
              const Divider(height: 20),
              if (c['landlordName'] != null) _who(context, Icons.person_outline, 'Landlord', '${c['landlordName']}'),
              if (c['agencyName'] != null)
                _who(context, Icons.business_outlined, 'Managed by', '${c['agencyName']}', phone: c['agencyPhone'] as String?),
              for (final ct in caretakers) _who(context, Icons.badge_outlined, 'Caretaker', '${ct['name']}', phone: ct['phone'] as String?),
            ],
          ]);
        },
      ),
    );
  }

  Widget _who(BuildContext context, IconData icon, String role, String name, {String? phone}) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Icon(icon, size: 20, color: context.brand.textMuted),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(role, style: t.labelSmall),
            Text(name, style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
          ]),
        ),
        if (phone != null && phone.isNotEmpty)
          IconButton(tooltip: 'Call $phone', icon: const Icon(Icons.call_outlined), onPressed: () => launchUrl(Uri.parse('tel:$phone'))),
      ]),
    );
  }
}
