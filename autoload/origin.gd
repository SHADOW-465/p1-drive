extends Node
## Floating origin (PLAN 2.1). World = local + offset. Scene nodes live in local coords.

signal shifted(d: Vector3)

# maybe_shift rounds to whole STEPs, so each shift moves ~THRESHOLD and leaves the car near 0:
# 2048 m at 400 km/h (111 m/s) = ~18 s per shift (the owner's ~20 s hitch); 4096 m = ~37 s. Terrain3D relabels its
# regions on a whole-region shift (~50 ms) and re-imports the map on any other (~1 s), hence STEP = one region.
# float32 ulp at 4096 m is ~0.5 mm, still fine for physics/rendering.
const THRESHOLD: float = 4096.0
const STEP: float = 4096.0  # whole tiles (TileGen.TILE) and whole Terrain3D regions (256 x 16 m): a shift only relabels them

var offset: Vector3 = Vector3.ZERO
var shifts: int = 0


func to_world(local: Vector3) -> Vector3:
	return local + offset


func to_local(world: Vector3) -> Vector3:
	return world - offset


## Call from a physics frame with the car's local position; shifts by whole tiles when far out.
func maybe_shift(local: Vector3) -> bool:
	if maxf(absf(local.x), absf(local.z)) <= THRESHOLD:
		return false
	shift_by(Vector3(roundf(local.x / STEP) * STEP, 0.0, roundf(local.z / STEP) * STEP))
	return true


func shift_by(d: Vector3) -> void:
	offset += d
	shifts += 1
	shifted.emit(d)


func reset() -> void:
	offset = Vector3.ZERO
	shifts = 0
