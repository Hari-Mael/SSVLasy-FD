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
\set T1 '00000000-0000-0000-0000-000000000101'
\set CR '00000000-0000-0000-0000-000000000b0e'

select pg_temp.as_admin();
select (now() at time zone 'Indian/Antananarivo')::date as today \gset
update public.campaigns set state = 'finished' where owner_id = :'C1' and state = 'running';
insert into public.campaigns (id, owner_id, name, camp_type, days, start_date, state, current_day, weather)
values (:'CR', :'C1', 'Camp repas', 'lehibe', 3, date :'today', 'running', 1, 'chaleur');

select pg_temp.check_count('sans feu, aucun repas possible', (select private.meals_possible(100, 50, 20, 0)::bigint), 0);
select pg_temp.check_count('avec 25 de feu, 2 repas possibles', (select private.meals_possible(100, 50, 20, 25)::bigint), 2);

update public.team_camp_state set wood = 100, water = 50, food = 20, fire = 0, missed_meal_days = 0, blocked_since = null, sick = false where team_id = :'T1';
select pg_temp.as_user(:'C1');
select public.advance_day(:'CR');
select pg_temp.check_count('jour sans feu : pas de cuisson, bois intact', (select wood from public.team_camp_state where team_id = :'T1')::bigint, 100);
select pg_temp.check_count('jour sans feu : repas manqués comptés', (select missed_meal_days from public.team_camp_state where team_id = :'T1')::bigint, 1);

select pg_temp.as_admin();
update public.team_camp_state set fire = 25 where team_id = :'T1';
select pg_temp.as_user(:'C1');
select public.advance_day(:'CR');
select pg_temp.check_count('avec feu : 2 repas, bois 80', (select wood from public.team_camp_state where team_id = :'T1')::bigint, 80);
select pg_temp.check_count('avec feu : le feu est consommé (25 - 2 x 10 = 5)', (select fire from public.team_camp_state where team_id = :'T1')::bigint, 5);
select pg_temp.check_count('avec feu : plus de jour manqué', (select missed_meal_days from public.team_camp_state where team_id = :'T1')::bigint, 0);

select pg_temp.as_admin();
select 'TESTS REPAS ET FEU OK' as resultat;
