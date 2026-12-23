-- A yes is to what was proposed. So it is refused when what the action takes or does was changed after that, since whoever says yes sees only its name.
set search_path = graphboard, public;

alter table action add column changed_at timestamptz;
update action set changed_at = created_at;
alter table action alter column changed_at set not null, alter column changed_at set default clock_timestamp();

create function action_changed() returns trigger language plpgsql set search_path = graphboard, public, pg_temp as $$
begin
  new.changed_at := case when (new.type, new.fits, new.unless, new.inputs, new.does) is distinct from (old.type, old.fits, old.unless, old.inputs, old.does)
    then clock_timestamp() else old.changed_at end;
  return new;
end $$;
create trigger changed before update on action for each row execute function action_changed();

-- as in 018, with one more reason to refuse a yes
create or replace function act_decide(which uuid, yes boolean, given jsonb, because text) returns setof act
  language plpgsql security definer set search_path = graphboard, public, pg_temp as $$
declare a act; mine int; own boolean; rules board_action; begin
  select l.rank into mine from act x join level(me()) l on l.board = x.board where x.id = which;
  if mine is null then return; end if;
  select * into a from act where id = which for update;
  own := exists (select from act x where x.id = which and x.by = me());
  if a.state <> 'proposed' then raise exception 'that is % already', a.state; end if;
  if not (own and not yes) then
    if mine < 2 or coalesce((select kind from principal where id = me()), '') <> 'person' then
      raise exception 'not allowed' using errcode = '42501'; end if;
  end if;
  if yes then
    select * into rules from board_action b where b.board = a.board and b.action = a.action;
    if not found then raise exception 'this board has turned off the action "%"', a.action; end if;
    if exists (select from action x where x.name = a.action and x.changed_at > a.at) then
      raise exception 'the action "%" was changed after this was proposed: say no, and propose it again', a.action; end if;
    if rules.ask = 'everyone' and own then raise exception 'somebody else has to say yes to this'; end if;
  end if;
  return query update act set state = case when yes then 'done' else 'dismissed' end, decided_by = me(), decided_at = clock_timestamp(), why = because,
      proposed = case when yes and given is distinct from a.inputs then a.inputs end, inputs = case when yes then given else a.inputs end
    where id = which returning *;
end $$;
