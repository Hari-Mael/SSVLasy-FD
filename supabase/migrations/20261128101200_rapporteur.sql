alter table public.team_members
    add column is_rapporteur boolean not null default false;

create unique index team_one_rapporteur
    on public.team_members (team_id) where is_rapporteur;

create or replace function public.designate_rapporteur(p_user uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_team uuid;
begin
    select team_id into v_team from public.team_members where user_id = p_user;
    if v_team is null then
        raise exception 'MEMBRE_INCONNU' using errcode = 'P0001';
    end if;
    if not private.can_manage_team(v_team) then
        raise exception 'NON_AUTORISE' using errcode = '42501';
    end if;

    update public.team_members set is_rapporteur = false
    where team_id = v_team and is_rapporteur;
    update public.team_members set is_rapporteur = true
    where user_id = p_user;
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
    if not exists (
        select 1 from public.team_members
        where user_id = auth.uid() and is_rapporteur
    ) then
        raise exception 'NON_RAPPORTEUR' using errcode = '42501';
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
            select jsonb_build_object('bois', s.wood, 'eau', s.water, 'nourriture', s.food)
            from public.team_camp_state s where s.team_id = v_team
        ), '{}'::jsonb)
    );
end;
$$;

revoke execute on function public.designate_rapporteur(uuid) from public, anon;
grant execute on function public.designate_rapporteur(uuid) to authenticated;
revoke execute on function public.submit_report(text) from public, anon;
grant execute on function public.submit_report(text) to authenticated;
revoke execute on function public.read_day_summary() from public, anon;
grant execute on function public.read_day_summary() to authenticated;
