-- プロジェクトごとのメンバー（招待制）
--   ・プロジェクトは、招待されたメンバーと管理者だけが見られる
--   ・メンバーを追加・削除できるのは、プロジェクトを作った人と管理者
--   ・プロジェクトに入っていないタスク（マイタスク）は、作った人・担当者・管理者だけが見られる
-- Supabase の SQL Editor で 1 回実行してください（何度実行しても大丈夫です）

-- 1) 管理者フラグ
alter table public.profiles add column if not exists is_admin boolean not null default false;

-- 管理者がまだ誰もいなければ、最初に登録したユーザー（アプリを立ち上げた人）を管理者にする
update public.profiles set is_admin = true
 where not exists (select 1 from public.profiles where is_admin)
   and id = (select id from auth.users order by created_at limit 1);

-- 本人が画面やAPIから自分を管理者にできないようにする（SQL Editor からは変更できる）
create or replace function public.profiles_protect_admin()
returns trigger language plpgsql as $$
begin
  if current_user in ('authenticated', 'anon') then
    new.is_admin := old.is_admin;
  end if;
  return new;
end $$;
drop trigger if exists profiles_protect_admin on public.profiles;
create trigger profiles_protect_admin
  before update on public.profiles
  for each row execute function public.profiles_protect_admin();

-- 2) プロジェクトのメンバー表
create table if not exists public.project_members (
  id         uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  user_id    uuid not null references public.profiles(id) on delete cascade,
  added_by   uuid references public.profiles(id) on delete set null default auth.uid(),
  created_at timestamptz not null default now(),
  unique (project_id, user_id)
);
create index if not exists project_members_user_idx on public.project_members (user_id);

-- 今あるプロジェクトには、今いる全員をメンバーとして入れておく（見え方は今と同じ）
insert into public.project_members (project_id, user_id, added_by)
select p.id, pr.id, null from public.projects p cross join public.profiles pr
on conflict (project_id, user_id) do nothing;

-- 新しく作ったプロジェクトには、作った人を自動でメンバーにする
create or replace function public.projects_add_creator()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.created_by is not null then
    insert into project_members (project_id, user_id, added_by)
    values (new.id, new.created_by, new.created_by)
    on conflict (project_id, user_id) do nothing;
  end if;
  return new;
end $$;
drop trigger if exists projects_add_creator on public.projects;
create trigger projects_add_creator
  after insert on public.projects
  for each row execute function public.projects_add_creator();

-- 作成者を書き換えて管理権限を取れないようにする
create or replace function public.projects_protect_creator()
returns trigger language plpgsql as $$
begin
  if current_user in ('authenticated', 'anon') then
    new.created_by := old.created_by;
  end if;
  return new;
end $$;
drop trigger if exists projects_protect_creator on public.projects;
create trigger projects_protect_creator
  before update on public.projects
  for each row execute function public.projects_protect_creator();

-- 3) 権限チェック用の関数
create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select is_admin from profiles where id = auth.uid()), false);
$$;

