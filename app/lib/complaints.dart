// Tenant complaints that are not repairs: noise, neighbours, security, rubbish,
// services, bills, staff. Tenants send them from their app and follow the
// answers; the office (and the caretaker, unless it is office-only) replies in
// the same thread. All changes go through Cloud Functions so each is recorded.
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'call_error.dart';
import 'complaint_text.dart';
import 'statements.dart' show functions;
import 'ui/format.dart';
import 'ui/pager.dart';
import 'ui/resident_shell.dart' show showAdaptiveSheet;
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'ui/live.dart';

export 'complaint_text.dart';

/// Who is looking: the words and buttons differ.
enum ComplaintViewer { tenant, caretaker, office }

// ---------------------------------------------------------------------------
// Sending a complaint (tenant)
// ---------------------------------------------------------------------------

/// The tenant's form. [onRepair] switches to the repair form for broken things.
class ComplaintSheet extends StatefulWidget {
  const ComplaintSheet({super.key, required this.agency, required this.unitId, this.onRepair});
  final DocumentReference agency;
  final String unitId;
  final VoidCallback? onRepair;
  @override
  State<ComplaintSheet> createState() => _ComplaintSheetState();
}

class _ComplaintSheetState extends State<ComplaintSheet> {
  final _title = TextEditingController();
  final _details = TextEditingController();
  final _photos = <Uint8List>[];
  String? _category;
  bool _officeOnly = false;
  bool _busy = false;
  String? _error;

  bool get _lockedOffice => officeOnlyCategories.contains(_category);

  Future<void> _pick(ImageSource source) async {
    final f = await ImagePicker().pickImage(source: source, maxWidth: 1600, imageQuality: 80);
    if (f == null) return;
    final bytes = await f.readAsBytes();
    setState(() => _photos.add(bytes));
  }

