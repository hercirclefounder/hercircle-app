-- LAIMAŹ additive dating foundation
-- Review-only migration: do not apply to production until reviewed and tested.
-- One-time migration: apply once to a clean LAIMAZ development project; do not rerun blindly.
-- Existing HerCircle tables, profiles, Auth users, policies and triggers are untouched.
-- Requires Supabase Storage schema/policies and authenticated/service_role API grants.
-- Apply first to a separate Supabase development project/branch where possible.

begin;

create table public.dating_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null check (char_length(trim(display_name)) between 1 and 60),
  bio text check (bio is null or char_length(bio) <= 700),
  city text,
  interests text[] not null default '{}',
  relationship_intention text not null default 'serious'
    check (relationship_intention in ('serious', 'marriage_minded', 'open_to_serious')),
  profile_status text not null default 'draft'
    check (profile_status in ('draft', 'active', 'paused', 'suspended')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.dating_preferences (
  user_id uuid primary key references auth.users(id) on delete cascade,
  min_age smallint not null default 18 check (min_age between 18 and 100),
  max_age smallint not null default 35 check (max_age between 18 and 100),
  preferred_genders text[] not null default '{}',
  preferred_relationship_intentions text[] not null default '{serious,marriage_minded,open_to_serious}',
  preferred_cities text[] not null default '{}',
  constraint dating_preferences_gender_values check (
    preferred_genders <@ array['woman', 'man', 'non_binary']::text[]
  ),
  constraint dating_preferences_intention_values check (
    preferred_relationship_intentions <@ array['serious', 'marriage_minded', 'open_to_serious']::text[]
  ),
  constraint dating_preferences_array_limits check (
    cardinality(preferred_genders) <= 3
    and cardinality(preferred_relationship_intentions) <= 3
    and cardinality(preferred_cities) <= 50
  ),
  max_distance_km integer check (max_distance_km is null or max_distance_km between 1 and 1000),
  updated_at timestamptz not null default now(),
  constraint dating_preferences_age_order check (min_age <= max_age)
);

create table public.profile_photos (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  storage_path text not null,
  display_order smallint not null default 0 check (display_order between 0 and 20),
  moderation_status text not null default 'pending'
    check (moderation_status in ('pending', 'approved', 'rejected')),
  is_primary boolean not null default false,
  created_at timestamptz not null default now(),
  unique (user_id, storage_path)
);

create table public.profile_prompts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  prompt_key text not null check (char_length(trim(prompt_key)) between 1 and 60),
  answer text not null check (char_length(trim(answer)) between 1 and 500),
  moderation_status text not null default 'pending'
    check (moderation_status in ('pending', 'approved', 'rejected')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, prompt_key)
);

create table public.profile_likes (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null references auth.users(id) on delete cascade,
  receiver_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  constraint profile_likes_not_self check (sender_id <> receiver_id),
  constraint profile_likes_unique_pair unique (sender_id, receiver_id)
);

create table public.matches (
  id uuid primary key default gen_random_uuid(),
  user_a uuid not null references auth.users(id) on delete cascade,
  user_b uuid not null references auth.users(id) on delete cascade,
  status text not null default 'active' check (status in ('active', 'unmatched', 'blocked')),
  created_at timestamptz not null default now(),
  ended_at timestamptz,
  constraint matches_distinct_users check (user_a < user_b),
  constraint matches_unique_pair unique (user_a, user_b)
);

create table public.conversations (
  id uuid primary key default gen_random_uuid(),
  match_id uuid not null unique references public.matches(id) on delete cascade,
  created_at timestamptz not null default now(),
  last_message_at timestamptz
);

create table public.direct_messages (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  sender_id uuid not null references auth.users(id) on delete cascade,
  content text not null check (char_length(trim(content)) between 1 and 4000),
  created_at timestamptz not null default now(),
  edited_at timestamptz
);

create table public.user_blocks (
  blocker_id uuid not null references auth.users(id) on delete cascade,
  blocked_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  constraint user_blocks_not_self check (blocker_id <> blocked_id),
  primary key (blocker_id, blocked_id)
);

