// Advertising vacant units on the agency's Realtor Platform: connecting it with the
// code its owner makes there, and the advert form for one unit.
// Server side: functions/src/listingApp.ts (callables connectListingApp,
// disconnectListingApp, getUnitAdvert, publishUnitListing).
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'models.dart' show kes;
import 'statements.dart' show functions;
import 'ui/format.dart' show friendlyDay;
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'vacancies_view.dart' show Vacancy;

/// The connection as the agency's own record shows it. The key itself is never here.
class ListingApp {
  const ListingApp({required this.agencyName, required this.autoPublish, this.areas = const [], this.connectedAt, this.problem});
  static ListingApp? from(Map<String, dynamic>? agency) {
    final l = agency?['listingApp'] as Map?;
    if (l == null) return null;
    return ListingApp(
      agencyName: l['agencyName'] as String? ?? '',
      autoPublish: l['autoPublish'] == true,
      areas: [for (final a in l['areas'] as List? ?? const []) (slug: a['slug'] as String, name: a['name'] as String, county: a['county'] as String? ?? '')],
      connectedAt: l['connectedAt'] as String?,
      problem: l['problem'] as String?,
    );
  }

  final String agencyName;

  /// Off: a manager there approves each new advert and each change.
  final bool autoPublish;
  final List<({String slug, String name, String county})> areas;
  final String? connectedAt, problem;
}

/// The words for a failed call: the server's own when it gave some.
String _why(Object e) => e is FirebaseFunctionsException && e.code != 'internal' && e.message != null
    ? e.message!.replaceFirst(RegExp(r'\s*\[\d+\]$'), '')
    : 'Something went wrong. Check your connection and try again.';

// ---------------------------------------------------------------- connecting

/// Beside the page title: "Connect Realtor Platform", or the connection once there is one.
class ListingAppButton extends StatelessWidget {
  const ListingAppButton({super.key, required this.agency, required this.app});
  final DocumentReference agency;
  final ListingApp? app;

  @override
  Widget build(BuildContext context) {
    final a = app;
    if (a != null) {
      return OutlinedButton.icon(
        key: const Key('listing-app'),
        icon: Icon(a.problem == null ? Icons.link : Icons.link_off, size: 18, color: a.problem == null ? context.brand.success : context.brand.danger),
        label: const Text('Realtor Platform'),
        onPressed: () => showDialog(context: context, builder: (_) => ListingAppDialog(agency: agency, app: a)),
      );
    }
    return OutlinedButton.icon(
      key: const Key('connect-listing-app'),
      icon: const Icon(Icons.add_link, size: 18),
      label: const Text('Connect Realtor Platform'),
      onPressed: () async {
        // A demo pass shares its server with other visitors' agencies: it keeps the pretend listing app.
        final claims = (await FirebaseAuth.instance.currentUser?.getIdTokenResult())?.claims ?? const <String, dynamic>{};
        if (!context.mounted) return;
        if (claims['demoUntil'] is num) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Connecting is off in this demo. With your own system, vacant units show on your Realtor Platform.')));
          return;
        }
        showDialog(context: context, builder: (_) => ConnectListingAppDialog(agency: agency));
      },
    );
  }
}

/// Paste the code from Realtor Platform.
class ConnectListingAppDialog extends StatefulWidget {
  const ConnectListingAppDialog({super.key, required this.agency});
  final DocumentReference agency;
  @override
  State<ConnectListingAppDialog> createState() => _ConnectListingAppDialogState();
}

