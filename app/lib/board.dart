import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'damage.dart';
import 'models.dart';
import 'demo.dart';
import 'main.dart' show demoControls;
import 'demo_pass.dart' show DemoPassesScreen;
import 'demo_sign_in.dart' show demoSignIn;
import 'landlords.dart';
import 'statements.dart';
import 'tenant_statement.dart';
import 'vacancies.dart';
import 'repairs.dart';
import 'dashboard.dart';
import 'users.dart';
import 'expenses.dart';
import 'checks.dart';
import 'properties.dart';
import 'invoices.dart';
import 'inbox.dart';
import 'payment_terms.dart' show LateFeesDialog;
import 'past_tenants.dart';
import 'payments.dart';
import 'meter_replaced.dart' show openMeterReplaced;
import 'agreements.dart';
import 'tenancy_terms.dart';
import 'tenancy_notices.dart';
import 'tenant_message.dart' show openTenantMessage;
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'complaints.dart' show ComplaintsScreen;
import 'units_board.dart';
import 'units_board_view.dart';
import 'ledger_view.dart';
import 'ui/date_picker.dart' show formatMonth;
import 'ui/format.dart' show friendlyDay, floorLabel;
import 'ui/live.dart';
export 'units_board_view.dart' show ageingColor;




class _Section {
  const _Section(this.label, this.icon, this.selectedIcon, this.group, {this.short});
  final String label, group;
  final String? short;
  final IconData icon, selectedIcon;
}

/// The office app: a sidebar on wide screens (as in the Realtor admin), a
/// drawer plus a bottom bar of the most used pages on phones.
class BoardScreen extends StatefulWidget {
  final String agencyId;
  /// May make personal demo passes (the demo's owner).
  final bool passOwner;
  /// May add and remove users (an office admin, not a demo pass).
  final bool manageUsers;
  /// An office admin (adds landlords and buildings). Office accounts add and edit units.
  final bool isAdmin;
  const BoardScreen({super.key, required this.agencyId, this.passOwner = false, this.manageUsers = false, this.isAdmin = false});
  @override
  State<BoardScreen> createState() => _BoardScreenState();
}

class _BoardScreenState extends State<BoardScreen> {
  int _tab = 0;
  final _scaffold = GlobalKey<ScaffoldState>();
  late final DocumentReference<Map<String, dynamic>> _agency =
      FirebaseFirestore.instance.collection('agencies').doc(widget.agencyId);
  // Kept in state: a new stream on every build would resubscribe and rebuild the page in a loop.
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _agencyDoc = _agency.liveSnapshots();

  static const _sections = [
    _Section('Overview', Icons.space_dashboard_outlined, Icons.space_dashboard, ''),
    _Section('Units and balances', Icons.grid_view_outlined, Icons.grid_view_rounded, 'Money', short: 'Units'),
    _Section('Unmatched payments', Icons.move_to_inbox_outlined, Icons.move_to_inbox, 'Money', short: 'Unmatched'),
    _Section('To confirm', Icons.fact_check_outlined, Icons.fact_check, 'Money'),
    _Section('Vacancies', Icons.meeting_room_outlined, Icons.meeting_room, 'Properties'),
    _Section('Repairs', Icons.handyman_outlined, Icons.handyman, 'Properties'),
    _Section('Statements', Icons.request_quote_outlined, Icons.request_quote, 'Landlords'),
    _Section('Messages', Icons.sms_outlined, Icons.sms, 'Tenants'),
    _Section('Landlords', Icons.people_alt_outlined, Icons.people_alt, 'Landlords'),
    _Section('Users', Icons.manage_accounts_outlined, Icons.manage_accounts, 'Agency'),
    _Section('Demo controls', Icons.play_circle_outline, Icons.play_circle, 'Demo', short: 'Demo'),
    _Section('Demo passes', Icons.confirmation_number_outlined, Icons.confirmation_number, 'Demo', short: 'Passes'),
    _Section('Month-end checks', Icons.rule_outlined, Icons.rule, 'Money', short: 'Checks'),
    _Section('Expenses and advances', Icons.receipt_long_outlined, Icons.receipt_long, 'Landlords', short: 'Expenses'),
    _Section('Properties and units', Icons.apartment_outlined, Icons.apartment, 'Properties', short: 'Properties'),
    _Section('Tenant invoices', Icons.request_quote_outlined, Icons.request_quote, 'Tenants', short: 'Invoices'),
    _Section('Past tenants', Icons.history_outlined, Icons.history, 'Tenants', short: 'Past tenants'),
    _Section('Tenant statements', Icons.picture_as_pdf_outlined, Icons.picture_as_pdf, 'Tenants', short: 'Tenant statements'),
    _Section('Complaints', Icons.forum_outlined, Icons.forum, 'Tenants'),
    _Section('Agreements and notices', Icons.gavel_outlined, Icons.gavel, 'Tenants', short: 'Agreements'),
  ];

