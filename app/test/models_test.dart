import 'package:flutter_test/flutter_test.dart';
import 'package:rental_admin/models.dart';

void main() {
  test('kes formats cents', () {
    expect(kes(1250000), 'KES 12,500');
    expect(kes(-1000000), '-KES 10,000');
    expect(kes(5050), 'KES 50.50');
  });
  test('ageing matches the functions rule', () {
    final now = DateTime.parse('2026-12-08');
    expect(const Balance(-1, -1, 0, null).ageing(now), Ageing.credit);
    expect(const Balance(0, 0, 0, null).ageing(now), Ageing.clear);
    expect(const Balance(100, 100, 0, '2026-11').ageing(now), Ageing.d31to60);
    expect(const Balance(100, 100, 0, '2026-10').ageing(now), Ageing.d60plus);
    expect(const Balance(100, 100, 0, '2026-12').ageing(now), Ageing.d1to30);
    // The bill's own due date wins over the 1st of its month.
    expect(const Balance(100, 100, 0, '2026-12', '2026-12-08').ageing(now), Ageing.current);
    expect(const Balance(100, 100, 0, '2026-12', '2026-12-07').ageing(now), Ageing.d1to30);
  });
}