class _ConnectListingAppDialogState extends State<ConnectListingAppDialog> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await functions.httpsCallable('connectListingApp').call({'agencyId': widget.agency.id, 'code': _code.text.trim()});
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      Navigator.pop(context);
      messenger.showSnackBar(SnackBar(content: Text('Connected to Realtor Platform for ${(r.data as Map)['agencyName']}. Press Advertise on a vacant unit.')));
    } catch (e) {
      if (mounted) setState(() => _error = _why(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    Widget step(String n, String text) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            CircleAvatar(radius: 11, backgroundColor: context.brand.primarySoft, child: Text(n, style: t.labelSmall?.copyWith(fontWeight: FontWeight.w800))),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: t.bodyMedium)),
          ]),
        );
    return AppDialog(
      title: const Text('Connect Realtor Platform'),
      scrollable: true,
      content: SizedBox(
        width: 460,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Vacant units you advertise here show on your property website. They come down by themselves when the unit is let.',
              style: t.bodyMedium?.copyWith(color: context.brand.textMuted)),
          const SizedBox(height: 14),
          step('1', 'In Realtor Platform, sign in as the owner. Open Users, then Rental system.'),
          step('2', 'Connect Rental Manager there and copy the code.'),
          step('3', 'Paste the code here.'),
          const SizedBox(height: 4),
          TextField(
            key: const Key('connect-code'),
            controller: _code,
            autocorrect: false,
            enableSuggestions: false,
            minLines: 2,
            maxLines: 4,
            onChanged: (_) => setState(() => _error = null),
            decoration: InputDecoration(
                labelText: 'Connection code', hintText: 'rpc1.…', helperText: 'Treat it like a password.', errorText: _error, errorMaxLines: 4),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
            key: const Key('connect-save'),
            onPressed: _busy || _code.text.trim().isEmpty ? null : _connect,
            child: Text(_busy ? 'Connecting…' : 'Connect')),
      ],
    );
  }
}

/// The connection as it stands, a new code, and disconnecting.
class ListingAppDialog extends StatefulWidget {
  const ListingAppDialog({super.key, required this.agency, required this.app});
  final DocumentReference agency;
  final ListingApp app;
  @override
  State<ListingAppDialog> createState() => _ListingAppDialogState();
}

class _ListingAppDialogState extends State<ListingAppDialog> {
  bool _sure = false, _busy = false;
  String? _error;

  Future<void> _disconnect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = (await functions
              .httpsCallable('disconnectListingApp', options: HttpsCallableOptions(timeout: const Duration(minutes: 9)))
              .call({'agencyId': widget.agency.id}))
          .data as Map;
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      Navigator.pop(context);
      final down = (r['takenDown'] as num).toInt(), left = (r['left'] as num).toInt();
      messenger.showSnackBar(SnackBar(
          content: Text([
        'Realtor Platform is disconnected.',
        if (down > 0) '$down ${down == 1 ? 'advert was' : 'adverts were'} taken down.',
        if (left > 0) '$left could not be taken down from here: close ${left == 1 ? 'it' : 'them'} in Realtor Platform.',
      ].join(' '))));
    } catch (e) {
      if (mounted) setState(() => _error = _why(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final a = widget.app;
    return AppDialog(
      title: const Text('Realtor Platform'),
      scrollable: true,
      content: SizedBox(
        width: 440,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(a.agencyName, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          if (a.connectedAt != null) Text('Connected ${friendlyDay(a.connectedAt!.substring(0, 10))}', style: t.bodySmall),
          const SizedBox(height: 12),
          Text(a.autoPublish ? 'Adverts go live at once.' : 'A manager there approves each new advert and each change before it shows.', style: t.bodyMedium),
          const SizedBox(height: 6),
          Text('Only the unit, its rent, charges, place, text and photos are sent. Tenants\' names and balances never leave this system.', style: t.bodyMedium),
          if (a.problem != null)
            Padding(padding: const EdgeInsets.only(top: 12), child: Text(a.problem!, style: t.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.error))),
          if (_sure)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text('Every advert from here comes down from Realtor Platform. The units stay as they are.', style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
            ),
          if (_error != null)
            Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: t.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.error))),
        ]),
      ),
      actions: [
        TextButton(
          key: const Key('listing-app-new-code'),
          onPressed: _busy
              ? null
              : () {
                  final nav = Navigator.of(context);
                  nav.pop();
                  showDialog(context: nav.context, builder: (_) => ConnectListingAppDialog(agency: widget.agency));
                },
          child: const Text('Paste a new code'),
        ),
        _sure
            ? FilledButton(
                key: const Key('disconnect-sure'), onPressed: _busy ? null : _disconnect, child: Text(_busy ? 'Taking adverts down…' : 'Disconnect and take down'))
            : OutlinedButton(key: const Key('disconnect'), onPressed: () => setState(() => _sure = true), child: const Text('Disconnect')),
      ],
    );
  }
}