  /// Phone bottom bar: the four pages used most, then "More" for the drawer.
  static const _bottom = [0, 1, 4, 5];

  /// Sidebar order (new pages are appended to [_sections], so their index stays put).
  static const _order = [0, 1, 2, 3, 12, 14, 4, 5, 6, 8, 13, 15, 16, 17, 18, 19, 7, 9, 10, 11];

  List<int> get _visible => [for (final i in _order) if ((i != 9 || widget.manageUsers) && (i != 10 || demoControls) && (i != 11 || widget.passOwner)) i];

  Widget _page(DocumentReference agency) => switch (_tab) {
        0 => DashboardScreen(agency: agency, onOpen: (i) => setState(() => _tab = i)),
        1 => UnitsBoard(agency: agency),
        2 => InboxScreen(agency: agency),
        3 => IssuesList(agency: agency),
        4 => VacanciesScreen(agency: agency, isAdmin: widget.isAdmin),
        5 => ListView(padding: pagePadding(context), children: [
            const PageHeader(title: 'Repairs', subtitle: 'Reported by caretakers and tenants, newest first.'),
            RepairList(
              agency: agency,
              canUpdate: true,
              canCost: true,
              query: agency.collection('repairs').orderBy('createdAt', descending: true).limit(200),
            ),
          ]),
        6 => StatementsScreen(agency: agency),
        7 => MessagesScreen(agency: agency),
        8 => LandlordsScreen(agency: agency),
        9 => UsersScreen(agency: agency),
        10 => DemoScreen(agency: agency),
        11 => const DemoPassesScreen(),
        12 => ChecksScreen(agency: agency, onOpen: (i) => setState(() => _tab = i)),
        14 => PropertiesScreen(agency: agency, isAdmin: widget.isAdmin),
        15 => InvoicesScreen(agency: agency, isAdmin: widget.isAdmin),
        16 => PastTenantsScreen(agency: agency),
        17 => TenantStatementsScreen(agency: agency),
        18 => ComplaintsScreen(agency: agency),
        19 => AgreementsNoticesScreen(agency: agency, isAdmin: widget.isAdmin),
        _ => ExpensesScreen(agency: agency),
      };