create or replace function public.can_see_project(pid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select pid is not null and (
    public.is_admin()
    or exists (select 1 from project_members m where m.project_id = pid and m.user_id = auth.uid())
    or exists (select 1 from projects p where p.id = pid and p.created_by = auth.uid())
  );
$$;

create or replace function public.can_manage_project(pid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_admin()
      or exists (select 1 from projects p where p.id = pid and p.created_by = auth.uid());
$$;

create or replace function public.can_see_task_fields(p_project uuid, p_parent uuid, p_created uuid, p_assignee uuid)
returns boolean language plpgsql stable security definer set search_path = public as $$
begin
  if public.is_admin() then return true; end if;
  if p_project is not null then return public.can_see_project(p_project); end if;
  if p_parent is not null then return public.can_see_task(p_parent); end if;
  return p_created = auth.uid() or p_assignee = auth.uid();
end $$;

create or replace function public.can_see_task(tid uuid)
returns boolean language plpgsql stable security definer set search_path = public as $$
declare t record;
begin
  select project_id, parent_id, created_by, assignee_id into t from tasks where id = tid;
  if not found then return false; end if;
  return public.can_see_task_fields(t.project_id, t.parent_id, t.created_by, t.assignee_id);
end $$;

revoke execute on function public.is_admin(), public.can_see_project(uuid), public.can_manage_project(uuid),
  public.can_see_task_fields(uuid, uuid, uuid, uuid), public.can_see_task(uuid) from public, anon;
grant execute on function public.is_admin(), public.can_see_project(uuid), public.can_manage_project(uuid),
  public.can_see_task_fields(uuid, uuid, uuid, uuid), public.can_see_task(uuid) to authenticated;

-- 4) アクセス権（RLS）を「全員すべて」から「メンバーだけ」に変更
drop policy if exists "members all projects" on public.projects;
drop policy if exists "projects read" on public.projects;
drop policy if exists "projects insert" on public.projects;
drop policy if exists "projects update" on public.projects;
drop policy if exists "projects delete" on public.projects;
create policy "projects read" on public.projects
  for select to authenticated using (public.can_see_project(id));
create policy "projects insert" on public.projects
  for insert to authenticated with check (created_by = auth.uid());
create policy "projects update" on public.projects
  for update to authenticated using (public.can_see_project(id)) with check (public.can_see_project(id));
create policy "projects delete" on public.projects
  for delete to authenticated using (public.can_manage_project(id));

drop policy if exists "members all sections" on public.sections;
drop policy if exists "sections by project" on public.sections;
create policy "sections by project" on public.sections
  for all to authenticated using (public.can_see_project(project_id)) with check (public.can_see_project(project_id));

drop policy if exists "members all tasks" on public.tasks;
drop policy if exists "tasks by project" on public.tasks;
create policy "tasks by project" on public.tasks
  for all to authenticated
  using (public.can_see_task_fields(project_id, parent_id, created_by, assignee_id))
  with check (public.can_see_task_fields(project_id, parent_id, created_by, assignee_id));

drop policy if exists "members read comments" on public.comments;
drop policy if exists "write own comments" on public.comments;
create policy "members read comments" on public.comments
  for select to authenticated using (public.can_see_task(task_id));
create policy "write own comments" on public.comments
  for insert to authenticated with check (author_id = auth.uid() and public.can_see_task(task_id));

drop policy if exists "members read activities" on public.activities;
create policy "members read activities" on public.activities
  for select to authenticated using (public.can_see_task(task_id));

drop policy if exists "members read attachments" on public.attachments;
drop policy if exists "members add attachments" on public.attachments;
drop policy if exists "members delete attachments" on public.attachments;
create policy "members read attachments" on public.attachments
  for select to authenticated using (public.can_see_task(task_id));
create policy "members add attachments" on public.attachments
  for insert to authenticated with check (uploaded_by = auth.uid() and public.can_see_task(task_id));
create policy "members delete attachments" on public.attachments
  for delete to authenticated using (public.can_see_task(task_id));

-- Supabase Storage（R2 を使う前の添付ファイル）。ファイル名の先頭はタスクID
drop policy if exists "members read attachment files" on storage.objects;
drop policy if exists "members upload attachment files" on storage.objects;
drop policy if exists "members delete attachment files" on storage.objects;
create policy "members read attachment files" on storage.objects
  for select to authenticated using (
    bucket_id = 'attachments' and split_part(name, '/', 1) ~ '^[0-9a-f-]{36}$'
    and public.can_see_task(split_part(name, '/', 1)::uuid));
create policy "members upload attachment files" on storage.objects
  for insert to authenticated with check (
    bucket_id = 'attachments' and split_part(name, '/', 1) ~ '^[0-9a-f-]{36}$'
    and public.can_see_task(split_part(name, '/', 1)::uuid));
create policy "members delete attachment files" on storage.objects
  for delete to authenticated using (
    bucket_id = 'attachments' and split_part(name, '/', 1) ~ '^[0-9a-f-]{36}$'
    and public.can_see_task(split_part(name, '/', 1)::uuid));

-- 5) メンバー表のアクセス権
alter table public.project_members enable row level security;
drop policy if exists "members read project members" on public.project_members;
drop policy if exists "managers add project members" on public.project_members;
drop policy if exists "managers remove project members" on public.project_members;
create policy "members read project members" on public.project_members
  for select to authenticated using (public.can_see_project(project_id));
create policy "managers add project members" on public.project_members
  for insert to authenticated with check (public.can_manage_project(project_id));
create policy "managers remove project members" on public.project_members
  for delete to authenticated using (public.can_manage_project(project_id) or user_id = auth.uid());

-- 6) リアルタイム配信に追加
do $$
begin
  if not exists (select 1 from pg_publication_tables
                  where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'project_members') then
    alter publication supabase_realtime add table public.project_members;
  end if;
end $$;

-- ↓ 管理者になっている人（自分の名前が出れば OK）
select name, email from public.profiles where is_admin;
