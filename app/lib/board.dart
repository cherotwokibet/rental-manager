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
import 'vacancies.dart';
import 'repairs.dart';
import 'dashboard.dart';
import 'users.dart';
import 'expenses.dart';
import 'checks.dart';
import 'properties.dart';
import 'invoices.dart';
import 'payment_terms.dart' show LateFeesDialog;
import 'past_tenants.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

enum Filter { all, arrears, credit, notOccupied }


Color ageingColor(Ageing a) => switch (a) {
      Ageing.credit => const Color(0xFF1D5FBF),
      Ageing.clear => const Color(0xFF28622A),
      Ageing.current => const Color(0xFF717171),
      Ageing.d1to30 => const Color(0xFFB7791F),
      Ageing.d31to60 => const Color(0xFFC2410C),
      Ageing.d60plus => const Color(0xFFB91C1C),
    };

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
  late final Stream<DocumentSnapshot<Map<String, dynamic>>> _agencyDoc = _agency.snapshots();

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
  ];

  /// Phone bottom bar: the four pages used most, then "More" for the drawer.
  static const _bottom = [0, 1, 4, 5];

  /// Sidebar order (new pages are appended to [_sections], so their index stays put).
  static const _order = [0, 1, 2, 3, 12, 14, 4, 5, 6, 8, 13, 15, 16, 7, 9, 10, 11];

  List<int> get _visible => [for (final i in _order) if ((i != 9 || widget.manageUsers) && (i != 10 || demoControls) && (i != 11 || widget.passOwner)) i];

  Widget _page(DocumentReference agency) => switch (_tab) {
        0 => DashboardScreen(agency: agency, onOpen: (i) => setState(() => _tab = i)),
        1 => UnitsBoard(agency: agency),
        2 => InboxList(agency: agency),
        3 => IssuesList(agency: agency),
        4 => VacanciesScreen(agency: agency),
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

class UnitsBoard extends StatefulWidget {
  final DocumentReference agency;
  const UnitsBoard({super.key, required this.agency});
  @override
  State<UnitsBoard> createState() => _UnitsBoardState();
}

class _UnitsBoardState extends State<UnitsBoard> {
  Filter _filter = Filter.all;
  String _query = '';
  String? _property;

  bool _matches(Unit u) {
    final q = _query.toLowerCase();
    if (q.isNotEmpty && !u.code.toLowerCase().contains(q) && !(u.tenantName ?? '').toLowerCase().contains(q)) {
      return false;
    }
    if (_property != null && u.propertyId != _property) return false;
    return switch (_filter) {
      Filter.all => true,
      Filter.arrears => u.balance.totalCents > 0,
      Filter.credit => u.balance.totalCents < 0,
      Filter.notOccupied => !u.occupied,
    };
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: widget.agency.collection('units').orderBy('propertyId').snapshots(),
      builder: (context, snap) {
        if (snap.hasError) return Center(child: Text('Could not load units: ${snap.error}'));
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        // Units taken out of use (Properties and units) are not on the board.
        final all = snap.data!.docs.map(Unit.fromDoc).where((u) => u.status != 'archived').toList()..sort(_byCode);
        final shown = all.where(_matches).toList();
        final properties = <String, String>{
          for (final u in all) u.propertyId: '${u.propertyName} · ${u.landlordName ?? u.landlordId}'
        };
        final groups = <String, List<Unit>>{};
        for (final u in shown) {
          groups.putIfAbsent(u.propertyId, () => []).add(u);
        }
        final pad = pagePadding(context);
        final phone = isPhone(context);
        return CustomScrollView(slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(pad.left, pad.top, pad.right, 4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const PageHeader(title: 'Units and balances', subtitle: 'Every unit, its tenant and what they owe, from the ledger.'),
                _Summary(units: all, now: now),
                const SizedBox(height: 16),
                Panel(
                  padding: EdgeInsets.all(phone ? 12 : 16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Wrap(spacing: 12, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
                      SizedBox(
                        width: phone ? double.infinity : 280,
                        child: TextField(
                          decoration: toolbarInput(context, icon: Icons.search, hint: 'Search unit or tenant'),
                          onChanged: (v) => setState(() => _query = v),
                        ),
                      ),
                      SizedBox(
                        width: phone ? double.infinity : 320,
                        child: DropdownButtonFormField<String?>(
                          initialValue: _property,
                          isExpanded: true,
                          decoration: toolbarInput(context, icon: Icons.apartment_outlined),
                          items: [
                            const DropdownMenuItem(value: null, child: Text('All properties')),
                            for (final e in properties.entries)
                              DropdownMenuItem(value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis)),
                          ],
                          onChanged: (v) => setState(() => _property = v),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 12),
                    ChipRow<Filter>(
                      options: const {
                        Filter.all: 'All',
                        Filter.arrears: 'In arrears',
                        Filter.credit: 'In credit',
                        Filter.notOccupied: 'Vacant / not rented',
                      },
                      selected: _filter,
                      onSelected: (f) => setState(() => _filter = f),
                    ),
                    const SizedBox(height: 12),
                    Wrap(spacing: 16, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                      Text('${shown.length} of ${all.length} units',
                          style: Theme.of(context).textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700)),
                      const _Legend(),
                    ]),
                  ]),
                ),
              ]),
            ),
          ),
          for (final g in groups.entries) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(pad.left, 22, pad.right, 10),
                child: Row(children: [
                  Icon(Icons.apartment_outlined, size: 18, color: context.brand.textMuted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(properties[g.key] ?? g.key,
                        overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                  ),
                  Text('${g.value.length} units', style: Theme.of(context).textTheme.bodySmall),
                ]),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: pad.left),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: phone ? 200 : 230, mainAxisExtent: 104, mainAxisSpacing: 10, crossAxisSpacing: 10),
                delegate: SliverChildListDelegate(
                    [for (final u in g.value) _UnitTile(unit: u, now: now, agency: widget.agency)]),
              ),
            ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 32)),
        ]);
      },
    );
  }

  static int _byCode(Unit a, Unit b) {
    final c = a.propertyId.compareTo(b.propertyId);
    if (c != 0) return c;
    final na = int.tryParse(a.code.replaceAll(RegExp(r'\D'), ''));
    final nb = int.tryParse(b.code.replaceAll(RegExp(r'\D'), ''));
    final la = a.code.replaceAll(RegExp(r'\d'), ''), lb = b.code.replaceAll(RegExp(r'\d'), '');
    if (la != lb) return la.compareTo(lb);
    return (na ?? 0).compareTo(nb ?? 0);
  }
}

