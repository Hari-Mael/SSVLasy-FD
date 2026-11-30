create or replace function private.attempt_window_minutes(p_attempt integer)
returns integer
language sql
immutable
as $$
    select (array[15, 10, 5])[least(greatest(p_attempt, 1), 3)]
$$;

create or replace function private.expire_if_due(p_activity uuid, p_team uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_progress public.team_activity%rowtype;
begin
    select * into v_progress from public.team_activity
    where activity_id = p_activity and team_id = p_team
    for update;

    if not found or v_progress.status <> 'open'
       or v_progress.deadline_at is null or now() < v_progress.deadline_at then
        return false;
    end if;

    insert into public.attempts (activity_id, team_id, number, outcome)
    values (p_activity, p_team, v_progress.attempts_used + 1, 'expired');

    update public.team_activity
    set attempts_used = attempts_used + 1,
        deadline_at = null,
        status = (case when attempts_used + 1 >= 3 then 'skipped' else 'open' end)::public.progress_status,
        updated_at = now()
    where activity_id = p_activity and team_id = p_team;

    return true;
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

    perform private.lock_progress(p_activity, v_team);
    perform private.expire_if_due(p_activity, v_team);

    select * into v_progress from public.team_activity
    where activity_id = p_activity and team_id = v_team;

    if v_progress.status in ('solved', 'skipped') then
        raise exception 'ACTIVITE_TERMINEE' using errcode = 'P0001';
    end if;
    if v_progress.status = 'skip_only' then
        raise exception 'SKIP_ONLY' using errcode = 'P0001';
    end if;

    if v_progress.status = 'open' and v_progress.deadline_at is null then
        update public.team_activity
        set deadline_at = now() + make_interval(mins => private.attempt_window_minutes(v_progress.attempts_used + 1)),
            updated_at = now()
        where activity_id = p_activity and team_id = v_team;
    end if;

    select * into v_progress from public.team_activity
    where activity_id = p_activity and team_id = v_team;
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
    v_awarded integer;
begin
    v_team := private.play_team_for(p_user, p_activity);
    select points into v_points from public.activities where id = p_activity;
    perform private.lock_progress(p_activity, v_team);

    if private.expire_if_due(p_activity, v_team) then
        select * into v_progress from public.team_activity
        where activity_id = p_activity and team_id = v_team;
        return jsonb_build_object('outcome', 'expired', 'progress', to_jsonb(v_progress));
    end if;

    select * into v_progress from public.team_activity
    where activity_id = p_activity and team_id = v_team;

    if v_progress.status in ('solved', 'skipped') then
        raise exception 'ACTIVITE_TERMINEE' using errcode = 'P0001';
    end if;
    if v_progress.status = 'skip_only' then
        raise exception 'SKIP_ONLY' using errcode = 'P0001';
    end if;
    if v_progress.status = 'open' and v_progress.deadline_at is null then
        raise exception 'ESSAI_NON_DEMARRE' using errcode = 'P0001';
    end if;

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
    end if;

    insert into public.attempts (activity_id, team_id, number, outcome)
    values (p_activity, v_team, v_attempts, v_outcome::public.attempt_outcome);

    update public.team_activity
    set status = v_status::public.progress_status,
        attempts_used = v_attempts,
        deadline_at = null,
        awarded_points = v_awarded,
        updated_at = now()
    where activity_id = p_activity and team_id = v_team;

    select * into v_progress from public.team_activity
    where activity_id = p_activity and team_id = v_team;

    return jsonb_build_object('outcome', v_outcome, 'progress', to_jsonb(v_progress));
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
    perform private.lock_progress(p_activity, v_team);
    perform private.expire_if_due(p_activity, v_team);

    select * into v_progress from public.team_activity
    where activity_id = p_activity and team_id = v_team;

    if v_progress.attempts_used = 0 then
        raise exception 'AUCUNE_ERREUR' using errcode = 'P0001';
    end if;
    if v_progress.deadline_at is not null then
        raise exception 'CHOIX_INDISPONIBLE' using errcode = 'P0001';
    end if;

    if p_choice = 'retry' and v_progress.status = 'open' then
        update public.team_activity
        set status = 'free_retry', updated_at = now()
        where activity_id = p_activity and team_id = v_team;
    elsif p_choice = 'skip' and v_progress.status in ('open', 'free_retry', 'skip_only') then
        update public.team_activity
        set status = 'skipped', updated_at = now()
        where activity_id = p_activity and team_id = v_team;
    else
        raise exception 'CHOIX_INDISPONIBLE' using errcode = 'P0001';
    end if;

    select * into v_progress from public.team_activity
    where activity_id = p_activity and team_id = v_team;
    return to_jsonb(v_progress);
end;
$$;

create or replace function public.auto_expire_attempts()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_row record;
    v_count integer := 0;
begin
    for v_row in
        select activity_id, team_id from public.team_activity
        where status = 'open' and deadline_at is not null and now() >= deadline_at
    loop
        if private.expire_if_due(v_row.activity_id, v_row.team_id) then
            v_count := v_count + 1;
        end if;
    end loop;
    return v_count;
end;
$$;

do $$
begin
    if exists (select 1 from pg_extension where extname = 'pg_cron') then
        perform cron.schedule('sahavola-expiration-essais', '* * * * *', 'select public.auto_expire_attempts()');
    end if;
end;
$$;

revoke execute on function public.play_start(uuid, uuid) from public, anon, authenticated;
grant execute on function public.play_start(uuid, uuid) to service_role;
revoke execute on function public.play_submit(uuid, uuid, boolean) from public, anon, authenticated;
grant execute on function public.play_submit(uuid, uuid, boolean) to service_role;
revoke execute on function public.play_choose(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.play_choose(uuid, uuid, text) to service_role;
revoke execute on function public.auto_expire_attempts() from public, anon, authenticated;
