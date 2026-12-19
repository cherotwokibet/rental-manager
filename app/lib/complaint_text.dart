// Words for tenant complaints, kept apart from the Firebase screens so they can
// be tested. The categories match functions/src/domain/complaints.ts.
import 'package:flutter/material.dart';

/// What a complaint can be about: (label, icon, example title).
const complaintCategories = <String, (String, IconData, String)>{
  'noise': ('Noise', Icons.volume_up_outlined, 'e.g. Loud music from B4 after midnight'),
  'neighbour': ('A neighbour', Icons.people_outline, 'e.g. Neighbour blocks the corridor with things'),
  'security': ('Security or safety', Icons.shield_outlined, 'e.g. Gate left open at night'),
  'cleanliness': ('Cleanliness or rubbish', Icons.delete_outline, 'e.g. Rubbish not collected this week'),
  'services': ('Water, power or services', Icons.bolt_outlined, 'e.g. Power tokens not loading, water rationing'),
  'common_areas': ('Parking or shared spaces', Icons.local_parking_outlined, 'e.g. Someone parks in my slot'),
  'billing': ('My bills or payments', Icons.receipt_long_outlined, 'e.g. My payment is not showing'),
  'staff': ('Caretaker or office staff', Icons.badge_outlined, 'e.g. How I was spoken to'),
  'other': ('Something else', Icons.more_horiz, 'Say what the problem is'),
};

/// Always seen by the office only: bills are the office's job, and a complaint
/// about the caretaker must not go to the caretaker.
const officeOnlyCategories = {'billing', 'staff'};

String complaintCategoryLabel(Object? c) => complaintCategories[c]?.$1 ?? 'Complaint';
IconData complaintCategoryIcon(Object? c) => complaintCategories[c]?.$2 ?? Icons.forum_outlined;

/// Status words: the tenant's view and the office's view differ a little.
String complaintStatusLabel(Object? status, {required bool forTenant}) => switch (status) {
  'open' => forTenant ? 'Sent' : 'New',
  'in_review' => 'Being looked into',
  'resolved' => forTenant ? 'Sorted? Tell us' : 'Sorted, waiting for tenant',
  'closed' => 'Closed',
  _ => '$status',
};

Color complaintStatusColor(Object? status) => switch (status) {
  'open' => const Color(0xFFC2410C),
  'in_review' => const Color(0xFF1D5FBF),
  'resolved' => const Color(0xFF7C3AED),
  'closed' => const Color(0xFF28622A),
  _ => Colors.grey,
};

/// One line in a complaint's history, as the reader should see it.
String complaintEventLine(Map item, {required bool forTenant}) {
  final actor = item['actor'];
  final who = switch (actor) {
    'tenant' => forTenant ? 'You' : ((item['name'] as String?) ?? 'The tenant'),
    'caretaker' => 'The caretaker',
    _ => 'The office',
  };
  if (actor == 'tenant') {
    switch (item['action']) {
      case 'confirm':
        return forTenant ? 'You said it is sorted' : '$who said it is sorted';
      case 'withdraw':
        return forTenant ? 'You withdrew the complaint' : '$who withdrew the complaint';
      case 'reopen':
        return forTenant ? 'You said it is not sorted' : '$who said it is not sorted';
    }
  }
  return switch (item['status']) {
    'open' when actor == 'tenant' && item['text'] == null => '$who sent the complaint',
    'open' => '$who reopened it',
    'in_review' => '$who is looking into it',
    'resolved' => '$who marked it sorted',
    'closed' when actor == 'tenant' => forTenant ? 'You closed it' : '$who closed it',
    'closed' => '$who closed it',
    _ => '$who wrote',
  };
}