class _Summary extends StatelessWidget {
  final List<Unit> units;
  final DateTime now;
  const _Summary({required this.units, required this.now});

  @override
  Widget build(BuildContext context) {
    final occupied = units.where((u) => u.occupied).length;
    final rentable = units.where((u) => u.status != 'not_rented').length;
    final debtors = units.where((u) => u.balance.totalCents > 0).toList();
    final arrears = debtors.fold<int>(0, (s, u) => s + u.balance.totalCents);
    final credit = units.where((u) => u.balance.totalCents < 0).fold<int>(0, (s, u) => s + u.balance.totalCents);
    final over60 = debtors.where((u) => u.balance.ageing(now) == Ageing.d60plus).fold<int>(0, (s, u) => s + u.balance.totalCents);
    return StatGrid(maxAcross: 5, children: [
      StatCard(
          icon: Icons.home_work_outlined,
          label: 'Occupancy',
          value: '${(occupied * 100 / (rentable == 0 ? 1 : rentable)).round()}%',
          caption: '$occupied of $rentable rentable units'),
      StatCard(
          icon: Icons.account_balance_wallet_outlined,
          label: 'Owed by tenants',
          value: kes(arrears),
          caption: '${debtors.length} tenants in arrears',
          tone: arrears > 0 ? StatTone.bad : StatTone.normal),
      StatCard(
          icon: Icons.hourglass_bottom,
          label: 'Of which 60+ days',
          value: kes(over60),
          caption: 'oldest debts',
          tone: over60 > 0 ? StatTone.attention : StatTone.normal),
      StatCard(icon: Icons.savings_outlined, label: 'Tenants in credit', value: kes(-credit), caption: 'paid ahead', tone: StatTone.good),
      StatCard(
          icon: Icons.meeting_room_outlined,
          label: 'Vacant / not rented',
          value: '${units.length - occupied}',
          caption: 'of ${units.length} units'),
    ]);
  }
}

class _Legend extends StatelessWidget {
  const _Legend();
  @override
  Widget build(BuildContext context) => Wrap(spacing: 14, runSpacing: 4, children: [
        for (final a in Ageing.values)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(color: ageingColor(a), shape: BoxShape.circle)),
            const SizedBox(width: 5),
            Text(a.label, style: Theme.of(context).textTheme.bodySmall),
          ]),
      ]);
}

class _UnitTile extends StatelessWidget {
  final Unit unit;
  final DateTime now;
  final DocumentReference agency;
  const _UnitTile({required this.unit, required this.now, required this.agency});

