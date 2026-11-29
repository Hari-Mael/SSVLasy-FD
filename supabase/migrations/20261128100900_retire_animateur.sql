do $$
begin
    if exists (select 1 from public.profiles where role = 'animateur') then
        raise exception 'ANIMATEURS_EXISTANTS : convertir ces comptes en chef avant cette migration';
    end if;
end;
$$;

drop policy campaigns_select on public.campaigns;
create policy campaigns_select on public.campaigns
    for select to authenticated using (
        private.can_manage_chef(owner_id)
        or owner_id = private.my_chef_id()
    );

drop policy activities_select on public.activities;
create policy activities_select on public.activities
    for select to authenticated using (
        private.can_manage_campaign(campaign_id)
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
    if not private.can_manage_activity(p_activity_id) then
        raise exception 'NON_AUTORISE' using errcode = '42501';
    end if;

    select status into v_status from public.activities where id = p_activity_id for update;
    if v_status is distinct from 'draft' then
        raise exception 'TRANSITION_ACTIVITE' using errcode = 'P0001';
    end if;

    update public.activities set status = 'published' where id = p_activity_id;
end;
$$;

drop function private.can_animate_activity(uuid);
drop function private.can_animate_campaign(uuid);
drop function private.animator_chef();

drop trigger profiles_animator_parent on public.profiles;
drop function private.enforce_animator_parent();

alter table public.profiles drop constraint profiles_animator_of_check;
alter table public.profiles drop column animator_of;

alter table public.profiles
    add constraint profiles_no_animateur check (role <> 'animateur');
