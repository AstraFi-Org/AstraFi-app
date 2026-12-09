-- Create the private 'avatars' Storage bucket used by the app and delete-account Edge Function.
insert into storage.buckets (id, name, public)
values ('avatars', 'avatars', false)
on conflict (id) do nothing;

-- Restrict each authenticated user to their own '<user_id>/avatar.jpg' object.
drop policy if exists "Users can read own avatar" on storage.objects;
create policy "Users can read own avatar"
on storage.objects for select
to authenticated
using (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = lower(auth.uid()::text)
);

drop policy if exists "Users can upload own avatar" on storage.objects;
create policy "Users can upload own avatar"
on storage.objects for insert
to authenticated
with check (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = lower(auth.uid()::text)
);

drop policy if exists "Users can update own avatar" on storage.objects;
create policy "Users can update own avatar"
on storage.objects for update
to authenticated
using (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = lower(auth.uid()::text)
)
with check (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = lower(auth.uid()::text)
);

drop policy if exists "Users can delete own avatar" on storage.objects;
create policy "Users can delete own avatar"
on storage.objects for delete
to authenticated
using (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = lower(auth.uid()::text)
);
