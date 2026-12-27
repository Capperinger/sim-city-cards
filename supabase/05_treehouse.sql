alter table players add bonus int not null default 0, add bonus_day date;
create table treehouse_games(player_id uuid primary key references players on delete cascade, deck int[] not null, piles jsonb not null, status text not null default 'play');
alter table treehouse_games enable row level security;

create function treehouse(pile int default null, higher boolean default null, fresh boolean default false) returns jsonb
language plpgsql security definer set search_path=public as $$
declare g treehouse_games; d int[]; nxt int; old int; n int; today date := (now() at time zone 'America/New_York')::date;
begin
  perform me();
  select * into g from treehouse_games where player_id=auth.uid();
  if not found or fresh then
    select array_agg(x order by random()) into d from generate_series(0,51) x;
    insert into treehouse_games(player_id,deck,piles) values (auth.uid(), d[10:52],
      (select jsonb_agg(jsonb_build_object('c',d[i],'n',3) order by i) from generate_series(1,9) i))
    on conflict (player_id) do update set deck=excluded.deck, piles=excluded.piles, status='play'
    returning * into g;
  elsif pile is not null and higher is not null and g.status='play' then
    if pile<0 or pile>8 or (g.piles->pile->>'n')::int=0 then raise exception 'Pick an open pile'; end if;
    nxt := g.deck[array_lower(g.deck,1)]; old := (g.piles->pile->>'c')::int; n := (g.piles->pile->>'n')::int;
    if (higher and nxt%13 > old%13) or (not higher and nxt%13 < old%13) then n := n-1; end if;
    g.piles := jsonb_set(g.piles, array[pile::text], jsonb_build_object('c',nxt,'n',n));
    g.deck := g.deck[array_lower(g.deck,1)+1:array_upper(g.deck,1)];
    if not exists(select 1 from jsonb_array_elements(g.piles) p where (p->>'n')::int>0) then
      g.status := 'won';
      update players set bonus=bonus+1, bonus_day=today where id=auth.uid() and bonus_day is distinct from today;
    elsif coalesce(cardinality(g.deck),0)=0 then g.status := 'lost';
    end if;
    update treehouse_games set deck=coalesce(g.deck,'{}'), piles=g.piles, status=g.status where player_id=auth.uid();
  end if;
  return jsonb_build_object('piles',g.piles,'left',coalesce(cardinality(g.deck),0),'status',g.status);
end $$;
revoke execute on function treehouse(int,boolean,boolean) from public, anon;
grant execute on function treehouse(int,boolean,boolean) to authenticated;

create or replace function two_a_day() returns trigger language plpgsql set search_path=public as $$
declare d date := (now() at time zone 'America/New_York')::date;
begin
  if (select count(*) from pack_history where player_id=new.player_id and (opened_at at time zone 'America/New_York')::date = d)
     >= 2 + (select count(*) from players where id=new.player_id and bonus_day=d)
  then raise exception 'No more packs today'; end if;
  return new;
end $$;

do $$
declare f text := pg_get_functiondef('open_pack()'::regprocedure);
begin
  f := replace(f, 'if p.full_at - now()', 'if p.bonus = 0 and p.full_at - now()');
  f := replace(f, 'set full_at=greatest(full_at,now())+interval ''12 hours'',',
    'set full_at=case when bonus>0 then full_at else greatest(full_at,now())+interval ''12 hours'' end, bonus=greatest(bonus-1,0),');
  execute f;
end $$;
