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
\set AN '00000000-0000-0000-0000-000000000a01'
\set CL '00000000-0000-0000-0000-000000000901'
\set AC '00000000-0000-0000-0000-000000000a11'
\set AC2 '00000000-0000-0000-0000-000000000a12'
\set CAMP2 '00000000-0000-0000-0000-000000000202'

select pg_temp.as_admin();
insert into auth.users (id) values (:'AN');
insert into public.profiles (id, role, display_name, animator_of) values (:'AN', 'animateur', 'Animateur test', :'C1');

select pg_temp.expect_error(format($q$insert into public.profiles (id, role, display_name, animator_of) values (%L, 'animateur', 'Sans chef', %L)$q$, '00000000-0000-0000-0000-000000000a02', :'M1'), 'ANIMATEUR_SANS_CHEF');

insert into public.activities (id, campaign_id, title, day, slot_start, slot_end, points, cipher, encoded_text, status) values
    (:'AC', :'CL', 'Brouillon animateur', 1, '09:00', '10:00', 5, 'caesar', 'x', 'draft'),
    (:'AC2', :'CAMP2', 'Brouillon autre chef', 1, '09:00', '10:00', 5, 'caesar', 'x', 'draft');

select count(*) as nb_campagnes_c1 from public.campaigns where owner_id = :'C1' \gset
select pg_temp.as_user(:'AN');
select pg_temp.check_count('animateur voit toutes les campagnes de son chef', (select count(*) from public.campaigns where owner_id = :'C1')::bigint, :nb_campagnes_c1);
select pg_temp.check_count('animateur ne voit pas les campagnes d un autre chef', (select count(*) from public.campaigns where owner_id = :'C2')::bigint, 0);
select pg_temp.check_count('animateur voit les brouillons de son chef', (select count(*) from public.activities where id = :'AC')::bigint, 1);
select pg_temp.check_count('animateur ne voit pas les brouillons d un autre chef', (select count(*) from public.activities where id = :'AC2')::bigint, 0);
select pg_temp.check_count('animateur ne voit aucun secret', (select count(*) from public.activity_secrets)::bigint, 0);
select pg_temp.expect_error($q$select public.create_team('Interdit')$q$, 'REAL_CHEF_REQUIRED');
select pg_temp.expect_error($q$select public.create_campaign('Interdit', 'feno', 2, current_date)$q$, 'REAL_CHEF_REQUIRED');
select pg_temp.expect_error(format($q$select public.transition_campaign(%L, 'scheduled')$q$, :'CL'), 'NON_AUTORISE');
select pg_temp.expect_error(format($q$select public.unblock_team(%L)$q$, '00000000-0000-0000-0000-000000000101'), 'NON_AUTORISE');
select pg_temp.expect_error(format($q$select public.publish_activity(%L)$q$, :'AC2'), 'NON_AUTORISE');
select public.publish_activity(:'AC');
select pg_temp.check_count('animateur publie une activité de son chef', (select count(*) from public.activities where id = :'AC' and status = 'published')::bigint, 1);

select pg_temp.as_admin();
select pg_temp.check_count('activité publiée visible (état confirmé)', (select count(*) from public.activities where id = :'AC' and status = 'published')::bigint, 1);
select 'TESTS ANIMATEUR OK' as resultat;
