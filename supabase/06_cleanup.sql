create function drop_unowned() returns trigger language plpgsql security definer set search_path=public as $$
begin
  if not exists(select 1 from collection where player_id=old.player_id and card_id=old.card_id) then
    update players set favorites=array_remove(favorites,old.card_id),
      deck=case when old.card_id=any(deck) then '{}'::int[] else deck end where id=old.player_id;
  end if;
  return null;
end $$;
create trigger drop_unowned after delete on collection for each row execute function drop_unowned();
revoke execute on function drop_unowned() from public, anon, authenticated;