create table public.user_reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references auth.users(id) on delete cascade,
  reported_user_id uuid not null references auth.users(id) on delete cascade,
  category text not null check (category in ('harassment', 'fake_profile', 'spam', 'inappropriate_content', 'underage_suspicion', 'other')),
  details text check (details is null or char_length(details) <= 2000),
  status text not null default 'open' check (status in ('open', 'reviewing', 'resolved', 'dismissed')),
  created_at timestamptz not null default now(),
  constraint user_reports_not_self check (reporter_id <> reported_user_id)
);

create table public.verification_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  verification_type text not null check (verification_type in ('age', 'photo', 'identity')),
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected', 'needs_review')),
  provider_reference text,
  created_at timestamptz not null default now(),
  reviewed_at timestamptz
);

-- Enable RLS on every new user-facing table.
alter table public.dating_profiles enable row level security;
alter table public.dating_preferences enable row level security;
alter table public.profile_photos enable row level security;
alter table public.profile_prompts enable row level security;
alter table public.profile_likes enable row level security;
alter table public.matches enable row level security;
alter table public.conversations enable row level security;
alter table public.direct_messages enable row level security;
alter table public.user_blocks enable row level security;
alter table public.user_reports enable row level security;
alter table public.verification_requests enable row level security;

-- Public-facing profile fields only. Private preferences and account data stay elsewhere.
-- Make policy creation repeatable when this review migration is re-applied.
drop policy if exists "Active dating profiles are discoverable" on public.dating_profiles;
drop policy if exists "Users create own draft dating profile" on public.dating_profiles;
drop policy if exists "Users update own draft or paused dating profile" on public.dating_profiles;
drop policy if exists "Users read own dating preferences" on public.dating_preferences;
drop policy if exists "Users create own dating preferences" on public.dating_preferences;
drop policy if exists "Users update own dating preferences" on public.dating_preferences;
drop policy if exists "Users read own photo records" on public.profile_photos;
drop policy if exists "Approved photos are discoverable" on public.profile_photos;
drop policy if exists "Users add own pending photo records" on public.profile_photos;
drop policy if exists "Users update own pending photo records" on public.profile_photos;
drop policy if exists "Users delete own photo records" on public.profile_photos;
drop policy if exists "Users read own prompt answers" on public.profile_prompts;
drop policy if exists "Approved prompts are discoverable" on public.profile_prompts;
drop policy if exists "Users add own pending prompt answers" on public.profile_prompts;
drop policy if exists "Users update own pending prompt answers" on public.profile_prompts;
drop policy if exists "Users delete own prompt answers" on public.profile_prompts;
drop policy if exists "Users read likes they sent" on public.profile_likes;
drop policy if exists "Users withdraw likes they sent" on public.profile_likes;
drop policy if exists "Matched users read their matches" on public.matches;
drop policy if exists "Participants read conversations" on public.conversations;
drop policy if exists "Participants read direct messages" on public.direct_messages;
drop policy if exists "Users read blocks they created" on public.user_blocks;
drop policy if exists "Users block others as themselves" on public.user_blocks;
drop policy if exists "Users remove blocks they created" on public.user_blocks;
drop policy if exists "Users submit reports as themselves" on public.user_reports;
drop policy if exists "Users read own verification requests" on public.verification_requests;
drop policy if exists "Users create own pending verification requests" on public.verification_requests;