  @override
  Widget build(BuildContext context) {
    final agency = _agency;
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 1000;
    final phone = width < Breakpoints.phone;
    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: _agencyDoc,
      builder: (context, snap) {
        final name = (snap.data?.data()?['name'] as String?) ?? 'Rental manager';
        final sidebar = _Sidebar(
          agencyName: name,
          sections: _sections,
          visible: _visible,
          current: _tab,
          inDrawer: !wide,
          onSelect: (i) {
            if (!wide) Navigator.of(context).maybePop();
            setState(() => _tab = i);
          },
        );
        if (wide) {
          return Scaffold(
            body: Row(children: [
              SizedBox(width: 256, child: sidebar),
              VerticalDivider(width: 1, color: Theme.of(context).colorScheme.outlineVariant),
              Expanded(child: _page(agency)),
            ]),
          );
        }
        final current = _sections[_tab];
        final bottomIndex = _bottom.indexOf(_tab);
        return Scaffold(
          key: _scaffold,
          appBar: AppBar(
            titleSpacing: 4,
            title: Row(children: [
              const AppMark(size: 28),
              const SizedBox(width: 10),
              Flexible(child: Text(current.short ?? current.label, overflow: TextOverflow.ellipsis)),
            ]),
            actions: [
              IconButton(tooltip: 'Sign out', icon: const Icon(Icons.logout), onPressed: () => FirebaseAuth.instance.signOut()),
              const SizedBox(width: 4),
            ],
          ),
          drawer: Drawer(width: 290, child: sidebar),
          body: _page(agency),
          bottomNavigationBar: phone
              ? DecoratedBox(
                  decoration: BoxDecoration(border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant))),
                  child: NavigationBar(
                    selectedIndex: bottomIndex < 0 ? _bottom.length : bottomIndex,
                    onDestinationSelected: (i) {
                      if (i == _bottom.length) {
                        _scaffold.currentState?.openDrawer();
                      } else {
                        setState(() => _tab = _bottom[i]);
                      }
                    },
                    destinations: [
                      for (final i in _bottom)
                        NavigationDestination(
                          icon: Icon(_sections[i].icon),
                          selectedIcon: Icon(_sections[i].selectedIcon),
                          label: _sections[i].short ?? _sections[i].label,
                        ),
                      const NavigationDestination(icon: Icon(Icons.menu), selectedIcon: Icon(Icons.menu_open), label: 'More'),
                    ],
                  ),
                )
              : null,
        );
      },
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.agencyName,
    required this.sections,
    required this.visible,
    required this.current,
    required this.onSelect,
    this.inDrawer = false,
  });
  final String agencyName;
  final List<_Section> sections;
  final List<int> visible;
  final int current;
  final ValueChanged<int> onSelect;
  final bool inDrawer;

  @override
  Widget build(BuildContext context) {
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final user = FirebaseAuth.instance.currentUser;
    final email = user?.email ?? user?.displayName ?? 'Demo visitor';
    final initials = email.isEmpty ? '?' : email[0].toUpperCase();

    Widget item(int i) {
      final s = sections[i];
      final on = i == current;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
        child: Material(
          color: on ? b.primarySoft : Colors.transparent,
          borderRadius: BorderRadius.circular(b.radiusMd),
          child: InkWell(
            borderRadius: BorderRadius.circular(b.radiusMd),
            onTap: () => onSelect(i),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(children: [
                Icon(on ? s.selectedIcon : s.icon, size: 20, color: on ? scheme.primary : b.textMuted),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(s.label,
                      style: t.bodyMedium?.copyWith(
                          color: on ? scheme.primary : scheme.onSurface, fontWeight: on ? FontWeight.w700 : FontWeight.w500)),
                ),
              ]),
            ),
          ),
        ),
      );
    }

    final groups = <String, List<int>>{};
    for (final i in visible) {
      (groups[sections[i].group] ??= []).add(i);
    }
    return Material(
      color: scheme.surface,
      child: SafeArea(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 16, 12),
            child: Row(children: [
              const AppMark(size: 38),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(agencyName, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                  Text('Rental manager', style: t.bodySmall),
                ]),
              ),
              DecoratedBox(
                decoration: BoxDecoration(color: b.primarySoft, borderRadius: BorderRadius.circular(b.radiusSm)),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  child: Text('Office', style: t.labelSmall?.copyWith(color: scheme.primary, fontWeight: FontWeight.w700)),
                ),
              ),
            ]),
          ),
          Expanded(
            child: ListView(padding: const EdgeInsets.only(bottom: 12), children: [
              for (final e in groups.entries) ...[
                if (e.key.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 16, 16, 6),
                    child: Text(e.key.toUpperCase(),
                        style: t.labelSmall?.copyWith(color: b.textMuted, letterSpacing: 0.8, fontWeight: FontWeight.w700)),
                  ),
                for (final i in e.value) item(i),
              ],
            ]),
          ),
          Divider(height: 1, color: scheme.outlineVariant),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: b.primarySoft,
                child: Text(initials, style: t.labelLarge?.copyWith(fontWeight: FontWeight.w700, color: scheme.primary)),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(email, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600)),
                  Text('Agency office', style: t.bodySmall),
                ]),
              ),
              IconButton(tooltip: 'Sign out', icon: const Icon(Icons.logout), onPressed: () => FirebaseAuth.instance.signOut()),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// The unit's page: a dialog on wide screens, full screen on phones.
