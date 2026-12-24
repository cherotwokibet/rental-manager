import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/advertise.dart';
import 'package:rental_admin/models.dart';
import 'package:rental_admin/ui/theme.dart';
import 'package:rental_admin/vacancies_view.dart';

// The form only asks the agency for its id.
// ignore: subtype_of_sealed_class
class _Agency extends Fake implements DocumentReference<Object?> {
  @override
  String get id => 'demo';
}

const areas = [
  (slug: 'kilimani', name: 'Kilimani', county: 'Nairobi'),
  (slug: 'kahawa', name: 'Kahawa', county: 'Kiambu'),
  (slug: 'kahawa-west', name: 'Kahawa West', county: 'Nairobi'),
];

Map<String, dynamic> listing({bool live = true, String status = 'live', bool editPending = false, String? reason, String? problem, String? photoProblem, Map? due, String? why}) => {
      'provider': 'realtor-platform',
      'live': live,
      'problem': problem,
      'photoProblem': photoProblem,
      'takeDownDue': due,
      'withdrawnReason': why,
      'app': {'status': status, 'url': 'https://homes.example/listing/x', 'editPending': editPending, 'reason': reason},
    };

Vacancy unit({bool advertised = false, AdvertState? advert}) => Vacancy(
    unit: Unit(code: 'KS-1', propertyId: 'p', propertyName: 'Kahawa Court', baseRentCents: 2500000), vacantSince: '2026-12-01', advertised: advertised, advert: advert);

Future<void> pump(WidgetTester t, Widget child, {Size size = const Size(1400, 1600)}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(theme: buildBrandTheme(), home: Scaffold(body: child)));
  await t.pumpAndSettle();
}

Widget form({Vacancy? vacancy, bool autoPublish = true, Map<String, dynamic> initial = const {}}) => AdvertiseDialog(
      agency: _Agency(),
      vacancy: vacancy ?? unit(),
      app: ListingApp(agencyName: 'Demo Homes', autoPublish: autoPublish, areas: areas),
      initial: {'type': 'apartment', 'beds': 2, 'baths': 1, 'photos': const [], 'location': 'Kahawa West, Nairobi', ...initial},
    );

void main() {
  test('what the pill says about an advert', () {
    String? label(Map<String, dynamic> l) => AdvertState.fromListing(l)!.note?.$1;
    expect(label(listing()), null);
    expect(label(listing(status: 'pending')), 'Waiting for approval');
    expect(label(listing(editPending: true)), 'Change waiting');
    expect(label(listing(photoProblem: 'too small')), 'Photo missing');
    expect(label(listing(problem: 'No answer.')), 'Change not sent');
    expect(label(listing(due: {'problem': 'No answer.'}, problem: 'x')), 'Still showing');
    expect(label(listing(live: false, status: 'draft', why: 'sent back on Realtor Platform', reason: 'Blurry photos')), 'Sent back');
    // Taken down by us is not "sent back".
    expect(label(listing(live: false, status: 'draft', why: 'by admin')), null);
    // The demo's pretend listing app has none of this.
    expect(AdvertState.fromListing({'provider': 'mock', 'live': true}), null);
  });

  test('the area is guessed from the address, the longest name first', () {
    expect(guessArea('Off Kamiti Rd, Kahawa West', areas), 'kahawa-west');
    expect(guessArea('Kilimani', areas), 'kilimani');
    expect(guessArea('Kilimanjaro Road', areas), null);
    expect(guessArea(null, areas), null);
  });

  test('photo types come from the bytes', () {
    Uint8List b(List<int> x) => Uint8List.fromList([...x, ...List.filled(12, 0)]);
    expect(photoType(b([0xFF, 0xD8, 0xFF])), 'image/jpeg');
    expect(photoType(b([0x89, 0x50, 0x4E, 0x47])), 'image/png');
    expect(photoType(b('%PDF-1.7'.codeUnits)), null);
    expect(photoType(Uint8List(3)), null);
  });

  testWidgets('no Advertise button without a listing app; the pill opens the advert when connected', (t) async {
    await pump(t, VacanciesView(vacancies: [unit()], actions: const VacancyActions(canAdvertise: false)));
    expect(find.text('Advertise'), findsNothing);
    expect(find.text('Let unit'), findsOneWidget);

    var opened = 0;
    await pump(
        t,
        VacanciesView(
            vacancies: [unit(advertised: true, advert: AdvertState.fromListing(listing(status: 'pending')))], actions: VacancyActions(editAdvert: (_) async => opened++)));
    expect(find.text('Waiting for approval'), findsOneWidget);
    await t.tap(find.byKey(const Key('advert-KS-1')));
    await t.pump();
    expect(opened, 1);
  });

  testWidgets('the form opens filled in, and asks only what fits the kind of home', (t) async {
    await pump(t, form());
    expect(find.text('Put it live'), findsOneWidget);
    expect(find.text('Kahawa West'), findsWidgets);
    expect(find.text('Bedrooms'), findsOneWidget);
    await t.tap(find.byKey(const Key('advert-type')));
    await t.pumpAndSettle();
    await t.tap(find.text('Bedsitter').last);
    await t.pumpAndSettle();
    expect(find.text('Bedrooms'), findsNothing);
    expect(find.text('Bathrooms'), findsOneWidget);
    await t.tap(find.byKey(const Key('advert-type')));
    await t.pumpAndSettle();
    await t.tap(find.text('Shop or office').last);
    await t.pumpAndSettle();
    expect(find.text('Bathrooms'), findsNothing);
    expect(find.byKey(const Key('advert-use')), findsOneWidget);
  });

  testWidgets('an area typed but not on the list is not sent', (t) async {
    await pump(t, form());
    await t.enterText(find.descendant(of: find.byKey(const Key('advert-area')), matching: find.byType(TextField)), 'Somewhere');
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('advert-send')));
    await t.pumpAndSettle();
    expect(find.text('Choose the area the building is in, from the list.'), findsOneWidget);
  });

  testWidgets('approval and a sent-back reason are said on the form, on a phone too', (t) async {
    final back = AdvertState.fromListing(listing(live: false, status: 'draft', why: 'sent back on Realtor Platform', reason: 'Blurry photos'));
    await pump(t, form(vacancy: unit(advert: back), autoPublish: false), size: const Size(390, 844));
    expect(find.text('Sent back on Realtor Platform: Blurry photos'), findsOneWidget);
    expect(find.text('Send for approval'), findsOneWidget);
    expect(t.takeException(), null);
  });
}
