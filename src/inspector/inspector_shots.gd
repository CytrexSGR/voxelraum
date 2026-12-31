class_name InspectorShots
extends RefCounted
## Where inspector screenshots go: <pictures>/Voxelraum/inspector_<tag>_<yyyyMMdd-HHmmss>.png. In the project folder a text
## file `LOCAL` can name another folder; a build does not carry it.

const LOCAL := "res://tools/shots_dir.txt"

static var dir_override := ""


static func dir() -> String:
	var d := dir_override
	if d == "":
		d = FileAccess.get_file_as_string(LOCAL).strip_edges() if FileAccess.file_exists(LOCAL) else ""
	if d.begins_with("~/"):
		d = OS.get_environment("HOME").path_join(d.substr(2))
	if d == "":
		var pictures := OS.get_system_dir(OS.SYSTEM_DIR_PICTURES)
		d = pictures.path_join("Voxelraum") if pictures.is_absolute_path() else ProjectSettings.globalize_path("user://screenshots")
	return d


## Writes `img`, returns the path; "" when there is no image (headless) or the write failed.
static func save(img: Image, tag: String) -> String:
	if img == null or img.is_empty():
		return ""
	var d := dir()
	DirAccess.make_dir_recursive_absolute(d)
	var stamp := Time.get_datetime_string_from_system(false, false).replace("-", "").replace(":", "").replace("T", "-").replace(" ", "-")
	var path := d.path_join("inspector_%s_%s.png" % [tag if tag != "" else "view", stamp])
	if img.save_png(path) != OK:
		return ""
	return path