drop policy if exists "Users read own dating profile" on public.dating_profiles;
drop policy if exists "Users create own draft dating profile" on public.dating_profiles;
drop policy if exists "Users update own dating profile fields" on public.dating_profiles;
drop policy if exists "Users read own dating preferences" on public.dating_preferences;
drop policy if exists "Users create own dating preferences" on public.dating_preferences;
drop policy if exists "Users update own dating preferences" on public.dating_preferences;
drop policy if exists "Users read own photo records" on public.profile_photos;
drop policy if exists "Approved photos are discoverable" on public.profile_photos;
drop policy if exists "Users add own pending photo records" on public.profile_photos;
drop policy if exists "Users update own pending photo records" on public.profile_photos;
drop policy if exists "Users delete own photo records" on public.profile_photos;
drop policy if exists "Users read own prompt answers" on public.profile_prompts;
drop policy if exists "Approved prompts are discoverable" on public.profile_prompts;
drop policy if exists "Users add own pending prompt answers" on public.profile_prompts;
drop policy if exists "Users update own pending prompt answers" on public.profile_prompts;
drop policy if exists "Users delete own prompt answers" on public.profile_prompts;
drop policy if exists "Users read likes they sent" on public.profile_likes;
drop policy if exists "Users withdraw likes they sent" on public.profile_likes;
drop policy if exists "Matched users read their matches" on public.matches;
drop policy if exists "Participants read conversations" on public.conversations;
drop policy if exists "Participants read direct messages" on public.direct_messages;
drop policy if exists "Users read blocks they created" on public.user_blocks;
drop policy if exists "Users block others as themselves" on public.user_blocks;
drop policy if exists "Users remove blocks they created" on public.user_blocks;
drop policy if exists "Users submit reports as themselves" on public.user_reports;
drop policy if exists "Users read own verification requests" on public.verification_requests;
drop policy if exists "Users create own pending verification requests" on public.verification_requests;

create policy "Users read own dating profile"
on public.dating_profiles for select to authenticated
using (auth.uid() = user_id);

drop policy if exists "Active dating profiles are discoverable" on public.dating_profiles;
create policy "Active dating profiles are discoverable"
on public.dating_profiles for select to authenticated
using (profile_status = 'active');

drop policy if exists "Users create own dating profile" on public.dating_profiles;
create policy "Users create own draft dating profile"
on public.dating_profiles for insert to authenticated
with check (auth.uid() = user_id and profile_status = 'draft');

drop policy if exists "Users update own dating profile" on public.dating_profiles;
create policy "Users update own dating profile fields"
on public.dating_profiles for update to authenticated
using (auth.uid() = user_id and profile_status in ('draft', 'paused', 'active'))
with check (auth.uid() = user_id and profile_status in ('draft', 'paused', 'active'));

-- Owners may edit profile content while active, but cannot change moderation
-- or publication state. Only trusted service-role workflows may change status.
create or replace function public.laimaz_protect_profile_status()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.profile_status is distinct from old.profile_status
     and coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Profile status can only be changed by a trusted server workflow';
  end if;
  return new;
end;
$$;

drop trigger if exists dating_profiles_protect_status on public.dating_profiles;
create trigger dating_profiles_protect_status
before update of profile_status on public.dating_profiles
for each row execute function public.laimaz_protect_profile_status();

-- Preferences are private to their owner.
create policy "Users read own dating preferences"
on public.dating_preferences for select to authenticated
using (auth.uid() = user_id);
create policy "Users create own dating preferences"
on public.dating_preferences for insert to authenticated
with check (auth.uid() = user_id);
create policy "Users update own dating preferences"
on public.dating_preferences for update to authenticated
using (auth.uid() = user_id)
with check (auth.uid() = user_id);

-- Owners can manage their own photo records; only approved photos of active profiles are discoverable.
create policy "Users read own photo records"
on public.profile_photos for select to authenticated
using (auth.uid() = user_id);
create policy "Approved photos are discoverable"
on public.profile_photos for select to authenticated
using (
  moderation_status = 'approved'
  and exists (
    select 1 from public.dating_profiles dp
    where dp.user_id = profile_photos.user_id
      and dp.profile_status = 'active'
  )
);
create policy "Users add own pending photo records"
on public.profile_photos for insert to authenticated
with check (auth.uid() = user_id and moderation_status = 'pending');
create policy "Users update own pending photo records"
on public.profile_photos for update to authenticated
using (auth.uid() = user_id and moderation_status = 'pending')
with check (auth.uid() = user_id and moderation_status = 'pending');
create policy "Users delete own photo records"
on public.profile_photos for delete to authenticated
using (auth.uid() = user_id);

