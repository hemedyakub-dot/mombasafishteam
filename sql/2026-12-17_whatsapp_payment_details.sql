-- WhatsApp: when an order is placed (status 'Pending Payment'), send the customer the M-Pesa till number.
-- Its own switch, wa.config.payment_mode (off / test / live), so the other order updates are not affected.
-- Inside WhatsApp's 24-hour window (the customer wrote to us in the last 23 hours) it goes as a normal message.
-- Outside it, Meta only allows an approved template: set wa.config.payment_template to its name once approved.
-- Until then, those orders are skipped with the reason 'chat closed, payment template not approved yet'.
set local lock_timeout = '3s';
alter table wa.config
  add column payment_mode text not null default 'off' check (payment_mode in ('off','test','live')),
  add column payment_template text;
alter table wa.outbox drop constraint outbox_event_check;
alter table wa.outbox add constraint outbox_event_check check (event = any (array['order_confirmed','order_packed','order_ready',
  'order_on_the_way','order_arrived','order_payment','auto_reply','stop_reply','staff_reply','ai_reply','reopen_chat','offer']));

-- The words, used for the normal message and shown to staff. p: name, order, items KES (or ''), delivery type, tracking link.
create function wa.payment_text(p jsonb) returns text
language sql immutable set search_path to 'pg_catalog' as $$
  select format(E'Asante %s! We have received your MombasaFish order %s.\n\n', p->>0, p->>1)
    || case when coalesce(p->>2,'') <> '' then 'Order value: KES ' || (p->>2) || case p->>3
         when 'pickup' then E' (you collect, so there is no delivery fee).\n\n'
         when 'mombasa' then E' for the fish. The rider fee for your area is added, and we will confirm it here.\n\n'
         else E' for the fish. Delivery and the cooler box are added, and we will confirm them here.\n\n' end else '' end
    || E'To pay by M-Pesa:\nBuy Goods and Services\nTill Number: 4515459\nName: Hemed Yakub Hanzuan\n\n'
    || E'After paying, reply here with your M-Pesa message and we will confirm your order.'
    || case when coalesce(p->>4,'') <> '' then E'\n\nTrack your order: ' || (p->>4) else '' end
$$;
revoke all on function wa.payment_text(jsonb) from public, anon, authenticated;

-- Queue it when an order is created waiting for payment.
create or replace function wa.queue_order_event() returns trigger
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $function$
declare v_event text;
begin
  begin
    if tg_op = 'INSERT' then
      if new.status = 'Prepaid' then v_event := 'order_confirmed';
      elsif new.status = 'Pending Payment' then v_event := 'order_payment'; end if;
    elsif new.status is distinct from old.status then
      if old.status = 'Pending Payment' and new.status = 'Prepaid' then v_event := 'order_confirmed';
      elsif new.status = 'In Transit' and old.status in ('Pending Payment','Prepaid','Packed') then v_event := 'order_on_the_way';
      elsif new.status = 'Packed' and old.status in ('Pending Payment','Prepaid') then
        v_event := case when new.delivery_type = 'pickup' then 'order_ready' else 'order_packed' end;
      elsif new.status = 'Delivered' and old.status in ('Prepaid','Packed','In Transit')
        and new.delivery_type is distinct from 'pickup' and new.confirmed_by is distinct from 'customer' then v_event := 'order_arrived';
      end if;
    end if;
    if v_event is not null then
      insert into wa.outbox as w (event, order_number, send_after)
      values (v_event, new.order_number, now() + (select delay from wa.config))
      on conflict (order_number, event) do update
        set status = 'queued', reason = null, created_at = now(), send_after = excluded.send_after, updated_at = now()
        where w.status = 'skipped';   -- a skipped message never left, so a real repeat may send; anything else stays once only
    end if;
  exception when others then
    raise warning 'wa.queue_order_event: %', sqlerrm;
  end;
  return new;
end $function$;

create or replace function wa.send_due(p_limit integer default 10) returns integer
language plpgsql security definer set search_path to 'pg_catalog','pg_temp' as $function$
declare
  c wa.config%rowtype; r wa.outbox%rowtype; o public.mfm_orders%rowtype;
  v_phone text; v_skip text; v_tpl text; v_params jsonb; v_paid numeric; v_payload jsonb; v_body text; v_items numeric;
  v_token text; v_req bigint; v_mode text; n int := 0;
