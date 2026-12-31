class_name InspectorPick
extends RefCounted
## Picks the VoxelBody under a screen position with a physics ray.

const RANGE_M := 30000.0


## The body under `screen_pos` as seen by `cam`, null for empty space.
static func at_screen(cam: Camera3D, screen_pos: Vector2) -> VoxelBody:
	if cam == null or not cam.is_inside_tree():
		return null
	var space := cam.get_world_3d().direct_space_state
	var from := cam.project_ray_origin(screen_pos)
	var to := from + cam.project_ray_normal(screen_pos) * RANGE_M
	var q := PhysicsRayQueryParameters3D.create(from, to)
	q.collide_with_bodies = true
	q.collide_with_areas = false
	var hit := space.intersect_ray(q)
	if hit.is_empty():
		return null
	return body_of(hit.get("collider"))


## The first VoxelBody on the way up from a collider (the collider itself included).
static func body_of(collider: Variant) -> VoxelBody:
	var n := collider as Node
	var hops := 0
	while n != null and hops < 16:
		if n is VoxelBody:
			return n as VoxelBody
		n = n.get_parent()
		hops += 1
	return null
