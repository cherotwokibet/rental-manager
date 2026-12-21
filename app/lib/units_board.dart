import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import 'board.dart' show showUnitDetail;
import 'models.dart';
import 'units_board_view.dart';
import 'ui/live.dart';

/// Units and balances, live from Firestore.
class UnitsBoard extends StatefulWidget {
  final DocumentReference agency;
  const UnitsBoard({super.key, required this.agency});
  @override
  State<UnitsBoard> createState() => _UnitsBoardState();
}

class _UnitsBoardState extends State<UnitsBoard> {
  // Kept in state: a new stream on every build would resubscribe in a loop.
  late final _units = widget.agency.collection('units').orderBy('propertyId').liveSnapshots();

  @override
  Widget build(BuildContext context) => StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _units,
        builder: (context, snap) {
          if (snap.hasError) return Center(child: Text('Could not load units: ${snap.error}'));
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          // Units taken out of use (Properties and units) are not on the board.
          final all = snap.data!.docs.map(Unit.fromDoc).where((u) => u.status != 'archived').toList();
          return UnitsBoardView(units: all, onOpen: (u) => showUnitDetail(context, unit: u, agency: widget.agency));
        },
      );
}

