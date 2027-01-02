-- Run AFTER 11 (once). Subteam starter decks, solo battles with rewards, new missions.
alter table public.players add column solo_won int[] not null default '{}', add column sets text[] not null default '{}';
alter table public.battles add column level int;

create function public.bot_id() returns uuid language sql immutable set search_path=public as $$ select '00000000-0000-0000-0000-000000000000'::uuid $$;

-- borrow a subteam deck: no ownership needed, no legendaries or secrets
create function public.use_starter(sub text) returns void language plpgsql security definer set search_path=public as $$
declare ids int[];
begin perform me();
  if sub is null or sub not in ('Software','Electrical','CAD','FAB','Business') then raise exception 'Unknown starter deck'; end if;
  select array_agg(id) into ids from (
    select c.id from cards c, generate_series(1,2) n
    where not c.secret and coalesce(c.rarity,'common')<>'legendary' and (split_part(c.subteam,' ',1)=sub or c.rarity='common')
    order by coalesce(split_part(c.subteam,' ',1)=sub,false) desc, n, random() limit 15) q;
  update players set deck_cards=ids, deck_items=array['tape','tape','wrench','wrench','bumper'] where id=auth.uid();
end $$;

create function public.bot_side(lv int) returns jsonb language plpgsql security definer set search_path=public as $$
declare bots jsonb; t jsonb;
begin
  select jsonb_agg(jsonb_build_object('id',q.id,'hp',q.hp,'max',q.hp,'atk',q.hp/2-case when lv=1 then 15 else 10 end,'el',coalesce(q.elem,'Leader'),
      'q',coalesce(q.quick,'Pep Talk'),'b',coalesce(q.big,'Drive Team Call'),'fx',coalesce(q.fx,'power'),'en','[]'::jsonb,'born',0))
    into bots from (select c.*, case c.rarity when 'legendary' then 120 when 'epic' then 100 when 'rare' then 80 else 60 end hp from cards c
      where not c.secret and coalesce(c.rarity,'common') = any(case lv when 1 then array['common'] when 2 then array['common','rare'] else array['rare','epic'] end)
      order by random() limit 12) q;
  select jsonb_agg(distinct x->'el') into t from jsonb_array_elements(bots) x;
  return jsonb_build_object('a',bots->0,'bench','[]'::jsonb,'hand',jsonb_build_array(bots->1,bots->2),'pile',bots #- '{0}' #- '{0}' #- '{0}',
    'items','[]'::jsonb,'types',t,'next',t->>0,'zone',null,'pts',0);
end $$;

-- the same battle rules, but for whoever is passed in, so the bot plays by them too
do $$
declare f text := pg_get_functiondef('public.act(bigint,text,integer,text)'::regprocedure); a text[];
begin
  foreach a slice 1 in array array[
    ['FUNCTION public.act(b bigint', 'FUNCTION public.act_as(who uuid, b bigint'],
    ['me_ uuid := auth.uid();', 'me_ uuid := who;'],
    ['begin perform me();', 'begin'],
    ['act.b', 'act_as.b'],
    ['foe := case when r.p1=me_ then r.p2 else r.p1 end;', 'foe := coalesce(case when r.p1=me_ then r.p2 else r.p1 end, public.bot_id());']] loop
    if position(a[1] in f)=0 then raise exception 'missing %', a[1]; end if;
    f := replace(f,a[1],a[2]);
  end loop;
  execute f;
end $$;

create function public.bot_turn(b bigint) returns void language plpgsql security definer set search_path=public as $$
declare s jsonb; bot uuid := bot_id();
begin
  select state->bot::text into s from battles where id=b;
  if s->'hand'->0 is not null and jsonb_array_length(s->'bench')<3 then perform act_as(bot,b,'bench',0); end if;
  if s->>'zone' is not null then perform act_as(bot,b,'energy',-1); end if;
  select state->bot::text into s from battles where id=b;
  if s->'a'->>'st' is distinct from 'Jammed' and jsonb_array_length(s->'a'->'en')>=3 and (s->'a'->'en') ? (s->'a'->>'el') and not coalesce((s->>'nobig')::boolean,false)
    then perform act_as(bot,b,'attack',1);
  elsif s->'a'->>'st' is distinct from 'Jammed' and jsonb_array_length(s->'a'->'en')>=1 then perform act_as(bot,b,'attack',0);
  else perform act_as(bot,b,'end'); end if;
