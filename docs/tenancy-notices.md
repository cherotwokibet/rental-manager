# Agreements and tenancy notices: what the law asks and how the app follows it

Researched 18 December 2026. Not legal advice: an advocate should review the notice
wording and the tenancy agreement template before wider rollout.

## Which law applies (functions/src/domain/tenancyNotice.ts `regimeFor`)

| Tenancy | Law | What the app allows |
|---|---|---|
| Residential, rent above KES 2,500 a month | Land Act 2012, Part VII (leases) | Notice to remedy, then notice to vacate |
| Dwelling at KES 2,500 a month or less | Rent Restriction Act (Cap 296) | Demand to remedy only; only the Rent Restriction Tribunal can order the tenant out |
| Shop, hotel or catering premises, no written lease or one of 5 years or less | Landlord and Tenant (Shops, Hotels and Catering Establishments) Act (Cap 301) | Demand to remedy only; termination needs the prescribed Form A (at least 2 months, tenant may refer to the Business Premises Rent Tribunal), prepared by an advocate |

The Landlord and Tenant Bill (2021) that would replace these Acts was still not law in 2026.

## The two steps (Land Act)

1. **Notice to remedy** (s.75): names the breach, gives at least **30 days** to put it right and,
   for a breach other than unpaid rent, asks for reasonable compensation. It tells the tenant they
   may apply to court for relief (s.76).
2. **Notice to vacate**: only after an open notice to remedy has run out. A monthly tenancy ends on
   at least **one full rent period's** notice (s.57(4)); the app requires the last day of a month at
   least one full month after the notice.
3. A tenant who stays is removed only by **court order** (s.73: re-entry without court only where
   nobody is in occupation). Self-help (locking out, cutting water or power, removing belongings)
   is unlawful; every notice and the caretaker SMS say so.

## Delivery

SMS, email with PDF and the tenant app, plus the office records delivery **by hand** (signed slip
on the PDF) or **registered post** (receipt number). Courts look for personal or postal service;
an SMS or WhatsApp alone is weak proof. The landlord's instruction (how and when) is recorded on
every notice, and the landlord gets a copy by email.

## Who sees agreements

- Tenancy agreement: the tenant, in their app.
- House rules: every tenant of the building.
- Landlord's management agreement and caretaker's agreement: office only, unless the office shares
  them with the building's tenants (they may show commission, pay or ID numbers; Data Protection
  Act 2019). Tenants always see the landlord's name, the agency and the caretaker's phone.

## Sources

- Land Act 2012 (Cap 280): kenyalaw.org/akn/ke/act/2012/6; sections 57, 65, 73, 75, 76
- Landlord and Tenant (Shops, Hotels and Catering Establishments) Act, Cap 301: sections 2, 4, 6, 7, 10
- Rent Restriction Act, Cap 296 (standard rent threshold KES 2,500)
- Practitioner guides on eviction process in Kenya (2025-2026)
