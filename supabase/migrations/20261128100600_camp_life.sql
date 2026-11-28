alter table public.game_config
    add column meals_per_day integer not null default 3 check (meals_per_day > 0),
    add column meal_energy_gain integer not null default 20,
    add column missed_meal_energy_loss integer not null default 25,
    add column max_missed_days integer not null default 2 check (max_missed_days > 0),
    add column notify_after_minutes integer not null default 15 check (notify_after_minutes > 0),
    add column sick_after_minutes integer not null default 30 check (sick_after_minutes > 0),
    add column wood_night_reserve integer not null default 15 check (wood_night_reserve >= 0);

create table public.camp_resource_rules (
    resource public.camp_resource primary key,
    yield_amount integer not null check (yield_amount > 0),
    meal_cost integer not null check (meal_cost > 0)
);
insert into public.camp_resource_rules (resource, yield_amount, meal_cost) values
    ('wood', 45, 10), ('water', 30, 10), ('food', 15, 5);

create table public.camp_capacities (
    camp_type public.camp_type not null,
    resource public.camp_resource not null,
    capacity integer not null check (capacity > 0),
    primary key (camp_type, resource)
);
insert into public.camp_capacities (camp_type, resource, capacity) values
    ('tselatra', 'wood', 90), ('tselatra', 'water', 60), ('tselatra', 'food', 30),
    ('lehibe', 'wood', 135), ('lehibe', 'water', 90), ('lehibe', 'food', 45),
    ('feno', 'wood', 180), ('feno', 'water', 120), ('feno', 'food', 60);

alter table public.camp_resource_rules enable row level security;
alter table public.camp_capacities enable row level security;
create policy camp_resource_rules_read on public.camp_resource_rules
    for select to authenticated using (true);
create policy camp_capacities_read on public.camp_capacities
    for select to authenticated using (true);
grant select on public.camp_resource_rules, public.camp_capacities to authenticated;

create or replace function private.lock_camp_state(p_team uuid)
returns public.team_camp_state
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_state public.team_camp_state%rowtype;
begin
    insert into public.team_camp_state (team_id) values (p_team) on conflict do nothing;
    select * into v_state from public.team_camp_state where team_id = p_team for update;
    return v_state;
end;
$$;

create or replace function private.meals_possible(p_wood integer, p_water integer, p_food integer)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
    select least(
        (select meals_per_day from public.game_config),
        greatest(0, p_wood - (select wood_night_reserve from public.game_config))
            / (select meal_cost from public.camp_resource_rules where resource = 'wood'),
        p_water / (select meal_cost from public.camp_resource_rules where resource = 'water'),
        p_food / (select meal_cost from public.camp_resource_rules where resource = 'food')
    )
$$;

create or replace function private.running_campaign_of_team(p_team uuid)
returns public.campaigns
language sql
stable
security definer
set search_path = ''
as $$
    select c.* from public.campaigns c
    join public.teams t on t.chef_id = c.owner_id
    where t.id = p_team and c.state = 'running'
    order by c.created_at desc
    limit 1
$$;

create or replace function public.collect_resource(p_resource public.camp_resource)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_team uuid := private.my_team_id();
    v_campaign public.campaigns%rowtype;
    v_state public.team_camp_state%rowtype;
    v_yield integer;
    v_capacity integer;
    v_current integer;
    v_gained integer;
begin
    if v_team is null then
        raise exception 'NON_MEMBRE' using errcode = '42501';
    end if;

    v_campaign := private.running_campaign_of_team(v_team);
    if v_campaign.id is null then
        raise exception 'AUCUNE_CAMPAGNE' using errcode = 'P0001';
    end if;

    if exists (
        select 1 from public.team_day_actions
        where team_id = v_team and campaign_id = v_campaign.id
          and day = v_campaign.current_day and resource = p_resource
    ) then
        raise exception 'COLLECTE_DEJA_FAITE' using errcode = 'P0001';
    end if;

    v_state := private.lock_camp_state(v_team);
    if v_state.sick or v_state.blocked_since is not null then
        raise exception 'EQUIPE_BLOQUEE' using errcode = 'P0001';
    end if;

    select yield_amount into v_yield from public.camp_resource_rules where resource = p_resource;
    select capacity into v_capacity from public.camp_capacities
        where camp_type = v_campaign.camp_type and resource = p_resource;
    v_current := case p_resource
        when 'wood' then v_state.wood
        when 'water' then v_state.water
        else v_state.food
    end;
    v_gained := least(v_yield, v_capacity - v_current);
    if v_gained <= 0 then
        raise exception 'STOCK_PLEIN' using errcode = 'P0001';
    end if;

    update public.team_camp_state
    set wood = case when p_resource = 'wood' then wood + v_gained else wood end,
        water = case when p_resource = 'water' then water + v_gained else water end,
        food = case when p_resource = 'food' then food + v_gained else food end
    where team_id = v_team;

    insert into public.team_day_actions (team_id, campaign_id, day, resource)
    values (v_team, v_campaign.id, v_campaign.current_day, p_resource);

    return v_gained;
