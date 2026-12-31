-- Run AFTER 06 (once). Hourglasses have no daily cap; finishes and flairs stack.
drop trigger if exists two_a_day on pack_history;
drop function if exists two_a_day();
alter table collection add column flairs text[] not null default '{}';
update collection set flairs='{glow}' where flair;

drop function open_pack();
create function open_pack(stack boolean default false) returns jsonb language plpgsql security definer set search_path=public as $$
declare p players; c cards; r float; rar text; fin text; base text; hit boolean := false; pulls jsonb := '[]';
  lucky boolean := random() < 0.0005;
begin
  perform me();
  select * into p from players where id=auth.uid();
  if p.bonus = 0 and p.full_at - now() > interval '12 hours' then raise exception 'No packs ready yet'; end if;
  for i in 1..5 loop
    r := case when lucky then 85 + random()*15 else random()*100 end;
    rar := case when r<60 then 'common' when r<85 then 'rare' when r<97 then 'epic' else 'legendary' end;
    if i=5 and p.pity>=9 and not hit and rar in ('common','rare') then rar := 'epic'; end if;
    select * into c from cards where coalesce(rarity,'common')=rar order by random() limit 1;
    if not found then select * into c from cards order by (coalesce(rarity,'common')='common') desc, random() limit 1; end if;
    if c.rarity in ('epic','legendary') then hit := true; end if;
    if stack then
      r := random()*100;
      base := case when r<1.8 then 'fullart' when r<2.3 then 'gold' when r<2.5 then 'signature' end;
      fin := coalesce(nullif(concat_ws('+', base,
        case when random()<0.12 then 'reverse' end,
        case when lucky or random()<0.07 then 'holo' end,
        case when random()<0.035 then 'shiny' end),''),'normal');
    else
      r := case when lucky then 87 + random()*13 else random()*100 end;
      fin := case when r<75 then 'normal' when r<87 then 'reverse' when r<94 then 'holo'
        when r<97.5 then 'shiny' when r<99.3 then 'fullart' when r<99.8 then 'gold' else 'signature' end;
    end if;
    insert into collection(player_id,card_id,finish) values (p.id,c.id,fin)
      on conflict (player_id,card_id,finish) do update set qty=collection.qty+1;
    pulls := pulls || jsonb_build_object('card_id',c.id,'finish',fin);
  end loop;
  update players set full_at=case when bonus>0 then full_at else greatest(full_at,now())+interval '12 hours' end,
    bonus=greatest(bonus-1,0), points=points+5, xp=xp+5, opened=opened+1, pity=case when hit then 0 else pity+1 end where id=p.id;
  insert into pack_history(player_id,pulls) values (p.id,pulls);
  return pulls;
end $$;

-- spend exactly enough hourglasses to make one pack ready
create function rush_pack() returns void language plpgsql security definer set search_path=public as $$
declare p players; n int;
begin
  perform me();
  select * into p from players where id=auth.uid();
  n := ceil(extract(epoch from (p.full_at - now() - interval '12 hours'))/3600);
  if p.bonus>0 or n<=0 then raise exception 'A pack is already ready'; end if;
  if p.hg<n then raise exception 'You need % hourglasses', n; end if;
  update players set hg=hg-n, full_at=full_at - n*interval '1 hour' where id=p.id;
end $$;

drop function add_flair(int,text);
create function add_flair(c int, f text, fl text default 'glow') returns void language plpgsql security definer set search_path=public as $$
begin
  perform me();
  if fl is null or fl not in ('reverse','holo','shiny','glow') then raise exception 'Unknown flair'; end if;
  if fl = any(string_to_array(f,'+')) then raise exception 'This card already has that finish'; end if;
  update players set dust=dust-100 where id=auth.uid() and dust>=100;
  if not found then raise exception 'You need 100 gear dust'; end if;
  update collection set flairs=flairs||fl, flair=flair or fl='glow'
    where player_id=auth.uid() and card_id=c and finish=f and not fl=any(flairs);
  if not found then raise exception 'Already has that flair'; end if;
end $$;

revoke execute on function open_pack(boolean), rush_pack(), add_flair(int,text,text) from public, anon;
grant execute on function open_pack(boolean), rush_pack(), add_flair(int,text,text) to authenticated;
