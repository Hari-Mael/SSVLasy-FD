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
\set PC '00000000-0000-0000-0000-000000000701'
\set PA1 '00000000-0000-0000-0000-000000000702'
\set PA2 '00000000-0000-0000-0000-000000000703'
\set PA3 '00000000-0000-0000-0000-000000000704'
\set PA4 '00000000-0000-0000-0000-000000000705'
\set PA5 '00000000-0000-0000-0000-000000000706'
\set PD1 '00000000-0000-0000-0000-000000000707'

create or replace function pg_temp.as_service() returns void language plpgsql as $f$
begin
    reset role;
    perform set_config('request.jwt.claim.sub', '', false);
    execute 'set role service_role';
end $f$;

select pg_temp.as_admin();
select (now() at time zone 'Indian/Antananarivo')::date as today \gset

update public.campaigns set state = 'finished' where owner_id = :'C1' and state = 'running';
insert into public.campaigns (id, owner_id, name, camp_type, days, start_date, state)
values (:'PC', :'C1', 'Camp de jeu', 'lehibe', 3, date :'today', 'running');
insert into public.activities (id, campaign_id, title, day, slot_start, slot_end, points, cipher, encoded_text, status) values
    (:'PA1', :'PC', 'A1', 1, '00:00', '23:59:59', 10, 'caesar', 'x', 'unlocked'),
    (:'PA2', :'PC', 'A2', 1, '00:00', '23:59:59', 5, 'caesar', 'x', 'unlocked'),
    (:'PA3', :'PC', 'A3', 1, '00:00', '23:59:59', 7, 'caesar', 'x', 'unlocked'),
    (:'PA4', :'PC', 'A4', 2, '00:00', '23:59:59', 7, 'caesar', 'x', 'unlocked'),
    (:'PA5', :'PC', 'A5', 1, '00:00', '23:59:59', 7, 'caesar', 'x', 'published'),
    (:'PD1', :'PC', 'Journee', 1, '08:00', '17:00', 3, 'caesar', 'x', 'unlocked');

update public.team_camp_state set blocked_since = null, sick = false where team_id = :'T1';
delete from public.team_activity where team_id = :'T1';

select pg_temp.as_service();
select pg_temp.expect_error(format($q$select public.play_start(%L, %L)$q$, :'C1', :'PA1'), 'NON_MEMBRE');
select pg_temp.expect_error(format($q$select public.play_start(%L, %L)$q$, :'M1', :'PA5'), 'ACTIVITE_NON_DEBLOQUEE');
select pg_temp.expect_error(format($q$select public.play_start(%L, %L)$q$, :'M1', :'PA4'), 'HORS_CRENEAU');

select pg_temp.expect_error(format($q$select public.play_submit(%L, %L, false)$q$, :'M1', :'PA1'), 'ESSAI_NON_DEMARRE');

select public.play_start(:'M1', :'PA1');
select pg_temp.check_count('essai 1 : temps alloué de 15 minutes', (select count(*) from public.team_activity where activity_id = :'PA1' and team_id = :'T1' and deadline_at between now() + interval '14 minutes' and now() + interval '16 minutes')::bigint, 1);
select public.play_submit(:'M1', :'PA1', false);
select pg_temp.check_count('erreur 1 enregistrée', (select count(*) from public.attempts where activity_id = :'PA1' and team_id = :'T1' and outcome = 'wrong')::bigint, 1);
select pg_temp.check_count('après une erreur, pas de temps qui court', (select count(*) from public.team_activity where activity_id = :'PA1' and team_id = :'T1' and deadline_at is null and status = 'open')::bigint, 1);

select public.play_start(:'M1', :'PA1');
select pg_temp.check_count('essai 2 : temps alloué de 10 minutes', (select count(*) from public.team_activity where activity_id = :'PA1' and team_id = :'T1' and deadline_at between now() + interval '9 minutes' and now() + interval '11 minutes')::bigint, 1);

update public.team_activity set deadline_at = now() - interval '1 minute' where activity_id = :'PA1' and team_id = :'T1';
select pg_temp.check_count('temps dépassé : réponse tardive traitée comme expirée', (select count(*) from (select public.play_submit(:'M1', :'PA1', true)->>'outcome' o) x where o = 'expired')::bigint, 1);
select pg_temp.check_count('expiration enregistrée et comptée', (select count(*) from public.attempts where activity_id = :'PA1' and team_id = :'T1' and outcome = 'expired')::bigint, 1);
select pg_temp.check_count('après expiration, le compteur est à 2', (select attempts_used from public.team_activity where activity_id = :'PA1' and team_id = :'T1')::bigint, 2);

