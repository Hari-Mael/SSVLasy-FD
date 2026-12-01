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
\set T1 '00000000-0000-0000-0000-000000000101'
\set CL '00000000-0000-0000-0000-000000000901'

select pg_temp.as_admin();
select (now() at time zone 'Indian/Antananarivo')::date as today \gset

select pg_temp.check_count('fenêtre rapport : 19h30 locale ouverte', (select count(*) from (select private.report_window_open('2026-12-01 16:30+00', 'Indian/Antananarivo') b) x where b), 1);
select pg_temp.check_count('fenêtre rapport : 10h locale fermée', (select count(*) from (select private.report_window_open('2026-12-01 07:00+00', 'Indian/Antananarivo') b) x where b), 0);
select pg_temp.check_count('fenêtre rapport : 19h00 exactement ouverte', (select count(*) from (select private.report_window_open('2026-12-01 16:00+00', 'Indian/Antananarivo') b) x where b), 1);
select pg_temp.check_count('fenêtre rapport : 20h00 exactement fermée', (select count(*) from (select private.report_window_open('2026-12-01 17:00+00', 'Indian/Antananarivo') b) x where b), 0);

update public.campaigns set state = 'finished' where owner_id = :'C1' and state = 'running';
insert into public.campaigns (id, owner_id, name, camp_type, days, start_date, state, current_day, weather)
values (:'CL', :'C1', 'Camp auto', 'lehibe', 5, (:'today'::date - 1), 'running', 1, 'chaleur');
update public.game_config set day_advance_time = '00:00';
update public.team_camp_state set wood = 100, water = 50, food = 20, fire = 1000, missed_meal_days = 0, blocked_since = null, sick = false where team_id = :'T1';
update public.team_members set energy = 100 where team_id = :'T1';

select public.auto_advance_days();
select pg_temp.check_count('passage automatique : 2 jours rattrapés (jour 3)', (select current_day from public.campaigns where id = :'CL')::bigint, 3);
select pg_temp.check_count('repas traités une seule fois par jour : bois 60', (select wood from public.team_camp_state where team_id = :'T1')::bigint, 60);
select public.auto_advance_days();
select pg_temp.check_count('relance sans effet : toujours jour 3', (select current_day from public.campaigns where id = :'CL')::bigint, 3);

update public.campaigns set start_date = :'today'::date + 1, current_day = 1 where id = :'CL';
update public.game_config set day_advance_time = '23:59:59';
select public.auto_advance_days();
select pg_temp.check_count('pas de passage avant le début de la campagne', (select current_day from public.campaigns where id = :'CL')::bigint, 1);
update public.game_config set day_advance_time = '20:00';

update public.team_camp_state set blocked_since = now() - interval '31 minutes', sick = false where team_id = :'T1';
select public.auto_mark_sick();
select pg_temp.check_count('maladie automatique après 30 min', (select count(*) from public.team_camp_state where team_id = :'T1' and sick), 1);
update public.team_camp_state set blocked_since = null, sick = false where team_id = :'T1';

select pg_temp.as_admin();
update public.team_members set is_rapporteur = true where user_id = :'M1';
select pg_temp.as_user(:'M1');
select pg_temp.expect_error($q$select public.submit_report('   ')$q$, 'RAPPORT_VIDE');
select pg_temp.expect_error(format($q$select public.submit_report(%L)$q$, repeat('a', 2001)), 'RAPPORT_TROP_LONG');
select pg_temp.check_count('aucun rapport enregistré sans fenêtre valide', (select count(*) from public.daily_reports)::bigint, 0);
select pg_temp.as_user(:'C1');
select pg_temp.expect_error($q$select public.submit_report('Rapport du chef')$q$, 'NON_MEMBRE');

select pg_temp.as_admin();
select 'TESTS AUTOMATISATION OK' as resultat;
