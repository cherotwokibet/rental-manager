// Users: the agency admin adds office staff and caretakers, changes their role
// or buildings, resends the invite, and turns access off or removes it.
// Server side: functions/src/team.ts (callables listAgencyUsers, inviteAgencyUser,
// updateAgencyUser, changeAgencyUserAccess).
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'demo_pass.dart' show shortWhen;
import 'statements.dart' show functions;
import 'ui/pager.dart';
import 'ui/theme.dart';
import 'users_view.dart';
import 'ui/widgets.dart';

const roleLabels = <String, String>{
  'admin': 'Office admin',
  'accounts': 'Office accounts',
  'caretaker': 'Caretaker',
};
const roleScopes = <String, String>{
  'admin': 'Everything, including adding and removing users.',
  'accounts': 'Units, payments, statements and repairs. Not users or settings.',
  'caretaker': 'Units, repairs and water meters in their buildings, on their phone.',
};

String _message(Object e) => switch (e) {
      FirebaseFunctionsException(:final message?) => message.replaceFirst(RegExp(r'\s*\[\d+\]$'), ''),
      FirebaseAuthException(:final message?) => message,
      _ => 'Something went wrong. Check your connection and try again.',
    };

/// A Kenyan mobile as 2547XXXXXXXX (for a WhatsApp link); null if not one.
String? waNumber(String? phone) {
  final digits = (phone ?? '').replaceAll(RegExp(r'\D'), '');
  final m = RegExp(r'^(?:254|0)?([17]\d{8})$').firstMatch(digits);
  return m == null ? null : '254${m.group(1)}';
}

/// +254712345678 -> 0712 345 678.
String localPhone(String e164) {
  final d = e164.replaceAll(RegExp(r'\D'), '');
  if (d.length != 12) return e164;
  return '0${d.substring(3, 6)} ${d.substring(6, 9)} ${d.substring(9)}';
}

class TeamMember {
  TeamMember(Map<String, dynamic> m)
      : uid = m['uid'] as String,
        name = m['name'] as String? ?? '',
        email = m['email'] as String?,
        phone = m['phone'] as String?,
        role = m['role'] as String? ?? 'accounts',
        propertyIds = ((m['propertyIds'] as List?) ?? const []).cast<String>(),
        buildings = ((m['buildings'] as List?) ?? const []).cast<String>(),
        owner = m['owner'] == true,
        status = m['status'] as String? ?? 'invited',
        lastSignIn = DateTime.tryParse(m['lastSignIn'] as String? ?? ''),
        createdAt = DateTime.tryParse(m['createdAt'] as String? ?? ''),
        invitedBy = m['invitedBy'] as String?,
        lastInviteAt = DateTime.tryParse(m['lastInviteAt'] as String? ?? '');
  final String uid, name, role, status;
  final String? email, phone, invitedBy;
  final List<String> propertyIds, buildings;
  final bool owner;
  final DateTime? lastSignIn, createdAt, lastInviteAt;
  bool get office => role != 'caretaker';
}

class UsersScreen extends StatefulWidget {
  const UsersScreen({super.key, required this.agency});
  final DocumentReference agency;
  @override
  State<UsersScreen> createState() => _UsersScreenState();
}

class _UsersScreenState extends State<UsersScreen> {
  List<TeamMember>? _users;
  String? _error;
  String _filter = 'all';
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String get _me => FirebaseAuth.instance.currentUser?.uid ?? '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await functions.httpsCallable('listAgencyUsers').call({'agencyId': widget.agency.id});
      final list = ((r.data as Map)['users'] as List).map((u) => TeamMember((u as Map).cast<String, dynamic>())).toList();
      if (mounted) {
        setState(() {
          _users = list;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = _message(e));
    }
  }

