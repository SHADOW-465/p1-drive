# City-Racing-style layer: build plan (draft, Nov 26 2026)

Owner wants: auto shops (paint/tuning), car dealerships, races, NPC traffic, police chases, plus a garage where car colour can be changed in a physical place.
Inspiration named by owner: "City Racing" (2008 freeware street racing game). Only verified fact: a freeware street racing game set in a large city with rural surroundings (MobyGames listing snippet). The feature list above comes from the owner's memory, not from a source.

## Why phases
Each item needs the one before it. NPC cars and police are the heaviest: this game already runs 24 fps avg on Lofoten and about 42 on Map 1 at medium, so traffic must be small and cheap.

## Phases (build in this order, each verified by render + tests before the next)
1. **Garage + paint (first, smallest):** a physical garage building at a fixed spot on Map 1 (and one on Lofoten). Drive in or press a key at the door: camera orbits the car, colour picker (preset swatches + free colour), finish (gloss/matte/metallic), saved per car in settings. Needs no money system.
2. **Races:** start markers on the road, waypoint race, timer, finish line, reward. Reuses the road graph and autodrive waypoints.
3. **Money + dealership:** money from races; dealership building where the 5 existing cars can be bought/sold. Only 5 cars exist today, so this is a thin shop until more models are added.
4. **Auto shop:** tuning (power/grip/brakes) that edits car numbers in data/cars.json at runtime. After the garage exists.
5. **NPC traffic:** cheap kinematic cars following the road graph, 8-12 near the player only, using free low-poly models (none in the repo yet: must be sourced, CC0 or credited).
6. **Police chase:** needs traffic. A wanted level, 1-3 pursuit cars that follow the player, a busted/escape rule. Police livery by repainting an existing car model unless a free police model is found.

## Shippable cut
Phases 1-2 are the first release. Phases 3-4 next. Phases 5-6 only after traffic cost is measured on this laptop.

## Risks
- Frame rate: traffic and police multiply physics + draw calls. Measure before keeping.
- Asset licences: any downloaded model must be CC0 or CC-BY and credited in assets/CREDITS.md.
- Scope: this is a game layer, not a map fix. Roads/bridges, interiors and water jobs come before it.
