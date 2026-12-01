\set ON_ERROR_STOP 1
create or replace function pg_temp.expect_error(stmt text, msg text) returns void language plpgsql as $$
begin
    execute stmt;
    raise exception 'ATTENDU ERREUR "%" mais succès : %', msg, stmt;
exception when others then
    if sqlerrm not like '%' || msg || '%' then
        raise exception 'MAUVAISE ERREUR (attendu "%") : % sur %', msg, sqlerrm, stmt;
    end if;
    raise notice 'OK erreur attendue : %', msg;
end $$;

create or replace function pg_temp.check_count(label text, actual bigint, expected bigint) returns void language plpgsql as $$
begin
    if actual <> expected then
        raise exception 'ECHEC % : attendu %, obtenu %', label, expected, actual;
    end if;
    raise notice 'OK % = %', label, actual;
end $$;

create or replace function pg_temp.as_user(uid uuid) returns void language plpgsql as $$
begin
    perform set_config('request.jwt.claim.sub', coalesce(uid::text, ''), false);
    execute case when uid is null then 'set role anon' else 'set role authenticated' end;
end $$;

create or replace function pg_temp.as_admin() returns void language plpgsql as $$
begin
    reset role;
    perform set_config('request.jwt.claim.sub', '', false);
end $$;


\set C1 '00000000-0000-0000-0000-000000000002'
\set M1 '00000000-0000-0000-0000-000000000011'
\set M2 '00000000-0000-0000-0000-000000000012'
\set T1 '00000000-0000-0000-0000-000000000101'
\set CF '00000000-0000-0000-0000-000000000a0f'

select pg_temp.as_admin();
select (now() at time zone 'Indian/Antananarivo')::date as today \gset
update public.campaigns set state = 'finished' where owner_id = :'C1' and state = 'running';
insert into public.campaigns (id, owner_id, name, camp_type, days, start_date, state, current_day, weather)
values (:'CF', :'C1', 'Camp feu', 'lehibe', 3, date :'today', 'running', 1, 'chaleur');
update public.team_camp_state set fire = 0, blocked_since = null, sick = false where team_id = :'T1';
delete from public.team_day_actions where team_id = :'T1';

select pg_temp.as_user(:'M1');
select public.collect_resource('fire');
select pg_temp.check_count('collecte du feu : 30', (select fire from public.team_camp_state where team_id = :'T1')::bigint, 30);
select pg_temp.expect_error($q$select public.collect_resource('fire')$q$, 'COLLECTE_DEJA_FAITE');
select pg_temp.check_count('lecture : le feu apparaît dans les stocks', (select (public.read_my_camp()->>'feu')::bigint), 30);
select pg_temp.check_count('lecture : la corvée feu est marquée faite', (select count(*) from (select jsonb_array_elements_text(public.read_my_camp()->'actions_done') a) x where a = 'fire')::bigint, 1);

select pg_temp.as_admin();
update public.campaigns set current_day = 2 where id = :'CF';
update public.team_camp_state set fire = 135 where team_id = :'T1';
select pg_temp.as_user(:'M1');
select pg_temp.expect_error($q$select public.collect_resource('fire')$q$, 'STOCK_PLEIN');

select pg_temp.as_user(:'M2');
select pg_temp.check_count('résumé du rapporteur : feu inclus', (select (public.read_day_summary()->'stocks'->>'feu')::bigint), 135);

select pg_temp.as_admin();
select 'TESTS FEU OK' as resultat;
