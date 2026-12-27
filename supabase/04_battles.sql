-- Run AFTER upgrade2.sql (once).
alter table players add deck int[] not null default '{}';
create table battles(id bigserial primary key, p1 uuid references players on delete cascade, p2 uuid references players on delete cascade,
  state jsonb, turn uuid, winner uuid, status text not null default 'invite');
alter table battles enable row level security;

create function two_a_day() returns trigger language plpgsql as $$
begin
  if (select count(*) from pack_history where player_id=new.player_id
      and (opened_at at time zone 'America/New_York')::date = (now() at time zone 'America/New_York')::date) >= 2
  then raise exception 'You already opened 2 packs today'; end if;
  return new;
end $$;
create trigger two_a_day before insert on pack_history for each row execute function two_a_day();

create function set_deck(ids int[]) returns void language plpgsql security definer set search_path=public as $$
begin perform me();
  if (select count(distinct card_id) from collection where player_id=auth.uid() and card_id=any(ids)) <> 5 or cardinality(ids) <> 5
    then raise exception 'Pick 5 different cards you own'; end if;
  update players set deck=ids where id=auth.uid();
end $$;

create function fighter(pid uuid) returns jsonb language sql security definer set search_path=public as $$
  select jsonb_build_object('shield', false,
    'items', (select jsonb_agg(i) from (select i from unnest(array['tape','battery','bumper','wrench']) i order by random() limit 3) x),
    'cards', (select jsonb_agg(jsonb_build_object('id',c.id,'hp',h.hp,'max',h.hp,'atk',h.atk) order by random())
      from players p join cards c on c.id=any(p.deck),
      lateral (select case c.rarity when 'legendary' then 120 when 'epic' then 100 when 'rare' then 80 else 60 end hp,
                      case c.rarity when 'legendary' then 50 when 'epic' then 40 when 'rare' then 30 else 20 end atk) h
      where p.id=pid))
$$;

create function challenge(pid uuid) returns void language plpgsql security definer set search_path=public as $$
begin perform me();
  if pid=auth.uid() or (select cardinality(deck) from players where id=auth.uid()) <> 5 then raise exception 'Save a 5-card deck first'; end if;
  delete from battles where p1=auth.uid() and status='invite';
  insert into battles(p1,p2) values (auth.uid(),pid);
end $$;
create function accept_battle(b bigint) returns void language plpgsql security definer set search_path=public as $$
declare r battles;
begin perform me();
  select * into r from battles where id=b and p2=auth.uid() and status='invite' for update;
  if not found or (select cardinality(deck) from players where id=r.p2) <> 5 then raise exception 'Save a 5-card deck first'; end if;
  update battles set status='active', turn = case when random()<0.5 then r.p1 else r.p2 end,
    state = jsonb_build_object(r.p1::text, fighter(r.p1), r.p2::text, fighter(r.p2)) where id=b;
end $$;
create function play(b bigint, item text default null) returns void language plpgsql security definer set search_path=public as $$
declare r battles; foe uuid; a jsonb; d jsonb; hp int; dmg int;
begin perform me();
  select * into r from battles where id=b and status='active' and turn=auth.uid() for update;
  if not found then raise exception 'Not your turn'; end if;
  foe := case when r.p1=auth.uid() then r.p2 else r.p1 end;
  a := r.state->auth.uid()::text; d := r.state->foe::text;
  dmg := (a->'cards'->0->>'atk')::int;
  if item is not null then
    if not (a->'items') ? item then raise exception 'You do not have that item'; end if;
    a := jsonb_set(a,'{items}',(a->'items') - item);
    if item='tape' then a := jsonb_set(a,'{cards,0,hp}', to_jsonb(least((a->'cards'->0->>'max')::int, (a->'cards'->0->>'hp')::int+30)));
    elsif item='battery' then dmg := dmg+20;
    elsif item='wrench' then dmg := dmg+10;
    elsif item='bumper' then a := jsonb_set(a,'{shield}','true'); end if;
  end if;
  if (d->>'shield')::boolean then dmg := greatest(0, dmg-30); d := jsonb_set(d,'{shield}','false'); end if;
  hp := (d->'cards'->0->>'hp')::int - dmg;
  if hp <= 0 then d := jsonb_set(d,'{cards}',(d->'cards') - 0); else d := jsonb_set(d,'{cards,0,hp}',to_jsonb(hp)); end if;
  update battles set state = jsonb_build_object(auth.uid()::text,a,foe::text,d), turn=foe,
    status = case when jsonb_array_length(d->'cards') <= 2 then 'done' else 'active' end,
    winner = case when jsonb_array_length(d->'cards') <= 2 then auth.uid() end where id=b;
end $$;
create function quit_battle(b bigint) returns void language plpgsql security definer set search_path=public as $$
begin perform me();
  update battles set winner = case when status='active' then case when p1=auth.uid() then p2 else p1 end end, status='done'
  where id=b and auth.uid() in (p1,p2) and status<>'done';
end $$;
create function my_battles() returns jsonb language plpgsql security definer set search_path=public as $$
begin perform me();
  return coalesce((select jsonb_agg(x order by x.id desc) from (select t.*, u.name n1, v.name n2 from battles t
    join players u on u.id=t.p1 join players v on v.id=t.p2 where auth.uid() in (t.p1,t.p2) order by t.id desc limit 8) x),'[]');
end $$;

revoke execute on all functions in schema public from public, anon;
grant execute on function set_deck(int[]), challenge(uuid), accept_battle(bigint), play(bigint,text), quit_battle(bigint), my_battles() to authenticated;
revoke execute on function fighter(uuid) from authenticated;
