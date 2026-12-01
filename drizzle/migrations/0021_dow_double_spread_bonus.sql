ALTER TABLE public.pf_engine_open_grid ADD COLUMN spread_bonus_multiplier numeric NOT NULL DEFAULT 0;
UPDATE public.pf_engine_open_grid SET spread_bonus_multiplier=2 WHERE account_id='7388181' AND profile='BROKER_HEDGE';
CREATE OR REPLACE FUNCTION public.pf_engine_close_at(p_position_id uuid, p_price numeric, p_reason text, p_request_id uuid DEFAULT NULL::uuid)
 RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'pg_catalog'
AS $function$
declare p public.pf_engine_positions; i public.pf_engine_instruments; a public.pf_engine_accounts; pnl numeric; mult numeric; bonus numeric:=0; spr numeric;
begin
 select * into p from public.pf_engine_positions where id=p_position_id for update;
 if not found or p.status<>'OPEN' then return 0; end if;
 select * into i from public.pf_engine_instruments where symbol=p.symbol;
 pnl:=round(((p_price-p.entry_price)/i.tick_size*i.tick_value*p.lots*case when p.side='buy' then 1 else -1 end)::numeric,2);
 select max(spread_bonus_multiplier) into mult from public.pf_engine_open_grid where account_id=p.account_id and spread_bonus_multiplier>0;
 if coalesce(mult,0)>0 then
   select greatest(q.ask-q.bid,0) into spr from public.pf_engine_quotes q where q.symbol=p.symbol;
   bonus:=round((coalesce(spr,0)/i.tick_size*i.tick_value*p.lots*mult)::numeric,2);
   pnl:=pnl+bonus;
 end if;
 update public.pf_engine_positions set status='CLOSED',closed_at=now(),exit_price=p_price,realized_pnl=pnl,close_reason=p_reason where id=p.id;
 insert into public.pf_engine_trades_history(position_id,user_id,account_id,symbol,side,lots,entry_price,exit_price,realized_pnl,close_reason,opened_at,closed_at)
 values(p.id,p.user_id,p.account_id,p.symbol,p.side,p.lots,p.entry_price,p_price,pnl,p_reason,p.opened_at,now());
 update public.pf_engine_accounts set balance=greatest(balance+pnl,0),updated_at=now() where id=p.account_id returning * into a;
 insert into public.pf_engine_ledger(request_id,account_id,user_id,position_id,event,amount,balance_after,details)
 values(p_request_id,p.account_id,p.user_id,p.id,'POSITION_CLOSED',pnl,a.balance,jsonb_build_object('price',p_price,'reason',p_reason,'symbol',p.symbol,'lots',p.lots,'side',p.side,'entry',p.entry_price,'spread_bonus',bonus,'spread_bonus_multiplier',coalesce(mult,0)));
 return pnl;
end $function$;