extends Node
## Probe: boots the cruise map at the spawn, waits for the streamer, then sums triangles of every visible mesh grouped by
## owner (node path, 2 levels under main), MultiMeshes counted per visible instance. Answers "what eats the tri budget".
## Run: ... res://tests/tri_breakdown.tscn -- --map=cruise --preset=low

var main: Node3D
var car: Car
var k: int = 0


func _ready() -> void:
	main = (load("res://main.tscn") as PackedScene).instantiate() as Node3D
	add_child(main)
	car = main.get_node("P1") as Car


func _process(_dt: float) -> void:
	k += 1
	if k < 400:
		return
	var groups: Dictionary = {}
	var cam: Camera3D = get_viewport().get_camera_3d()
	_walk(main, groups, cam)
	var keys: Array = groups.keys()
	keys.sort_custom(func(a: String, b: String) -> bool: return int(groups[a][0]) > int(groups[b][0]))
	var total: int = 0
	for key: String in keys:
		total += int(groups[key][0])
	print("TRIS total %dk (visible MeshInstance3D/MultiMesh only; Terrain3D clipmap not included), render %dk" % [total / 1000, RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME) / 1000])
	for key: String in keys.slice(0, 25):
		print("  %7dk  %4d inst  %s" % [int(groups[key][0]) / 1000, int(groups[key][1]), key])
	get_tree().quit()


static func _tris(m: Mesh) -> int:
	if m == null:
		return 0
	var t: int = 0
	for s: int in m.get_surface_count():
		var a: Array = m.surface_get_arrays(s)
		var ix: PackedInt32Array = a[Mesh.ARRAY_INDEX] if a[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
		t += ix.size() / 3 if not ix.is_empty() else (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
	return t


func _walk(n: Node, groups: Dictionary, cam: Camera3D) -> void:
	if n is Node3D and not (n as Node3D).is_visible_in_tree():
		return
	var tris: int = 0
	var inst: int = 0
	if n is MeshInstance3D:
		var mi := n as MeshInstance3D
		var far: float = mi.visibility_range_end
		var d: float = mi.global_position.distance_to(cam.global_position)
		if far <= 0.0 or d <= far + mi.visibility_range_end_margin:
			tris = _tris(mi.mesh)
			inst = 1
	elif n is MultiMeshInstance3D:
		var mmi := n as MultiMeshInstance3D
		var mm: MultiMesh = mmi.multimesh
		var far_m: float = mmi.visibility_range_end
		var near_m: float = mmi.visibility_range_begin
		var d_m: float = (mmi.global_transform * mmi.get_aabb().get_center()).distance_to(cam.global_position)
		if far_m > 0.0 and d_m > far_m + mmi.visibility_range_end_margin or d_m < near_m:
			mm = null  # past its visibility range: not drawn
		if mm != null:
			var c: int = mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count
			tris = _tris(mm.mesh) * c
			inst = c
	if tris > 0:
		var path: String = str(main.get_path_to(n))
		var parts: PackedStringArray = path.split("/")
		var key: String = "/".join(parts.slice(0, mini(2, parts.size()))) + " :" + n.get_class()
		if parts.size() > 2 and parts[1].begins_with("Tile_"):
			key = "Tile*/" + "/".join(parts.slice(2, mini(4, parts.size()))) + " :" + n.get_class() + " " + (n as GeometryInstance3D).get_class()
			if n is MeshInstance3D and (n as MeshInstance3D).mesh != null:
				key += " " + (n as MeshInstance3D).mesh.resource_path.get_file()
			elif n is MultiMeshInstance3D and (n as MultiMeshInstance3D).multimesh.mesh != null:
				var mesh: Mesh = (n as MultiMeshInstance3D).multimesh.mesh
				key = "Tile*/%s :MultiMesh %s (%d tris each)" % [parts[2], mesh.resource_path.get_file() if mesh.resource_path != "" else mesh.resource_name, _tris(mesh)]
		if not groups.has(key):
			groups[key] = [0, 0]
		groups[key][0] += tris
		groups[key][1] += inst
	for c: Node in n.get_children():
		_walk(c, groups, cam)