  void _snack(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _access(TeamMember u, String action) async {
    if (action == 'remove' || action == 'disable') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(action == 'remove' ? 'Remove ${u.name}?' : 'Turn off ${u.name}\'s access?'),
          content: Text(action == 'remove'
              ? 'Their account is deleted and they are signed out. To let them back in later, add them again.'
              : 'They are signed out and cannot sign in until you turn it back on. Nothing they did is changed.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(
              key: Key('confirm-$action'),
              onPressed: () => Navigator.pop(c, true),
              child: Text(action == 'remove' ? 'Remove' : 'Turn off'),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      final r = await functions.httpsCallable('changeAgencyUserAccess').call({'agencyId': widget.agency.id, 'uid': u.uid, 'action': action});
      final data = (r.data as Map).cast<String, dynamic>();
      if (action == 'resend' && mounted) {
        await showDialog(context: context, builder: (_) => InviteDialog(name: u.name, phone: u.phone, invite: data['invite'] as String, sent: data['sent'] as List));
      } else {
        _snack(switch (action) {
          'disable' => '${u.name} can no longer sign in.',
          'enable' => '${u.name} can sign in again.',
          _ => '${u.name} removed.',
        });
      }
      await _load();
    } catch (e) {
      _snack(_message(e));
    }
  }

  Future<void> _add() async {
    final added = await showDialog<bool>(context: context, builder: (_) => UserDialog(agency: widget.agency));
    if (added == true) await _load();
  }

  Future<void> _edit(TeamMember u) async {
    final changed = await showDialog<bool>(context: context, builder: (_) => UserDialog(agency: widget.agency, member: u));
    if (changed == true) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final users = _users;
    final q = _search.text.trim().toLowerCase();
    final shown = users
        ?.where((u) => _filter == 'all' || (_filter == 'office') == u.office)
        .where((u) => q.isEmpty || [u.name, u.email ?? '', u.phone ?? '', localPhone(u.phone ?? ''), ...u.buildings].any((x) => x.toLowerCase().contains(q)))
        .toList();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: pagePadding(context),
        children: [
          PageHeader(
            title: 'Users',
            subtitle: 'Office staff and caretakers who can sign in. Add someone, choose what they can see, and turn access off when they leave.',
            actions: [
              FilledButton.icon(
                key: const Key('add-user'),
                icon: const Icon(Icons.person_add_alt_1_outlined, size: 18),
                label: const Text('Add user'),
                onPressed: _add,
              ),
            ],
          ),
          if (users != null && users.length > 3) ...[
            Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
              SizedBox(
                width: isPhone(context) ? double.infinity : 320,
                child: TextField(
                  key: const Key('users-search'),
                  controller: _search,
                  decoration: toolbarInput(context, icon: Icons.search, hint: 'Name, email, phone or building'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              ChipRow<String>(
                options: {
                  'all': 'All (${users.length})',
                  'office': 'Office (${users.where((u) => u.office).length})',
                  'caretaker': 'Caretakers (${users.where((u) => !u.office).length})',
                },
                selected: _filter,
                onSelected: (f) => setState(() => _filter = f),
              ),
            ]),
            const SizedBox(height: 12),
          ],
          if (_error != null)
            Panel(child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)))
          else if (shown == null)
            const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
          else if (shown.isEmpty)
            Panel(
              child: EmptyState(
                icon: Icons.group_outlined,
                line: q.isNotEmpty || _filter != 'all'
                    ? 'Nobody matches. Clear the search or pick another filter.'
                    : 'Nobody here yet. Add your office staff and caretakers.',
              ),
            )
          else
            PagedColumn<TeamMember>(
              id: 'users',
              items: shown,
              noun: 'users',
              signature: (q, _filter),
              itemBuilder: (context, u, _) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _UserCard(
                  user: u,
                  me: u.uid == _me,
                  onEdit: () => _edit(u),
                  onAccess: (a) => _access(u, a),
                ),
              ),
            ),
          const SizedBox(height: 4),
          Panel(
            color: b.surfaceAlt,
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.info_outline, size: 20, color: b.textMuted),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Tenants are not added here: they sign in with "Sign in with your phone", using the number on their lease, '
                  'and see only their own home. Their number comes from the Let unit form (or the import). '
                  'Tenants and caretakers use the tenant app link; office staff get this private office link in their invite.',
                  style: t.bodyMedium,
                ),
              ),
            ]),
          ),
        ],
      ),
    );
  }
}

