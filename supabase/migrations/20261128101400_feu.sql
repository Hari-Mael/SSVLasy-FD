alter table public.team_camp_state
    add column fire integer not null default 0 check (fire >= 0);

insert into public.camp_resource_rules (resource, yield_amount, meal_cost) values
    ('fire', 30, 10);

insert into public.camp_capacities (camp_type, resource, capacity) values
    ('tselatra', 'fire', 90), ('lehibe', 'fire', 135), ('feno', 'fire', 180);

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
        when 'fire' then v_state.fire
        else v_state.food
    end;
    v_gained := least(v_yield, v_capacity - v_current);
    if v_gained <= 0 then
        raise exception 'STOCK_PLEIN' using errcode = 'P0001';
    end if;

    update public.team_camp_state
    set wood = case when p_resource = 'wood' then wood + v_gained else wood end,
        water = case when p_resource = 'water' then water + v_gained else water end,
        food = case when p_resource = 'food' then food + v_gained else food end,
        fire = case when p_resource = 'fire' then fire + v_gained else fire end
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
        'feu', v_state.fire,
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

create or replace function public.read_day_summary()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_team uuid := private.my_team_id();
    v_campaign public.campaigns%rowtype;
begin
    if v_team is null then
        raise exception 'NON_MEMBRE' using errcode = '42501';
    end if;
    if not exists (
        select 1 from public.team_members
        where user_id = auth.uid() and is_rapporteur
    ) then
        raise exception 'NON_RAPPORTEUR' using errcode = '42501';
    end if;

    v_campaign := private.running_campaign_of_team(v_team);
    if v_campaign.id is null then
        raise exception 'AUCUNE_CAMPAGNE' using errcode = 'P0001';
    end if;

    return jsonb_build_object(
        'jour', v_campaign.current_day,
        'activites', coalesce((
            select jsonb_agg(jsonb_build_object(
                'titre', a.title,
                'statut', p.status,
                'essais', p.attempts_used,
                'points', p.awarded_points
            ) order by a.slot_start)
            from public.activities a
            left join public.team_activity p
                on p.activity_id = a.id and p.team_id = v_team
            where a.campaign_id = v_campaign.id
              and a.day = v_campaign.current_day
              and a.status <> 'draft'
        ), '[]'::jsonb),
        'corvees', coalesce((
            select jsonb_agg(a.resource order by a.resource)
            from public.team_day_actions a
            where a.team_id = v_team and a.campaign_id = v_campaign.id
              and a.day = v_campaign.current_day
        ), '[]'::jsonb),
        'stocks', coalesce((
            select jsonb_build_object(
                'bois', s.wood, 'eau', s.water, 'nourriture', s.food, 'feu', s.fire)
            from public.team_camp_state s where s.team_id = v_team
        ), '{}'::jsonb)
    );
end;
$$;