  Future<void> _send() async {
    if (_category == null) {
      setState(() => _error = 'Choose what the complaint is about');
      return;
    }
    if (_title.text.trim().length < 3) {
      setState(() => _error = 'Say in a few words what the problem is');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final uid = FirebaseAuth.instance.currentUser!.uid;
      final paths = <String>[];
      for (final p in _photos) {
        final path = 'complaints/${widget.agency.id}/$uid/${DateTime.now().millisecondsSinceEpoch}-${paths.length}.jpg';
        await FirebaseStorage.instance.ref(path).putData(p, SettableMetadata(contentType: 'image/jpeg'));
        paths.add(path);
      }
      final r = await functions.httpsCallable('fileTenantComplaint').call({
        'agencyId': widget.agency.id,
        'category': _category,
        'title': _title.text.trim(),
        'details': _details.text.trim(),
        'officeOnly': _officeOnly || _lockedOffice,
        'photoPaths': paths,
      });
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      Navigator.pop(context, true);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Sent to ${r.data['officeOnly'] == true ? 'the office' : 'the office and caretaker'}. '
            'Your number is ${r.data['ref']}. Answers show under Complaints.',
          ),
          duration: const Duration(seconds: 6),
        ),
      );
    } on FirebaseException catch (e) {
      setState(() => _error = e.plain);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final hint = complaintCategories[_category]?.$3 ?? 'Say what the problem is';
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, 8, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Make a complaint', style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
            Text('Unit ${widget.unitId} · the office answers here and you can follow it step by step', style: t.bodySmall),
            if (widget.onRepair != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Material(
                  color: b.surfaceAlt,
                  borderRadius: BorderRadius.circular(b.radiusMd),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(b.radiusMd),
                    onTap: () {
                      Navigator.pop(context);
                      widget.onRepair!();
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      child: Row(
                        children: [
                          Icon(Icons.handyman_outlined, size: 18, color: Theme.of(context).colorScheme.primary),
                          const SizedBox(width: 10),
                          Expanded(child: Text('Something broken in your unit? Report a repair instead.', style: t.bodySmall)),
                          const Icon(Icons.chevron_right, size: 18),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 14),
            Text('What is it about?', style: t.labelLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in complaintCategories.entries)
                  ChoiceChip(
                    key: Key('complaint-cat-${e.key}'),
                    avatar: Icon(e.value.$2, size: 18),
                    label: Text(e.value.$1),
                    selected: _category == e.key,
                    onSelected: (on) => setState(() => _category = on ? e.key : null),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              key: const Key('complaint-title'),
              controller: _title,
              maxLength: 120,
              decoration: InputDecoration(labelText: 'The problem in a few words', hintText: hint, counterText: ''),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('complaint-details'),
              controller: _details,
              maxLines: 4,
              maxLength: 2000,
              decoration: const InputDecoration(
                labelText: 'Details (optional)',
                hintText: 'When it happens, how long it has gone on, anything you have tried',
                counterText: '',
              ),
            ),
            const SizedBox(height: 6),
            SwitchListTile(
              key: const Key('complaint-office-only'),
              contentPadding: EdgeInsets.zero,
              value: _officeOnly || _lockedOffice,
              onChanged: _lockedOffice ? null : (v) => setState(() => _officeOnly = v),
              title: const Text('Only the office should see this'),
              subtitle: Text(
                _lockedOffice
                    ? 'Complaints about ${_category == 'billing' ? 'bills' : 'staff'} always go to the office only.'
                    : 'Otherwise the caretaker sees it too, so it can be sorted on the spot.',
              ),
            ),
            Text('Photos (optional)', style: t.labelLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                for (final (i, p) in _photos.indexed)
                  Stack(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.memory(p, width: 72, height: 72, fit: BoxFit.cover),
                      ),
                      Positioned(
                        right: 0,
                        top: 0,
                        child: InkWell(
                          onTap: () => setState(() => _photos.removeAt(i)),
                          child: const CircleAvatar(
                            radius: 11,
                            backgroundColor: Colors.black54,
                            child: Icon(Icons.close, size: 14, color: Colors.white),
                          ),
                        ),
                      ),
                    ],
                  ),
                if (_photos.length < 3) ...[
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
              ],
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(_error!, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
              ),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const Key('complaint-send'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(50)),
              onPressed: _busy ? null : _send,
              icon: _busy
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.send_rounded),
              label: Text(_busy ? 'Sending…' : 'Send complaint'),
            ),
            const SizedBox(height: 6),
            Text(
              'For an emergency (fire, break-in, someone hurt) call 999 or 112 first, then the caretaker.',
              style: t.bodySmall?.copyWith(color: b.textMuted),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// The list (tenant, caretaker and office)
// ---------------------------------------------------------------------------

class ComplaintList extends StatefulWidget {
  const ComplaintList({
    super.key,
    required this.agency,
    required this.query,
    required this.viewer,
    this.filter,
    this.emptyWidget,
    this.signature,
  });
  final DocumentReference agency;
  final Query<Map<String, dynamic>> query;
  final ComplaintViewer viewer;

  /// Narrows what the query brought back (a tab on the office page).
  final bool Function(Map<String, dynamic> c)? filter;
  final Widget? emptyWidget;
  final Object? signature;
  @override
  State<ComplaintList> createState() => _ComplaintListState();
}

class _ComplaintListState extends State<ComplaintList> {
  late Stream<QuerySnapshot<Map<String, dynamic>>> _stream = widget.query.liveSnapshots();

  @override
  void didUpdateWidget(ComplaintList old) {
    super.didUpdateWidget(old);
    if (old.query != widget.query) _stream = widget.query.liveSnapshots();
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _stream,
      builder: (context, snap) {
        if (snap.hasError) return Text('${snap.error}');
        if (!snap.hasData) return const Padding(padding: EdgeInsets.all(12), child: LinearProgressIndicator(minHeight: 2));
        final docs = snap.data!.docs.where((d) => widget.filter?.call(d.data()) ?? true).toList();
        if (docs.isEmpty) {
          return widget.emptyWidget ??
              const Panel(
                child: EmptyState(icon: Icons.forum_outlined, line: 'No complaints here.'),
              );
        }
        return PagedColumn(
          id: 'complaints-${widget.viewer.name}',
          items: docs,
          noun: 'complaints',
          signature: widget.signature,
          itemBuilder: (context, d, i) => Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: ComplaintCard(id: d.id, data: d.data(), agency: widget.agency, viewer: widget.viewer),
          ),
        );
      },
    );
  }
}

class ComplaintCard extends StatelessWidget {
  const ComplaintCard({super.key, required this.id, required this.data, required this.agency, required this.viewer});
  final String id;
  final Map<String, dynamic> data;
  final DocumentReference agency;
  final ComplaintViewer viewer;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final forTenant = viewer == ComplaintViewer.tenant;
    final status = data['status'] as String? ?? 'open';
    final thread = ((data['thread'] as List?) ?? []).cast<Map>();
    final last = thread.lastWhere((e) => e['text'] != null, orElse: () => const {});
    final waiting = data['waitingOn'];
    final yourTurn = forTenant ? waiting == 'tenant' : waiting == 'office';
    final phone = isPhone(context);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: Key('complaint-$id'),
        onTap: () => showComplaint(context, agency: agency, id: id, viewer: viewer),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!forTenant && !phone) ...[CodeBadge('${data['unitId']}'), const SizedBox(width: 12)],
                  CircleAvatar(
                    radius: 16,
                    backgroundColor: Theme.of(context).colorScheme.primary.withValues(alpha: 0.08),
                    child: Icon(complaintCategoryIcon(data['category']), size: 17, color: Theme.of(context).colorScheme.primary),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${data['title']}', style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                        Text(
                          [
                            if (!forTenant && phone) '${data['unitId']}',
                            complaintCategoryLabel(data['category']),
                            '${data['ref']}',
                            if (!forTenant && data['tenantName'] != null) '${data['tenantName']}',
                          ].join(' · '),
                          style: t.labelSmall?.copyWith(color: b.textMuted),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  StatusPill(
                    label: complaintStatusLabel(status, forTenant: forTenant),
                    color: complaintStatusColor(status),
                  ),
                ],
              ),
              if (last.isNotEmpty) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusMd)),
                  child: Text(
                    '${_speaker(last, forTenant)}: ${last['text']}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.bodySmall,
                  ),
                ),
              ] else if ((data['details'] ?? '').toString().isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('${data['details']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: t.bodySmall),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      [
                        'Sent ${friendlyDay('${data['createdAt']}').toLowerCase()}',
                        if (data['updatedAt'] != data['createdAt'])
                          'last update ${friendlyDay('${data['updatedAt']}').toLowerCase()}',
                        if (!forTenant && data['officeOnly'] == true) 'office only',
                      ].join(' · '),
                      style: t.labelSmall?.copyWith(color: b.textMuted),
                    ),
                  ),
                  if (yourTurn && status != 'closed')
                    Text(
                      forTenant
                          ? (status == 'resolved' ? 'Is it sorted? Tap to answer' : 'New reply')
                          : (data['firstAnswerAt'] == null ? 'Needs a first answer' : 'Tenant replied'),
                      style: t.labelSmall?.copyWith(color: complaintStatusColor('open'), fontWeight: FontWeight.w700),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _speaker(Map item, bool forTenant) => switch (item['actor']) {
  'tenant' => forTenant ? 'You' : ((item['name'] as String?) ?? 'Tenant'),
  'caretaker' => 'Caretaker',
  _ => 'Office',
};

// ---------------------------------------------------------------------------
// One complaint: the story so far and what this viewer can do next
// ---------------------------------------------------------------------------

Future<void> showComplaint(
  BuildContext context, {
  required DocumentReference agency,
  required String id,
  required ComplaintViewer viewer,
}) => showAdaptiveSheet(
  context,
  maxWidth: 600,
  builder: (_) => ComplaintThread(agency: agency, id: id, viewer: viewer),
);

class ComplaintThread extends StatefulWidget {
  const ComplaintThread({super.key, required this.agency, required this.id, required this.viewer});
  final DocumentReference agency;
  final String id;
  final ComplaintViewer viewer;
  @override
  State<ComplaintThread> createState() => _ComplaintThreadState();
}

class _ComplaintThreadState extends State<ComplaintThread> {
  late final _doc = widget.agency.collection('complaints').doc(widget.id).liveSnapshots();
  final _text = TextEditingController();
  bool _busy = false;
  String? _error;
  bool _sayingNo = false;

  bool get _tenant => widget.viewer == ComplaintViewer.tenant;

  Future<void> _do(Map<String, dynamic> body, {bool needText = false}) async {
    final text = _text.text.trim();
    if (needText && text.isEmpty) {
      setState(() => _error = _tenant ? 'Write what is still wrong' : 'Write a reply first');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await functions.httpsCallable(_tenant ? 'tenantComplaintReply' : 'answerTenantComplaint').call({
        'agencyId': widget.agency.id,
        'complaintId': widget.id,
        if (text.isNotEmpty) 'text': text,
        ...body,
      });
      _text.clear();
      setState(() => _sayingNo = false);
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
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: _doc,
      builder: (context, snap) {
        if (snap.hasError) return Padding(padding: const EdgeInsets.all(20), child: Text('${snap.error}'));
        final c = snap.data?.data();
        if (c == null)
          return const Padding(
            padding: EdgeInsets.all(40),
            child: Center(child: CircularProgressIndicator()),
          );
        final status = c['status'] as String? ?? 'open';
        final thread = ((c['thread'] as List?) ?? []).cast<Map>();
        final photos = ((c['photoPaths'] as List?) ?? []).cast<String>();
        final canSeePhotos = widget.viewer != ComplaintViewer.caretaker;
        return SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(20, 8, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text('${c['title']}', style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
                    ),
                    const SizedBox(width: 8),
                    StatusPill(
                      label: complaintStatusLabel(status, forTenant: _tenant),
                      color: complaintStatusColor(status),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    complaintCategoryLabel(c['category']),
                    '${c['ref']}',
                    if (!_tenant) 'Unit ${c['unitId']}${c['tenantName'] != null ? ', ${c['tenantName']}' : ''}',
                    if (!_tenant && c['propertyName'] != null) '${c['propertyName']}',
                  ].join(' · '),
                  style: t.bodySmall?.copyWith(color: b.textMuted),
                ),
                if (c['officeOnly'] == true)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(
                      children: [
                        Icon(Icons.lock_outline, size: 15, color: b.textMuted),
                        const SizedBox(width: 6),
                        Text(
                          _tenant ? 'Only the office sees this' : 'Office only: the caretaker does not see this',
                          style: t.labelSmall?.copyWith(color: b.textMuted),
                        ),
                      ],
                    ),
                  ),
                if ((c['details'] ?? '').toString().isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text('${c['details']}', style: t.bodyMedium),
                ],
                if (photos.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  if (canSeePhotos)
                    Wrap(spacing: 6, runSpacing: 6, children: [for (final p in photos) _Photo(path: p)])
                  else
                    Text('${photos.length} photo(s), seen by the office', style: t.labelSmall?.copyWith(color: b.textMuted)),
                ],
                const SizedBox(height: 16),
                Text('What has happened', style: t.labelLarge),
                const SizedBox(height: 6),
                for (final item in thread) _ThreadRow(item: item, forTenant: _tenant),
                const SizedBox(height: 8),
                ..._actions(context, status),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(_error!, style: t.bodySmall?.copyWith(color: b.danger)),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _field(String label, {String? hint}) => TextField(
    key: const Key('complaint-reply'),
    controller: _text,
    minLines: 1,
    maxLines: 4,
    maxLength: 2000,
    enabled: !_busy,
    decoration: InputDecoration(labelText: label, hintText: hint, counterText: ''),
  );

  Widget _spinner() => const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2));

  List<Widget> _actions(BuildContext context, String status) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    if (_tenant) {
      if (status == 'closed') {
        return [
          Text(
            'This complaint is closed. If the problem comes back, send a new one.',
            style: t.bodySmall?.copyWith(color: b.textMuted),
          ),
        ];
      }
      if (status == 'resolved' && !_sayingNo) {
        return [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: complaintStatusColor('resolved').withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(b.radiusMd),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('This has been marked sorted. Is it?', style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      key: const Key('complaint-confirm'),
                      onPressed: _busy ? null : () => _do({'action': 'confirm'}),
                      icon: _busy ? _spinner() : const Icon(Icons.check_rounded, size: 18),
                      label: const Text('Yes, it is sorted'),
                    ),
                    OutlinedButton.icon(
                      key: const Key('complaint-not-sorted'),
                      onPressed: _busy ? null : () => setState(() => _sayingNo = true),
                      icon: const Icon(Icons.replay_rounded, size: 18),
                      label: const Text('No, still a problem'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ];
      }
      if (_sayingNo) {
        return [
          _field('What is still wrong?'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                key: const Key('complaint-reopen'),
                onPressed: _busy ? null : () => _do({'action': 'reopen'}, needText: true),
                child: _busy ? _spinner() : const Text('Send back to the office'),
              ),
              TextButton(onPressed: _busy ? null : () => setState(() => _sayingNo = false), child: const Text('Cancel')),
            ],
          ),
        ];
      }
      return [
        _field('Add a message', hint: 'Anything new, or an answer to the office'),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(
              key: const Key('complaint-send-reply'),
              onPressed: _busy ? null : () => _do({'action': 'reply'}, needText: true),
              icon: _busy ? _spinner() : const Icon(Icons.send_rounded, size: 18),
              label: const Text('Send'),
            ),
            TextButton(
              key: const Key('complaint-withdraw'),
              onPressed: _busy ? null : () => _do({'action': 'withdraw'}),
              child: const Text('Withdraw complaint'),
            ),
          ],
        ),
      ];
    }

    // Office and caretaker.
    final office = widget.viewer == ComplaintViewer.office;
    if (status == 'closed') {
      return [
        Text('Closed.', style: t.bodySmall?.copyWith(color: b.textMuted)),
        if (office)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : () => _do({'status': 'open'}),
              icon: const Icon(Icons.replay_rounded, size: 18),
              label: const Text('Reopen'),
            ),
          ),
      ];
    }
    return [
      _field('Reply to the tenant', hint: 'The tenant sees this in their app'),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.icon(
            key: const Key('complaint-answer'),
            onPressed: _busy ? null : () => _do({}, needText: true),
            icon: _busy ? _spinner() : const Icon(Icons.send_rounded, size: 18),
            label: const Text('Send reply'),
          ),
          if (status == 'open')
            OutlinedButton.icon(
              key: const Key('complaint-in-review'),
              onPressed: _busy ? null : () => _do({'status': 'in_review'}),
              icon: const Icon(Icons.visibility_outlined, size: 18),
              label: const Text('Looking into it'),
            ),
          if (status != 'resolved')
            OutlinedButton.icon(
              key: const Key('complaint-resolve'),
              onPressed: _busy ? null : () => _do({'status': 'resolved'}),
              icon: const Icon(Icons.task_alt_rounded, size: 18),
              label: const Text('Mark sorted'),
            ),
          if (office)
            TextButton(
              key: const Key('complaint-close'),
              onPressed: _busy ? null : () => _do({'status': 'closed'}),
              child: const Text('Close complaint'),
            ),
        ],
      ),
      const SizedBox(height: 4),
      Text(
        status == 'resolved'
            ? 'Waiting for the tenant to say it is sorted. They can also send it back.'
            : 'A reply alone keeps it open. "Mark sorted" asks the tenant to confirm.',
        style: t.labelSmall?.copyWith(color: b.textMuted),
      ),
    ];
  }
}