class _UserCard extends StatelessWidget {
  const _UserCard({required this.user, required this.me, required this.onEdit, required this.onAccess});
  final TeamMember user;
  final bool me;
  final VoidCallback onEdit;
  final ValueChanged<String> onAccess;

  @override
  Widget build(BuildContext context) {
    final u = user;
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final status = switch (u.status) {
      'active' => StatusPill(label: 'Active', color: b.success),
      'disabled' => StatusPill(label: 'Access off', color: b.danger),
      _ => StatusPill(label: 'Invited', color: b.warning),
    };
    final contact = [if (u.email != null) u.email!, if (u.phone != null) localPhone(u.phone!)].join(' · ');
    final seen = u.lastSignIn != null
        ? 'Last signed in ${shortWhen(u.lastSignIn!)}'
        : 'Not signed in yet${u.lastInviteAt != null ? ' · invited ${shortWhen(u.lastInviteAt!)}' : ''}${u.invitedBy != null ? ' by ${u.invitedBy}' : ''}';
    final locked = me || u.owner;
    final words = RegExp(r'[A-Za-z]+').allMatches(u.name).map((m) => m[0]!).take(2);
    final initials = words.isEmpty ? '?' : words.map((w) => w[0].toUpperCase()).join();
    return Panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          CircleAvatar(
            radius: 20,
            backgroundColor: u.status == 'disabled' ? b.surfaceAlt : b.primarySoft,
            child: Text(initials, style: t.labelLarge?.copyWith(fontWeight: FontWeight.w700, color: u.status == 'disabled' ? b.textMuted : scheme.primary)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text(u.name, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                StatusPill(label: roleLabels[u.role] ?? u.role, color: scheme.primary),
                status,
                if (u.owner) StatusPill(label: 'Owner', color: b.accentText, icon: Icons.star_rounded),
                if (me) StatusPill(label: 'You', color: b.info),
              ]),
              const SizedBox(height: 4),
              if (contact.isNotEmpty) Text(contact, style: t.bodyMedium),
              if (u.role == 'caretaker')
                Tooltip(
                  message: u.buildings.length > 4 ? u.buildings.join(', ') : '',
                  child: Text(u.buildings.isEmpty ? 'No buildings' : 'Buildings: ${buildingsLine(u.buildings)}', style: t.bodyMedium),
                ),
              Text(seen, style: t.bodySmall?.copyWith(color: b.textMuted)),
            ]),
          ),
        ]),
        if (!(locked && u.owner && !me)) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton.icon(
              key: Key('edit-${u.uid}'),
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: Text(locked ? 'Edit name' : 'Edit'),
              onPressed: onEdit,
            ),
            if (u.status != 'disabled' && !me)
              TextButton.icon(
                key: Key('resend-${u.uid}'),
                icon: const Icon(Icons.send_outlined, size: 16),
                label: Text(u.status == 'invited' ? 'Resend invite' : 'Send sign-in help'),
                onPressed: () => onAccess('resend'),
              ),
            if (!locked && u.status != 'disabled')
              TextButton(key: Key('disable-${u.uid}'), onPressed: () => onAccess('disable'), child: const Text('Turn off access')),
            if (!locked && u.status == 'disabled')
              TextButton(key: Key('enable-${u.uid}'), onPressed: () => onAccess('enable'), child: const Text('Turn access back on')),
            if (!locked)
              TextButton(
                key: Key('remove-${u.uid}'),
                style: TextButton.styleFrom(foregroundColor: b.danger),
                onPressed: () => onAccess('remove'),
                child: const Text('Remove'),
              ),
          ]),
        ],
      ]),
    );
  }
}

/// Add a user, or edit one (name, role, buildings).
class UserDialog extends StatefulWidget {
  const UserDialog({super.key, required this.agency, this.member});
  final DocumentReference agency;
  final TeamMember? member;
  @override
  State<UserDialog> createState() => _UserDialogState();
}

