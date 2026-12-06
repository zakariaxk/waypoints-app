-- spec_overrides.gears is a list of gear ratios (Core VehicleSpec.gears). The seed stored a
-- bare count, which failed to decode and took down every friends list that car appeared in.
update public.cars set spec_overrides = spec_overrides - 'gears'
  where spec_overrides ? 'gears' and jsonb_typeof(spec_overrides->'gears') <> 'array';

alter table public.cars add constraint cars_spec_overrides_gears check (
  not (spec_overrides ? 'gears')
  or (jsonb_typeof(spec_overrides->'gears') = 'array'
      and jsonb_array_length(spec_overrides->'gears') between 1 and 12)
);
