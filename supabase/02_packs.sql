-- Run in Supabase SQL Editor AFTER setup.sql (once).
alter table players add column full_at timestamptz not null default now(), add column wonder_at timestamptz not null default now(),
  add column hg int not null default 12, add column whg int not null default 12,
  add column points int not null default 0, add column xp int not null default 0,
  add column day date, add column opened int not null default 0, add column wondered int not null default 0,
  add column claimed text[] not null default '{}', add column favorites int[] not null default '{}',
  add column picked bigint[] not null default '{}';
drop function packs_left();

create function me() returns jsonb language plpgsql security definer set search_path=public as $$
declare d date := (now() at time zone 'America/New_York')::date; p players;
begin
  update players set day=d, opened=0, wondered=0, claimed='{}' where id=auth.uid() and day is distinct from d;
  select * into p from players where id=auth.uid() for update;
  if not found then raise exception 'Join the team first'; end if;
  return to_jsonb(p) || jsonb_build_object('now', now());
end $$;

create or replace function open_pack() returns jsonb language plpgsql security definer set search_path=public as $$
declare p players; c cards; r float; rar text; fin text; hit boolean := false; pulls jsonb := '[]';
  lucky boolean := random() < 0.0005;
begin
  perform me();
  select * into p from players where id=auth.uid();
  if p.full_at - now() > interval '12 hours' then raise exception 'No packs ready yet'; end if;
  for i in 1..5 loop
    r := case when lucky then 85 + random()*15 else random()*100 end;
    rar := case when r<60 then 'common' when r<85 then 'rare' when r<97 then 'epic' else 'legendary' end;
    if i=5 and p.pity>=9 and not hit and rar in ('common','rare') then rar := 'epic'; end if;
    select * into c from cards where coalesce(rarity,'common')=rar order by random() limit 1;
    if not found then select * into c from cards order by (coalesce(rarity,'common')='common') desc, random() limit 1; end if;
    if c.rarity in ('epic','legendary') then hit := true; end if;
    r := case when lucky then 87 + random()*13 else random()*100 end;
    fin := case when r<75 then 'normal' when r<87 then 'reverse' when r<94 then 'holo'
      when r<97.5 then 'shiny' when r<99.3 then 'fullart' when r<99.8 then 'gold' else 'signature' end;
    insert into collection values (p.id,c.id,fin,1) on conflict (player_id,card_id,finish) do update set qty=collection.qty+1;
    pulls := pulls || jsonb_build_object('card_id',c.id,'finish',fin);
  end loop;
  update players set full_at=greatest(full_at,now())+interval '12 hours', points=points+5, xp=xp+5,
    opened=opened+1, pity=case when hit then 0 else pity+1 end where id=p.id;
  insert into pack_history(player_id,pulls) values (p.id,pulls);
  return pulls;
end $$;

create function wonder_cost(pulls jsonb) returns int language sql stable security definer set search_path=public as $$
  select max(case c.rarity when 'legendary' then 4 when 'epic' then 3 when 'rare' then 2 else 1 end)
  from jsonb_array_elements(pulls) x join cards c on c.id=(x->>'card_id')::int
$$;
create function wonder_offers() returns jsonb language plpgsql security definer set search_path=public as $$
begin
  perform me();
  return coalesce((select jsonb_agg(o) from (
    select h.id, h.pulls, wonder_cost(h.pulls) cost,
      split_part(coalesce(u.raw_user_meta_data->>'full_name','Teammate'),' ',1) "from"
    from pack_history h join auth.users u on u.id=h.player_id, players p
    where p.id=auth.uid() and h.player_id<>p.id and not h.id = any(p.picked)
      and h.opened_at > now()-interval '14 days' order by random() limit 3) o), '[]');
end $$;
create function wonder_pick(h bigint) returns jsonb language plpgsql security definer set search_path=public as $$
declare p players; q jsonb; n int; x jsonb;
begin
  perform me();
  select * into p from players where id=auth.uid();
  select pulls into q from pack_history where id=h and player_id<>p.id;
  if q is null or h = any(p.picked) then raise exception 'That pick is gone'; end if;
  n := wonder_cost(q);
  if p.wonder_at - now() > (5-n) * interval '12 hours' then raise exception 'Not enough wonder stamina'; end if;
  x := q -> floor(random()*jsonb_array_length(q))::int;
  insert into collection values (p.id,(x->>'card_id')::int,x->>'finish',1)
    on conflict (player_id,card_id,finish) do update set qty=collection.qty+1;
  update players set wonder_at=greatest(wonder_at,now())+n*interval '12 hours', wondered=wondered+1,
    xp=xp+1, picked=picked||h where id=p.id;
  return x;
end $$;

create function use_hourglass(kind text) returns void language plpgsql security definer set search_path=public as $$
begin
  perform me();
  if kind='pack' then update players set hg=hg-1, full_at=full_at-interval '1 hour' where id=auth.uid() and hg>0 and full_at>now();
  else update players set whg=whg-1, wonder_at=wonder_at-interval '1 hour' where id=auth.uid() and whg>0 and wonder_at>now(); end if;
end $$;
create function claim(m text) returns void language plpgsql security definer set search_path=public as $$
begin
  perform me();
  update players set claimed=claimed||m, hg=hg+case when m='wonder' then 0 else 2 end, whg=whg+case when m='wonder' then 2 else 0 end
  where id=auth.uid() and not m = any(claimed)
    and ((m='open1' and opened>=1) or (m='open2' and opened>=2) or (m='wonder' and wondered>=1));
end $$;
create function exchange(card int) returns void language plpgsql security definer set search_path=public as $$
declare cost int;
begin
  perform me();
  select case rarity when 'legendary' then 500 when 'epic' then 150 when 'rare' then 70 else 35 end into cost from cards where id=card;
  update players set points=points-cost where id=auth.uid() and points>=cost;
  if not found then raise exception 'Not enough pack points'; end if;
  insert into collection values (auth.uid(),card,'normal',1) on conflict (player_id,card_id,finish) do update set qty=collection.qty+1;
end $$;
create function set_favorite(card int) returns void language plpgsql security definer set search_path=public as $$
begin
  perform me();
  update players set favorites = case when card = any(favorites) then array_remove(favorites,card)
      when cardinality(favorites)<5 then favorites||card else favorites end
  where id=auth.uid() and exists(select 1 from collection where player_id=auth.uid() and card_id=card);
end $$;

revoke execute on all functions in schema public from public, anon;
grant execute on function join_team(text), me(), open_pack(), wonder_offers(), wonder_pick(bigint),
  use_hourglass(text), claim(text), exchange(int), set_favorite(int) to authenticated;
revoke execute on function wonder_cost(jsonb) from authenticated;