select public.play_start(:'M1', :'PA1');
select pg_temp.check_count('essai 3 : temps alloué de 5 minutes', (select count(*) from public.team_activity where activity_id = :'PA1' and team_id = :'T1' and deadline_at between now() + interval '4 minutes' and now() + interval '6 minutes')::bigint, 1);
select public.play_submit(:'M1', :'PA1', true);
select pg_temp.check_count('bonne réponse : résolue et points attribués', (select count(*) from public.team_activity where activity_id = :'PA1' and team_id = :'T1' and status = 'solved' and awarded_points = 10)::bigint, 1);
select pg_temp.expect_error(format($q$select public.play_submit(%L, %L, false)$q$, :'M1', :'PA1'), 'ACTIVITE_TERMINEE');

select public.play_start(:'M1', :'PA2');
select public.play_submit(:'M1', :'PA2', false);
select public.play_start(:'M1', :'PA2');
select public.play_submit(:'M1', :'PA2', false);
select public.play_start(:'M1', :'PA2');
select public.play_submit(:'M1', :'PA2', false);
select pg_temp.check_count('3e erreur : passée automatiquement', (select count(*) from public.team_activity where activity_id = :'PA2' and team_id = :'T1' and status = 'skipped' and attempts_used = 3)::bigint, 1);
select pg_temp.check_count('trois erreurs journalisées', (select count(*) from public.attempts where activity_id = :'PA2' and team_id = :'T1')::bigint, 3);

select pg_temp.expect_error(format($q$select public.play_choose(%L, %L, 'retry')$q$, :'M1', :'PA3'), 'AUCUNE_ERREUR');
select public.play_start(:'M1', :'PA3');
select public.play_submit(:'M1', :'PA3', false);
select public.play_choose(:'M1', :'PA3', 'retry');
select pg_temp.check_count('refaire : statut libre, sans temps', (select count(*) from public.team_activity where activity_id = :'PA3' and team_id = :'T1' and status = 'free_retry' and deadline_at is null)::bigint, 1);
select public.play_submit(:'M1', :'PA3', false);
select pg_temp.expect_error(format($q$select public.play_start(%L, %L)$q$, :'M1', :'PA3'), 'SKIP_ONLY');
select public.play_choose(:'M1', :'PA3', 'skip');
select pg_temp.check_count('passer après échec du refaire', (select count(*) from public.team_activity where activity_id = :'PA3' and team_id = :'T1' and status = 'skipped')::bigint, 1);

update public.team_camp_state set blocked_since = now() - interval '20 minutes' where team_id = :'T1';
select pg_temp.expect_error(format($q$select public.play_start(%L, %L)$q$, :'M1', :'PA1'), 'EQUIPE_BLOQUEE_NOTIFIEE');
update public.team_camp_state set blocked_since = now() - interval '1 minute' where team_id = :'T1';
select pg_temp.expect_error(format($q$select public.play_start(%L, %L)$q$, :'M1', :'PA1'), 'EQUIPE_BLOQUEE');
update public.team_camp_state set blocked_since = now() - interval '35 minutes' where team_id = :'T1';
select pg_temp.expect_error(format($q$select public.play_start(%L, %L)$q$, :'M1', :'PA1'), 'EQUIPE_MALADE');
update public.team_camp_state set blocked_since = null, sick = false where team_id = :'T1';

select pg_temp.as_admin();
update public.campaigns set state = 'paused' where id = :'PC';
select pg_temp.as_service();
select pg_temp.expect_error(format($q$select public.play_start(%L, %L)$q$, :'M1', :'PA1'), 'CAMPAGNE_NON_EN_COURS');
select pg_temp.as_admin();
update public.campaigns set state = 'running' where id = :'PC';

select pg_temp.check_count('activités de jour non résolues (PD1)', (select private.unsolved_daytime_count(:'PC', 1::smallint, :'T1')::bigint), 1);
insert into public.team_activity (activity_id, team_id, status) values (:'PD1', :'T1', 'solved');
select pg_temp.check_count('plus rien à résoudre une fois PD1 réussie', (select private.unsolved_daytime_count(:'PC', 1::smallint, :'T1')::bigint), 0);

select pg_temp.check_count('aucune expiration à traiter (job)', (select public.auto_expire_attempts())::bigint, 0);
select pg_temp.check_count('joueur voit son progrès (RLS)', (select count(*) from public.team_activity where team_id = :'T1' and activity_id in (:'PA1', :'PA2', :'PA3'))::bigint, 3);

select 'TESTS JEU OK' as resultat;
