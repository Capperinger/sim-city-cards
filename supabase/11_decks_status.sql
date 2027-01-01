-- Run AFTER 10 (once). 20-card decks, collectible trainers, coin flips and status effects.
create table public.trainers(player_id uuid references public.players on delete cascade, kind text, qty int not null default 1, primary key(player_id,kind));
alter table public.trainers enable row level security;
create policy "own trainers" on public.trainers for select to authenticated using (player_id=auth.uid());
alter table public.players add column deck_cards int[] not null default '{}', add column deck_items text[] not null default '{}';

create function public.give_trainer() returns trigger language plpgsql security definer set search_path=public as $$
begin
  insert into trainers(player_id,kind) values (new.player_id,(array['tape','wrench','bumper','battery','coach'])[1+floor(random()*5)::int])
    on conflict (player_id,kind) do update set qty=trainers.qty+1;
  return null;
end $$;
create trigger give_trainer after insert on public.pack_history for each row execute function public.give_trainer();

create function public.set_deck20(ids int[], items text[]) returns void language plpgsql security definer set search_path=public as $$
begin perform me();
  if cardinality(ids)+cardinality(items)<>20 or cardinality(ids)<5 then raise exception 'A deck is 20 cards with at least 5 robots'; end if;
  if exists(select 1 from unnest(ids) i group by i having count(*)>2 or count(*)>coalesce((select sum(qty) from collection where player_id=auth.uid() and card_id=i),0)
      or i in (select id from cards where secret)) then raise exception 'Too many copies of a card'; end if;
  -- everyone has 2 free tape, wrench and bumper; collected copies add the rest
  if exists(select 1 from unnest(items) k group by k having count(*)>2 or k not in ('tape','wrench','bumper','battery','coach')
      or count(*)>case when k in ('tape','wrench','bumper') then 2 else coalesce((select qty from trainers where player_id=auth.uid() and kind=k),0) end)
    then raise exception 'You do not own those trainers'; end if;
  update players set deck_cards=ids, deck_items=items where id=auth.uid();
end $$;

create or replace function public.side(pid uuid) returns jsonb language plpgsql security definer set search_path=public as $$
declare bots jsonb; a jsonb; pile jsonb; hand jsonb; items jsonb; t jsonb;
begin
  select jsonb_agg(jsonb_build_object('id',c.id,'hp',h.hp,'max',h.hp,'atk',h.hp/2-10,'el',coalesce(c.elem,'Leader'),
      'q',coalesce(c.quick,'Pep Talk'),'b',coalesce(c.big,'Drive Team Call'),'fx',coalesce(c.fx,'power'),'en','[]'::jsonb,'born',0) order by random())
    into bots from players p, unnest(p.deck_cards) d join cards c on c.id=d,
    lateral (select case c.rarity when 'legendary' then 120 when 'epic' then 100 when 'rare' then 80 else 60 end hp) h where p.id=pid;
  if bots is null then raise exception 'Both players need a saved 20-card deck'; end if;
  a := bots->0;
  select jsonb_agg(x order by random()) into pile from (select value x from jsonb_array_elements(bots - 0)
    union all select to_jsonb(k) from players p, unnest(p.deck_items) k where p.id=pid) q;
  select coalesce(jsonb_agg(v) filter (where jsonb_typeof(v)='object'),'[]'), coalesce(jsonb_agg(v) filter (where jsonb_typeof(v)='string'),'[]')
    into hand, items from jsonb_array_elements(pile) with ordinality y(v,i) where i<=4;
  pile := pile #- '{0}' #- '{0}' #- '{0}' #- '{0}';
  select jsonb_agg(distinct x->'el') into t from jsonb_array_elements(bots) x;
  return jsonb_build_object('a',a,'bench','[]'::jsonb,'hand',hand,'pile',pile,'items',items,'types',t,'next',t->>0,'zone',null,'pts',0);
end $$;

create or replace function public.turn_start(s jsonb, energy boolean) returns jsonb language plpgsql set search_path=public as $$
declare c jsonb := s->'pile'->0; n int := jsonb_array_length(s->'types'); k text;
begin
  if c is not null then
    k := case when jsonb_typeof(c)='string' then 'items' else 'hand' end;
    s := s || jsonb_build_object(k,(s->k)||jsonb_build_array(c),'pile',(s->'pile')-0);
  end if;
  if s->'a'->>'st'='Short circuit' then
    s := jsonb_set(s,'{a,hp}',to_jsonb(greatest(10,(s->'a'->>'hp')::int-10)));
    if random()<0.5 then s := jsonb_set(s,'{a}',(s->'a')-'st'); end if;
  end if;
  return s || jsonb_build_object('zone', case when energy then s->>'next' end,
    'next', s->'types'->>floor(random()*n)::int, 'sup',false, 'ret',false, 'boost',0);
end $$;

create or replace function public.challenge(pid uuid) returns void language plpgsql security definer set search_path=public as $$
begin perform me();
  if pid=auth.uid() or (select cardinality(deck_cards) from players where id=auth.uid())=0 then raise exception 'Save a 20-card deck first'; end if;
  delete from battles where p1=auth.uid() and status='invite';
  insert into battles(p1,p2) values (auth.uid(),pid);
end $$;

-- patch the battle rules
do $$
declare f text := pg_get_functiondef('public.act(bigint,text,integer,text)'::regprocedure); a text[];
begin
  foreach a slice 1 in array array[
    ['f := s->''a''; g := o->''a''; dmg', 'if s->''a''->>''st''=''Jammed'' then raise exception ''Jammed: cannot attack this turn''; end if; f := s->''a''; g := o->''a''; dmg'],
    ['hp := (g->>''hp'')::int - dmg;', 'if x=1 then if random()<0.5 then o := jsonb_set(o,''{a,st}'',to_jsonb(case when fx in (''brownout'',''loop'') then ''Jammed'' else ''Short circuit'' end)); r.state := r.state||''{"flip":"Coin flip: heads, status applied"}''; else r.state := r.state||''{"flip":"Coin flip: tails"}''; end if; end if; hp := (g->>''hp'')::int - dmg;'],
    ['g := s->''a'';', 'if s->''a''->>''st''=''Jammed'' then raise exception ''Jammed: cannot swap''; end if; g := (s->''a'') - ''st'';'],
    ['if done then', 'if done then if s->''a''->>''st''=''Jammed'' then s := jsonb_set(s,''{a}'',(s->''a'')-''st''); end if;']] loop
    if position(a[1] in f)=0 then raise exception 'missing %', a[1]; end if;
    f := replace(f,a[1],a[2]);
  end loop;
  execute f;
end $$;
revoke execute on function public.give_trainer(), public.side(uuid), public.turn_start(jsonb,boolean), public.set_deck20(int[],text[]) from public, anon, authenticated;
grant execute on function public.set_deck20(int[],text[]) to authenticated;

-- accepting no longer needs the old 5-card deck (side() checks for the 20-card one)
do $$
declare f text := pg_get_functiondef('public.accept_v2(bigint)'::regprocedure);
  old text := 'or (select cardinality(deck) from players where id=r.p2) <> 5';
begin
  if position(old in f)=0 then raise exception 'missing accept check'; end if;
  execute replace(f,old,'');
end $$;
