-- What is known of a person, who is a thing like any other: what they said of themselves, and what somebody took from it. A person says yes to it, sees
-- all of it and can have it forgotten. And an action that may wait more than once for the same thing, since of a person many things are noted.
set search_path = graphboard, public;

insert into vocabulary values ('people', 'http://xmlns.com/foaf/0.1/', 'who somebody is, and what is known of them');
insert into term (name, kind, vocabulary, spread, iri, about) values
  ('Person', 'thing', 'people', 0.5, 'http://xmlns.com/foaf/0.1/Person', 'somebody: what is known of them is what is so of this thing now');

-- `many`: it may be proposed for a thing while the same action waits there with other inputs, and what was refused is not proposed again
alter table action add column many boolean not null default false;
alter table act add column apart text not null default '';
drop index act_waits;
create unique index act_waits on act (board, action, target, apart) where state = 'proposed';

-- what tells two such proposals apart: the inputs that have to be given, whatever the size of their letters
create function act_apart(of_action text, given jsonb) returns text language sql stable set search_path = graphboard, public, pg_temp as $$
  select case when a.many then md5(coalesce((select string_agg(i ->> 'name' || '=' || lower(btrim(given ->> (i ->> 'name'))), '|' order by i ->> 'name')
    from jsonb_array_elements(a.inputs) i where i -> 'required' is distinct from 'false'), '')) else '' end from action a where a.name = of_action $$;

-- as in 018, with these two
create or replace function act_new(on_board uuid, of_action text, lasting uuid, target text[], called text, given jsonb, only_propose boolean) returns setof act
  language plpgsql security definer set search_path = graphboard, public, pg_temp as $$
declare mine int; rules board_action; waits boolean; this text; begin
  select l.rank into mine from level(me()) l where l.board = on_board;
  if mine is null then raise exception 'not allowed' using errcode = '42501'; end if;
  select * into rules from board_action b where b.board = on_board and b.action = of_action;
  if not found then raise exception 'this board has not turned on the action "%"', of_action; end if;
  if not exists (select from node n where n.id = lasting and n.board = on_board) then raise exception 'the thing is not on this board'; end if;
  waits := only_propose or rules.ask = 'everyone' or coalesce((select kind from principal where id = me()), '') <> 'person';
  if mine < (case when waits and rules.propose = 'read' then 1 else 2 end) then raise exception 'not allowed' using errcode = '42501'; end if;
  if waits and (select count(*) from act a where a.board = on_board and a.by = me() and a.state = 'proposed') >= 200 then
    raise exception 'you have 200 proposals on this board that wait for an answer'; end if;
  this := act_apart(of_action, given);
  if exists (select from act a where a.board = on_board and a.action = of_action and a.target = act_new.target and a.apart = this and a.state = 'proposed') then
    raise exception 'that is proposed already, and waits for an answer'; end if;
  if waits and this <> '' and exists (select from act a where a.board = on_board and a.action = of_action and a.target = act_new.target and a.apart = this
      and a.state = 'dismissed' and a.decided_by is distinct from a.by) then
    raise exception 'that was proposed before, and the answer was no'; end if;
  return query insert into act (board, action, node, target, name, inputs, state, by, apart)
    values (on_board, of_action, lasting, target, called, given, case when waits then 'proposed' else 'done' end, me(), this) returning *;
end $$;

insert into action (name, type, many, about, inputs, does) values
  ('note about them', 'Person', true, 'One thing about this person that will still matter in a month: their name, what they prefer, a detail of their life or work. What is noted under the same words takes the place of what was there. Only what they said themselves or what follows from it; never health, faith, politics, origin or sex life unless they ask for it.',
   '[{"name": "what", "kind": "text", "most": 60, "about": "what it is of them, in a few plain words, such as: prefers answers, is called, works on"},
     {"name": "value", "kind": "text", "most": 200, "about": "as short as it can be, such as: short, with the result first"},
     {"name": "heard", "kind": "choice", "choices": ["said", "inferred"], "about": "whether they said so, or it is taken from what they said or did"},
     {"name": "from", "kind": "text", "most": 200, "required": false, "about": "where: the day and their words"}]',
   '[{"set": "{what}", "to": "{value}"}]');

-- One property of a thing is forgotten: what was observed and said of it, and what was proposed and done under its name. It takes `write`
create function forget_property(on_board uuid, thing uuid, called text) returns int
  language plpgsql security definer set search_path = graphboard, public, pg_temp as $$
declare acts uuid[]; n int; begin
  if coalesce((select l.rank from level(me()) l where l.board = on_board), 0) < 2 then raise exception 'not allowed' using errcode = '42501'; end if;
  delete from observation o where o.board = on_board and o.node = thing and o.property = called;
  get diagnostics n = row_count;
  delete from statement s where s.board = on_board and s.node = thing and s.property = called;
  with gone as (delete from act a where a.board = on_board and a.node = thing and exists (select from action x, jsonb_array_elements(x.does) d
      where x.name = a.action and d ->> 'set' = '{what}' and a.inputs ->> 'what' = called) returning a.id)
    select array_agg(id) into acts from gone;
  delete from node x where x.board = on_board and x.type = 'Action' and x.key = any (select 'act: ' || id from unnest(acts) id);
  return n + coalesce(cardinality(acts), 0);
end $$;
revoke execute on function act_apart(text, jsonb), forget_property(uuid, uuid, text) from public;
grant execute on function forget_property(uuid, uuid, text) to graphboard_app;
