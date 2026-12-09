-- Remove legacy oversized avatar_base64 payloads from auth user metadata so
-- issued JWT access tokens stay compact and do not trigger HTTP 520 header errors.
update auth.users
set raw_user_meta_data = raw_user_meta_data - 'avatar_base64'
where raw_user_meta_data ? 'avatar_base64';