class _UserDialogState extends State<UserDialog> {
  late final _name = TextEditingController(text: widget.member?.name);
  final _email = TextEditingController(), _phone = TextEditingController();
  late String _role = widget.member?.role ?? 'accounts';
  late Set<String> _props = {...?widget.member?.propertyIds};
  late final Future<List<BuildingOption>> _options = _loadOptions();

  /// Buildings (not archived, unless already given) with their landlord's name.
  Future<List<BuildingOption>> _loadOptions() async {
    final got = await Future.wait([widget.agency.collection('properties').get(), widget.agency.collection('landlords').get()]);
    final landlords = {for (final d in got[1].docs) d.id: '${(d.data() as Map)['name'] ?? d.id}'};
    return [
      for (final d in got[0].docs)
        if ((d.data() as Map)['archived'] != true || _props.contains(d.id))
          BuildingOption(
            id: d.id,
            name: '${(d.data() as Map)['name'] ?? d.id}',
            landlord: landlords[(d.data() as Map)['landlordId']] ?? '',
          ),
    ];
  }
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _done;

  bool get _editing => widget.member != null;
  bool get _locked {
    final m = widget.member;
    return m != null && (m.owner || m.uid == FirebaseAuth.instance.currentUser?.uid);
  }

  @override
  void dispose() {
    for (final c in [_name, _email, _phone]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().length < 2) return setState(() => _error = 'Their name, please.');
    if (_role == 'caretaker' && _props.isEmpty) return setState(() => _error = 'Pick the buildings this caretaker looks after, or All buildings.');
    if (_role == 'caretaker' && !buildingIdsFit(_props)) {
      return setState(() => _error = 'Too many buildings to pick one by one. Use All buildings for this caretaker.');
    }
    if (!_editing && _email.text.trim().isEmpty && _phone.text.trim().isEmpty) {
      return setState(() => _error = 'Give an email address or a mobile number to sign in with.');
    }
    if (!_editing && _role != 'caretaker' && _email.text.trim().isEmpty) {
      return setState(() => _error = 'Office staff sign in with email and password on the office link: add their email address.');
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_editing) {
        final r = await functions.httpsCallable('updateAgencyUser').call({
          'agencyId': widget.agency.id,
          'uid': widget.member!.uid,
          'name': _name.text.trim(),
          if (!_locked) 'role': _role,
          if (!_locked && _role == 'caretaker') 'propertyIds': _props.toList(),
        });
        if (!mounted) return;
        if ((r.data as Map)['signedOut'] == true) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Saved. ${_name.text.trim()} is signed out and gets the new access when they sign in again.')));
        }
        Navigator.pop(context, true);
      } else {
        final r = await functions.httpsCallable('inviteAgencyUser').call({
          'agencyId': widget.agency.id,
          'name': _name.text.trim(),
          'email': _email.text.trim(),
          'phone': _phone.text.trim(),
          'role': _role,
          if (_role == 'caretaker') 'propertyIds': _props.toList(),
        });
        setState(() => _done = (r.data as Map).cast<String, dynamic>());
      }
    } catch (e) {
      setState(() => _error = _message(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final done = _done;
    if (done != null) {
      return InviteDialog(
        name: _name.text.trim(),
        phone: _phone.text.trim(),
        invite: done['invite'] as String,
        sent: done['sent'] as List,
        onDone: () => Navigator.pop(context, true),
      );
    }
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return AlertDialog(
      title: Text(_editing ? 'Edit ${widget.member!.name}' : 'Add user'),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextField(
              key: const Key('user-name'),
              controller: _name,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Name', hintText: 'Jane Wanjiku'),
            ),
            if (!_editing) ...[
              TextField(
                key: const Key('user-email'),
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email', hintText: 'jane@agency.co.ke', helperText: 'Office staff usually sign in with email'),
              ),
              TextField(
                key: const Key('user-phone'),
                controller: _phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Mobile', hintText: '0712 345 678', helperText: 'Caretakers can sign in with just their phone (SMS code). Office staff need an email.'),
              ),
            ] else ...[
              const SizedBox(height: 8),
              Text(
                [if (widget.member!.email != null) widget.member!.email!, if (widget.member!.phone != null) localPhone(widget.member!.phone!)].join(' · '),
                style: t.bodyMedium?.copyWith(color: b.textMuted),
              ),
            ],
            const SizedBox(height: 18),
            Text('Role', style: t.labelLarge),
            const SizedBox(height: 8),
            if (_locked)
              Text('${roleLabels[_role]}. ${widget.member!.owner ? 'The owner\'s role' : 'Your own role'} cannot be changed here.', style: t.bodyMedium)
            else
              RadioGroup<String>(
                groupValue: _role,
                onChanged: (r) => setState(() => _role = r ?? _role),
                child: Column(children: [
                  for (final r in roleLabels.keys)
                    RadioListTile<String>(
                      key: Key('role-$r'),
                      value: r,
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text(roleLabels[r]!, style: t.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
                      subtitle: Text(roleScopes[r]!),
                    ),
                ]),
              ),
            if (_role == 'caretaker' && !_locked) ...[
              const SizedBox(height: 12),
              FutureBuilder<List<BuildingOption>>(
                future: _options,
                builder: (context, snap) {
                  if (snap.hasError) return Text('${snap.error}');
                  if (!snap.hasData) return const LinearProgressIndicator();
                  return CaretakerBuildingsField(
                    options: snap.data!,
                    selected: _props,
                    onChanged: (v) => setState(() {
                      _props = v;
                      _error = null;
                    }),
                  );
                },
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, key: const Key('user-error'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(
          key: const Key('user-save'),
          onPressed: _busy ? null : _save,
          child: _busy
              ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(_editing ? 'Save' : 'Add and invite'),
        ),
      ],
    );
  }
}

/// The invite: how it was sent, and Copy / WhatsApp to send it yourself.
class InviteDialog extends StatelessWidget {
  const InviteDialog({super.key, required this.name, required this.invite, required this.sent, this.phone, this.onDone});
  final String name, invite;
  final String? phone;
  final List sent;
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final wa = waNumber(phone);
    Widget line(Map s) {
      final ok = s['ok'] == true;
      final mock = '${s['id'] ?? ''}'.startsWith('MOCK');
      final via = s['via'] == 'sms' ? 'SMS to ${localPhone('${s['to']}')}' : 'Email to ${s['to']}';
      return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(ok ? (mock ? Icons.science_outlined : Icons.check_circle_outline) : Icons.error_outline, size: 18, color: ok ? (mock ? b.warning : b.success) : b.danger),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              ok ? (mock ? '$via: demo mode, recorded but not really sent' : '$via: sent') : '$via: not sent (${s['error']})',
              style: t.bodyMedium,
            ),
          ),
        ]),
      );
    }

    return AlertDialog(
      title: Text('$name is added'),
      content: SizedBox(
        width: 520,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          for (final s in sent) line((s as Map)),
          const SizedBox(height: 8),
          Text('You can also send it yourself, by WhatsApp or SMS. It has no password in it.', style: t.bodyMedium),
          const SizedBox(height: 12),
          DecoratedBox(
            decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusSm)),
            child: Padding(padding: const EdgeInsets.all(12), child: SelectableText(invite, key: const Key('user-invite'), style: t.bodyMedium)),
          ),
        ]),
      ),
      actions: [
        TextButton.icon(
          onPressed: () {
            Clipboard.setData(ClipboardData(text: invite));
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Invite copied')));
          },
          icon: const Icon(Icons.copy, size: 18),
          label: const Text('Copy'),
        ),
        TextButton.icon(
          onPressed: () => launchUrl(Uri.https('wa.me', wa == null ? '/' : '/$wa', {'text': invite}), mode: LaunchMode.externalApplication),
          icon: const Icon(Icons.chat_outlined, size: 18),
          label: const Text('WhatsApp'),
        ),
        FilledButton(key: const Key('invite-done'), onPressed: onDone ?? () => Navigator.pop(context), child: const Text('Done')),
      ],
    );
  }
}