/// It follows the unit live, so a notice, move-out or payment shows the moment it is saved.
Future<void> showUnitDetail(BuildContext context, {required Unit unit, required DocumentReference agency}) {
  if (isPhone(context)) {
    return Navigator.of(context).push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => Scaffold(
        appBar: AppBar(title: Text(unit.code)),
        body: Padding(
            padding: const EdgeInsets.all(16),
            child: LiveUnit(unit: unit, agency: agency, builder: (u) => UnitDetailBody(unit: u, agency: agency))),
      ),
    ));
  }
  return showDialog(
      context: context, builder: (_) => LiveUnit(unit: unit, agency: agency, builder: (u) => UnitDetail(unit: u, agency: agency)));
}

/// Rebuilds with the unit's latest saved state (starting from [unit] until the first read).
class LiveUnit extends StatelessWidget {
  final Unit unit;
  final DocumentReference agency;
  final Widget Function(Unit) builder;
  const LiveUnit({super.key, required this.unit, required this.agency, required this.builder});

  @override
  Widget build(BuildContext context) => StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: agency.collection('units').doc(unit.code).snapshots(),
        builder: (context, snap) => builder(snap.data?.exists == true ? Unit.fromDoc(snap.data!) : unit),
      );
}

class UnitDetail extends StatelessWidget {
  final Unit unit;
  final DocumentReference agency;
  const UnitDetail({super.key, required this.unit, required this.agency});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 720),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 8, 0),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: unit.code, style: t.headlineSmall),
                    if (unit.propertyName.isNotEmpty)
                      TextSpan(text: '   ${unit.propertyName}', style: t.bodyMedium?.copyWith(color: b.textMuted)),
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const PopupCloseButton(),
            ]),
            // Scrollbar in its own lane, straight under the X.
            Expanded(child: PopupBody(child: UnitDetailBody(unit: unit, agency: agency))),
          ]),
        ),
      ),
    );
  }
}

/// What a unit's page shows: who lives there, what to do next, balance and ledger.
/// One scrolling column, so a long ledger never squeezes the buttons and balance.
class UnitDetailBody extends StatelessWidget {
  final Unit unit;
  final DocumentReference agency;
  const UnitDetailBody({super.key, required this.unit, required this.agency});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final owes = unit.balance.totalCents;
    final ageing = unit.balance.ageing(DateTime.now());
    final color = owes > 0 ? ageingColor(ageing) : (owes < 0 ? ageingColor(Ageing.credit) : ageingColor(Ageing.clear));
    final lease = unit.leaseId;

