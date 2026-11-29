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

create or replace function pg_temp.as_admin() returns void language plpgsql as $$
begin
    reset role;
    perform set_config('request.jwt.claim.sub', '', false);
end $$;

\set C1 '00000000-0000-0000-0000-000000000002'
\set M1 '00000000-0000-0000-0000-000000000011'

select pg_temp.as_admin();
select pg_temp.expect_error(format($q$insert into public.profiles (id, role, display_name) values (%L, 'animateur', 'Animateur refusé')$q$, '00000000-0000-0000-0000-000000000a01'), 'profiles_no_animateur');
select pg_temp.check_count('aucun compte animateur', (select count(*) from public.profiles where role = 'animateur')::bigint, 0);
select pg_temp.check_count('le chef publie seul : pas de rôle animateur', (select count(*) from public.profiles where id = :'C1' and role = 'chef')::bigint, 1);
select 'TESTS SANS ANIMATEUR OK' as resultat;