/// Above the vacancies while the connection does not work.
class ListingAppProblem extends StatelessWidget {
  const ListingAppProblem({super.key, required this.agency, required this.app, required this.isAdmin});
  final DocumentReference agency;
  final ListingApp app;
  final bool isAdmin;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Panel(
          color: const Color(0xFFFFFAEE),
          child: Row(children: [
            Icon(Icons.link_off, color: context.brand.danger),
            const SizedBox(width: 12),
            Expanded(child: Text('${app.problem} Until then, changes and take-downs do not reach Realtor Platform.')),
            if (isAdmin)
              TextButton(
                  onPressed: () => showDialog(context: context, builder: (_) => ConnectListingAppDialog(agency: agency)), child: const Text('Connect again')),
          ]),
        ),
      );
}

// ---------------------------------------------------------------- one unit's advert

/// Same list as functions/src/domain/advert.ts.
const homeTypes = <String, String>{
  'bedsitter': 'Bedsitter',
  'single-room': 'Single room',
  'studio': 'Studio',
  'apartment': 'Apartment',
  'maisonette': 'Maisonette',
  'townhouse': 'Townhouse',
  'bungalow': 'Bungalow',
  'villa': 'Villa',
  'mansion': 'Mansion',
  'penthouse': 'Penthouse',
  'hostel': 'Hostel',
  'commercial': 'Shop or office',
};
const commercialUses = <String, String>{
  'shop': 'Shop',
  'office': 'Office',
  'warehouse': 'Warehouse',
  'showroom': 'Showroom',
  'industrial': 'Industrial space',
  'building': 'Whole building',
  'other': 'Other',
};
const _oneRoom = {'bedsitter', 'single-room', 'studio'};
const maxAdvertPhotos = 12;

/// Realtor Platform turns away photos whose longer side is under this many pixels.
const minPhotoEdge = 1024;

/// The file type from its first bytes: a phone may call any picture "image.jpg".
String? photoType(Uint8List b) {
  if (b.length < 12) return null;
  if (b[0] == 0xFF && b[1] == 0xD8) return 'image/jpeg';
  if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return 'image/png';
  if (String.fromCharCodes(b.sublist(0, 4)) == 'RIFF' && String.fromCharCodes(b.sublist(8, 12)) == 'WEBP') return 'image/webp';
  return null;
}

/// The area whose name is in the building's address, longest name first ("Kilimani, Nairobi"), or null.
String? guessArea(String? location, List<({String slug, String name, String county})> areas) {
  final at = ' ${(location ?? '').toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ')} ';
  final hits = [for (final a in areas) if (at.contains(' ${a.name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim()} ')) a]
    ..sort((a, b) => b.name.length.compareTo(a.name.length));
  return hits.isEmpty ? null : hits.first.slug;
}

class _Photo {
  _Photo.saved(String this.path) : bytes = null;
  _Photo.picked(Uint8List this.bytes);

  /// Where it is stored; null until it has been uploaded.
  String? path;
  final Uint8List? bytes;
  late final Future<String>? url = bytes == null ? FirebaseStorage.instance.ref(path!).getDownloadURL() : null;
}

/// What goes on Realtor Platform for one unit. It opens with what was chosen last time.
class AdvertiseDialog extends StatefulWidget {
  const AdvertiseDialog({super.key, required this.agency, required this.vacancy, required this.app, this.initial});
  final DocumentReference agency;
  final Vacancy vacancy;
  final ListingApp app;

  /// The form's contents, for tests; otherwise read from the server.
  final Map<String, dynamic>? initial;
  @override
  State<AdvertiseDialog> createState() => _AdvertiseDialogState();
}