    void open(Widget dialog) => showDialog(context: context, builder: (_) => dialog);
    final more = <(String, IconData, VoidCallback)>[
      if (lease != null)
        ('Tenancy agreement', Icons.handshake_outlined, () => open(LeaseAgreementDialog(agency: agency, leaseId: lease, unitId: unit.code))),
      if (lease != null)
        ('Breach or vacate notice', Icons.gavel_rounded, () => openNotices(context, agency, unit, lease)),
      if (lease != null)
        ('Change the rent', Icons.price_change_outlined, () => openTenancyTerms(context, agency, leaseId: lease, unitId: unit.code)),
      if (lease != null)
        ('Renew the lease', Icons.event_repeat_outlined,
            () => openTenancyTerms(context, agency, leaseId: lease, unitId: unit.code, renew: true)),
      if (lease != null)
        ('Late fees', Icons.timer_outlined, () => open(LateFeesDialog(agency: agency, leaseId: lease, unitId: unit.code))),
      if (lease != null)
        ('Monthly charges', Icons.receipt_long_outlined,
            () => open(ChargesDialog(agency: agency, leaseId: lease, unitId: unit.code))),
      if (lease != null && unit.status == 'occupied')
        ('Charge for damage', Icons.build_outlined, () => open(DamageDialog(agency: agency, leaseId: lease, unitId: unit.code))),
      if ((unit.status == 'notice' ? lease : (lease == null ? unit.lastLeaseId : null)) case final l?)
        ('Deposit at move-out', Icons.savings_outlined, () => open(DepositDialog(agency: agency, leaseId: l, unitId: unit.code))),
      if (lease != null || unit.lastLeaseId != null)
        ('Water meter at change of tenant', Icons.water_drop_outlined,
            () => open(MeterHandoverDialog(agency: agency, unitId: unit.code, leaseId: lease, lastLeaseId: unit.lastLeaseId))),
      ('Water meter replaced', Icons.published_with_changes_outlined, () => openMeterReplaced(context, agency, unit)),
    ];

    final facts = [
      unit.floor == null || unit.floor!.trim().isEmpty ? null : floorLabel(unit.floor!),
      switch (unit.use) { 'commercial' => 'Commercial', 'staff' => 'Staff', 'residential' => 'Residential', _ => null },
      'Rent ${kes(unit.baseRentCents)} a month',
      if (unit.nextRent case final n?) '${kes((n['rentCents'] as num).toInt())} from ${formatMonth('${n['from']}')}',
    ].whereType<String>().join(' · ');

