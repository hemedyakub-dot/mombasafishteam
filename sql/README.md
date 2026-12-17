# Database changes for the team app

Applied by hand to the shop database (Supabase project tcpqbrchpxpshmqprbkv).

| File | Applied | What |
|---|---|---|
| 2026-11-15_catchtrace_link.sql | 15 Nov 2026 | Stock received with a CatchTrace QR code (shop-admin.html). Additive only: new table `mfm_shop_trace_links`, new functions `add_shop_stock_traced`, `shop_trace_code_used`, `shop_trace_links_recent`, `shop_trace_coverage`. All owner-only. |
| 2026-11-15b_counter_traced.sql | 15 Nov 2026 | Counter POS: TRACED mark and TRACE QR screen (counter.html). Additive only: new function `shop_traced_now` (any shop staff; returns only what the public trace page shows). |
| 2026-11-21_honey_01_ordering.sql | 21 Nov 2026 | Honey self-service ordering (mombasafish.com/honey). Additive: `mfm_honey_products`, `mfm_honey_price_history`, `mfm_honey_orders`, `mfm_honey_order_items`; public `mfm_honey_catalogue`, `mfm_honey_place_order` (prices worked out in the database; creates a normal shop order through `mfm_place_order`); staff `mfm_honey_admin_orders`, `mfm_honey_confirm`, `mfm_honey_mark_ready`; owner `mfm_honey_set_prices`. |
| 2026-11-21_honey_02_honeycomb.sql | 21 Nov 2026 | Version 2.0: Natural Honeycomb; two pricing groups that qualify for wholesale separately (`mfm_honey_price_groups`, 7 kg each); group and price kept on every order and line; owner product management (`mfm_honey_admin_products`, `mfm_honey_update_product`, `mfm_honey_set_group_min`), `mfm_honey_product_history`, `mfm_honey_group_history`; public photo bucket `honey-products` (owner + emailed code to upload). |

Honey tests: `sql/test_honey_01.sql` and `sql/test_honey_02.sql` run with the migration in ONE batch that ends with a deliberate error, so the live database rolls everything back (29 + 18 + 35 checks passed on 21 Nov 2026); `tests/honey-portal.test.js` (56, offline) and `tests/honey-orders.test.js` (35, offline).

Tests (local only, never against the live database):
- `sql/test_catchtrace_link.sh`: 27 tests of the functions, on a local copy of the live definitions
- `tests/shop-admin-catchtrace.test.js`: 16 browser tests of Shop Admin, offline
- `tests/staff-label-catchtrace.test.js`: 6 browser tests of the CatchTrace QR on the delivery label (Dispatch), offline
- `tests/counter-catchtrace.test.js`: 7 browser tests of the Counter (the QR code is decoded and checked), offline

To undo the CatchTrace link (only with the owner's say-so; it deletes the link records, not the stock):
```sql
drop function public.shop_traced_now();
drop function public.shop_trace_coverage(integer);
drop function public.shop_trace_links_recent(integer);
drop function public.shop_trace_code_used(text);
drop function public.add_shop_stock_traced(bigint, numeric, text, text, text, text, jsonb, boolean);
drop table public.mfm_shop_trace_links;
```

## WhatsApp inbox (whatsapp.html)

`2026-12-15_whatsapp_inbox.sql`, applied 15 Dec 2026. Messages to 0113 286 336, kept 30 days, and staff replies. Staff replies have their own switch in the private table `wa.config`: `reply_mode` is `off`, `test` (test phone only) or `live`.

`2026-12-15_whatsapp_suggest.sql`, applied 15 Dec 2026, and the Edge Function `supabase/functions/whatsapp-suggest`: "Suggest a reply", written by Claude. It drafts only, staff send. Switch: `ai_enabled` in `wa.config`; daily limit: `ai_daily_limit`. The key is the Edge Function secret `ANTHROPIC_API_KEY`.

`2026-12-15_whatsapp_media.sql`, applied 15 Dec 2026, and the Edge Function `supabase/functions/whatsapp-media`: staff can open photos, voice notes, videos and documents in the inbox. Only Meta's reference is kept; the file itself is fetched when staff press the button, so old files stop opening once Meta deletes them.

Migration `whatsapp_number_in_messages`, applied 15 Dec 2026: eight customer-facing functions now say WhatsApp 0113 286 336 instead of 0787 668 888. Only the number changed. Phone calls stay on 0787 668 888.

`2026-12-15_whatsapp_stages.sql`, applied 15 Dec 2026. `wa.config` has three switches, each `off`, `test` or `live`: `reply_mode` (staff replies), `auto_reply_mode` (the "we have received your message" reply and the STOP reply) and `mode` (order messages). Dispatch stages queue Packed, Ready to collect, On the way and Arrived. An order message is never sent while `mode` is off or its template column is empty; fill a template column only after Meta approves that template.

`2026-12-15_whatsapp_auto_reply_at_once.sql`, applied 15 Dec 2026: automatic replies go out as soon as a message arrives, not on the next minute.

`2026-12-15_whatsapp_answers.sql`, applied 15 Dec 2026, and the Edge Function `supabase/functions/whatsapp-answer`: Claude answers customers by itself, using the website (prices, boxes, `babu-knowledge.json`) and live orders, delivery and honey prices. Switch: `answer_mode` in `wa.config` (`off`, `test`, `live`), also the button in the inbox. Limits: `answer_daily_limit` and `answer_phone_limit`. It stays quiet for an hour after a staff reply, when staff pause it for a customer, and after STOP. When it cannot answer, the customer gets the plain "we have received your message" reply and staff see "Needs you". To test without messaging anyone, insert a row in `wa.answers` with a made-up conversation in `practice`.

`2026-12-15_whatsapp_alerts.sql`, applied 15 Dec 2026, and the Edge Function `supabase/functions/whatsapp-alert`: when a chat needs staff, every device with alerts turned on in `whatsapp.html` gets one notification (`whatsapp-sw.js`; silent from 9 pm to 6 am). If nobody replies or presses Done in 10 minutes, one email goes out through `notify_outbox` to the active `notify_recipients`. Messages the AI leaves alone (paused, off, staff already in the chat) are flagged too. The signing keys were made once by the function and live in Vault (`wa_push_keys`).

`2026-12-17_whatsapp_reopen_chat.sql`, applied 17 Dec 2026: the **Reopen chat** button in `whatsapp.html`. More than 24 hours after a customer's last message, staff can send one Meta-approved message (`chat_follow_up`) asking them to write back, once until they answer, never after STOP. Their answer goes to staff, not the AI. The button stays off until `wa.config.reopen_template` is set, after Meta approves the message.

`2026-12-17_whatsapp_offers.sql`, applied 17 Dec 2026: marketing messages from 0113. `wa.queue_offer(campaign, template, text)` queues one approved message per customer per campaign, only for customers in `growth.consent` who agreed to WhatsApp offers; consent and STOP are checked again at the moment of sending. `wa.config.offer_mode` is `off` by default (`test` = only the test phone). Offers are queued between 8 am and 8 pm only.
