-- Run AFTER setup.sql and upgrade.sql (once). Then fill in emails in the "allowed" table.
create table allowed(card_name text primary key references cards(name), email text unique);
insert into allowed(card_name) select name from cards;
create table likes(liker uuid references players on delete cascade, liked uuid references players on delete cascade, primary key(liker,liked));
create table trades(id bigserial primary key, from_id uuid unique references players on delete cascade,
  to_id uuid references players on delete cascade, give_card int, give_finish text, want_card int, want_finish text);
alter table allowed enable row level security; alter table likes enable row level security; alter table trades enable row level security;
alter table players add name text, add dust int not null default 0, add tickets int not null default 0,
  add login_day date, add shared_day date, add milestones int[] not null default '{}';
alter table collection add flair boolean not null default false;

create or replace function join_team(code text) returns boolean language plpgsql security definer set search_path=public as $$
declare n text;
begin
  select card_name into n from allowed where lower(email)=lower(auth.jwt()->>'email');
  if n is null then return false; end if;
  insert into players(id,name) values (auth.uid(),n) on conflict (id) do update set name=n;
  return true;
end $$;

create or replace function me() returns jsonb language plpgsql security definer set search_path=public as $$
declare d date := (now() at time zone 'America/New_York')::date; p players;
begin
  if not exists(select 1 from allowed where lower(email)=lower(auth.jwt()->>'email')) then raise exception 'You are not on the team list'; end if;
  update players set day=d, opened=0, wondered=0, claimed='{}' where id=auth.uid() and day is distinct from d;
  select * into p from players where id=auth.uid() for update;
  if not found then raise exception 'Join the team first'; end if;
  return to_jsonb(p) || jsonb_build_object('now',now());
end $$;

create function move(a uuid, b uuid, c int, f text) returns void language plpgsql security definer set search_path=public as $$
begin
  update collection set qty=qty-1 where player_id=a and card_id=c and finish=f and qty>0;
  if not found then raise exception 'That card is no longer available'; end if;
  delete from collection where player_id=a and qty=0;
  if b is not null then insert into collection(player_id,card_id,finish) values (b,c,f)
    on conflict (player_id,card_id,finish) do update set qty=collection.qty+1; end if;
end $$;

create function members() returns jsonb language plpgsql security definer set search_path=public as $$
begin perform me();
  return (select jsonb_agg(x) from (select id, name, favorites,
    (select count(*) from likes where liked=p.id) likes,
    (select count(distinct card_id) from collection where player_id=p.id) total from players p order by name) x);
end $$;
create function profile(pid uuid) returns jsonb language plpgsql security definer set search_path=public as $$
begin perform me(); return coalesce((select jsonb_agg(c) from collection c where player_id=pid),'[]'); end $$;
create function like_player(pid uuid) returns void language plpgsql security definer set search_path=public as $$
begin perform me(); if pid=auth.uid() then return; end if;
  insert into likes values (auth.uid(),pid) on conflict do nothing;
  if found then update players set tickets=tickets+1 where id=pid; end if;
end $$;
create function share_card(pid uuid, c int, f text) returns void language plpgsql security definer set search_path=public as $$
declare d date := (now() at time zone 'America/New_York')::date;
begin perform me();
  if pid=auth.uid() or not exists(select 1 from collection where player_id=auth.uid() and card_id=c and finish=f and qty>1) then raise exception 'You can only share a spare copy'; end if;
  update players set shared_day=d where id=auth.uid() and shared_day is distinct from d;
  if not found then raise exception 'One share per day'; end if;
  perform move(auth.uid(),pid,c,f);
end $$;

create function offer_trade(pid uuid, gc int, gf text, wc int, wf text) returns void language plpgsql security definer set search_path=public as $$
begin perform me();
  if pid=auth.uid() or (select coalesce(rarity,'common') from cards where id=gc) is distinct from (select coalesce(rarity,'common') from cards where id=wc)
    then raise exception 'Trades must be the same rarity'; end if;
  if not exists(select 1 from collection where player_id=auth.uid() and card_id=gc and finish=gf)
    or not exists(select 1 from collection where player_id=pid and card_id=wc and finish=wf) then raise exception 'Card not available'; end if;
  insert into trades(from_id,to_id,give_card,give_finish,want_card,want_finish) values (auth.uid(),pid,gc,gf,wc,wf)
    on conflict (from_id) do update set to_id=pid, give_card=gc, give_finish=gf, want_card=wc, want_finish=wf, id=nextval('trades_id_seq');
end $$;
create function my_trades() returns jsonb language plpgsql security definer set search_path=public as $$
begin perform me();
  return coalesce((select jsonb_agg(x) from (select t.*, p.name sender from trades t join players p on p.id=t.from_id
    where auth.uid() in (t.from_id,t.to_id)) x),'[]');
end $$;
create function answer_trade(t bigint, ok boolean) returns void language plpgsql security definer set search_path=public as $$
declare r trades;
begin perform me();
  delete from trades where id=t and (to_id=auth.uid() or (from_id=auth.uid() and not ok)) returning * into r;
  if not found then raise exception 'That trade is gone'; end if;
  if ok then perform move(r.from_id,r.to_id,r.give_card,r.give_finish); perform move(r.to_id,r.from_id,r.want_card,r.want_finish); end if;
end $$;

create function recycle(c int, f text) returns void language plpgsql security definer set search_path=public as $$
begin perform me();
  if not exists(select 1 from collection where player_id=auth.uid() and card_id=c and finish=f and qty>1) then raise exception 'Keep at least one copy'; end if;
  perform move(auth.uid(),null,c,f);
  update players set dust=dust+(select case rarity when 'legendary' then 200 when 'epic' then 60 when 'rare' then 25 else 10 end from cards where id=c) where id=auth.uid();
end $$;
create function add_flair(c int, f text) returns void language plpgsql security definer set search_path=public as $$
begin perform me();
  update players set dust=dust-100 where id=auth.uid() and dust>=100;
  if not found then raise exception 'You need 100 gear dust'; end if;
  update collection set flair=true where player_id=auth.uid() and card_id=c and finish=f and not flair;
  if not found then raise exception 'Already has flair'; end if;
end $$;
create function reward(kind text, n int default 0) returns void language plpgsql security definer set search_path=public as $$
declare d date := (now() at time zone 'America/New_York')::date;
begin perform me();
  if kind='daily' then update players set login_day=d, hg=hg+2, tickets=tickets+1 where id=auth.uid() and login_day is distinct from d;
  elsif kind='buy_hg' then update players set tickets=tickets-1, hg=hg+2 where id=auth.uid() and tickets>0;
  elsif kind='buy_whg' then update players set tickets=tickets-1, whg=whg+2 where id=auth.uid() and tickets>0;
  elsif kind='milestone' and n in (5,10,25,55) then update players set milestones=milestones||n, hg=hg+12
    where id=auth.uid() and not n=any(milestones) and (select count(distinct card_id) from collection where player_id=auth.uid())>=n;
  end if;
end $$;

revoke execute on all functions in schema public from public, anon;
grant execute on function join_team(text), members(), profile(uuid), like_player(uuid), share_card(uuid,int,text),
  offer_trade(uuid,int,text,int,text), my_trades(), answer_trade(bigint,boolean), recycle(int,text), add_flair(int,text), reward(text,int) to authenticated;
revoke execute on function move(uuid,uuid,int,text), wonder_cost(jsonb) from authenticated;