    return ListView(padding: const EdgeInsets.only(bottom: 20), children: [
      Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
        StatusPill(label: unit.statusLabel, color: unit.occupied ? b.success : b.textMuted),
        if (unit.tenantName != null) Text(unit.tenantName!, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
      ]),
      const SizedBox(height: 4),
      Text(facts, style: t.bodySmall?.copyWith(color: b.textMuted)),
      if (unit.moveOutDate != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('Notice given: moves out ${friendlyDay(unit.moveOutDate!)}',
              style: t.bodyMedium?.copyWith(color: b.warning, fontWeight: FontWeight.w600)),
        ),
      if (unit.legalNotice != null && lease != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: NoticeBanner(notice: unit.legalNotice!, onTap: () => openNotices(context, agency, unit, lease)),
        ),
      const SizedBox(height: 12),
      // Balance first: it is what people open a unit to see.
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusMd)),
        child: Wrap(spacing: 28, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.end, children: [
          _kv(context, owes < 0 ? 'In credit' : 'Balance', kes(owes.abs()), color: color, big: true),
          _kv(context, 'Rent', kes(unit.balance.rentCents)),
          _kv(context, 'Water', kes(unit.balance.waterCents)),
          if (owes > 0 && unit.balance.oldestUnpaidPeriod != null)
            _kv(context, 'Unpaid since', formatMonth(unit.balance.oldestUnpaidPeriod!),
                note: ageing.label, noteColor: ageingColor(ageing)),
        ]),
      ),
      const SizedBox(height: 12),
      Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
        if (unit.status == 'vacant')
          FilledButton.icon(
            icon: const Icon(Icons.key_outlined, size: 18),
            label: const Text('Let this unit'),
            onPressed: () {
              Navigator.pop(context);
              showDialog(
                  context: context,
                  builder: (_) =>
                      LetUnitDialog(agency: agency, unitId: unit.code, baseRentCents: unit.baseRentCents, depositCents: unit.depositCents));
            },
          ),
        if (lease != null)
          FilledButton.tonalIcon(
            key: const Key('unit-record-payment'),
            icon: const Icon(Icons.payments_outlined, size: 18),
            label: const Text('Record payment'),
            onPressed: () => open(RecordPaymentDialog(
                agencyId: agency.id, unitId: unit.code, tenantName: unit.tenantName, owedCents: unit.balance.totalCents)),
          ),
        if (lease != null)
          FilledButton.tonalIcon(
            key: const Key('unit-message'),
            icon: const Icon(Icons.sms_outlined, size: 18),
            label: const Text('Message tenant'),
            onPressed: () => openTenantMessage(context, agency, unit),
          ),
        if (lease != null)
          OutlinedButton.icon(
            icon: const Icon(Icons.contact_phone_outlined, size: 18),
            label: const Text('Phone and email'),
            onPressed: () => open(TenantContactDialog(agency: agency, leaseId: lease, unitId: unit.code)),
          ),
        StatusActions(agency: agency, unitId: unit.code, status: unit.status),
        if (more.isNotEmpty)
          MenuAnchor(
            builder: (context, c, _) => OutlinedButton.icon(
              key: const Key('unit-more'),
              onPressed: () => c.isOpen ? c.close() : c.open(),
              icon: const Icon(Icons.more_horiz, size: 18),
              label: const Text('More'),
            ),
            menuChildren: [
              for (final (label, icon, onTap) in more)
                MenuItemButton(leadingIcon: Icon(icon, size: 18), onPressed: onTap, child: Text(label)),
            ],
          ),
      ]),
      if (demoControls && lease != null)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const Key('unit-open-tenant-app'),
            icon: const Icon(Icons.phone_iphone, size: 18),
            label: const Text('Open their tenant app (demo)'),
            onPressed: () async {
              final nav = Navigator.of(context);
              if (await demoSignIn(context, agencyId: agency.id, as: 'tenant', leaseId: lease)) {
                nav.popUntil((r) => r.isFirst);
              }
            },
          ),
        ),
      const SizedBox(height: 14),
      Row(children: [
        Expanded(child: Text('Statement', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
        if (lease != null || unit.lastLeaseId != null)
          StatementButton(agencyId: agency.id, unitId: unit.code, leaseId: lease ?? unit.lastLeaseId),
      ]),
      const SizedBox(height: 8),
      if (lease == null)
        Text(unit.lastLeaseId == null ? 'No tenant at the moment.' : 'No tenant at the moment. Past tenants and what they owe are below.',
            style: t.bodyMedium?.copyWith(color: b.textMuted))
      else
        LeaseLedger(agency: agency, leaseId: lease, scroll: false),
      UnitPastTenants(agency: agency, unitId: unit.code),
    ]);
  }

  Widget _kv(BuildContext context, String k, String v, {Color? color, bool big = false, String? note, Color? noteColor}) {
    final t = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(k, style: t.labelSmall),
      Text(v, style: (big ? t.titleLarge : t.titleMedium)?.copyWith(fontWeight: FontWeight.w700, color: color)),
      if (note != null) Text(note, style: t.labelSmall?.copyWith(color: noteColor, fontWeight: FontWeight.w600)),
    ]);
  }
}

/// The unit's breach and vacate notices. Only admins issue or withdraw them.
Future<void> openNotices(BuildContext context, DocumentReference agency, Unit unit, String leaseId) async {
  final r = await FirebaseAuth.instance.currentUser?.getIdTokenResult();
  if (!context.mounted) return;
  await showDialog(
      context: context,
      builder: (_) => TenancyNoticesDialog(agency: agency, unit: unit, leaseId: leaseId, isAdmin: r?.claims?['role'] == 'admin'));
}

/// Office page: open notices across the agency, and every agreement on file.
class AgreementsNoticesScreen extends StatefulWidget {
  final DocumentReference agency;
  final bool isAdmin;
  const AgreementsNoticesScreen({super.key, required this.agency, required this.isAdmin});
  @override
  State<AgreementsNoticesScreen> createState() => _AgreementsNoticesScreenState();
}

