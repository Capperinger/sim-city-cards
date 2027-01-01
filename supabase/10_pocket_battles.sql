-- Run AFTER 09 (once). Pocket-style battles: energy zone, bench, trainers, evolution, 3 points.
create function public.turn_start(s jsonb, energy boolean) returns jsonb language plpgsql set search_path=public as $$
declare k text := (array['tape','wrench','bumper','battery','coach'])[1+floor(random()*5)::int]; n int := jsonb_array_length(s->'types');
begin
  if jsonb_array_length(s->'pile')>0 then s := s || jsonb_build_object('hand',(s->'hand')||(s->'pile'->0),'pile',(s->'pile')-0); end if;
  if jsonb_array_length(s->'items')<5 then s := jsonb_set(s,'{items}',(s->'items')||to_jsonb(k)); end if;
  return s || jsonb_build_object('zone', case when energy then s->>'next' end,
    'next', s->'types'->>floor(random()*n)::int, 'sup',false, 'ret',false, 'boost',0);
end $$;

create function public.side(pid uuid) returns jsonb language plpgsql security definer set search_path=public as $$
declare c jsonb; t jsonb;
begin
  select jsonb_agg(x || '{"en":[],"born":0}') into c from jsonb_array_elements(fighter(pid)->'cards') x;
  select jsonb_agg(distinct x->'el') into t from jsonb_array_elements(c) x;
  return jsonb_build_object('a',c->0,'bench','[]'::jsonb,'hand',jsonb_build_array(c->1,c->2),'pile',jsonb_build_array(c->3,c->4),
    'items','[]'::jsonb,'types',t,'next',t->>0,'zone',null,'pts',0);
end $$;

create function public.accept_v2(b bigint) returns void language plpgsql security definer set search_path=public as $$
declare r battles; a uuid; z uuid;
begin perform me();
  select * into r from battles where id=b and p2=auth.uid() and status='invite' for update;
  if not found or (select cardinality(deck) from players where id=r.p2) <> 5 then raise exception 'Save a 5-card deck first'; end if;
  if random()<0.5 then a:=r.p1; z:=r.p2; else a:=r.p2; z:=r.p1; end if;
  update battles set status='active', turn=a, state=jsonb_build_object('v',2,'t',1,a::text,turn_start(side(a),false),z::text,side(z)) where id=b;
end $$;

create function public.act(b bigint, kind text, x int default 0, item text default null) returns void language plpgsql security definer set search_path=public as $$
declare r battles; me_ uuid := auth.uid(); foe uuid; s jsonb; o jsonb; f jsonb; g jsonb; path text[]; t int; dmg int; hp int; fx text; done boolean := false; over boolean := false;
  ring text[] := array['Spark','Metal','Torque','Design','Funding','Code'];
