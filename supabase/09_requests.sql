-- Run AFTER 08 (once). Card evolutions and player requests.
alter table public.cards add column if not exists evolves_from int references public.cards(id) on delete set null;
create table public.requests(id bigserial primary key, player_id uuid not null references public.players on delete cascade,
  created_at timestamptz not null default now(), kind text not null check (kind in ('Image','Card fix','Idea','Bug','Other')),
  message text not null check (char_length(message) between 1 and 1000), photo_path text);
alter table public.requests enable row level security;

create function public.send_request(kind text, message text, photo text default null) returns void language plpgsql security definer set search_path=public as $$
begin
  if not exists(select 1 from players where id=auth.uid()) then raise exception 'Sign in first'; end if;
  if (select count(*) from requests r where r.player_id=auth.uid() and r.created_at > now()-interval '1 day') >= 5 then
    raise exception 'You can send 5 requests a day'; end if;
  if photo is not null and split_part(photo,'/',1) <> auth.uid()::text then raise exception 'Bad photo'; end if;
  insert into requests(player_id,kind,message,photo_path) values (auth.uid(), send_request.kind, trim(send_request.message), photo);
end $$;
revoke execute on function public.send_request(text,text,text) from public, anon;
grant execute on function public.send_request(text,text,text) to authenticated;

insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
  values ('requests','requests',false,5242880,array['image/jpeg','image/png','image/webp']) on conflict (id) do nothing;
create policy "players upload request photos" on storage.objects for insert to authenticated
  with check (bucket_id='requests' and (storage.foldername(name))[1] = auth.uid()::text);
