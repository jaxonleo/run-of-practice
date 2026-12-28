-- Softball gets its own skill categories and sub-tags, so Goals, skill
-- tagging and the public softball drills (ROP-Public-Library-Softball.json,
-- imported by scripts/import-public-library.mjs) work like other sports.
-- Adds rows only, and is safe to run twice.
insert into public.skill_categories (sport, name, sort_order)
select v.sport, v.name, v.sort_order from (values
  ('Softball', 'Hitting', 1),
  ('Softball', 'Fielding', 2),
  ('Softball', 'Pitching', 3),
  ('Softball', 'Throwing', 4),
  ('Softball', 'Baserunning', 5),
  ('Softball', 'Conditioning', 6),
  ('Softball', 'Team Play', 7)
) as v(sport, name, sort_order)
where not exists (
  select 1 from public.skill_categories sc where sc.sport = v.sport and sc.name = v.name
);

insert into public.skill_tags (category_id, scope, name)
select sc.id, 'global', v.tag_name
from (values
  ('Softball', 'Hitting', 'Bat path'),
  ('Softball', 'Hitting', 'Timing / pitch recognition'),
  ('Softball', 'Hitting', 'Contact to all fields'),
  ('Softball', 'Hitting', 'Bunting / bat control'),
  ('Softball', 'Hitting', 'Slapping'),
  ('Softball', 'Fielding', 'Glove work / fundamentals'),
  ('Softball', 'Fielding', 'Footwork on ground balls'),
  ('Softball', 'Fielding', 'Pop-up communication'),
  ('Softball', 'Fielding', 'Outfield reads / routes'),
  ('Softball', 'Pitching', 'Windmill mechanics'),
  ('Softball', 'Pitching', 'Command'),
  ('Softball', 'Pitching', 'Change of speed'),
  ('Softball', 'Pitching', 'Fielding the circle'),
  ('Softball', 'Pitching', 'Catching / framing'),
  ('Softball', 'Throwing', 'Arm action'),
  ('Softball', 'Throwing', 'Accuracy'),
  ('Softball', 'Throwing', 'Quick release / transfers'),
  ('Softball', 'Throwing', 'Arm care / warm-up'),
  ('Softball', 'Baserunning', 'Leaving on release'),
  ('Softball', 'Baserunning', 'First-to-third'),
  ('Softball', 'Baserunning', 'Sliding technique'),
  ('Softball', 'Baserunning', 'Stealing bags'),
  ('Softball', 'Conditioning', 'Speed / sprint work'),
  ('Softball', 'Conditioning', 'Agility'),
  ('Softball', 'Conditioning', 'Strength'),
  ('Softball', 'Conditioning', 'Endurance'),
  ('Softball', 'Team Play', 'Situational awareness'),
  ('Softball', 'Team Play', 'Communication'),
  ('Softball', 'Team Play', 'Cutoffs and relays'),
  ('Softball', 'Team Play', 'Bunt defense')
) as v(sport, category, tag_name)
join public.skill_categories sc on sc.sport = v.sport and sc.name = v.category
where not exists (
  select 1 from public.skill_tags st
  where st.category_id = sc.id and st.scope = 'global' and st.name = v.tag_name
);
