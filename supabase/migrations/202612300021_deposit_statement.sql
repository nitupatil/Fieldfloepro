-- 202612300021: jar deposit must appear in customer statement.
-- Cause: deposit debit entry existed (entry_type='deposit') but Accounts
-- statement filtered deposit entries out. Frontend fix includes them.
-- This SQL guarantees the debit entry exists for every deposit order
-- (POS / backdated / delivery) and backfills missing ones, idempotently.
begin;

create or replace function private.ensure_jar_deposit_entry()
returns trigger language plpgsql security definer set search_path=''
as $$
declare v_ref text; v_entry bigint;
begin
  if coalesce(new.jar_deposit_amount,0)<=0 or new.customer_id is null then
    return new;
  end if;
  if lower(coalesce(new.order_status,'')) in ('cancelled','canceled','refunded') then
    return new;
  end if;
  v_ref:='POS jar deposit · Order #'||new.order_id;
  select entry_id into v_entry from public.customer_account_entries
   where customer_id=new.customer_id and entry_type='deposit'
     and coalesce(debit,0)>0
     and (reference=v_ref or reference ilike '%Order #'||new.order_id||'%')
   order by entry_id limit 1;
  if v_entry is null then
    insert into public.customer_account_entries(customer_id,entry_date,entry_type,debit,credit,reference,notes)
    values(new.customer_id,coalesce(new.created_at,now()),'deposit',new.jar_deposit_amount,0,v_ref,
           'Refundable jar deposit due for '||coalesce(new.jar_deposit_quantity,1)||' jar(s).');
  else
    update public.customer_account_entries
       set debit=new.jar_deposit_amount
     where entry_id=v_entry and abs(coalesce(debit,0)-new.jar_deposit_amount)>0.001;
  end if;
  return new;
end; $$;
revoke execute on function private.ensure_jar_deposit_entry() from public,anon,authenticated;

drop trigger if exists trg_ensure_jar_deposit_entry on public.orders;
create trigger trg_ensure_jar_deposit_entry
  after insert or update of jar_deposit_amount on public.orders
  for each row execute function private.ensure_jar_deposit_entry();

-- Backfill existing deposit orders missing the debit entry (incl. latest).
insert into public.customer_account_entries(customer_id,entry_date,entry_type,debit,credit,reference,notes)
select o.customer_id,coalesce(o.created_at,now()),'deposit',o.jar_deposit_amount,0,
       'POS jar deposit · Order #'||o.order_id,
       'Refundable jar deposit due for '||coalesce(o.jar_deposit_quantity,1)||' jar(s).'
from public.orders o
where coalesce(o.jar_deposit_amount,0)>0
  and lower(coalesce(o.order_status,'')) not in ('cancelled','canceled','refunded')
  and not exists(
    select 1 from public.customer_account_entries e
    where e.customer_id=o.customer_id and e.entry_type='deposit'
      and coalesce(e.debit,0)>0
      and e.reference ilike '%Order #'||o.order_id||'%');

commit;
notify pgrst,'reload schema';

-- VERIFY: latest deposit orders + their statement deposit entry
select o.order_id,o.created_at,c.customer_name,o.total_amount,o.jar_deposit_amount,
       e.entry_id,e.entry_type,e.debit,e.credit,e.reference
from public.orders o
join public.customers c on c.customer_id=o.customer_id
left join public.customer_account_entries e
  on e.customer_id=o.customer_id and e.entry_type='deposit'
 and e.reference ilike '%Order #'||o.order_id||'%'
where coalesce(o.jar_deposit_amount,0)>0
order by o.order_id desc, e.entry_id
limit 20;
