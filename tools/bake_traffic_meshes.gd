extends SceneTree
## Verifies runtime real-car NPC traffic and police ArrayMeshes built by TrafficMesh from
## data/cars.json (assets_nc/cars/...). Traffic and police now build full-exterior real supercar
## meshes directly at runtime without decimation and without Kenney cc0_cars toy blocks.
## Run: Godot --headless --path . -s res://tools/bake_traffic_meshes.gd

var _done: bool = false


func _process(_dt: float) -> bool:
	if _done:
		return true
	_done = true
	var tm_script: GDScript = load("res://world/traffic_mesh.gd") as GDScript
	if tm_script == null:
		push_error("bake_traffic_meshes: failed to load res://world/traffic_mesh.gd")
		quit(1)
		return true
	var ids: PackedStringArray = tm_script.get("REAL_CAR_IDS")
	for id: String in ids:
		var m: ArrayMesh = tm_script.call("build_real_car_mesh", id) as ArrayMesh
		if m == null:
			print("MISSING %s (assets_nc not present)" % id)
			continue
		var tris: int = int(tm_script.call("tri_count", m))
		var psi: int = int(tm_script.call("paint_surface_index", m))
		var bb: AABB = m.get_aabb()
		print("TRAFFIC %s: %d tris, %d surfaces, paint_surf=%d, AABB pos=%s size=%s" % [id, tris, m.get_surface_count(), psi, bb.position, bb.size])
	var pol: ArrayMesh = tm_script.call("build_real_car_mesh", "bentley_exp10_speed6", Color(0.04, 0.055, 0.085), true, null, true) as ArrayMesh
	if pol != null:
		var ptris: int = int(tm_script.call("tri_count", pol))
		var pbb: AABB = pol.get_aabb()
		print("POLICE bentley_exp10_speed6: %d tris, %d surfaces, AABB pos=%s size=%s" % [ptris, pol.get_surface_count(), pbb.position, pbb.size])
	print("TRAFFIC REAL MESH CHECK DONE")
	quit(0)
	return true