-- Prompt answers: owner access plus approved answers on active profiles.
create policy "Users read own prompt answers"
on public.profile_prompts for select to authenticated
using (auth.uid() = user_id);
create policy "Approved prompts are discoverable"
on public.profile_prompts for select to authenticated
using (
  moderation_status = 'approved'
  and exists (
    select 1 from public.dating_profiles dp
    where dp.user_id = profile_prompts.user_id
      and dp.profile_status = 'active'
  )
);
create policy "Users add own pending prompt answers"
on public.profile_prompts for insert to authenticated
with check (auth.uid() = user_id and moderation_status = 'pending');
create policy "Users update own pending prompt answers"
on public.profile_prompts for update to authenticated
using (auth.uid() = user_id and moderation_status = 'pending')
with check (auth.uid() = user_id and moderation_status = 'pending');
create policy "Users delete own prompt answers"
on public.profile_prompts for delete to authenticated
using (auth.uid() = user_id);

-- Likes are private to the sender in this first foundation migration.
-- Mutual-like processing must be performed by a trusted server function, not a client insert into matches.
create policy "Users read likes they sent"
on public.profile_likes for select to authenticated
using (auth.uid() = sender_id);
-- Like creation is reserved for a trusted Edge Function until reciprocal-block,
-- target-profile eligibility and rate-limit checks are implemented server-side.
create policy "Users withdraw likes they sent"
on public.profile_likes for delete to authenticated
using (auth.uid() = sender_id);

-- Matches, conversations and messages are participant-readable.
-- No client-side INSERT policy is provided for matches or conversations.
create policy "Matched users read their matches"
on public.matches for select to authenticated
using (auth.uid() = user_a or auth.uid() = user_b);

create policy "Participants read conversations"
on public.conversations for select to authenticated
using (
  exists (
    select 1 from public.matches m
    where m.id = conversations.match_id
      and m.status = 'active'
      and (auth.uid() = m.user_a or auth.uid() = m.user_b)
  )
);

create policy "Participants read direct messages"
on public.direct_messages for select to authenticated
using (
  exists (
    select 1
    from public.conversations c
    join public.matches m on m.id = c.match_id
    where c.id = direct_messages.conversation_id
      and m.status = 'active'
      and (auth.uid() = m.user_a or auth.uid() = m.user_b)
  )
);
-- Direct-message creation is reserved for a trusted Edge Function. This prevents
-- client inserts until match participation, block state in both directions,
-- rate limits and abuse controls are enforced server-side.

-- Blocks: each user can manage and view only blocks they created.
create policy "Users read blocks they created"
on public.user_blocks for select to authenticated
using (auth.uid() = blocker_id);
create policy "Users block others as themselves"
on public.user_blocks for insert to authenticated
with check (auth.uid() = blocker_id);
create policy "Users remove blocks they created"
on public.user_blocks for delete to authenticated
using (auth.uid() = blocker_id);

-- Reports: users may submit reports; no client read/update policy is granted.
create policy "Users submit reports as themselves"
on public.user_reports for insert to authenticated
with check (auth.uid() = reporter_id and status = 'open');

-- Verification: users can create and view their own requests; review fields are not client-updatable.
create policy "Users read own verification requests"
on public.verification_requests for select to authenticated
using (auth.uid() = user_id);
create policy "Users create own pending verification requests"
on public.verification_requests for insert to authenticated
with check (auth.uid() = user_id and status = 'pending' and provider_reference is null and reviewed_at is null);

-- Maintain updated_at consistently for editable profile/preferences/prompt rows.
create or replace function public.laimaz_set_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists dating_profiles_set_updated_at on public.dating_profiles;
create trigger dating_profiles_set_updated_at
before update on public.dating_profiles
for each row execute function public.laimaz_set_updated_at();

drop trigger if exists dating_preferences_set_updated_at on public.dating_preferences;
create trigger dating_preferences_set_updated_at
before update on public.dating_preferences
for each row execute function public.laimaz_set_updated_at();

drop trigger if exists profile_prompts_set_updated_at on public.profile_prompts;
create trigger profile_prompts_set_updated_at
before update on public.profile_prompts
for each row execute function public.laimaz_set_updated_at();