  @override
  Widget build(BuildContext context) {
    final a = unit.balance.ageing(now);
    final b = context.brand;
    final scheme = Theme.of(context).colorScheme;
    final color = unit.occupied ? ageingColor(a) : b.borderStrong;
    final t = Theme.of(context).textTheme;
    final r = BorderRadius.circular(b.radiusMd);
    final owes = unit.balance.totalCents;
    return Material(
      color: unit.occupied ? scheme.surface : b.surfaceAlt,
      borderRadius: r,
      child: InkWell(
        borderRadius: r,
        onTap: () => showUnitDetail(context, unit: unit, agency: agency),
        child: Ink(
          decoration: BoxDecoration(borderRadius: r, border: Border.all(color: scheme.outlineVariant)),
          child: ClipRRect(
            borderRadius: r,
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Container(width: 4, color: color),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Text(unit.code, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                      const Spacer(),
                      if (unit.status == 'notice')
                        StatusPill(label: 'Notice', color: b.warning)
                      else if (!unit.occupied)
                        StatusPill(label: unit.statusLabel, color: b.textMuted)
                      else if (owes != 0)
                        StatusPill(label: a.label, color: color),
                    ]),
                    const SizedBox(height: 2),
                    Text(unit.tenantName ?? (unit.occupied ? '' : 'No tenant'),
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
                    const Spacer(),
                    if (unit.occupied)
                      Text(owes == 0 ? 'Paid up' : (owes < 0 ? '${kes(-owes)} credit' : kes(owes)),
                          style: t.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: owes > 0 ? color : (owes < 0 ? ageingColor(Ageing.credit) : ageingColor(Ageing.clear)),
                              fontFeatures: const [FontFeature.tabularFigures()]))
                    else
                      Text('${kes(unit.baseRentCents)} / month', style: t.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
                  ]),
                ),
              ),
            ]),
          ),
        ),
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
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 640),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Text(unit.code, style: t.headlineSmall),
              const Spacer(),
              IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
            ]),
            Expanded(child: UnitDetailBody(unit: unit, agency: agency)),
          ]),
        ),
      ),
    );
  }
}

/// What a unit's page shows: who lives there, what to do next, balance and ledger.
class UnitDetailBody extends StatelessWidget {
  final Unit unit;
  final DocumentReference agency;
  const UnitDetailBody({super.key, required this.unit, required this.agency});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final owes = unit.balance.totalCents;
    final color = owes > 0 ? ageingColor(unit.balance.ageing(DateTime.now())) : (owes < 0 ? ageingColor(Ageing.credit) : ageingColor(Ageing.clear));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              StatusPill(label: unit.statusLabel, color: unit.occupied ? b.success : b.textMuted),
              if (unit.tenantName != null) Text(unit.tenantName!, style: t.titleMedium),
            ]),
            const SizedBox(height: 6),
            Text([unit.propertyName, unit.floor, 'use: ${unit.use}', 'rent ${kes(unit.baseRentCents)}'].whereType<String>().where((s) => s.isNotEmpty).join(' · '),
                style: t.bodySmall),
            if (unit.moveOutDate != null) Text('Notice given: moves out ${unit.moveOutDate}', style: t.bodyMedium),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (unit.status == 'vacant')
                FilledButton.icon(
                  icon: const Icon(Icons.key_outlined, size: 18),
                  label: const Text('Let this unit'),
                  onPressed: () {
                    Navigator.pop(context);
                    showDialog(
                        context: context,
                        builder: (_) => LetUnitDialog(agency: agency, unitId: unit.code, baseRentCents: unit.baseRentCents, depositCents: unit.depositCents));
                  },
                ),
              if (unit.leaseId != null)
                OutlinedButton.icon(
                  icon: const Icon(Icons.sms_outlined, size: 18),
                  label: const Text('Send SMS'),
                  onPressed: () => openTenantSms(context, agency, leaseIds: [unit.leaseId!]),
                ),
              if (unit.leaseId != null)
                OutlinedButton(
                  onPressed: () => showDialog(
                      context: context, builder: (_) => TenantContactDialog(agency: agency, leaseId: unit.leaseId!, unitId: unit.code)),
                  child: const Text('Phone and email'),
                ),
              if (unit.leaseId != null)
                OutlinedButton(
                  onPressed: () => showDialog(
                      context: context, builder: (_) => LateFeesDialog(agency: agency, leaseId: unit.leaseId!, unitId: unit.code)),
                  child: const Text('Late fees'),
                ),
              if (unit.leaseId != null)
                OutlinedButton(
                  onPressed: () => showDialog(
                      context: context, builder: (_) => ChargesDialog(agency: agency, leaseId: unit.leaseId!, unitId: unit.code)),
                  child: const Text('Monthly charges'),
                ),
              if (unit.leaseId != null && unit.status == 'occupied')
                OutlinedButton(
                  onPressed: () => showDialog(
                      context: context, builder: (_) => DamageDialog(agency: agency, leaseId: unit.leaseId!, unitId: unit.code)),
                  child: const Text('Charge for damage'),
                ),
              if ((unit.status == 'notice' ? unit.leaseId : (unit.leaseId == null ? unit.lastLeaseId : null)) case final l?)
                OutlinedButton(
                  onPressed: () => showDialog(
                      context: context, builder: (_) => DepositDialog(agency: agency, leaseId: l, unitId: unit.code)),
                  child: const Text('Deposit at move-out'),
                ),
              StatusActions(agency: agency, unitId: unit.code, status: unit.status),
              if (demoControls && unit.leaseId != null)
                TextButton.icon(
                  key: const Key('unit-open-tenant-app'),
                  icon: const Icon(Icons.phone_iphone, size: 18),
                  label: const Text('Open their tenant app (demo)'),
                  onPressed: () async {
                    final nav = Navigator.of(context);
                    if (await demoSignIn(context, agencyId: agency.id, as: 'tenant', leaseId: unit.leaseId)) {
                      nav.popUntil((r) => r.isFirst);
                    }
                  },
                ),
            ]),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: b.surfaceAlt, borderRadius: BorderRadius.circular(b.radiusMd)),
              child: Wrap(spacing: 28, runSpacing: 10, children: [
              _kv(context, 'Balance', kes(unit.balance.totalCents), color: color),
              _kv(context, 'Rent', kes(unit.balance.rentCents)),
              _kv(context, 'Water', kes(unit.balance.waterCents)),
              _kv(context, 'Oldest unpaid', unit.balance.oldestUnpaidPeriod ?? '—'),
            ])),
            const SizedBox(height: 16),
            Text('Ledger', style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Expanded(
              child: unit.leaseId == null
                  ? ListView(children: [
                      Text(unit.lastLeaseId == null ? 'No tenant at the moment.' : 'No tenant at the moment. Past tenants and what they owe are below.'),
                      UnitPastTenants(agency: agency, unitId: unit.code),
                    ])
                  : ListView(children: [
                      LeaseLedger(agency: agency, leaseId: unit.leaseId!, scroll: false),
                      UnitPastTenants(agency: agency, unitId: unit.code),
                    ]),
            ),
          ]);
  }

  Widget _kv(BuildContext context, String k, String v, {Color? color}) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(k, style: Theme.of(context).textTheme.labelSmall),
        Text(v, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: color)),
      ]);
}