end $$;

create or replace function public.act(b bigint, kind text, x int default 0, item text default null) returns void language plpgsql security definer set search_path=public as $$
declare r battles;
begin perform me();
  perform act_as(auth.uid(),b,kind,x,item);
  select * into r from battles q where q.id=act.b;
  if r.level is null then return; end if;
  if r.status='active' and r.turn=bot_id() then perform bot_turn(r.id); select * into r from battles q where q.id=act.b; end if;
  -- first win per difficulty per day pays 1, 2 or 3 pack hourglasses
  if r.status='done' and r.winner=auth.uid() then
    update players set solo_won=solo_won||r.level, hg=hg+r.level where id=auth.uid() and not r.level=any(solo_won);
  end if;
end $$;

create function public.solo_start(lv int) returns void language plpgsql security definer set search_path=public as $$
begin perform me();
  if lv is null or lv not in (1,2,3) then raise exception 'Unknown difficulty'; end if;
  if (select cardinality(deck_cards) from players where id=auth.uid())=0 then raise exception 'Pick a starter deck or save a deck first'; end if;
  delete from battles where p1=auth.uid() and level is not null;
  insert into battles(p1,level,status,turn,state) values (auth.uid(),lv,'active',auth.uid(),
    jsonb_build_object('v',2,'t',1,auth.uid()::text,turn_start(side(auth.uid()),false),bot_id()::text,bot_side(lv)));
end $$;

create function public.my_solo() returns jsonb language plpgsql security definer set search_path=public as $$
begin perform me();
  return (select to_jsonb(t) from battles t where p1=auth.uid() and level is not null order by id desc limit 1);
end $$;

create or replace function public.claim(m text) returns void language plpgsql security definer set search_path=public as $$
begin
  perform me();
  update players set claimed=claimed||m, hg=hg+case when m='wonder' then 0 else 2 end, whg=whg+case when m='wonder' then 2 else 0 end
  where id=auth.uid() and not m = any(claimed)
    and ((m='open1' and opened>=1) or (m='open2' and opened>=2) or (m='wonder' and wondered>=1) or (m='solo' and cardinality(solo_won)>=1));
end $$;

-- collect every (non-secret) card of a subteam once for 12 pack hourglasses
create function public.claim_set(sub text) returns void language plpgsql security definer set search_path=public as $$
begin perform me();
  update players set sets=sets||sub, hg=hg+12 where id=auth.uid() and not sub=any(sets)
    and sub in ('Software','Electrical','CAD','FAB','Business')
    and not exists(select 1 from cards c where not c.secret and split_part(c.subteam,' ',1)=sub
      and not exists(select 1 from collection k where k.player_id=auth.uid() and k.card_id=c.id));
end $$;

-- reset solo wins with the other daily counters
do $$
declare f text := pg_get_functiondef('public.me()'::regprocedure);
begin
  if position('claimed=''{}''' in f)=0 then raise exception 'missing daily reset'; end if;
  execute replace(f,'claimed=''{}''','claimed=''{}'', solo_won=''{}''');
end $$;

revoke execute on function public.bot_id(), public.bot_side(int), public.act_as(uuid,bigint,text,int,text), public.bot_turn(bigint),
  public.use_starter(text), public.solo_start(int), public.my_solo(), public.claim_set(text) from public, anon, authenticated;
grant execute on function public.use_starter(text), public.solo_start(int), public.my_solo(), public.claim_set(text) to authenticated;
