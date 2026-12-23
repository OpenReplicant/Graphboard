-- The passages that name new things. Under row security Postgres keeps the search for words off its index, since it could tell something of
-- rows one may not see: 350 names among 6,700 passages took 20 s. So this looks as the server does, and asks itself what the caller may.
create function graphboard.named_before(ids uuid[]) returns void language sql security definer set search_path = graphboard, public, pg_temp as $$
  insert into mention (passage, node, board)
  select p.id, n.id, p.board from node n join passage p on p.words @@ phraseto_tsquery('english', n.name)
   where n.id = any(ids) and n.board in (select may(1)) and p.board in (select may(2))
     and length(n.name) >= 3 and strpos(lower(p.text), lower(n.name)) > 0
  on conflict do nothing $$;
revoke execute on function graphboard.named_before(uuid[]) from public;
grant execute on function graphboard.named_before(uuid[]) to graphboard_app;
