import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/complaint_text.dart';

void main() {
  test('categories match the server, and bills and staff are office-only', () {
    expect(complaintCategories.keys, [
      'noise',
      'neighbour',
      'security',
      'cleanliness',
      'services',
      'common_areas',
      'billing',
      'staff',
      'other',
    ]);
    expect(officeOnlyCategories, {'billing', 'staff'});
    expect(complaintCategoryLabel('nope'), 'Complaint');
  });

  test('status words differ for the tenant and the office', () {
    expect(complaintStatusLabel('open', forTenant: true), 'Sent');
    expect(complaintStatusLabel('open', forTenant: false), 'New');
    expect(complaintStatusLabel('resolved', forTenant: true), 'Sorted? Tell us');
  });

  test('history lines say who did what', () {
    expect(complaintEventLine({'actor': 'tenant', 'status': 'open', 'text': null}, forTenant: true), 'You sent the complaint');
    expect(complaintEventLine({'actor': 'office', 'status': 'in_review'}, forTenant: true), 'The office is looking into it');
    expect(
      complaintEventLine({'actor': 'tenant', 'status': 'closed', 'action': 'confirm', 'name': 'Jane'}, forTenant: false),
      'Jane said it is sorted',
    );
    expect(
      complaintEventLine({'actor': 'tenant', 'status': 'open', 'action': 'reopen'}, forTenant: true),
      'You said it is not sorted',
    );
    expect(complaintEventLine({'actor': 'caretaker', 'status': 'resolved'}, forTenant: true), 'The caretaker marked it sorted');
  });
}
