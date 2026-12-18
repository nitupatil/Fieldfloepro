
create or replace function public.delivery_staff_complete_refill(
 p_jar_type text,p_quantity integer,p_cost_per_refill numeric default null,
 p_paid_by_staff boolean default false,p_payment_mode text default 'cash',p_remarks text default null)
returns bigint language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_refill bigint; v_cost numeric; v_total numeric; v_config_key text;
begin
 select role into v_role from public.profiles where id=v_uid and is_active=true;
 if v_role<>'delivery_boy' then raise exception 'Active delivery staff access required'; end if;
 if p_jar_type not in ('20L','5L') then raise exception 'Invalid jar type'; end if;
 if coalesce(p_quantity,0)<=0 then raise exception 'Quantity must be positive'; end if;
 if p_payment_mode not in ('cash','upi','bank','other') then raise exception 'Invalid payment mode'; end if;
 v_config_key:=case when p_jar_type='20L' then 'refill_cost_per_jar_20L' else 'refill_cost_per_jar_5L' end;
 select (setting_value#>>'{}')::numeric into v_cost from public.app_settings where setting_key=v_config_key and is_editable=true;
 if v_cost is null or v_cost<=0 then raise exception 'Set a positive % refill cost in Settings before recording refills',p_jar_type; end if;
 if p_cost_per_refill is not null and abs(p_cost_per_refill-v_cost)>0.005 then
   raise exception 'Refill cost is controlled by Settings. Current % rate is %',p_jar_type,v_cost;
 end if;
 v_total:=v_cost*p_quantity;
 v_refill:=private.create_refill(p_jar_type,p_quantity,v_uid,'employee',v_uid::text,v_cost,p_remarks);
 perform private.complete_refill(v_refill);
 if p_paid_by_staff and v_total>0 then
  insert into public.delivery_staff_cash_ledger(employee_id,entry_type,amount,payment_mode,reference,notes,related_refill_id,created_by)
  values(v_uid,'refill_paid_by_staff',v_total,p_payment_mode,'Refill #'||v_refill,
   coalesce(p_remarks,'Refill expense paid personally by delivery staff'),v_refill,v_uid);
 end if;
 return v_refill;
end; $$;
revoke all on function public.delivery_staff_complete_refill(text,integer,numeric,boolean,text,text) from public,anon;
grant execute on function public.delivery_staff_complete_refill(text,integer,numeric,boolean,text,text) to authenticated;
