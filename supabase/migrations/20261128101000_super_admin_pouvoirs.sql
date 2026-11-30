drop function public.create_team(text);

create or replace function public.create_team(p_name text, p_chef_id uuid default null)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_chef uuid;
    v_new_id uuid;
begin
    if private.is_super_admin() then
        if p_chef_id is null then
            raise exception 'CHEF_REQUIS' using errcode = 'P0001';
        end if;
        v_chef := p_chef_id;
    elsif private.my_role() = 'chef' then
        if p_chef_id is not null and p_chef_id <> auth.uid() then
            raise exception 'NON_AUTORISE' using errcode = '42501';
        end if;
        v_chef := auth.uid();
    else
        raise exception 'REAL_CHEF_REQUIRED' using errcode = '42501';
    end if;

    insert into public.teams (chef_id, name)
    values (v_chef, trim(p_name))
    returning id into v_new_id;

    return v_new_id;
end;
$$;

drop function public.create_campaign(text, public.camp_type, integer, date, text);

create or replace function public.create_campaign(
    p_name text,
    p_camp_type public.camp_type,
    p_days integer,
    p_start_date date,
    p_timezone text default 'Indian/Antananarivo',
    p_owner_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_owner uuid;
    v_new_id uuid;
begin
    if private.is_super_admin() then
        if p_owner_id is null then
            raise exception 'CHEF_REQUIS' using errcode = 'P0001';
        end if;
        v_owner := p_owner_id;
    elsif private.my_role() = 'chef' then
        if p_owner_id is not null and p_owner_id <> auth.uid() then
            raise exception 'NON_AUTORISE' using errcode = '42501';
        end if;
        v_owner := auth.uid();
    else
        raise exception 'REAL_CHEF_REQUIRED' using errcode = '42501';
    end if;

    if p_days < 1 or p_days > 11
       or (p_camp_type = 'tselatra' and p_days > 3)
       or (p_camp_type = 'lehibe' and p_days > 5) then
        raise exception 'DUREE_INVALIDE' using errcode = 'P0001';
    end if;
    if not exists (select 1 from pg_timezone_names where name = p_timezone) then
        raise exception 'FUSEAU_INCONNU' using errcode = '22023';
    end if;

    insert into public.campaigns (owner_id, name, camp_type, days, start_date, timezone)
    values (v_owner, trim(p_name), p_camp_type, p_days::smallint, p_start_date, p_timezone)
    returning id into v_new_id;

    return v_new_id;
end;
$$;

revoke execute on function public.create_team(text, uuid) from public, anon;
grant execute on function public.create_team(text, uuid) to authenticated;
revoke execute on function public.create_campaign(text, public.camp_type, integer, date, text, uuid) from public, anon;
grant execute on function public.create_campaign(text, public.camp_type, integer, date, text, uuid) to authenticated;
