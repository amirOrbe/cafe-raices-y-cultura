# Product

<!-- impeccable:product-schema 1 -->

## Platform

web

## Users
Café Raíces y Cultura (CRC) is a café in Mexico that doubles as its own POS. Staff use it daily: waiters and baristas take orders on a phone, standing, often one-handed and in a hurry; the owner (Ricardo Valerio) administers from the admin panel.

The **La Vera Film House** section serves four audiences, all confirmed:
- **CRC waiters/baristas** (phone): receive film rolls from customers, label the bag, hand finished bags back and collect payment.
- **Miguel Vera**, owner of La Vera Film House, an independent film lab and CRC collaborator — on his **phone** in the street (home pickups, status changes) and on a **computer** at the lab (board, and later photo uploads).
- **Ricardo** (admin), who checks statuses and money now and then.
- **End customers** (public tracking page, phone): people who left film at the café and want to know where it is.

## Product Purpose
Track every bag of film from the moment a customer leaves it at CRC until they pick it up, without losing one and without anyone asking "where is it?". Phase 1 covers reception with a unique bag code, status chain (recibido → recogido → en proceso → fotos listas → devuelto → entregado), chain-of-custody log, payment at delivery, and a public tracking page. Later phases: status emails, photo galleries with expiring links, online requests, commission and settlement reports.

## Positioning
A lab and a café sharing one counter: the customer leaves film while having coffee, Miguel collects it, and it comes back to the same counter. The app is the shared memory of that handoff.

## Operating Context
- The customer pays **CRC**, at pickup in the café. CRC owes the lab its share; the CRC cut is **undecided** (leave configurable, do not invent a number).
- Film is also sold at the CRC stand (also in the menu as retail) with a commission for CRC; settlement reporting is a later phase.
- Prices (revelado $100, escaneo $100, revelado + digitalizado $180, impresión fina a cotizar, remjet +$30, express +$50, ultraexpress +$100) are editable catalog data, snapshotted per order.
- Today photos travel by a 7-day WeTransfer link; the plan is app-hosted galleries with a 15-day unique link per customer.
- Paper bags carry the order code; codes are read by humans, so no look-alike characters.
- UI text is in Spanish; code in English.

## Capabilities and Constraints
- Stack is fixed: Phoenix LiveView, Tailwind v4 + DaisyUI (`cafe-light` / `cafe-dark`), Postgres, Fly.io. Mobile-first; cards on mobile, `table-fixed` tables on desktop.
- Lab revenue must not mix into café finances.
- Roles: `lab` (Miguel, only the lab section), `empleado` and `admin`. Admins can see the lab by default (not yet confirmed by Ricardo).
- Undecided: CRC's cut of lab services; image storage for phase 3 (Tigris suggested); who may see lab money.

## Brand Commitments
CRC's existing theme leads. La Vera appears as a discreet accent (logo/frog in the lab header and on the customer page). Tone toward end customers: close, informal «tú», no technical jargon, no forced humor.

## Evidence on Hand
La Vera's service price list (image supplied by the user, Dec 2026). No testimonials, photos or press were supplied; do not fabricate any.

## Product Principles
1. A bag is never "somewhere": every status says who has it and since when.
2. The fast path at the counter takes seconds, thumb-reachable, with the least typing.
3. The customer sees one calm answer: where are my rolls and what's next.
4. Money for the lab stays separate from the café's.

## Accessibility & Inclusion
Staff use phones standing and one-handed: large tap targets (≥44 px) and high contrast in bright café light. Codes avoid ambiguous characters.
