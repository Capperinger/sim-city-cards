-- Run AFTER 12 (once). Card wishlist and admin stats.
alter table public.players add column wishes int[] not null default '{}';

create function public.wish(c int) returns void language plpgsql security definer set search_path=public as $$
begin perform me();
  if c = any((select wishes from players where id=auth.uid())::int[]) then
    update players set wishes=array_remove(wishes,c) where id=auth.uid();
  else
    if not exists(select 1 from cards where id=c and not secret) then raise exception 'That card cannot be wishlisted'; end if;
    update players set wishes=wishes||c where id=auth.uid() and cardinality(wishes)<10;
    if not found then raise exception 'Your wishlist is full (10 cards)'; end if;
  end if;
end $$;

create function public.wishlists() returns jsonb language plpgsql security definer set search_path=public as $$
begin perform me();
  return coalesce((select jsonb_object_agg(id,wishes) from players where cardinality(wishes)>0),'{}');
end $$;

create function public.admin_stats() returns jsonb language plpgsql security definer set search_path=public as $$
begin
  if not is_admin() then raise exception 'Admins only'; end if;
  return jsonb_build_object(
    'players', coalesce((select jsonb_agg(x order by x.day desc nulls last, x.name) from (select p.name, p.day,
        (select count(*) from pack_history h where h.player_id=p.id) packs,
        (select count(distinct card_id) from collection k where k.player_id=p.id) cards from players p) x),'[]'),
    'today', (now() at time zone 'America/New_York')::date,
    'unowned', coalesce((select jsonb_agg(c.name order by c.name) from cards c where not exists(select 1 from collection k where k.card_id=c.id)),'[]'),
    'signatures', (select coalesce(sum(qty),0) from collection where finish like '%signature%'));
end $$;

revoke execute on function public.wish(int), public.wishlists(), public.admin_stats() from public, anon;
grant execute on function public.wish(int), public.wishlists(), public.admin_stats() to authenticated;