-- Private photo storage. The object name must start with the authenticated user's UUID.
-- Keep this bucket private; serve approved images through authenticated access or short-lived signed URLs.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'laimaz-profile-photos',
  'laimaz-profile-photos',
  false,
  10485760,
  array['image/jpeg', 'image/png', 'image/webp']::text[]
)
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "LAIMAZ users upload own profile photos" on storage.objects;
drop policy if exists "LAIMAZ users read own profile photos" on storage.objects;
drop policy if exists "LAIMAZ users read approved profile photos" on storage.objects;
drop policy if exists "LAIMAZ users update own profile photos" on storage.objects;
drop policy if exists "LAIMAZ users delete own profile photos" on storage.objects;

create policy "LAIMAZ users upload own profile photos"
on storage.objects for insert to authenticated
with check (
  bucket_id = 'laimaz-profile-photos'
  and (storage.foldername(name))[1] = auth.uid()::text
);

create policy "LAIMAZ users read own profile photos"
on storage.objects for select to authenticated
using (
  bucket_id = 'laimaz-profile-photos'
  and (storage.foldername(name))[1] = auth.uid()::text
);

create policy "LAIMAZ users read approved profile photos"
on storage.objects for select to authenticated
using (
  bucket_id = 'laimaz-profile-photos'
  and exists (
    select 1
    from public.profile_photos pp
    join public.dating_profiles dp on dp.user_id = pp.user_id
    where pp.storage_path = storage.objects.name
      and pp.moderation_status = 'approved'
      and dp.profile_status = 'active'
  )
);

create policy "LAIMAZ users update own profile photos"
on storage.objects for update to authenticated
using (
  bucket_id = 'laimaz-profile-photos'
  and (storage.foldername(name))[1] = auth.uid()::text
)
with check (
  bucket_id = 'laimaz-profile-photos'
  and (storage.foldername(name))[1] = auth.uid()::text
);

create policy "LAIMAZ users delete own profile photos"
on storage.objects for delete to authenticated
using (
  bucket_id = 'laimaz-profile-photos'
  and (storage.foldername(name))[1] = auth.uid()::text
);


-- Explicit Data API privileges. RLS remains the row-level security boundary.
revoke all on table
  public.dating_profiles,
  public.dating_preferences,
  public.profile_photos,
  public.profile_prompts,
  public.profile_likes,
  public.matches,
  public.conversations,
  public.direct_messages,
  public.user_blocks,
  public.user_reports,
  public.verification_requests
from anon, authenticated;

grant select, insert, update on public.dating_profiles to authenticated;
grant select, insert, update on public.dating_preferences to authenticated;
grant select, insert, update, delete on public.profile_photos to authenticated;
grant select, insert, update, delete on public.profile_prompts to authenticated;
grant select, delete on public.profile_likes to authenticated;
grant select on public.matches to authenticated;
grant select on public.conversations to authenticated;
grant select on public.direct_messages to authenticated;
grant select, insert, delete on public.user_blocks to authenticated;
grant insert on public.user_reports to authenticated;
grant select, insert on public.verification_requests to authenticated;

grant all privileges on table
  public.dating_profiles,
  public.dating_preferences,
  public.profile_photos,
  public.profile_prompts,
  public.profile_likes,
  public.matches,
  public.conversations,
  public.direct_messages,
  public.user_blocks,
  public.user_reports,
  public.verification_requests
to service_role;

-- Supporting indexes for common lookups.
create index if not exists dating_profiles_discovery_idx
  on public.dating_profiles (profile_status, city);
create index if not exists profile_photos_user_order_idx
  on public.profile_photos (user_id, display_order);
create index if not exists profile_prompts_user_idx
  on public.profile_prompts (user_id);
create index if not exists profile_likes_receiver_idx
  on public.profile_likes (receiver_id, created_at desc);
create index if not exists matches_user_a_idx
  on public.matches (user_a, status, created_at desc);
create index if not exists matches_user_b_idx
  on public.matches (user_b, status, created_at desc);
create index if not exists direct_messages_conversation_idx
  on public.direct_messages (conversation_id, created_at desc);
create index if not exists user_reports_status_idx
  on public.user_reports (status, created_at desc);
create index if not exists verification_requests_user_idx
  on public.verification_requests (user_id, created_at desc);

commit;