class _AdvertiseDialogState extends State<AdvertiseDialog> {
  final _text = TextEditingController(), _pin = TextEditingController(), _areaText = TextEditingController();
  final _photos = <_Photo>[];
  String _type = 'apartment', _use = 'shop';
  int _beds = 1, _baths = 1;
  String? _area, _error;
  bool _loaded = false, _busy = false;
  String _doing = '';

  String get unitId => widget.vacancy.code;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _text.dispose();
    _pin.dispose();
    _areaText.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final f = widget.initial ??
          Map<String, dynamic>.from((await functions.httpsCallable('getUnitAdvert').call({'agencyId': widget.agency.id, 'unitId': unitId})).data as Map);
      if (!mounted) return;
      setState(() {
        _type = homeTypes.containsKey(f['type']) ? f['type'] as String : 'apartment';
        _use = commercialUses.containsKey(f['commercialUse']) ? f['commercialUse'] as String : 'shop';
        _beds = (f['beds'] as num? ?? 1).toInt();
        _baths = (f['baths'] as num? ?? 1).toInt();
        _text.text = f['description'] as String? ?? '';
        _pin.text = f['pin'] as String? ?? '';
        _area = f['area'] as String? ?? guessArea(f['location'] as String?, widget.app.areas);
        _photos.addAll([for (final p in f['photos'] as List? ?? const []) _Photo.saved(p as String)]);
        _loaded = true;
      });
    } catch (e) {
      if (mounted) setState(() => _error = _why(e));
    }
  }

  Future<void> _pick() async {
    final room = maxAdvertPhotos - _photos.length;
    final files = await ImagePicker().pickMultiImage(maxWidth: 2048, maxHeight: 2048, imageQuality: 85);
    if (files.isEmpty) return;
    var small = 0, other = 0;
    final add = <_Photo>[];
    for (final f in files.take(room)) {
      final bytes = await f.readAsBytes();
      if (photoType(bytes) == null) {
        other++;
        continue;
      }
      final img = await decodeImageFromList(bytes);
      final edge = img.width > img.height ? img.width : img.height;
      img.dispose();
      edge < minPhotoEdge ? small++ : add.add(_Photo.picked(bytes));
    }
    if (!mounted) return;
    setState(() {
      _photos.addAll(add);
      _error = [
        if (small > 0) '$small ${small == 1 ? 'photo is' : 'photos are'} too small to show well. Use the original, not one sent over WhatsApp.',
        if (other > 0) '$other ${other == 1 ? 'file is' : 'files are'} not a JPG, PNG or WebP photo.',
        if (files.length > room) 'An advert holds $maxAdvertPhotos photos.',
      ].join(' ');
      if (_error!.isEmpty) _error = null;
    });
  }

  /// The box can be typed in without picking from the list, so what it says decides, not the last pick.
  String? _areaNow() {
    final said = _areaText.text.trim().toLowerCase();
    final hits = widget.app.areas.where((a) => a.name.toLowerCase() == said);
    return hits.any((a) => a.slug == _area) ? _area : hits.firstOrNull?.slug;
  }

  Future<void> _send() async {
    final area = _areaNow();
    if (area == null) {
      setState(() => _error = 'Choose the area the building is in, from the list.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      for (final (i, p) in _photos.indexed) {
        if (p.path != null) continue;
        setState(() => _doing = 'Uploading photo ${i + 1} of ${_photos.length}…');
        final type = photoType(p.bytes!)!;
        final path = 'unitPhotos/${widget.agency.id}/$unitId/${DateTime.now().millisecondsSinceEpoch}-$i.${type.substring(6).replaceFirst('jpeg', 'jpg')}';
        await FirebaseStorage.instance.ref(path).putData(p.bytes!, SettableMetadata(contentType: type));
        p.path = path; // kept, so trying again does not upload it twice
      }
      if (!mounted) return;
      setState(() => _doing = 'Sending to Realtor Platform…');
      final r = (await functions.httpsCallable('publishUnitListing', options: HttpsCallableOptions(timeout: const Duration(minutes: 5))).call({
        'agencyId': widget.agency.id,
        'unitId': unitId,
        'advert': {
          'type': _type,
          if (_type == 'commercial') 'commercialUse': _use,
          'beds': _beds,
          'baths': _baths,
          'area': area,
          'pin': _pin.text.trim(),
          'description': _text.text.trim(),
          'photos': [for (final p in _photos) p.path],
        },
      }))
          .data as Map;
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      Navigator.pop(context);
      final app = r['app'] as Map?;
      messenger.showSnackBar(SnackBar(
          content: Text([
        switch (app) {
          {'status': 'pending'} => '$unitId is sent. It shows once a manager on Realtor Platform approves it.',
          {'editPending': true} => 'The change is sent. It shows once a manager on Realtor Platform approves it.',
          _ => '$unitId is live on Realtor Platform.',
        },
        if (r['photoProblem'] != null) 'A photo was not added: ${r['photoProblem']}',
      ].join(' '))));
    } catch (e) {
      if (mounted) setState(() => _error = _why(e));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _doing = '';
        });
      }
    }
  }

  Widget _thumb(int i) {
    final p = _photos[i];
    const size = 84.0;
    Widget dot(IconData icon, String tip, VoidCallback onTap) => Tooltip(
          message: tip,
          child: InkWell(
            onTap: _busy ? null : onTap,
            child: Padding(
                padding: const EdgeInsets.all(3), child: CircleAvatar(radius: 12, backgroundColor: Colors.black54, child: Icon(icon, size: 15, color: Colors.white))),
          ),
        );
    return SizedBox.square(
      dimension: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Stack(fit: StackFit.expand, children: [
          if (p.bytes != null)
            Image.memory(p.bytes!, fit: BoxFit.cover, cacheWidth: 240)
          else
            FutureBuilder<String>(
              future: p.url,
              builder: (c, s) => s.hasData ? Image.network(s.data!, fit: BoxFit.cover) : ColoredBox(color: c.brand.surfaceAlt, child: Icon(Icons.photo_outlined, color: c.brand.textMuted)),
            ),
          Positioned(right: 0, top: 0, child: dot(Icons.close, 'Remove', () => setState(() => _photos.removeAt(i)))),
          if (i == 0)
            Positioned(
                left: 0, right: 0, bottom: 0, child: Container(color: Colors.black54, alignment: Alignment.center, child: const Text('Main photo', style: TextStyle(color: Colors.white, fontSize: 11))))
          else
            Positioned(left: 0, top: 0, child: dot(Icons.star_outline, 'Make it the main photo', () => setState(() => _photos.insert(0, _photos.removeAt(i))))),
        ]),
      ),
    );
  }

  Widget _count(String label, int value, ValueChanged<int> set, {int min = 0}) => DropdownButtonFormField<int>(
        key: Key('advert-$label'),
        initialValue: value,
        decoration: InputDecoration(labelText: label),
        items: [for (var n = min; n <= (value > 8 ? value : 8); n++) DropdownMenuItem(value: n, child: Text('$n'))],
        onChanged: _busy ? null : (v) => setState(() => set(v!)),
      );

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final b = context.brand;
    final v = widget.vacancy;
    final note = v.advert?.note;
    const gap = SizedBox(height: 14);
    final error = _error == null
        ? null
        : Padding(padding: const EdgeInsets.only(top: 10), child: Text(_error!, key: const Key('advert-error'), style: t.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.error)));
    return AppDialog(
      title: Text(v.advertised ? 'Advert for $unitId' : 'Advertise $unitId'),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: !_loaded
            ? Column(mainAxisSize: MainAxisSize.min, children: [
                if (error == null) const LinearProgressIndicator() else ...[error, TextButton(onPressed: _load, child: const Text('Try again'))],
              ])
            : Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (note != null)
                  Container(
                    key: const Key('advert-note'),
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: (note.$2 ? b.warning : b.info).withValues(alpha: 0.10), borderRadius: BorderRadius.circular(10)),
                    child: Text(note.$3, style: t.bodyMedium),
                  ),
                Text('${v.unit.propertyName} · ${kes(v.unit.baseRentCents)} a month', style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                Text('The rent, deposit and monthly charges come from the unit, and follow it when they change.', style: t.bodySmall),
                gap,
                Text('Photos', style: t.titleSmall),
                const SizedBox(height: 6),
                Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  for (var i = 0; i < _photos.length; i++) _thumb(i),
                  if (_photos.length < maxAdvertPhotos)
                    OutlinedButton.icon(
                        key: const Key('advert-photos'), onPressed: _busy ? null : _pick, icon: const Icon(Icons.add_photo_alternate_outlined, size: 18), label: const Text('Add photos')),
                ]),
                const SizedBox(height: 4),
                Text(_photos.isEmpty ? 'Adverts with photos get far more calls. Leave out faces and number plates.' : '${_photos.length} of $maxAdvertPhotos. Leave out faces and number plates.',
                    style: t.bodySmall),
                gap,
                FieldRow(children: [
                  DropdownButtonFormField<String>(
                    key: const Key('advert-type'),
                    initialValue: _type,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Kind of home'),
                    items: [for (final e in homeTypes.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                    onChanged: _busy ? null : (x) => setState(() => _type = x!),
                  ),
                  if (_type == 'commercial')
                    DropdownButtonFormField<String>(
                      key: const Key('advert-use'),
                      initialValue: _use,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Use'),
                      items: [for (final e in commercialUses.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
                      onChanged: _busy ? null : (x) => setState(() => _use = x!),
                    )
                  else ...[
                    if (!_oneRoom.contains(_type)) _count('Bedrooms', _beds, (n) => _beds = n),
                    _count('Bathrooms', _baths, (n) => _baths = n),
                  ],
                ]),
                gap,
                LayoutBuilder(
                  builder: (context, box) => DropdownMenu<String>(
                    key: const Key('advert-area'),
                    controller: _areaText,
                    width: box.maxWidth,
                    menuHeight: 280,
                    enabled: !_busy,
                    enableFilter: true,
                    requestFocusOnTap: true,
                    initialSelection: _area,
                    label: const Text('Area'),
                    hintText: 'Type to search, e.g. Kilimani',
                    helperText: 'Kept for every unit in ${v.unit.propertyName}.',
                    dropdownMenuEntries: [
                      for (final a in widget.app.areas) DropdownMenuEntry(value: a.slug, label: a.name, trailingIcon: a.county.isEmpty ? null : Text(a.county, style: t.bodySmall)),
                    ],
                    onSelected: (s) => setState(() {
                      _area = s;
                      _error = null;
                    }),
                  ),
                ),
                gap,
                TextField(
                  key: const Key('advert-pin'),
                  controller: _pin,
                  enabled: !_busy,
                  decoration: const InputDecoration(
                      labelText: 'Map pin (optional)',
                      hintText: '-1.2921, 36.7856',
                      helperText: 'In Google Maps, press and hold the building, then copy the numbers.',
                      helperMaxLines: 2),
                ),
                gap,
                TextField(
                  key: const Key('advert-text'),
                  controller: _text,
                  enabled: !_busy,
                  minLines: 3,
                  maxLines: 8,
                  maxLength: 2800,
                  decoration: const InputDecoration(
                      labelText: 'Description (optional)', hintText: 'e.g. Borehole water, tiled floors, parking, 5 minutes from the stage.', alignLabelWithHint: true),
                ),
                Text('Do not write a tenant\'s name or number here: everyone can read it.', style: t.bodySmall),
                ?error,
              ]),
      ),
      actions: [
        if (_busy && _doing.isNotEmpty) Text(_doing, style: t.bodySmall),
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
            key: const Key('advert-send'),
            onPressed: _busy || !_loaded ? null : _send,
            child: Text(v.advertised ? 'Send the change' : (widget.app.autoPublish ? 'Put it live' : 'Send for approval'))),
      ],
    );
  }
}
