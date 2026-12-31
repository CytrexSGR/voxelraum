class_name PropMeshes
## Procedural prop placeholders (docs/plan-build-2.md, P6), registered with MeshSlots like the mount parts.
## One cell = 1 m (the prop renderer scales by the body's voxel size). Surfaces `metal`, `accent`, `glow`.
## Pipe runs along local Z, girder and antenna stand along local Y on the cell's bottom face, the panel is a
## 0.15 m slab on the bottom face (local -Y), which is the face the prop is attached to.

const KEYS: Array[String] = ["prop_pipe", "prop_girder", "prop_antenna", "prop_panel", "prop_boom", "prop_neon"]

static var _registered := false


static func ensure_registered() -> void:
	if _registered:
		return
	_registered = true
	MeshSlots.register("prop_pipe", build_pipe)
	MeshSlots.register("prop_girder", build_girder)
	MeshSlots.register("prop_antenna", build_antenna)
	MeshSlots.register("prop_panel", build_panel)
	MeshSlots.register("prop_boom", build_boom)
	MeshSlots.register("prop_neon", build_neon)


## 8-sided pipe with flanges at both ends and a collar in the middle. Rests on the bottom face (axis 0.24 m
## above it, the flange radius is 0.26), so a run along a hull does not hover.
static func build_pipe() -> Mesh:
	var b := MountMeshes.Builder.new()
	var lift := -0.24
	b.frustum("metal", Vector3(0, lift, -0.5), 0.17, 0.17, 1.0, 8, "z", false)
	b.frustum("metal", Vector3(0, lift, -0.5), 0.26, 0.26, 0.08, 8, "z", true)
	b.frustum("metal", Vector3(0, lift, 0.42), 0.26, 0.26, 0.08, 8, "z", true)
	b.frustum("accent", Vector3(0, lift, -0.04), 0.21, 0.21, 0.08, 8, "z", true)
	return b.commit()


## Truss: four posts, rings top and bottom, diagonal braces on every side.
static func build_girder() -> Mesh:
	var b := MountMeshes.Builder.new()
	var o := 0.38
	for sx: float in [-1.0, 1.0]:
		for sz: float in [-1.0, 1.0]:
			b.box("metal", Vector3(sx * o, 0, sz * o), Vector3(0.1, 1.0, 0.1))
	for yy: float in [-0.47, 0.47]:
		b.box("metal", Vector3(0, yy, o), Vector3(0.86, 0.06, 0.08))
		b.box("metal", Vector3(0, yy, -o), Vector3(0.86, 0.06, 0.08))
		b.box("metal", Vector3(o, yy, 0), Vector3(0.08, 0.06, 0.86))
		b.box("metal", Vector3(-o, yy, 0), Vector3(0.08, 0.06, 0.86))
	b.beam("accent", Vector3(-o, -0.45, o), Vector3(o, 0.45, o), 0.04)
	b.beam("accent", Vector3(o, -0.45, -o), Vector3(-o, 0.45, -o), 0.04)
	b.beam("accent", Vector3(o, -0.45, o), Vector3(o, 0.45, -o), 0.04)
	b.beam("accent", Vector3(-o, -0.45, -o), Vector3(-o, 0.45, o), 0.04)
	return b.commit()


## Mast with a dish (opening towards -Z) and a glowing tip.
static func build_antenna() -> Mesh:
	var b := MountMeshes.Builder.new()
	b.frustum("metal", Vector3(0, -0.5, 0), 0.22, 0.18, 0.1, 8)                   # foot
	b.frustum("metal", Vector3(0, -0.4, 0), 0.04, 0.035, 0.85, 6)                 # mast to y 0.45
	b.frustum("metal", Vector3(0.0, 0.1, 0.0), 0.3, 0.02, 0.2, 10, "z")           # dish: wide end at z 0, apex at +0.2
	b.box("metal", Vector3(0, 0.1, 0.0), Vector3(0.05, 0.05, 0.12))               # feed arm hub
	b.box("glow", Vector3(0, 0.49, 0), Vector3(0.09, 0.09, 0.09))                 # tip light
	return b.commit()


## 0.15 m slab flush with the bottom face, a thin accent frame on top.
static func build_panel() -> Mesh:
	var b := MountMeshes.Builder.new()
	b.box("metal", Vector3(0, -0.425, 0), Vector3(1.0, 0.15, 1.0))
	b.box("accent", Vector3(0, -0.345, 0), Vector3(0.86, 0.01, 0.06))
	b.box("accent", Vector3(0, -0.345, 0.38), Vector3(0.86, 0.01, 0.05))
	b.box("accent", Vector3(0, -0.345, -0.38), Vector3(0.86, 0.01, 0.05))
	return b.commit()


## Cantilever beam along local Z, resting on the bottom face: a square tube with accent bands and an end cap.
static func build_boom() -> Mesh:
	var b := MountMeshes.Builder.new()
	b.box("metal", Vector3(0, -0.3, 0), Vector3(0.2, 0.2, 1.0))
	b.box("metal", Vector3(0, -0.44, 0), Vector3(0.36, 0.12, 0.24))
	b.box("accent", Vector3(0, -0.3, -0.3), Vector3(0.22, 0.22, 0.06))
	b.box("accent", Vector3(0, -0.3, 0.3), Vector3(0.22, 0.22, 0.06))
	b.box("metal", Vector3(0, -0.3, 0.5), Vector3(0.3, 0.3, 0.04))
	return b.commit()


## Thin glowing strip on the bottom face (local -Y) with a slim metal frame.
static func build_neon() -> Mesh:
	var b := MountMeshes.Builder.new()
	b.box("metal", Vector3(0, -0.48, 0), Vector3(0.9, 0.04, 0.16))
	b.box("glow", Vector3(0, -0.45, 0), Vector3(0.84, 0.04, 0.08))
	return b.commit()