begin
  select * into c from wa.config for share;
  for r in select * from wa.outbox where status='queued' and send_after <= now()
           order by send_after limit p_limit for update skip locked loop
    begin
      v_skip := null; v_tpl := null; v_params := null; v_payload := null; v_phone := r.phone; v_body := r.body;

      if r.created_at < now() - c.max_age then v_skip := 'too old to send'; end if;

      if r.event like 'order\_%' then
        select * into o from public.mfm_orders where order_number = r.order_number;
        if not found then v_skip := 'order not found';
        else
          v_phone := growth.phone_key(o.contact);
          if o.stage = -1 or o.status = 'Cancelled' then v_skip := 'order cancelled';
          elsif o.merged_into is not null then v_skip := 'order merged';
          elsif (c.mode = 'live' or (r.event = 'order_payment' and c.payment_mode = 'live'))
            and exists (select 1 from public.mfm_order_value_best b where b.order_number = o.order_number and b.is_test) then v_skip := 'test order';
          elsif r.event = 'order_payment' then
            if o.status <> 'Pending Payment' or o.payment_status is distinct from 'pending' then v_skip := 'already paid or moved on'; end if;
            select b.items_kes into v_items from public.mfm_order_value_best b where b.order_number = o.order_number;
            v_tpl := c.payment_template;
            v_params := jsonb_build_array(wa.clean(public.mfm_greeting_name(o.customer_name)), wa.clean(o.order_number),
                          case when coalesce(v_items,0) > 0 then to_char(v_items,'FM999,999,990') else '' end, coalesce(o.delivery_type,'upcountry'),
                          case when o.tracking_code is not null then 'https://mombasafishteam.netlify.app/?order=' || replace(o.order_number,' ','%20')
                            || '&code=' || o.tracking_code else '' end);
            v_body := wa.payment_text(v_params);
            if v_tpl is null and v_skip is null and not exists (select 1 from wa.inbound i where i.phone = v_phone and i.received_at > now() - interval '23 hours') then
              v_skip := 'chat closed, payment template not approved yet';
            end if;
          elsif r.event = 'order_confirmed' then
            if o.status not in ('Prepaid','Packed') then v_skip := 'no longer at the confirmed step'; end if;
            select coalesce((select sum(p.amount_kes) from public.mfm_order_payments p where p.order_number = o.order_number and p.voided_at is null),
                            (select v.paid_kes from public.mfm_order_values v where v.order_number = o.order_number)) into v_paid;
            if coalesce(v_paid,0) <= 0 then v_skip := coalesce(v_skip, 'no payment amount recorded'); end if;
            v_tpl := c.confirmed_template;
            v_params := jsonb_build_array(wa.clean(public.mfm_greeting_name(o.customer_name)), wa.clean(o.order_number),
                          to_char(v_paid,'FM999,999,990'), wa.clean(o.tracking_code));
          elsif r.event in ('order_packed','order_ready') then
            if o.status <> 'Packed' then v_skip := 'no longer packed'; end if;
            if (r.event = 'order_ready') <> (o.delivery_type = 'pickup') then v_skip := 'delivery type changed'; end if;
            v_tpl := case r.event when 'order_ready' then c.ready_template else c.packed_template end;
            v_params := jsonb_build_array(wa.clean(public.mfm_greeting_name(o.customer_name)), wa.clean(o.order_number));
          elsif r.event = 'order_arrived' then
            if o.status <> 'Delivered' then v_skip := 'no longer delivered';
            elsif o.delivery_type = 'pickup' then v_skip := 'customer collects'; end if;
            v_tpl := c.arrived_template;
            v_params := jsonb_build_array(wa.clean(public.mfm_greeting_name(o.customer_name)), wa.clean(o.order_number));
          else
            if o.status <> 'In Transit' then v_skip := 'no longer in transit';
            elsif o.delivery_type = 'pickup' then v_skip := 'customer collects'; end if;
            v_tpl := c.on_the_way_template;
            v_params := jsonb_build_array(wa.clean(public.mfm_greeting_name(o.customer_name)), wa.clean(o.order_number),
                          coalesce(nullif(wa.clean(o.eta_note),''), 'we will confirm the time with you'));
          end if;
        end if;
      end if;

      if r.event = 'offer' then      -- asked again at the moment of sending
        v_tpl := r.template; v_params := r.params;
        if c.offer_mode = 'live' and not wa.may_offer(v_phone) then v_skip := coalesce(v_skip, 'has not agreed to offers'); end if;
      end if;
      if r.event = 'reopen_chat' then v_tpl := c.reopen_template; v_params := r.params; end if;

      if v_skip is null and (v_phone is null or v_phone !~ '^[0-9]{9,15}$') then v_skip := 'no usable phone number'; end if;
      if v_skip is null and r.event not in ('stop_reply','staff_reply') and exists (select 1 from wa.blocked b where b.phone = v_phone) then v_skip := 'customer replied STOP'; end if;

      if v_skip is not null then
        update wa.outbox set status='skipped', reason=v_skip, phone=v_phone, params=v_params, body=v_body, updated_at=now() where id=r.id;
        continue;
      end if;

      -- THE GATE: the only path to a network call is below this block.
      v_mode := case when r.event = 'offer' then c.offer_mode when r.event = 'order_payment' then c.payment_mode
                     when r.event in ('staff_reply','reopen_chat') then c.reply_mode when r.event = 'ai_reply' then c.answer_mode
                     when r.event in ('auto_reply','stop_reply') then c.auto_reply_mode else c.mode end;
      if not coalesce(v_mode = 'live' or (v_mode = 'test' and v_phone = c.test_phone), false) then
        update wa.outbox set status='dry_run', reason='sending is '||coalesce(v_mode,'off'), phone=v_phone, params=v_params, body=v_body, updated_at=now() where id=r.id;
        continue;
      end if;
      if (r.event like 'order\_%' or r.event in ('reopen_chat','offer')) and r.event <> 'order_payment' and v_tpl is null then
        update wa.outbox set status='dry_run', reason='template not switched on', phone=v_phone, params=v_params, updated_at=now() where id=r.id;
        continue;
      end if;

      select decrypted_secret into v_token from vault.decrypted_secrets where name = 'whatsapp_access_token';
      if coalesce(v_token,'') = '' then
        update wa.outbox set status='failed', reason='whatsapp_access_token is not in Vault', phone=v_phone, params=v_params, updated_at=now() where id=r.id;
        continue;
      end if;

      if r.event in ('auto_reply','stop_reply','staff_reply','ai_reply') or (r.event = 'order_payment' and v_tpl is null) then
        v_payload := jsonb_build_object('messaging_product','whatsapp','to',v_phone,'type','text','text',
          jsonb_build_object('body', v_body, 'preview_url', false));
      else
        -- a payment template takes name, order, value, tracking link (the delivery type is only for the normal message)
        if r.event = 'order_payment' then
          v_params := jsonb_build_array(v_params->>0, v_params->>1, coalesce(nullif(v_params->>2,''), 'to be confirmed'), coalesce(nullif(v_params->>4,''), 'https://mombasafishteam.netlify.app/'));
        end if;
        v_payload := jsonb_build_object('messaging_product','whatsapp','to',v_phone,'type','template','template',
          jsonb_build_object('name',v_tpl,'language',jsonb_build_object('code',c.language),'components',
            jsonb_build_array(jsonb_build_object('type','body','parameters',
              (select jsonb_agg(jsonb_build_object('type','text','text',t.v) order by t.i) from jsonb_array_elements_text(v_params) with ordinality t(v,i))))));
      end if;

      select net.http_post(
        url := format('https://graph.facebook.com/%s/%s/messages', c.api_version, c.phone_number_id),
        body := v_payload,
        headers := jsonb_build_object('Authorization','Bearer '||v_token,'Content-Type','application/json'),
        timeout_milliseconds := 15000) into v_req;
      update wa.outbox set status='sending', request_id=v_req, attempts=attempts+1, phone=v_phone, params=v_params, body=v_body, updated_at=now() where id=r.id;
      n := n + 1;
    exception when others then
      update wa.outbox set status='failed', reason=left('internal: '||sqlerrm,300), updated_at=now() where id=r.id;
    end;
  end loop;
  return n;
end $function$;
