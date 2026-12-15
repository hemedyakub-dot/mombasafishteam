-- Send automatic replies as soon as the message arrives; the every-minute job stays as the backup.
set local lock_timeout = '3s';
do $t$
declare d text; n text;
begin
  d := pg_get_functiondef('public.wa_webhook(jsonb)'::regprocedure);
  n := regexp_replace(d, 'end loop;\s+end loop;\s+end \$function\$', E'end loop;\n  end loop;\n  if exists (select 1 from wa.outbox where status = ''queued'' and event in (''auto_reply'',''stop_reply'')) then\n    begin perform wa.tick(); exception when others then raise warning ''wa_webhook tick: %'', sqlerrm; end;   -- send now; the every-minute job is the backup\n  end if;\nend $function$');
  if n = d then raise exception 'did not apply'; end if;
  execute n;
end $t$;