/// A tenancy's ledger with a running balance: current tenants on the unit page,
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
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final lines = snap.data!.docs.map(LedgerLine.fromDoc).toList()
            ..sort((a, b) => '${a.period}${a.effectiveAt}'.compareTo('${b.period}${b.effectiveAt}'));
          if (lines.isEmpty) return const Text('Nothing on this ledger yet.');
          var running = 0;
          final table = SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingRowHeight: 32,
              columnSpacing: 28,
              dataRowMinHeight: 30,
              dataRowMaxHeight: 36,
              columns: const [
                DataColumn(label: Text('Period')),
                DataColumn(label: Text('Entry')),
                DataColumn(label: Text('Account')),
                DataColumn(label: Text('Amount'), numeric: true),
                DataColumn(label: Text('Balance'), numeric: true),
              ],
              rows: [
                for (final l in lines)
                  DataRow(cells: [
                    DataCell(Text(l.period)),
                    DataCell(Text(l.typeLabel)),
                    DataCell(Text(l.account)),
                    DataCell(Text(kes(l.amountCents))),
                    DataCell(Text(kes(running += l.amountCents))),
                  ]),
              ],
            ),
          );
          return scroll ? SingleChildScrollView(child: table) : table;
        },
      );
}

class InboxList extends StatelessWidget {
  final DocumentReference agency;
  const InboxList({super.key, required this.agency});
  @override
  Widget build(BuildContext context) => _SimpleList(
        title: 'Unmatched payments',
        subtitle: 'Payments with no unit. Match each one to a unit, or mark it ignored.',
        stream: agency.collection('reconciliationInbox').where('status', isEqualTo: 'open').snapshots(),
        tile: (d) {
          final amt = d['amountCents'] as num?;
          final flags = (d.data()['flags'] as List?)?.cast<String>() ?? [];
          return ListTile(
            leading: const Icon(Icons.payments_outlined),
            title: Text(d['nameAsWritten'] ?? '(no name)'),
            subtitle: Text('${d['source']}  ·  receipts: ${(d['receipts'] as List).join(', ')}'
                '${flags.contains('amount_looks_like_phone') ? '\nAmount column held ${d['amountAsRead']}, which looks like a phone number: check the original sheet' : ''}'),
            trailing: Text(amt == null ? 'Amount unknown' : kes(amt.toInt())),
            isThreeLine: flags.isNotEmpty,
          );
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
