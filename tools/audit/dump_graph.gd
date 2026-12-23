extends Node
## Audit probe (read-only for the game): dumps the road graph as the game processed it, and the road-carved ground, so
## whole-map checks can run in Python.
## Run: godot --headless --path . res://tools/audit/dump_graph.tscn -- --map=<id> --out=<folder>


func _ready() -> void:
	var out: String = Settings.arg_value("--out", "")
	print("USERDIR ", OS.get_user_data_dir())
	print("MAP %s n=%d lattice=%.1f origin=%.1f" % [OsmWorld.DIR, OsmWorld.n, OsmWorld.lattice, OsmWorld.origin])
	print("MEM static after graph load %.0f MB (engine start to here %d ms)" % [OS.get_static_memory_usage() / 1048576.0, Time.get_ticks_msec()])
	print("GRAPH edges %d nodes %d km %.1f" % [RoadGraph.e_pts.size(), RoadGraph.nodes.size(), RoadGraph.total_km()])
	DirAccess.make_dir_recursive_absolute(out)
	_save(out + "/nodes.f32", RoadGraph.nodes.to_byte_array())
	_save(out + "/node_kind.i32", RoadGraph.node_kind.to_byte_array())
	_save(out + "/node_radius.f32", RoadGraph.node_radius.to_byte_array())
	var counts := PackedInt32Array()
	var ranges := PackedInt32Array()
	var hw := PackedFloat32Array()
	var chw := PackedFloat32Array()
	var pts := PackedVector3Array()
	var bank := PackedFloat32Array()
	var cap := PackedFloat32Array()
	for e: int in RoadGraph.e_pts.size():
		var p: PackedVector3Array = RoadGraph.e_pts[e]
		counts.append(p.size())
		pts.append_array(p)
		var rng: Vector2i = RoadMesher.edge_range(e)
		ranges.append(rng.x)
		ranges.append(rng.y)
		hw.append(RoadMesher.half_width(e))
		chw.append(RoadMesher.clear_hw(e))
		for i: int in p.size():
			bank.append(RoadGraph.bank(e, i))
			cap.append(RoadGraph.slab_cap(e, i))
	_save(out + "/counts.i32", counts.to_byte_array())
	_save(out + "/ranges.i32", ranges.to_byte_array())
	_save(out + "/half_width.f32", hw.to_byte_array())
	_save(out + "/clear_hw.f32", chw.to_byte_array())
	_save(out + "/pts.f32", pts.to_byte_array())
	_save(out + "/bank.f32", bank.to_byte_array())
	_save(out + "/cap.f32", cap.to_byte_array())
	_save(out + "/e_type.i32", RoadGraph.e_type.to_byte_array())
	_save(out + "/e_kind.i32", RoadGraph.e_kind.to_byte_array())
	_save(out + "/e_a.i32", RoadGraph.e_a.to_byte_array())
	_save(out + "/e_b.i32", RoadGraph.e_b.to_byte_array())
	_save(out + "/e_width.f32", RoadGraph.e_width.to_byte_array())
	_save(out + "/e_elev.u8", RoadGraph.e_elev)
	var t0: int = Time.get_ticks_msec()
	var bridge := T3dBridge.new(null)
	var img: Image = bridge._cached_ground()
	bridge.free()
	print("GROUND %dx%d ready in %d ms" % [img.get_width(), img.get_height(), Time.get_ticks_msec() - t0])
	_save(out + "/ground.f32", img.get_data())
	print("MEM static after ground %.0f MB, peak %.0f MB" % [OS.get_static_memory_usage() / 1048576.0, OS.get_static_memory_peak_usage() / 1048576.0])
	print("DUMP DONE")
	get_tree().quit()


func _save(path: String, data: PackedByteArray) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_buffer(data)
	f.close()