class _AgreementsNoticesScreenState extends State<AgreementsNoticesScreen> {
  String _tab = 'notices';

  Future<void> _openUnit(String code) async {
    final d = await widget.agency.collection('units').doc(code).get();
    if (!mounted || !d.exists) return;
    final u = Unit.fromDoc(d);
    if (u.leaseId != null) await openNotices(context, widget.agency, u, u.leaseId!);
  }

  @override
  Widget build(BuildContext context) {
    return ListView(padding: pagePadding(context), children: [
      const PageHeader(
        title: 'Agreements and notices',
        subtitle: 'Signed agreements for tenants, landlords and caretakers, and notices for breaches, timed to Kenyan law.',
      ),
      SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: 'notices', icon: Icon(Icons.gavel_rounded), label: Text('Open notices')),
          ButtonSegment(value: 'agreements', icon: Icon(Icons.description_outlined), label: Text('Agreements')),
        ],
        selected: {_tab},
        onSelectionChanged: (s) => setState(() => _tab = s.first),
      ),
      const SizedBox(height: 14),
      if (_tab == 'notices')
        OpenNoticesList(agency: widget.agency, onOpenUnit: _openUnit)
      else
        AgreementsList(agency: widget.agency, isAdmin: widget.isAdmin),
    ]);
  }
}

/// A tenancy's statement, month by month, newest first: current tenants on the unit page,
/// former tenants on their past tenancy page.
class LeaseLedger extends StatelessWidget {
  final DocumentReference agency;
  final String leaseId;
  /// Scrolls by itself (true) or sits inside a list that scrolls (false).
  final bool scroll;
  const LeaseLedger({super.key, required this.agency, required this.leaseId, this.scroll = true});

  @override
  Widget build(BuildContext context) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: agency.collection('leases').doc(leaseId).collection('ledgerEntries').orderBy('effectiveAt').snapshots(),
        builder: (context, snap) {
          if (snap.hasError) return Text('${snap.error}');
          if (!snap.hasData) return const LedgerLoading();
          final view = LedgerView(
            lines: snap.data!.docs.map(LedgerLine.fromDoc).toList(),
            onPayment: (id) => openPayment(context, agency, id),
          );
          return scroll ? SingleChildScrollView(child: view) : view;
        },
      );
}

class IssuesList extends StatelessWidget {
  final DocumentReference agency;
  const IssuesList({super.key, required this.agency});
  @override
  Widget build(BuildContext context) => _SimpleList(
        title: 'To confirm with the agency',
        subtitle: "Found while importing the agency's spreadsheets.",
        stream: agency.collection('importIssues').where('status', isEqualTo: 'open').snapshots(),
        tile: (d) => ListTile(
          leading: const Icon(Icons.help_outline),
          title: Text(d['text']),
          subtitle: Text([d.data()['unitCode'], d['source']].where((x) => x != null && x != '').join(' · ')),
        ),
      );
}

class _SimpleList extends StatelessWidget {
  final String title, subtitle;
  final Stream<QuerySnapshot<Map<String, dynamic>>> stream;
  final Widget Function(QueryDocumentSnapshot<Map<String, dynamic>>) tile;
  const _SimpleList({required this.title, required this.subtitle, required this.stream, required this.tile});

  @override
  Widget build(BuildContext context) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: stream,
        builder: (context, snap) {
          if (snap.hasError) return Center(child: Text('${snap.error}'));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final docs = snap.data!.docs;
          return ListView(padding: pagePadding(context), children: [
            PageHeader(
                title: title,
                subtitle: subtitle,
                leading: StatusPill(label: '${docs.length}', color: Theme.of(context).colorScheme.primary)),
            if (docs.isEmpty) const Panel(child: EmptyState(icon: Icons.done_all, line: 'Nothing here. All clear.')),
            for (final d in docs) Padding(padding: const EdgeInsets.only(bottom: 8), child: Card(child: tile(d))),
          ]);
        },
      );
}
