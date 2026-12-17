import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/message_text.dart';

void main() {
  test('SMS count: plain 160 then 153, Unicode 70 then 67', () {
    expect(smsCount('x' * 160).parts, 1);
    expect(smsCount('x' * 161).parts, 2);
    expect(smsCount('a € b').chars, 6);
    final u = smsCount('Thank you 🙏');
    expect(u.unicode, isTrue);
    expect(u.chars, 12);
    expect(u.unicodeChars, ['🙏']);
    expect(smsCount("It’s ${'x' * 70}").parts, 2);
    expect(smsCount('Hello').leftInPart, 155);
  });

  test('plain quotes and dashes keep it a normal SMS', () {
    final s = plainSms('It’s due — “today”…');
    expect(s, 'It\'s due - "today"...');
    expect(smsCount(s).unicode, isFalse);
  });

  test('templates fit the tenant and are filled in', () {
    const owing = TenantFacts(name: 'CHEBET STORES (demo)', unit: 'KS-6', balanceCents: 1000000, paybill: '600100');
    final t = templatesFor(owing);
    expect(t.map((m) => m.key), ['reminder', 'promise', 'thanks', 'visit']);
    expect(t.first.text, 'Hello Chebet, your balance for KS-6 is KES 10,000. Please pay via M-Pesa Paybill 600100, account KS-6. Thank you.');
    expect(t.every((m) => !smsCount(m.text).unicode), isTrue);

    const paid = TenantFacts(name: 'Grace', unit: 'A1', balanceCents: 0, moveOut: '31 Dec');
    final p = templatesFor(paid);
    expect(p.map((m) => m.key), ['thanks', 'visit', 'moveout']);
    expect(p.first.text, contains('fully paid up'));
    expect(blanksIn(p[1].text), ['[day]', '[time]', '[reason]']);
  });

  test('phone formats and WhatsApp link', () {
    expect(localPhone('254712345678'), '0712 345 678');
    expect(whatsAppLink('254712345678', 'Hi & bye').toString(), 'https://wa.me/254712345678?text=Hi%20%26%20bye');
    expect(whatsAppLink('0712345678', '').toString(), 'https://wa.me/254712345678');
  });
}
