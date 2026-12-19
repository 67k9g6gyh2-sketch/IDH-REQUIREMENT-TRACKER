-- Final grants: API functions are callable only by signed-in users; nothing is callable anonymously.
revoke execute on all functions in schema public from public;
revoke execute on all functions in schema public from anon;
grant execute on all functions in schema public to authenticated;
revoke execute on all functions in schema app from public;
revoke execute on all functions in schema app from anon;
grant execute on all functions in schema app to authenticated;
grant usage, select on all sequences in schema app to authenticated;
alter default privileges in schema public revoke execute on functions from public;
alter default privileges in schema app revoke execute on functions from public;