end;
$$;

create or replace function public.read_my_camp()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_team uuid := private.my_team_id();
    v_campaign public.campaigns%rowtype;
    v_state public.team_camp_state%rowtype;
    v_elapsed interval;
    v_status text;
begin
    if v_team is null then
        raise exception 'NON_MEMBRE' using errcode = '42501';
    end if;

    v_campaign := private.running_campaign_of_team(v_team);
    if v_campaign.id is null then
        raise exception 'AUCUNE_CAMPAGNE' using errcode = 'P0001';
    end if;

    v_state := private.lock_camp_state(v_team);

    if v_state.sick then
        v_status := 'sick';
    elsif v_state.blocked_since is null then
        v_status := 'normal';
    else
        v_elapsed := now() - v_state.blocked_since;
        if v_elapsed >= make_interval(mins => (select sick_after_minutes from public.game_config)) then
            v_status := 'sick';
            update public.team_camp_state set sick = true where team_id = v_team;
        elsif v_elapsed >= make_interval(mins => (select notify_after_minutes from public.game_config)) then
            v_status := 'notified';
        else
            v_status := 'blocked';
        end if;
    end if;

    return jsonb_build_object(
        'campaign_id', v_campaign.id,
        'day', v_campaign.current_day,
        'weather', v_campaign.weather,
        'camp_type', v_campaign.camp_type,
        'wood', v_state.wood,
        'water', v_state.water,
        'food', v_state.food,
        'status', v_status,
        'actions_done', coalesce((
            select jsonb_agg(a.resource order by a.resource)
            from public.team_day_actions a
            where a.team_id = v_team and a.campaign_id = v_campaign.id
              and a.day = v_campaign.current_day
        ), '[]'::jsonb)
    );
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
    v_team uuid;
    v_state public.team_camp_state%rowtype;
    v_config public.game_config%rowtype;
    v_meals integer;
    v_missed integer;
    v_missed_days integer;
    v_blocked timestamptz;
    v_delta integer;
    v_weather public.weather_kind;
begin
    select * into v_campaign from public.campaigns where id = p_campaign for update;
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

create or replace function public.set_weather(p_campaign uuid, p_weather public.weather_kind)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not private.can_manage_campaign(p_campaign) then
        raise exception 'NON_AUTORISE' using errcode = '42501';
    end if;
    update public.campaigns set weather = p_weather where id = p_campaign;
end;
$$;

create or replace function public.set_camp_type(p_campaign uuid, p_camp_type public.camp_type)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_max_days integer;
begin
    if not private.can_manage_campaign(p_campaign) then
        raise exception 'NON_AUTORISE' using errcode = '42501';
    end if;
    v_max_days := case p_camp_type when 'tselatra' then 3 when 'lehibe' then 5 else 11 end;
    if (select days from public.campaigns where id = p_campaign) > v_max_days then
        raise exception 'CAMP_TROP_LONG' using errcode = 'P0001';
    end if;
    update public.campaigns set camp_type = p_camp_type where id = p_campaign;
end;
$$;

create or replace function public.unblock_team(p_team uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_owner uuid;
begin
    select chef_id into v_owner from public.teams where id = p_team;
    if v_owner is null then
        raise exception 'EQUIPE_INCONNUE' using errcode = 'P0001';
    end if;
    if not (private.is_super_admin() or auth.uid() = v_owner) then
        raise exception 'NON_AUTORISE' using errcode = '42501';
    end if;
    perform private.lock_camp_state(p_team);
    update public.team_camp_state
    set missed_meal_days = 0, blocked_since = null, sick = false
    where team_id = p_team;
end;
$$;

revoke execute on all functions in schema private from public;
revoke execute on function public.collect_resource(public.camp_resource) from public, anon;
grant execute on function public.collect_resource(public.camp_resource) to authenticated;
revoke execute on function public.read_my_camp() from public, anon;
grant execute on function public.read_my_camp() to authenticated;
revoke execute on function public.advance_day(uuid) from public, anon;
grant execute on function public.advance_day(uuid) to authenticated;
revoke execute on function public.set_weather(uuid, public.weather_kind) from public, anon;
grant execute on function public.set_weather(uuid, public.weather_kind) to authenticated;
revoke execute on function public.set_camp_type(uuid, public.camp_type) from public, anon;
grant execute on function public.set_camp_type(uuid, public.camp_type) to authenticated;
revoke execute on function public.unblock_team(uuid) from public, anon;
grant execute on function public.unblock_team(uuid) to authenticated;
