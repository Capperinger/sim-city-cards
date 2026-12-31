-- Run AFTER 07 (once). 1.5x luck every day 7:00-7:15 PM New York time.
create function luck() returns numeric language sql stable set search_path=public as $$
  select case when (now() at time zone 'America/New_York')::time >= '19:00' and (now() at time zone 'America/New_York')::time < '19:15' then 1.5 else 1 end
$$;
revoke execute on function luck() from public, anon, authenticated;
do $$
declare f text := pg_get_functiondef('open_pack(boolean)'::regprocedure); a text[];
begin
  foreach a slice 1 in array array[
    ['random() < 0.0005;','random() < 0.0005*luck(); lk float := luck();'],
    ['else random()*100 end;'||chr(10)||'    rar','else 100-random()*100/lk end;'||chr(10)||'    rar'],
    ['else random()*100 end;'||chr(10)||'      fin','else 100-random()*100/lk end;'||chr(10)||'      fin'],
    ['r := random()*100;'||chr(10)||'      base','r := random()*100/lk;'||chr(10)||'      base'],
    ['<0.12 ','<0.12*lk '],['<0.07 ','<0.07*lk '],['<0.035 ','<0.035*lk ']] loop
    if position(a[1] in f)=0 then raise exception 'missing %', a[1]; end if;
    f := replace(f,a[1],a[2]);
  end loop;
  execute f;
end $$;
