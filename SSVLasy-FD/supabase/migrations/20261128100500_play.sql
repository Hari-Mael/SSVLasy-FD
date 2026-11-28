create or replace function private.unsolved_daytime_count(p_campaign uuid, p_day smallint, p_team uuid)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
    select count(*)::integer
    from public.activities a
    left join public.team_activity p on p.activity_id = a.id and p.team_id = p_team
    where a.campaign_id = p_campaign
      and a.day = p_day
      and a.status <> 'draft'
      and a.slot_end <= time '17:30'
      and coalesce(p.status::text, 'open') <> 'solved'
$$;

create or replace function private.play_team_for(p_user uuid, p_activity uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_team uuid;
    v_activity public.activities%rowtype;
    v_campaign public.campaigns%rowtype;
    v_camp public.team_camp_state%rowtype;
    v_now timestamptz := now();
    v_opens timestamptz;
    v_closes timestamptz;
    v_blocked_for interval;
begin
    select team_id into v_team from public.team_members where user_id = p_user;
    if v_team is null then
        raise exception 'NON_MEMBRE' using errcode = '42501';
    end if;

    select * into v_activity from public.activities where id = p_activity;
    if not found then
        raise exception 'ACTIVITE_INCONNUE' using errcode = 'P0001';
    end if;

    select * into v_campaign from public.campaigns where id = v_activity.campaign_id;
    if v_campaign.state <> 'running' then
        raise exception 'CAMPAGNE_NON_EN_COURS' using errcode = 'P0001';
    end if;
    if v_activity.status <> 'unlocked' then
        raise exception 'ACTIVITE_NON_DEBLOQUEE' using errcode = 'P0001';
    end if;

    v_opens := ((v_campaign.start_date + (v_activity.day - 1)) + v_activity.slot_start)
        at time zone v_campaign.timezone;
    v_closes := ((v_campaign.start_date + (v_activity.day - 1)) + v_activity.slot_end)
        at time zone v_campaign.timezone;
    if v_now < v_opens or v_now > v_closes then
        raise exception 'HORS_CRENEAU' using errcode = 'P0001';
    end if;

    select * into v_camp from public.team_camp_state where team_id = v_team;
    if found then
        if v_camp.sick then
            raise exception 'EQUIPE_MALADE' using errcode = 'P0001';
        end if;
        if v_camp.blocked_since is not null then
            v_blocked_for := v_now - v_camp.blocked_since;
            if v_blocked_for >= interval '30 minutes' then
                raise exception 'EQUIPE_MALADE' using errcode = 'P0001';
            elsif v_blocked_for >= interval '15 minutes' then
                raise exception 'EQUIPE_BLOQUEE_NOTIFIEE' using errcode = 'P0001';
            else
                raise exception 'EQUIPE_BLOQUEE' using errcode = 'P0001';
            end if;
        end if;
    end if;

    return v_team;
end;
$$;

create or replace function private.lock_progress(p_activity uuid, p_team uuid)
returns public.team_activity
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_progress public.team_activity%rowtype;
begin
    insert into public.team_activity (activity_id, team_id)
    values (p_activity, p_team)
    on conflict do nothing;

    select * into v_progress
    from public.team_activity
    where activity_id = p_activity and team_id = p_team
    for update;

    return v_progress;
end;
$$;

create or replace function private.ensure_can_answer(p_progress public.team_activity)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_remaining integer;
begin
    if p_progress.status in ('solved', 'skipped') then
        raise exception 'ACTIVITE_TERMINEE' using errcode = 'P0001';
    end if;
    if p_progress.status = 'skip_only' then
        raise exception 'SKIP_ONLY' using errcode = 'P0001';
    end if;
    if p_progress.deadline_at is not null and now() < p_progress.deadline_at then
        v_remaining := floor(extract(epoch from (p_progress.deadline_at - now())) / 60)::integer + 1;
        raise exception 'DELAI_ATTENTE:%', v_remaining using errcode = 'P0001';
    end if;
end;
$$;

create or replace function public.play_start(p_user uuid, p_activity uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_team uuid;
    v_activity public.activities%rowtype;
    v_progress public.team_activity%rowtype;
begin
    v_team := private.play_team_for(p_user, p_activity);
    select * into v_activity from public.activities where id = p_activity;

    if v_activity.slot_start >= time '21:00'
       and private.unsolved_daytime_count(v_activity.campaign_id, v_activity.day, v_team) > 0 then
        raise exception 'NUIT_RESERVEE' using errcode = 'P0001';
    end if;

    v_progress := private.lock_progress(p_activity, v_team);
    perform private.ensure_can_answer(v_progress);
    return to_jsonb(v_progress);
end;
$$;

create or replace function public.play_submit(p_user uuid, p_activity uuid, p_is_correct boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_team uuid;
    v_points integer;
    v_progress public.team_activity%rowtype;
    v_attempts smallint;
    v_outcome text;
    v_status text;
    v_deadline timestamptz := null;
    v_awarded integer;
    v_cooldowns constant integer[] := array[15, 10, 5];
begin
    v_team := private.play_team_for(p_user, p_activity);
    select points into v_points from public.activities where id = p_activity;
    v_progress := private.lock_progress(p_activity, v_team);
    perform private.ensure_can_answer(v_progress);

    v_attempts := (v_progress.attempts_used + 1)::smallint;
    v_awarded := v_progress.awarded_points;

    if p_is_correct then
        v_outcome := 'correct';
        v_status := 'solved';
        v_awarded := v_points;
    elsif v_progress.status = 'free_retry' then
        v_outcome := 'wrong';
        v_status := 'skip_only';
    elsif v_attempts >= 3 then
        v_outcome := 'wrong';
        v_status := 'skipped';
    else
        v_outcome := 'wrong';
        v_status := 'open';
        v_deadline := now() + make_interval(mins => v_cooldowns[v_attempts]);
    end if;

    insert into public.attempts (activity_id, team_id, number, outcome)
    values (p_activity, v_team, v_attempts, v_outcome::public.attempt_outcome);

    update public.team_activity
    set status = v_status::public.progress_status,
        attempts_used = v_attempts,
        deadline_at = v_deadline,
        awarded_points = v_awarded,
        updated_at = now()
    where activity_id = p_activity and team_id = v_team;

    select * into v_progress from public.team_activity
    where activity_id = p_activity and team_id = v_team;

    return jsonb_build_object(
        'outcome', v_outcome,
        'progress', to_jsonb(v_progress)
    );
end;
$$;

create or replace function public.play_choose(p_user uuid, p_activity uuid, p_choice text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_team uuid;
    v_progress public.team_activity%rowtype;
begin
    v_team := private.play_team_for(p_user, p_activity);
    v_progress := private.lock_progress(p_activity, v_team);

    if v_progress.attempts_used = 0 then
        raise exception 'AUCUNE_ERREUR' using errcode = 'P0001';
    end if;

    if p_choice = 'retry' and v_progress.status = 'open' then
        update public.team_activity
        set status = 'free_retry', deadline_at = null, updated_at = now()
        where activity_id = p_activity and team_id = v_team;
    elsif p_choice = 'skip' and v_progress.status in ('open', 'free_retry', 'skip_only') then
        update public.team_activity
        set status = 'skipped', deadline_at = null, updated_at = now()
        where activity_id = p_activity and team_id = v_team;
    else
        raise exception 'CHOIX_INDISPONIBLE' using errcode = 'P0001';
    end if;

    select * into v_progress from public.team_activity
    where activity_id = p_activity and team_id = v_team;
    return to_jsonb(v_progress);
end;
$$;

revoke execute on all functions in schema private from public;

revoke execute on function public.play_start(uuid, uuid) from public, anon, authenticated;
grant execute on function public.play_start(uuid, uuid) to service_role;

revoke execute on function public.play_submit(uuid, uuid, boolean) from public, anon, authenticated;
grant execute on function public.play_submit(uuid, uuid, boolean) to service_role;

revoke execute on function public.play_choose(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.play_choose(uuid, uuid, text) to service_role;
