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
\set M2 '00000000-0000-0000-0000-000000000012'
\set X1 '00000000-0000-0000-0000-000000000013'
\set T1 '00000000-0000-0000-0000-000000000101'

select pg_temp.as_admin();
update public.team_members set is_rapporteur = false where team_id = :'T1';

select pg_temp.as_user(:'C2');
select pg_temp.expect_error(format($q$select public.designate_rapporteur(%L)$q$, :'M1'), 'NON_AUTORISE');

select pg_temp.as_user(:'C1');
select public.designate_rapporteur(:'M1');
select pg_temp.check_count('chef désigne un rapporteur', (select count(*) from public.team_members where team_id = :'T1' and is_rapporteur)::bigint, 1);
select public.designate_rapporteur(:'M2');
select pg_temp.check_count('un seul rapporteur par équipe : le précédent est remplacé', (select count(*) from public.team_members where team_id = :'T1' and is_rapporteur)::bigint, 1);
select pg_temp.check_count('le nouveau rapporteur est bien M2', (select count(*) from public.team_members where user_id = :'M2' and is_rapporteur)::bigint, 1);
select pg_temp.expect_error(format($q$select public.designate_rapporteur(%L)$q$, :'C1'), 'MEMBRE_INCONNU');

select pg_temp.as_user(:'M1');
select pg_temp.expect_error($q$select public.submit_report('Rapport de M1')$q$, 'NON_RAPPORTEUR');
select pg_temp.expect_error($q$select public.read_day_summary()$q$, 'NON_RAPPORTEUR');

select pg_temp.as_user(:'M2');
select pg_temp.expect_error($q$select public.submit_report('   ')$q$, 'RAPPORT_VIDE');
select pg_temp.check_count('résumé de la journée lisible par le rapporteur', (select count(*) from (select public.read_day_summary() ? 'activites' and public.read_day_summary() ? 'corvees' and public.read_day_summary() ? 'stocks' ok) x where ok)::bigint, 1);

select pg_temp.as_user(:'C1');
select pg_temp.expect_error($q$select public.submit_report('Rapport du chef')$q$, 'NON_MEMBRE');

select pg_temp.as_admin();
select 'TESTS RAPPORTEUR OK' as resultat;
