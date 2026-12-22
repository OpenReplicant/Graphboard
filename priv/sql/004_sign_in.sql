-- Who the server is to Postgres, and signing in.
create extension if not exists pgcrypto schema public;
set search_path = graphboard, public;

-- The server signs in to Postgres as graphboard_server (Graphboard.DB gives it a password at each start). By itself it may read the
-- change log, make pgGraph's index and call the functions below. For everything else it becomes graphboard_app, for a principal.
do $$ begin
  if not exists (select from pg_roles where rolname = 'graphboard_server') then create role graphboard_server noinherit; end if;
end $$;
grant graphboard_app to graphboard_server;
grant usage on schema graphboard, graph to graphboard_server;
grant select on change to graphboard_server;
create policy stream on change for select to graphboard_server using (true);

-- pgGraph lets only somebody who may select from the tables build its index. It reads them as their owner; the server, by itself, sees no row
grant select on node, edge to graphboard_server;
create policy server on node as restrictive for select to graphboard_server using (false);
create policy server on edge as restrictive for select to graphboard_server using (false);
select graph.grant_graph('default', 'graphboard_server', 'build');

-- a function that runs as its owner looks among temporary tables last, so that nobody puts one in the place of a real one
do $$ declare f regprocedure; begin
  for f in select oid from pg_proc where pronamespace = 'graphboard'::regnamespace and prosecdef loop
    execute format('alter function %s set search_path = graphboard, public, pg_temp', f);
  end loop;
end $$;
revoke execute on function whose(bytea) from public;
grant execute on function whose(bytea) to graphboard_server;

-- nobody is granted these two: only the functions below reach them
create table password (
  principal uuid primary key references principal on delete cascade,
  hash text not null, -- bcrypt, with its salt
  set_at timestamptz not null default now()
);
create table failed (
  name bytea primary key, -- the hash of what was typed: some type their password there
  n int not null default 1,
  since timestamptz not null default now()
);
create table session (
  id uuid primary key default gen_random_uuid(),
  hash bytea not null unique, -- of the token, which only the browser has
  principal uuid not null references principal on delete cascade,
  device text not null default '',
  created_at timestamptz not null default now(),
  seen_at timestamptz not null default now(),
  ends_at timestamptz not null default now() + interval '30 days'
);
create index on session (principal);
alter table password enable row level security;
alter table failed enable row level security;
alter table session enable row level security;
-- everyone sees their own sessions, and may end them
create policy read on session for select using (principal = me());
create policy remove on session for delete using (principal = me());
grant select (id, principal, device, created_at, seen_at, ends_at), delete on session to graphboard_app;

-- however a session ends, whoever listens is told its id: the server closes the pages that are open with it
create function session_ended() returns trigger language plpgsql as
  $$ begin perform pg_notify('graphboard_session', old.id::text); return null; end $$;
create trigger ended after delete on session for each row execute function session_ended();

-- a new key is a new beginning: the password and the sessions there were stop with the old key
create function new_key() returns trigger language plpgsql security definer set search_path = graphboard, public, pg_temp as $$ begin
  delete from password where principal = new.id;
  delete from session where principal = new.id;
  return null;
end $$;
create trigger new_key after update on principal for each row when (old.key_hash is distinct from new.key_hash) execute function new_key();

-- Is this the key or the password of whoever has this name? `why` is null if so, 'wrong', or 'wait' after five failures in fifteen
-- minutes. A name that nobody has costs as much time and is counted the same. A key cannot be guessed, so it always works:
-- nobody can be kept out by somebody who fails in their name.
create function check_secret(called text, secret text, out who uuid, out why text) language plpgsql
  set search_path = graphboard, public, pg_temp as $$
declare kept text; by_key boolean; times int; this bytea := sha256(convert_to(called, 'UTF8')); begin
  select p.id, w.hash, p.key_hash = sha256(convert_to(secret, 'UTF8')) into who, kept, by_key
    from principal p left join password w on w.principal = p.id where p.name = called
    for key share of p; -- so that a key which is replaced meanwhile opens nothing
  if by_key then return; end if;
  -- counted before it is looked at, so that many at once are counted too
  delete from failed where since < now() - interval '15 minutes';
  insert into failed as f (name) values (this) on conflict (name) do update set n = f.n + 1 returning n into times;
  if times > 5 then
    why := 'wait';
  elsif crypt(secret, coalesce(kept, gen_salt('bf', 10))) = kept then
    delete from failed where name = this;
  else
    why := 'wrong';
  end if;
  if why is not null then who := null; end if;
end $$;

-- a session for whoever has this name and this key or password: its token, which is not kept, or why not
create function sign_in(called text, secret text, device text default '', out token text, out why text) language plpgsql security definer
  set search_path = graphboard, public, pg_temp as $$
declare who uuid; begin
  select c.who, c.why into who, why from check_secret(called, secret) c;
  if why is not null then return; end if;
  delete from session where ends_at < now();
  token := encode(gen_random_bytes(32), 'hex');
  insert into session (hash, principal, device) values (sha256(convert_to(token, 'UTF8')), who, left(sign_in.device, 200));
end $$;

-- whose session is this? By the hash of its token, as `whose` by the hash of a key
create function signed_in(token_hash bytea) returns table (id uuid, principal uuid) language plpgsql security definer
  set search_path = graphboard, public, pg_temp as $$ begin
  update session s set seen_at = now() where s.hash = token_hash and s.ends_at > now() and s.seen_at < now() - interval '1 minute';
  return query select s.id, s.principal from session s where s.hash = token_hash and s.ends_at > now();
end $$;

create function sign_out(token_hash bytea) returns void language sql security definer set search_path = graphboard, public, pg_temp as
  $$ delete from session where hash = token_hash $$;

-- A new password for whoever this session is of, who gives the key or the password they have now. Their other sessions end.
-- Why not, or null: 'signed out', 'wrong', 'wait', or 'length' (at least 12 letters; bcrypt reads no more than 72 bytes)
create function set_password(token_hash bytea, secret text, new_one text) returns text language plpgsql security definer
  set search_path = graphboard, public, pg_temp as $$
declare who uuid; called text; why text; begin
  select p.id, p.name into who, called from signed_in(token_hash) s join principal p on p.id = s.principal;
  if who is null then return 'signed out'; end if;
  if length(new_one) < 12 or octet_length(new_one) > 72 then return 'length'; end if;
  select c.why into why from check_secret(called, secret) c;
  if why is not null then return why; end if;
  insert into password (principal, hash) values (who, crypt(new_one, gen_salt('bf', 10)))
    on conflict (principal) do update set hash = excluded.hash, set_at = now();
  delete from session where principal = who and hash <> token_hash;
  return null;
end $$;

revoke execute on function new_key(), check_secret(text, text), sign_in(text, text, text), signed_in(bytea), sign_out(bytea),
  set_password(bytea, text, text) from public;
grant execute on function sign_in(text, text, text), signed_in(bytea), sign_out(bytea), set_password(bytea, text, text)
  to graphboard_server;
