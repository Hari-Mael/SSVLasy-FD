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
\set C2 '00000000-0000-0000-0000-000000000003'
\set M1 '00000000-0000-0000-0000-000000000011'
\set T1 '00000000-0000-0000-0000-000000000101'
\set CL '00000000-0000-0000-0000-000000000801'

select pg_temp.as_admin();
select (now() at time zone 'Indian/Antananarivo')::date as today \gset

update public.campaigns set state = 'finished' where owner_id = :'C1' and state = 'running';
insert into public.campaigns (id, owner_id, name, camp_type, days, start_date, state, current_day, weather)
values (:'CL', :'C1', 'Camp vie', 'lehibe', 5, date :'today', 'running', 1, 'chaleur');

update public.team_camp_state set wood = 0, water = 0, food = 0, missed_meal_days = 0, blocked_since = null, sick = false where team_id = :'T1';
update public.team_members set energy = 100 where team_id = :'T1';
delete from public.team_day_actions where team_id = :'T1';

select pg_temp.as_user(:'M1');
select public.collect_resource('wood');
select pg_temp.check_count('collecte du bois : 45', (select wood from public.team_camp_state where team_id = :'T1')::bigint, 45);
select pg_temp.expect_error($q$select public.collect_resource('wood')$q$, 'COLLECTE_DEJA_FAITE');
select public.collect_resource('water');
select public.collect_resource('food');
select pg_temp.check_count('eau 30 et nourriture 15', (select (water + food) from public.team_camp_state where team_id = :'T1')::bigint, 45);
select pg_temp.check_count('lecture : 3 actions faites', (select jsonb_array_length(public.read_my_camp()->'actions_done'))::bigint, 3);
select pg_temp.check_count('lecture : statut normal', (select count(*) from (select public.read_my_camp()->>'status' s) x where s = 'normal'), 1);

select pg_temp.as_user(:'C2');
select pg_temp.expect_error(format($q$select public.advance_day(%L)$q$, :'CL'), 'NON_AUTORISE');
select pg_temp.as_user(:'M1');
select pg_temp.expect_error(format($q$select public.advance_day(%L)$q$, :'CL'), 'NON_AUTORISE');

select pg_temp.as_admin();
update public.team_camp_state set wood = 100, water = 50, food = 20, fire = 1000 where team_id = :'T1';
update public.team_members set energy = 40 where team_id = :'T1';
select pg_temp.as_user(:'C1');
select public.advance_day(:'CL');
select pg_temp.check_count('jour 1 : 3 repas, bois 70', (select wood from public.team_camp_state where team_id = :'T1')::bigint, 70);
select pg_temp.check_count('jour 1 : eau 20, nourriture 5', (select (water * 1000 + food) from public.team_camp_state where team_id = :'T1')::bigint, 20005);
select pg_temp.check_count('jour 1 : énergie +60 plafonnée à 100', (select min(energy) from public.team_members where team_id = :'T1')::bigint, 100);

select public.advance_day(:'CL');
select pg_temp.check_count('jour 2 : 1 repas, bois 60', (select wood from public.team_camp_state where team_id = :'T1')::bigint, 60);
select pg_temp.check_count('jour 2 : énergie 100 - 30 = 70', (select min(energy) from public.team_members where team_id = :'T1')::bigint, 70);

select public.advance_day(:'CL');
select pg_temp.check_count('jour 3 : aucun repas, 1 jour manqué', (select missed_meal_days from public.team_camp_state where team_id = :'T1')::bigint, 1);
select pg_temp.check_count('jour 3 : pas encore bloquée', (select count(*) from public.team_camp_state where team_id = :'T1' and blocked_since is null), 1);

select public.advance_day(:'CL');
select pg_temp.check_count('jour 4 : 2 jours manqués : équipe bloquée', (select count(*) from public.team_camp_state where team_id = :'T1' and blocked_since is not null), 1);
select pg_temp.check_count('jour 4 : énergie plancher 0', (select min(energy) from public.team_members where team_id = :'T1')::bigint, 0);
select pg_temp.expect_error(format($q$select public.advance_day(%L)$q$, :'CL'), 'DERNIER_JOUR');

select pg_temp.as_user(:'M1');
select pg_temp.expect_error($q$select public.collect_resource('wood')$q$, 'EQUIPE_BLOQUEE');
select pg_temp.check_count('statut bloqué', (select count(*) from (select public.read_my_camp()->>'status' s) x where s = 'blocked'), 1);

select pg_temp.as_admin();
update public.team_camp_state set blocked_since = now() - interval '20 minutes' where team_id = :'T1';
select pg_temp.as_user(:'M1');
select pg_temp.check_count('statut notifié après 15 min', (select count(*) from (select public.read_my_camp()->>'status' s) x where s = 'notified'), 1);

select pg_temp.as_admin();
update public.team_camp_state set blocked_since = now() - interval '35 minutes' where team_id = :'T1';
select pg_temp.as_user(:'M1');
select pg_temp.check_count('statut malade après 30 min', (select count(*) from (select public.read_my_camp()->>'status' s) x where s = 'sick'), 1);
select pg_temp.as_admin();
select pg_temp.check_count('maladie enregistrée', (select count(*) from public.team_camp_state where team_id = :'T1' and sick), 1);

select pg_temp.as_user(:'M1');
select pg_temp.expect_error(format($q$select public.unblock_team(%L)$q$, :'T1'), 'NON_AUTORISE');
select pg_temp.as_user(:'C2');
select pg_temp.expect_error(format($q$select public.unblock_team(%L)$q$, :'T1'), 'NON_AUTORISE');
select pg_temp.as_user(:'C1');
select public.unblock_team(:'T1');
select pg_temp.check_count('déblocage : plus de blocage ni maladie', (select count(*) from public.team_camp_state where team_id = :'T1' and blocked_since is null and not sick and missed_meal_days = 0), 1);
select pg_temp.check_count('déblocage : le bois est conservé', (select wood from public.team_camp_state where team_id = :'T1')::bigint, 60);

select pg_temp.as_admin();
update public.team_camp_state set wood = 135 where team_id = :'T1';
select pg_temp.as_user(:'M1');
select pg_temp.expect_error($q$select public.collect_resource('wood')$q$, 'STOCK_PLEIN');
select pg_temp.as_admin();
update public.team_camp_state set wood = 105 where team_id = :'T1';
select pg_temp.as_user(:'M1');
select pg_temp.check_count('collecte partielle plafonnée : +30', (select public.collect_resource('wood'))::bigint, 30);

select pg_temp.as_user(:'M1');
select pg_temp.expect_error(format($q$select public.set_weather(%L, 'pluvieux')$q$, :'CL'), 'NON_AUTORISE');
select pg_temp.as_user(:'C1');
select public.set_weather(:'CL', 'pluvieux');
select pg_temp.check_count('météo modifiée par le chef', (select count(*) from public.campaigns where id = :'CL' and weather = 'pluvieux'), 1);
select pg_temp.expect_error(format($q$select public.set_camp_type(%L, 'tselatra')$q$, :'CL'), 'CAMP_TROP_LONG');
select public.set_camp_type(:'CL', 'feno');
select pg_temp.check_count('type de camp changé : feno', (select count(*) from public.campaigns where id = :'CL' and camp_type = 'feno'), 1);

select pg_temp.as_admin();
select 'TESTS VIE DU CAMP OK' as resultat;
