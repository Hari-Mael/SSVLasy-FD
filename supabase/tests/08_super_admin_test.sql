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


\set S '00000000-0000-0000-0000-000000000001'
\set C1 '00000000-0000-0000-0000-000000000002'
\set C2 '00000000-0000-0000-0000-000000000003'
\set M1 '00000000-0000-0000-0000-000000000011'

select pg_temp.as_admin();
select count(*) as nb_equipes_c2 from public.teams where chef_id = :'C2' \gset

select pg_temp.as_user(:'S');
select public.create_team('Équipe créée par le super admin', :'C2');
select pg_temp.check_count('super admin crée une équipe pour un chef', (select count(*) from public.teams where chef_id = :'C2')::bigint, :nb_equipes_c2 + 1);
select pg_temp.expect_error($q$select public.create_team('Sans chef')$q$, 'CHEF_REQUIS');
select public.create_campaign('Camp du super admin', 'feno', 2, current_date, 'Indian/Antananarivo', :'C2');
select pg_temp.check_count('super admin crée une campagne pour un chef', (select count(*) from public.campaigns where owner_id = :'C2' and name = 'Camp du super admin')::bigint, 1);
select pg_temp.expect_error($q$select public.create_campaign('Sans chef', 'feno', 2, current_date)$q$, 'CHEF_REQUIS');

select pg_temp.as_user(:'C1');
select pg_temp.expect_error(format($q$select public.create_team('Interdite', %L)$q$, :'C2'), 'NON_AUTORISE');
select pg_temp.expect_error(format($q$select public.create_campaign('Interdite', 'feno', 2, current_date, 'Indian/Antananarivo', %L)$q$, :'C2'), 'NON_AUTORISE');
select pg_temp.expect_error(format($q$select public.create_team('Quatrième équipe', %L)$q$, :'C1'), 'QUOTA_TEAMS_PER_CHEF');

select pg_temp.as_user(:'M1');
select pg_temp.expect_error($q$select public.create_team('Membre')$q$, 'REAL_CHEF_REQUIRED');

select pg_temp.as_admin();
select 'TESTS POUVOIRS SUPER ADMIN OK' as resultat;