class _ThreadRow extends StatelessWidget {
  const _ThreadRow({required this.item, required this.forTenant});
  final Map item;
  final bool forTenant;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final mine = (item['actor'] == 'tenant') == forTenant;
    final text = item['text'] as String?;
    final event =
        item['status'] != null || item['action'] == 'confirm' || item['action'] == 'withdraw' || item['action'] == 'reopen';
    final when = friendlyDay('${item['at']}');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          if (event)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
                children: [
                  Icon(Icons.circle, size: 8, color: complaintStatusColor(item['status'] ?? 'open')),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      '${complaintEventLine(item, forTenant: forTenant)} · $when',
                      style: t.labelSmall?.copyWith(color: b.textMuted),
                    ),
                  ),
                ],
              ),
            ),
          if (text != null)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Container(
                margin: const EdgeInsets.only(top: 2),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: mine ? b.primarySoft : b.surfaceAlt,
                  borderRadius: BorderRadius.circular(b.radiusMd),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_speaker(item, forTenant), style: t.labelSmall?.copyWith(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(text, style: t.bodyMedium),
                    if (!event) Text(when, style: t.labelSmall?.copyWith(color: b.textMuted, fontSize: 10)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Photo extends StatelessWidget {
  const _Photo({required this.path});
  final String path;
  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: FirebaseStorage.instance.ref(path).getDownloadURL(),
    builder: (context, s) => s.hasData
        ? ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image.network(s.data!, width: 84, height: 84, fit: BoxFit.cover),
          )
        : const SizedBox(width: 84, height: 84),
  );
}

// ---------------------------------------------------------------------------
// Office page
// ---------------------------------------------------------------------------

class ComplaintsScreen extends StatefulWidget {
  const ComplaintsScreen({super.key, required this.agency});
  final DocumentReference agency;
  @override
  State<ComplaintsScreen> createState() => _ComplaintsScreenState();
}

class _ComplaintsScreenState extends State<ComplaintsScreen> {
  late final _query = widget.agency.collection('complaints').orderBy('createdAt', descending: true).limit(500);
  late final _stream = _query.liveSnapshots();
  String _tab = 'answer';
  String _category = 'all';

  static bool _matches(String tab, Map<String, dynamic> c) => switch (tab) {
    'answer' => c['status'] != 'closed' && c['waitingOn'] == 'office',
    'tenant' => c['status'] != 'closed' && c['waitingOn'] == 'tenant',
    'closed' => c['status'] == 'closed',
    _ => true,
  };

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: _stream,
      builder: (context, snap) {
        final all = snap.data?.docs.map((d) => d.data()).toList() ?? const <Map<String, dynamic>>[];
        int n(String tab) => all.where((c) => _matches(tab, c)).length;
        final cats = {for (final c in all) c['category'] as String? ?? 'other'};
        return ListView(
          padding: pagePadding(context),
          children: [
            const PageHeader(
              title: 'Complaints',
              subtitle:
                  'Sent by tenants from their app: noise, neighbours, security, rubbish, services, bills and staff. '
                  'Repairs have their own page.',
            ),
            ChipRow<String>(
              options: {
                'answer': 'Needs an answer ${n('answer')}',
                'tenant': 'Waiting for tenant ${n('tenant')}',
                'closed': 'Closed ${n('closed')}',
                'all': 'All ${all.length}',
              },
              selected: _tab,
              onSelected: (v) => setState(() => _tab = v),
            ),
            if (cats.length > 1) ...[
              const SizedBox(height: 8),
              ChipRow<String>(
                options: {
                  'all': 'Any kind',
                  for (final k in complaintCategories.keys)
                    if (cats.contains(k)) k: complaintCategoryLabel(k),
                },
                selected: _category,
                onSelected: (v) => setState(() => _category = v),
              ),
            ],
            const SizedBox(height: 12),
            ComplaintList(
              agency: widget.agency,
              query: _query,
              viewer: ComplaintViewer.office,
              signature: (_tab, _category),
              filter: (c) => _matches(_tab, c) && (_category == 'all' || c['category'] == _category),
              emptyWidget: Panel(
                child: EmptyState(
                  icon: Icons.forum_outlined,
                  line: switch (_tab) {
                    'answer' => 'Nothing waiting for an answer.',
                    'tenant' => 'No complaints waiting for a tenant.',
                    'closed' => 'No closed complaints yet.',
                    _ => 'No complaints yet. Tenants send them from their app.',
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
