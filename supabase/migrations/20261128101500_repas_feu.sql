create or replace function private.meals_possible(
    p_wood integer,
    p_water integer,
    p_food integer,
    p_fire integer
)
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
        p_food / (select meal_cost from public.camp_resource_rules where resource = 'food'),
        p_fire / (select meal_cost from public.camp_resource_rules where resource = 'fire')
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
        v_meals := private.meals_possible(v_state.wood, v_state.water, v_state.food, v_state.fire);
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
            fire = fire - v_meals * (select meal_cost from public.camp_resource_rules where resource = 'fire'),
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

drop function private.meals_possible(integer, integer, integer);
