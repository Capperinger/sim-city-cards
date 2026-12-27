-- Roster is left out on purpose: add names in the Supabase Table Editor.
create table cards(id serial primary key, name text not null unique, is_leader boolean not null default false,
  subteam text check (subteam in ('Software','Electrical','CAD','Mechanical','Business','FAB')),
  rarity text check (rarity in ('common','rare','epic','legendary')), photo_url text);
create table players(id uuid primary key references auth.users on delete cascade,
  pack_day date, used int not null default 0, pity int not null default 0);
create table collection(player_id uuid references players on delete cascade, card_id int references cards on delete cascade,
  finish text, qty int not null default 1, primary key(player_id,card_id,finish));
create table pack_history(id bigserial primary key, player_id uuid references players on delete cascade,
  opened_at timestamptz not null default now(), pulls jsonb not null);
create table settings(invite_code text not null);
insert into settings values ('CHANGE-ME-to-a-long-secret-code');   -- change this!

alter table cards enable row level security;
alter table players enable row level security;
alter table collection enable row level security;
alter table pack_history enable row level security;
alter table settings enable row level security;
create policy "team reads cards" on cards for select to authenticated
  using (exists(select 1 from players where id = auth.uid()));
create policy "own player" on players for select to authenticated using (id = auth.uid());
create policy "own cards" on collection for select to authenticated using (player_id = auth.uid());

create function join_team(code text) returns boolean language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or not exists(select 1 from settings where invite_code = code) then return false; end if;
  insert into players(id) values (auth.uid()) on conflict do nothing;
  return true;
end $$;

create function packs_left() returns int language sql security definer set search_path = public as $$
  select case when pack_day = (now() at time zone 'America/New_York')::date then 2 - used else 2 end
  from players where id = auth.uid()
$$;

create function open_pack() returns jsonb language plpgsql security definer set search_path = public as $$
declare
  p players; c cards; today date := (now() at time zone 'America/New_York')::date;
  r float; rar text; fin text; hit boolean := false; pulls jsonb := '[]';
begin
  select * into p from players where id = auth.uid() for update;   -- lock stops double opens
  if not found then raise exception 'Join the team first'; end if;
  if p.pack_day is distinct from today then p.used := 0; end if;
  if p.used >= 2 then raise exception 'No packs left today'; end if;
  for i in 1..5 loop
    r := random()*100;
    rar := case when r < 60 then 'common' when r < 85 then 'rare' when r < 97 then 'epic' else 'legendary' end;
    if i = 5 and p.pity >= 9 and not hit and rar in ('common','rare') then
      rar := case when random() < 0.8 then 'epic' else 'legendary' end;
    end if;
    select * into c from cards where coalesce(rarity,'common') = rar order by random() limit 1;
    if not found then select * into c from cards where coalesce(rarity,'common') = 'common' order by random() limit 1; end if;
    if not found then select * into c from cards order by random() limit 1; end if;
    if c.rarity in ('epic','legendary') then hit := true; end if;
    r := random()*100;
    fin := case when r < 75 then 'normal' when r < 87 then 'reverse' when r < 94 then 'holo'
      when r < 97.5 then 'shiny' when r < 99.3 then 'fullart' when r < 99.8 then 'gold' else 'signature' end;
    insert into collection values (p.id, c.id, fin, 1)
      on conflict (player_id,card_id,finish) do update set qty = collection.qty + 1;
    pulls := pulls || jsonb_build_object('card_id', c.id, 'finish', fin);
  end loop;
  update players set pack_day = today, used = p.used + 1,
    pity = case when hit then 0 else p.pity + 1 end where id = p.id;
  insert into pack_history(player_id, pulls) values (p.id, pulls);
  return pulls;
end $$;

revoke execute on function join_team(text), packs_left(), open_pack() from public, anon;
grant execute on function join_team(text), packs_left(), open_pack() to authenticated;

