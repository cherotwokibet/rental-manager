// Pure helpers for writing to one tenant: how an SMS is counted, and the
// ready-made messages the office starts from. No Firebase here, so it is tested.

/// GSM-7: the plain alphabet phones send 160 to an SMS. Any other character
/// (an emoji, curly quotes, some accents) turns the whole message into
/// Unicode, 70 to an SMS, and Africa's Talking bills by the SMS part.
const _gsm7 = '@£\$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ !"#¤%&\'()*+,-./0123456789:;<=>?¡'
    'ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà';
const _gsm7Ext = '^{}\\[~]|€'; // these count as two

class SmsCount {
  final int chars, parts;
  final bool unicode;

  /// The characters that made it Unicode, to point them out.
  final List<String> unicodeChars;
  const SmsCount(this.chars, this.parts, this.unicode, [this.unicodeChars = const []]);

  /// Characters left before the message needs another SMS part.
  int get leftInPart {
    final per = unicode ? (parts == 1 ? 70 : 67) : (parts == 1 ? 160 : 153);
    return per * parts - chars;
  }
}

/// Same rule as the server (functions/src/domain/tenantInvoice.ts smsCount).
SmsCount smsCount(String text) {
  var units = 0;
  final odd = <String>{};
  for (final r in text.runes) {
    final ch = String.fromCharCode(r);
    if (_gsm7.contains(ch)) {
      units += 1;
    } else if (_gsm7Ext.contains(ch)) {
      units += 2;
    } else {
      odd.add(ch);
    }
  }
  if (odd.isNotEmpty) {
    final n = text.length; // UTF-16 units, as the network counts Unicode SMS
    return SmsCount(n, n <= 70 ? 1 : (n / 67).ceil(), true, odd.toList());
  }
  return SmsCount(units, units <= 160 ? 1 : (units / 153).ceil(), false);
}

/// Swaps the characters that most often turn a message Unicode by accident
/// (curly quotes, long dashes, ellipsis) for plain ones.
String plainSms(String s) => s
    .replaceAll(RegExp('[‘’‛′]'), "'")
    .replaceAll(RegExp('[“”„″]'), '"')
    .replaceAll(RegExp('[–—]'), '-')
    .replaceAll('…', '...')
    .replaceAll('\u00a0', ' ');

/// What the ready-made messages need to know about the tenant.
class TenantFacts {
  final String name, unit;
  final int balanceCents;
  final String? paybill, moveOut;
  final String account;
  const TenantFacts({
    required this.name,
    required this.unit,
    required this.balanceCents,
    this.paybill,
    this.moveOut,
    String? account,
  }) : account = account ?? unit;

  String get first {
    final f = name.split(RegExp(r'[/(,&]')).first.trim().split(RegExp(r'\s+')).first;
    return f.isEmpty ? 'Tenant' : f[0].toUpperCase() + f.substring(1).toLowerCase();
  }
}

String _kes(int cents) {
  final s = (cents.abs() ~/ 100).toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  return 'KES $s';
}

class MessageTemplate {
  final String key, label, text;
  const MessageTemplate(this.key, this.label, this.text);
}

/// The messages offered for this tenant, already filled in. Only the ones that
/// fit are offered: no rent reminder to someone who owes nothing.
List<MessageTemplate> templatesFor(TenantFacts f) {
  final pay = f.paybill == null
      ? 'quoting account ${f.account}'
      : 'via M-Pesa Paybill ${f.paybill}, account ${f.account}';
  return [
    if (f.balanceCents > 0)
      MessageTemplate('reminder', 'Rent reminder',
          'Hello ${f.first}, your balance for ${f.unit} is ${_kes(f.balanceCents)}. Please pay $pay. Thank you.'),
    if (f.balanceCents > 0)
      MessageTemplate('promise', 'Ask when they will pay',
          'Hello ${f.first}, we have not received rent for ${f.unit} (${_kes(f.balanceCents)} owed). Please reply with the date you will pay.'),
    MessageTemplate('thanks', 'Payment received',
        f.balanceCents > 0
            ? 'Hello ${f.first}, thank you for your payment. The balance for ${f.unit} is now ${_kes(f.balanceCents)}.'
            : 'Hello ${f.first}, thank you for your payment. ${f.unit} is fully paid up.'),
    MessageTemplate('visit', 'Caretaker visit',
        'Hello ${f.first}, the caretaker will come to ${f.unit} on [day] at [time] to [reason]. Please reply if that time does not suit you.'),
    if (f.moveOut != null)
      MessageTemplate('moveout', 'Move-out reminder',
          'Hello ${f.first}, a reminder that you move out of ${f.unit} on ${f.moveOut}. Please book the final meter reading and key handover with the caretaker.'),
  ];
}

/// The bits of a template still to fill in, such as "[day]".
List<String> blanksIn(String text) => RegExp(r'\[[a-z ]+\]').allMatches(text).map((m) => m[0]!).toList();

/// "0712 345 678" for a stored "254712345678".
String localPhone(String p) {
  final d = p.startsWith('254') ? '0${p.substring(3)}' : p;
  return d.length == 10 ? '${d.substring(0, 4)} ${d.substring(4, 7)} ${d.substring(7)}' : d;
}

/// A WhatsApp chat with the tenant, the message already typed in (sent from the
/// office phone; the rental manager does not see whether it was sent).
Uri whatsAppLink(String phone, String text) {
  final n = phone.startsWith('0') ? '254${phone.substring(1)}' : phone.replaceAll('+', '');
  return Uri.parse('https://wa.me/$n${text.trim().isEmpty ? '' : '?text=${Uri.encodeComponent(text)}'}');
}
