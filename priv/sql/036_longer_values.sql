-- A note on somebody, or what is in a dish, is longer than an amount or a state: 200 characters cut it off.
set search_path = graphboard, public;

alter table observation drop constraint observation_value_check, add check (length(value) <= 2000);
alter table statement drop constraint statement_value_check, add check (length(value) <= 2000);
