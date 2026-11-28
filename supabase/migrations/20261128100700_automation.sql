alter table public.game_config
    add column day_advance_time time not null default '20:00';

create unique index campaigns_one_running_per_owner
    on public.campaigns (owner_id) where state = 'running';

create table public.daily_reports (
    campaign_id uuid not null references public.campaigns (id) on delete cascade,
    team_id uuid not null references public.teams (id) on delete cascade,
    day smallint not null check (day >= 1),
    content text not null check (char_length(content) between 1 and 2000),
    submitted_at timestamptz not null default now(),
    primary key (campaign_id, team_id, day)
);
alter table public.daily_reports enable row level security;
create policy daily_reports_select on public.daily_reports
    for select to authenticated using (
        team_id = private.my_team_id() or private.can_manage_team(team_id)
    );
grant select on public.daily_reports to authenticated;

create or replace function private.report_window_open(p_now timestamptz, p_timezone text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select (p_now at time zone p_timezone)::time >= time '19:00'
       and (p_now at time zone p_timezone)::time < time '20:00'
$$;

create or replace function private.target_day(
    p_campaign public.campaigns,
    p_now timestamptz,
    p_advance_time time
)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
    select least(
        p_campaign.days,
        ((p_now at time zone p_campaign.timezone)::date - p_campaign.start_date) + 1
        + case when (p_now at time zone p_campaign.timezone)::time >= p_advance_time then 1 else 0 end
    )
$$;

create or replace function private.run_day_end(p_campaign uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_campaign public.campaigns%rowtype;
    v_config public.game_config%rowtype;
    v_team uuid;
    v_state public.team_camp_state%rowtype;
    v_meals integer;
    v_missed integer;
    v_missed_days integer;
    v_blocked timestamptz;
    v_delta integer;
    v_weather public.weather_kind;
begin
    select * into v_campaign from public.campaigns where id = p_campaign for update;
    select * into v_config from public.game_config;

    for v_team in select t.id from public.teams t where t.chef_id = v_campaign.owner_id loop
        v_state := private.lock_camp_state(v_team);
        v_meals := private.meals_possible(v_state.wood, v_state.water, v_state.food);
        v_missed := v_config.meals_per_day - v_meals;
        v_missed_days := case when v_meals = 0 then v_state.missed_meal_days + 1 else 0 end;
        v_blocked := v_state.blocked_since;
        if v_missed_days >= v_config.max_missed_days and v_blocked is null and not v_state.sick then
            v_blocked := now();
        end if;
        v_delta := v_meals * v_config.meal_energy_gain - v_missed * v_config.missed_meal_energy_loss;

        update public.team_camp_state
        set wood = wood - v_meals * (select meal_cost from public.camp_resource_rules where resource = 'wood'),
            water = water - v_meals * (select meal_cost from public.camp_resource_rules where resource = 'water'),
            food = food - v_meals * (select meal_cost from public.camp_resource_rules where resource = 'food'),
            missed_meal_days = v_missed_days,
            blocked_since = v_blocked
        where team_id = v_team;

        update public.team_members
        set energy = greatest(0, least(100, energy + v_delta))
        where team_id = v_team;
    end loop;

    v_weather := (select w from unnest(enum_range(null::public.weather_kind)) as w order by random() limit 1);

    update public.campaigns
    set current_day = current_day + 1, weather = v_weather
    where id = p_campaign;

    return jsonb_build_object('day', v_campaign.current_day + 1, 'weather', v_weather);
end;
$$;

create or replace function public.advance_day(p_campaign uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_campaign public.campaigns%rowtype;
begin
    select * into v_campaign from public.campaigns where id = p_campaign;
    if not found then
        raise exception 'CAMPAGNE_INCONNUE' using errcode = 'P0001';
    end if;
    if not private.can_manage_campaign(p_campaign) then
        raise exception 'NON_AUTORISE' using errcode = '42501';
    end if;
    if v_campaign.state <> 'running' then
        raise exception 'CAMPAGNE_NON_EN_COURS' using errcode = 'P0001';
    end if;
    if v_campaign.current_day >= v_campaign.days then
        raise exception 'DERNIER_JOUR' using errcode = 'P0001';
    end if;
    return private.run_day_end(p_campaign);
end;
$$;

create or replace function public.auto_advance_days()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_campaign_id uuid;
    v_now timestamptz := now();
    v_config public.game_config%rowtype;
    v_campaign public.campaigns%rowtype;
    v_count integer := 0;
begin
    select * into v_config from public.game_config;

    for v_campaign_id in select c.id from public.campaigns c where c.state = 'running' loop
        select * into v_campaign from public.campaigns where id = v_campaign_id;
        while v_campaign.current_day < private.target_day(v_campaign, v_now, v_config.day_advance_time) loop
            perform private.run_day_end(v_campaign_id);
            v_count := v_count + 1;
            select * into v_campaign from public.campaigns where id = v_campaign_id;
        end loop;
    end loop;

    return v_count;
end;
$$;

create or replace function public.auto_mark_sick()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_count integer;
begin
    with marked as (
        update public.team_camp_state s
        set sick = true
        from public.game_config c
        where s.sick = false
          and s.blocked_since is not null
          and now() - s.blocked_since >= make_interval(mins => c.sick_after_minutes)
        returning s.team_id
    )
    select count(*)::integer into v_count from marked;
    return v_count;
end;
$$;

create or replace function public.submit_report(p_content text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_team uuid := private.my_team_id();
    v_campaign public.campaigns%rowtype;
    v_text text := trim(coalesce(p_content, ''));
begin
    if v_team is null then
        raise exception 'NON_MEMBRE' using errcode = '42501';
    end if;
    if char_length(v_text) = 0 then
        raise exception 'RAPPORT_VIDE' using errcode = 'P0001';
    end if;
    if char_length(v_text) > 2000 then
        raise exception 'RAPPORT_TROP_LONG' using errcode = 'P0001';
    end if;

    v_campaign := private.running_campaign_of_team(v_team);
    if v_campaign.id is null then
        raise exception 'AUCUNE_CAMPAGNE' using errcode = 'P0001';
    end if;
    if not private.report_window_open(now(), v_campaign.timezone) then
        raise exception 'RAPPORT_FERME' using errcode = 'P0001';
    end if;

    insert into public.daily_reports (campaign_id, team_id, day, content)
    values (v_campaign.id, v_team, v_campaign.current_day, v_text)
    on conflict (campaign_id, team_id, day)
    do update set content = excluded.content, submitted_at = now();
end;
$$;

do $$
begin
    create extension if not exists pg_cron with schema pg_catalog;
exception when others then
    raise notice 'pg_cron indisponible, planification à activer manuellement : %', sqlerrm;
end;
$$;

do $$
begin
    if exists (select 1 from pg_extension where extname = 'pg_cron') then
        perform cron.schedule('sahavola-auto-jours', '* * * * *', 'select public.auto_advance_days()');
        perform cron.schedule('sahavola-maladie', '* * * * *', 'select public.auto_mark_sick()');
    end if;
end;
$$;

revoke execute on all functions in schema private from public;
revoke execute on function public.auto_advance_days() from public, anon, authenticated;
revoke execute on function public.auto_mark_sick() from public, anon, authenticated;
revoke execute on function public.advance_day(uuid) from public, anon;
grant execute on function public.advance_day(uuid) to authenticated;
revoke execute on function public.submit_report(text) from public, anon;
grant execute on function public.submit_report(text) to authenticated;