begin perform me();
  select * into r from battles q where q.id=act.b and q.status='active' and q.turn=me_ for update;
  if not found or r.state->>'v' is distinct from '2' then raise exception 'Not your turn'; end if;
  foe := case when r.p1=me_ then r.p2 else r.p1 end; s := r.state->me_::text; o := r.state->foe::text; t := (r.state->>'t')::int;
  path := case when x<0 then array['a'] else array['bench',x::text] end; f := s #> path;

  if kind='bench' then
    if s->'hand'->x is null or jsonb_array_length(s->'bench')>=3 then raise exception 'Bench is full'; end if;
    s := s || jsonb_build_object('bench',(s->'bench')||((s->'hand'->x)||jsonb_build_object('born',t)),'hand',(s->'hand')-x);
  elsif kind='energy' then
    if s->>'zone' is null or f is null then raise exception 'No energy to attach'; end if;
    s := jsonb_set(s,path||'en'::text,(f->'en')||(s->'zone')) || '{"zone":null}';
  elsif kind='evolve' then
    if f is null or f ? 'evo' or t<3 or (f->>'born')::int>=t or not exists(select 1 from collection k join cards c on c.id=k.card_id
      where k.player_id=me_ and c.evolves_from=(f->>'id')::int) then raise exception 'Cannot evolve yet'; end if;
    s := jsonb_set(s,path,f||jsonb_build_object('evo',true,'hp',(f->>'hp')::int+40,'max',(f->>'max')::int+40,'atk',(f->>'atk')::int+10));
  elsif kind='item' then
    if item is null or not (s->'items') ? item then raise exception 'You do not have that trainer'; end if;
    if coalesce((s->>'noitem')::boolean,false) and item<>'coach' then raise exception 'Brownout: no items this turn'; end if;
    if item='coach' then
      if (s->>'sup')::boolean then raise exception 'One supporter per turn'; end if;
      s := s || jsonb_build_object('sup',true,'boost',(s->>'boost')::int+20);
    elsif item='wrench' then s := s || jsonb_build_object('boost',(s->>'boost')::int+10);
    elsif item='tape' then s := jsonb_set(s,'{a,hp}',to_jsonb(least((s->'a'->>'max')::int,(s->'a'->>'hp')::int+20)));
    elsif item='battery' then s := jsonb_set(s,'{a,en}',(s->'a'->'en')||(s->'a'->'el'));
    elsif item='bumper' then s := s || '{"shield":true}'; end if;
    -- remove one copy only
    s := jsonb_set(s,'{items}',(s->'items') - (select (i-1)::int from jsonb_array_elements_text(s->'items') with ordinality y(v,i) where v=item limit 1));
  elsif kind='retreat' then
    hp := case when (s->'a'->>'max')::int>=120 then 2 else 1 end;
    if (s->>'ret')::boolean or x<0 or f is null or jsonb_array_length(s->'a'->'en')<hp then raise exception 'Cannot retreat'; end if;
    g := s->'a'; for i in 1..hp loop g := jsonb_set(g,'{en}',(g->'en')-0); end loop;
    s := jsonb_set(s,path,g) || jsonb_build_object('a',f,'ret',true);
  elsif kind='attack' then
    f := s->'a'; g := o->'a'; dmg := (f->>'atk')::int + (s->>'boost')::int;
    if x=1 then
      if jsonb_array_length(f->'en')<3 or not (f->'en') ? (f->>'el') or coalesce((s->>'nobig')::boolean,false) then raise exception 'Big move needs 3 energy, 1 matching'; end if;
      fx := f->>'fx'; dmg := dmg + case when fx='power' then 30 else 20 end;
    elsif jsonb_array_length(f->'en')<1 then raise exception 'Attach energy first'; end if;
    if ring[array_position(ring,f->>'el') % 6 + 1] = g->>'el' then dmg := dmg+20; end if;
    if fx='gear' and (g->>'hp')::int<(g->>'max')::int then dmg := dmg+20; end if;
    if fx='heal' then s := jsonb_set(s,'{a,hp}',to_jsonb(least((f->>'max')::int,(f->>'hp')::int+20))); end if;
    if fx='grant' and jsonb_array_length(s->'items')<5 then s := jsonb_set(s,'{items}',(s->'items')||'"tape"'::jsonb); end if;
    if fx='brownout' then o := o||'{"noitem":true}'; elsif fx='loop' then o := o||'{"nobig":true}'; end if;
    if coalesce((o->>'shield')::boolean,false) and fx is distinct from 'pierce' then dmg := greatest(0,dmg-30); o := o||'{"shield":false}'; end if;
    hp := (g->>'hp')::int - dmg;
    if hp>0 then o := jsonb_set(o,'{a,hp}',to_jsonb(hp));
    else
      s := s || jsonb_build_object('pts',(s->>'pts')::int + case when (g->>'max')::int>=120 then 2 else 1 end);
      over := (s->>'pts')::int>=3 or jsonb_array_length(o->'bench')=0;
      o := o || jsonb_build_object('a',o->'bench'->0,'bench',(o->'bench') - 0);
    end if;
    done := true;
  elsif kind='end' then done := true;
  else raise exception 'Unknown action'; end if;

  if done then
    s := s || '{"noitem":false,"nobig":false,"zone":null,"boost":0}';
    if not over then o := turn_start(o,true); end if;
  end if;
  update battles q set state = r.state || jsonb_build_object(me_::text,s,foe::text,o,'t',t+done::int),
    turn = case when done then foe else me_ end, status = case when over then 'done' else 'active' end,
    winner = case when over then me_ end where q.id=act.b;
end $$;

revoke execute on function public.turn_start(jsonb,boolean), public.side(uuid), public.accept_v2(bigint), public.act(bigint,text,int,text) from public, anon, authenticated;
grant execute on function public.accept_v2(bigint), public.act(bigint,text,int,text) to authenticated;
