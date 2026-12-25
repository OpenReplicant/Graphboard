-- What a calendar in a folder states (.ics). An event is schema.org's; who calls it and who is asked are Authors, known by their addresses.
set search_path = graphboard, public;

insert into term (name, kind, vocabulary, spread, iri, about) values
  ('Event',        'thing', 'papers', 0.5, 'https://schema.org/Event', 'something that happens at a time: a meeting, an appointment; it may repeat'),
  ('organised_by', 'link',  'papers', 0.3, 'https://schema.org/organizer', 'who calls it'),
  ('attended_by',  'link',  'papers', 0.3, 'https://schema.org/attendee', 'who is asked to it; `answer` says what they said');
insert into term_ends values ('organised_by', 'Event', 'Author'), ('attended_by', 'Event', 'Author');
