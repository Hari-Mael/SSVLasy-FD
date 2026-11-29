alter type public.user_role add value if not exists 'animateur';

alter table public.profiles
    add column animator_of uuid references public.profiles (id) on delete cascade;

alter table public.profiles
    add constraint profiles_animator_of_check
    check ((role = 'animateur') = (animator_of is not null));

create or replace function private.enforce_profile_limits()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
    current_count integer;
    limit_value integer;
begin
    if new.role not in ('chef', 'super_admin') then
        return new;
    end if;
    if tg_op = 'UPDATE' and old.role = new.role then
        return new;
    end if;

    perform pg_advisory_xact_lock(hashtext('profiles_role_' || new.role::text));
    select count(*) into current_count
    from public.profiles
    where role = new.role and id <> new.id;

    select case when new.role = 'super_admin' then max_super_admins else max_chefs end
    into limit_value
    from public.game_config;

    if current_count >= limit_value then
        raise exception 'QUOTA_USERS_%', upper(new.role::text) using errcode = 'P0001';
    end if;
    return new;
end;
$$;

create or replace function private.enforce_animator_parent()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if new.role = 'animateur' and not exists (
        select 1 from public.profiles
        where id = new.animator_of and role = 'chef' and active
    ) then
        raise exception 'ANIMATEUR_SANS_CHEF' using errcode = 'P0001';
    end if;
    return new;
end;
$$;

create trigger profiles_animator_parent
before insert or update of role, animator_of on public.profiles
for each row execute function private.enforce_animator_parent();

create or replace function private.animator_chef()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
    select p.animator_of from public.profiles p
    where p.id = auth.uid() and p.role = 'animateur' and p.active
$$;

create or replace function private.can_animate_campaign(p_campaign uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1 from public.campaigns c
        where c.id = p_campaign and c.owner_id = private.animator_chef()
    )
$$;

create or replace function private.can_animate_activity(p_activity uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.activities a
        join public.campaigns c on c.id = a.campaign_id
        where a.id = p_activity and c.owner_id = private.animator_chef()
    )
$$;

drop policy campaigns_select on public.campaigns;
create policy campaigns_select on public.campaigns
    for select to authenticated using (
        private.can_manage_chef(owner_id)
        or owner_id = private.my_chef_id()
        or owner_id = private.animator_chef()
    );

drop policy activities_select on public.activities;
create policy activities_select on public.activities
    for select to authenticated using (
        private.can_manage_campaign(campaign_id)
        or private.can_animate_campaign(campaign_id)
        or (status <> 'draft' and exists (
            select 1 from public.campaigns c
            where c.id = activities.campaign_id and c.owner_id = private.my_chef_id()
        ))
    );

create or replace function public.publish_activity(p_activity_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_status public.activity_status;
begin
    if not (private.can_manage_activity(p_activity_id) or private.can_animate_activity(p_activity_id)) then
        raise exception 'NON_AUTORISE' using errcode = '42501';
    end if;

    select status into v_status from public.activities where id = p_activity_id for update;
    if v_status is distinct from 'draft' then
        raise exception 'TRANSITION_ACTIVITE' using errcode = 'P0001';
    end if;

    update public.activities set status = 'published' where id = p_activity_id;
end;
$$;

revoke execute on function public.publish_activity(uuid) from public, anon;
grant execute on function public.publish_activity(uuid) to authenticated;
