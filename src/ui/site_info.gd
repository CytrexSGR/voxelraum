class_name SiteInfo
extends RefCounted
## What the player reads about the factions' building sites (`FactionSites`, docs/plan-sandbox-8-sites.md): the lines beside
## one, the entries of the system map, the marks of the galaxy map and the news. The sites of the current system are asked
## at most once a second (`here`).

const COL_DIM := Hud.COL_DIM
## A site with its mark on the galaxy map is known to him, or at most this many gates from home.
const HOME_HOPS := 2
## The station menu lists the running ones up to this many gates away.
const LIST_HOPS := 3
## A marked course ends this far outside the site, so that the autopilot never aims into it.
const APPROACH_M := 150.0
const POLL_MS := 1000
## More news than this at once is counted only.
const NEWS_SHOWN := 3

## What a partner gets in that system.
const EFFECTS := {
	"foundry": "Steel, alloy, parts and titanium cost you 12 % less here (and sell for less)",
	"dockyard": "Hulls 10 % cheaper and free repairs here",
	"bastion": "No roaming pirates here, two guards by your ships",
	"habitat": "Captains here cost 20 % less, you may hire one more",
}

static var _rows: Array[Dictionary] = []
static var _rows_key: Array = []
static var _rows_at := 0


# --- queries -------------------------------------------------------------------------------------

## The sites that stand in the current system: [{"site" (a `FactionSites` view), "finished", "wanted", "his", "worth"}].
static func here(m: Main) -> Array[Dictionary]:
	if m == null or m.sites == null or ShipCommands.refusal(m) != "":
		return []
	var key := [m.state.get_instance_id(), m.state.current_system]
	var now := Time.get_ticks_msec()
	if key != _rows_key or now - _rows_at >= POLL_MS:
		_rows_key = key
		_rows_at = now
		_rows = []
		var done := FactionSites.finished(m.state)
		var sites := FactionSites.list(m.state)
		sites.append_array(done.slice(maxi(done.size() - FactionSites.KEPT_BODIES, 0)))
		for site in sites:
			if (site["system"] as int) == m.state.current_system:
				_rows.append(row(m.state, site))
	return _rows


## Asks again at the next `here`.
static func forget() -> void:
	_rows_key = []


static func row(state: GameState, site: Dictionary) -> Dictionary:
	var finished := site.has("partner")
	return {"site": site, "finished": finished, "wanted": {} if finished else FactionSites.wanted(state, site),
			"his": his(state, site), "worth": worth(state, site), "open": 0.0 if finished else still_open(state, site)}


## Cr at base prices he brought to this site.
static func his(state: GameState, site: Dictionary) -> float:
	var rec := (state.sites.get("slots", {}) as Dictionary).get(str(site["slot"]), {}) as Dictionary
	if not rec.is_empty() and (rec["life"] as int) == (site["life"] as int):
		return rec["his"] as float
	var e := _done_entry(state, site)
	return 0.0 if e.is_empty() else e["his"] as float


## Cr at base prices of all five stages.
static func worth(state: GameState, site: Dictionary) -> float:
	var ring := state.galaxy.get_system(site["system"] as int).ring
	var out := 0.0
	for stage in FactionSites.STAGES:
		out += Economy.value_cr(FactionSites.bill(state.galaxy.seed, site["kind"] as String, ring, site["slot"] as int,
				site["life"] as int, stage))
	return out


## Cr at base prices he can still bring: what the running stage wants now and the stages after it whole.
static func still_open(state: GameState, site: Dictionary) -> float:
	var ring := state.galaxy.get_system(site["system"] as int).ring
	var stage := site["stage"] as int
	var out := Economy.value_cr(FactionSites.wanted(state, site))   # nothing while it is welded
	for k in range(stage + 1, FactionSites.STAGES):
		out += Economy.value_cr(FactionSites.bill(state.galaxy.seed, site["kind"] as String, ring, site["slot"] as int,
				site["life"] as int, k))
	return out


## The line about his part: what he has, and what makes him a partner while that can still be reached.
static func share_text(r: Dictionary) -> String:
	var have := percent(r["his"] as float, r["worth"] as float)
	var need := (r["worth"] as float) * FactionSites.PARTNER_SHARE
	if (r["his"] as float) >= need - 0.001:
		return "Your share: %d %%, enough for a partner" % have
	if (r["his"] as float) + (r["open"] as float) < need:
		return "Your share: %d %%, too late to become a partner here" % have
	return "Your share: %d %%, partner from %d %%" % [have, roundi(FactionSites.PARTNER_SHARE * 100.0)]


static func _done_entry(state: GameState, site: Dictionary) -> Dictionary:
	for e: Dictionary in state.sites.get("done", []) as Array:
		if (e["slot"] as int) == (site["slot"] as int) and (e["life"] as int) == (site["life"] as int):
			return e
	return {}


## His part of the whole site in percent.
static func percent(brought: float, whole: float) -> int:
	return 0 if whole <= 0.0 else floori(brought / whole * 100.0 + 0.001)


static func near_home(state: GameState, system: int) -> bool:
	return GalaxyMap.hops_from(state.galaxy, state.galaxy.home_id, HOME_HOPS).has(system)


## System id -> the running site the galaxy map marks there.
static func marks(state: GameState) -> Dictionary:
	var out := {}
	var rows := FactionSites.list(state)
	if rows.is_empty():
		return out
	var known := {}
	for id in GalaxyMap.known_systems(state):
		known[id] = true
	known.merge(DeepArray.reach(state))
	known.merge(GalaxyMap.hops_from(state.galaxy, state.galaxy.home_id, HOME_HOPS))
	for site in rows:
		if known.has(site["system"]):
			out[site["system"]] = site
	return out


# --- words ---------------------------------------------------------------------------------------

static func goods_text(wanted: Dictionary) -> String:
	var parts := PackedStringArray()
	for item: String in wanted:
		parts.append("%d %s" % [ceili(wanted[item] as float), Economy.item_name(item)])
	return ", ".join(parts)


static func clock(seconds: int) -> String:
	return "%d:%02d" % [floori(seconds / 60.0), seconds % 60]


static func stage_text(site: Dictionary) -> String:
	var stage := site["stage"] as int
	return "Stage %d of %d: %s" % [stage + 1, FactionSites.STAGES, GreatWorks.STAGE_NAMES[mini(stage, FactionSites.STAGES - 1)]]


static func hostile(state: GameState, site: Dictionary) -> bool:
	return state.standing(site["faction"] as String) == GameState.Standing.HOSTILE


## The lines of the maps for one site row, without its name.
static func detail_lines(state: GameState, r: Dictionary) -> PackedStringArray:
	var site := r["site"] as Dictionary
	var kind := site["kind"] as String
	var out := PackedStringArray()
	if r["finished"] as bool:
		if site["partner"] as bool:
			out.append("Finished. You are a partner.")
			out.append("%s." % EFFECTS[kind])
		else:
			out.append("Finished. You are not a partner.")
			out.append("Partners get: %s." % EFFECTS[kind])
		return out
	out.append(stage_text(site))
	var weld := site["weld"] as int
	if weld > 0:
		out.append("Welding, %s left" % clock(weld))
	else:
		out.append("%d %% of this stage is there" % floori((site["share"] as float) * 100.0))
		out.append("Wants: %s" % goods_text(r["wanted"] as Dictionary))
		if hostile(state, site):
			out.append("They take nothing from an enemy")
	out.append("%s." % share_text(r))
	out.append("Partners get: %s." % EFFECTS[kind])
	return out


## The lines beside a site in reach: [[text, colour]], the first on top.
static func panel_lines(m: Main, r: Dictionary) -> Array[Array]:
	var site := r["site"] as Dictionary
	var kind := site["kind"] as String
	var name := FactionSites.title(site)
	var out: Array[Array] = []
	if r["finished"] as bool:
		out.append(["%s, finished" % name, Hud.COL_TEXT])
		if site["partner"] as bool:
			out.append(["You are a partner", Hud.COL_ROUTE])
			out.append([EFFECTS[kind], Hud.COL_TEXT])
		else:
			out.append(["You are not a partner of this site", Hud.COL_DIM])
			out.append(["Partners get: %s" % EFFECTS[kind], Hud.COL_DIM])
		return out
	var stage := site["stage"] as int
	out.append(["%s, stage %d of %d: %s" % [name, stage + 1, FactionSites.STAGES, GreatWorks.STAGE_NAMES[stage]], Hud.COL_TEXT])
	out.append([share_text(r), Hud.COL_DIM])
	var weld := site["weld"] as int
	if weld > 0:
		out.append(["Welding, %s left" % clock(weld), Hud.COL_ROUTE])
		return out
	out.append(["%d %% of this stage is there" % floori((site["share"] as float) * 100.0), Hud.COL_DIM])
	var wanted := r["wanted"] as Dictionary
	var pays := 0.0
	for item: String in wanted:
		var held := floori(m.player.hold_units(item))
		var units := ceili(wanted[item] as float)
		var line := "%s: %d wanted at %d Cr each" % [Economy.item_name(item), units, roundi(FactionSites.price(item))]
		if held > 0:
			line += ", %d in your hold" % held
		pays += mini(held, units) * FactionSites.price(item)
		out.append([line, Hud.COL_TEXT if held > 0 else Hud.COL_DIM])
	if hostile(m.state, site):
		out.append(["They take nothing from an enemy", Hud.COL_WARN])
	elif m.state.creative:
		out.append([InputSetup.expand("{build_confirm}: deliver"), Hud.COL_ROUTE])
	elif pays > 0.0:
		out.append([InputSetup.expand("{build_confirm}: deliver from your hold for %s") % Hud.format_credits(floori(pays + 0.001)),
				Hud.COL_ROUTE])
	else:
		out.append(["Nothing in your hold that it takes", Hud.COL_DIM])
	return out


# --- in the system -------------------------------------------------------------------------------

## The site the confirm key would deliver to from the hold: in reach, still taking something that is aboard; {} when none.
static func to_deliver(m: Main) -> Dictionary:
	forget()
	for r in here(m):
		var site := r["site"] as Dictionary
		if (r["finished"] as bool) or not m.sites.in_reach(site):
			continue
		for item: String in r["wanted"] as Dictionary:
			if m.state.creative or m.player.hold_units(item) > 0.0:
				return site
	return {}


## The system map's entries of the sites here (`SystemScan`). No body to aim at: a course there ends beside the site, a
## pick in flight aims at its middle ("aim", "size": `TargetPick`).
static func map_items(m: Main, from: Vector3) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for r in here(m):
		var site := r["site"] as Dictionary
		var id := site["id"] as String
		var centre := site["pos"] as Vector3
		var body := m.sites.body(id)
		var radius := body.radius() if body != null else FactionSites.SITE_R
		var away := (from - centre).normalized() if from.distance_to(centre) > 1.0 else Vector3.UP
		var pos := centre + away * (radius + APPROACH_M)
		var faction := site["faction"] as String
		var sub := "Stage %d of %d" % [(site["stage"] as int) + 1, FactionSites.STAGES]
		if r["finished"] as bool:
			sub = "Partner" if (site["partner"] as bool) else "Finished"
		out.append({"kind": MapMath.K_STATION, "key": "site:%s" % id, "ref": null, "pos": pos, "heading": Vector2.ZERO,
			"name": FactionSites.title(site), "kind_name": "Building site", "sub": sub, "faction": faction,
			"stance": MapMath.stance(false, false, m.state.standing(faction)), "col": GalaxyMap.faction_colour(faction),
			"mission": false, "mission_label": "", "next": false, "lane": 0, "radius": 0.0, "height": pos.y - from.y,
			"aim": centre, "size": radius, "lines": detail_lines(m.state, r)})
	return out


# --- news ----------------------------------------------------------------------------------------

## Whether news of `site` reaches him: he is there, delivered there, or it is near home.
static func concerns(state: GameState, site: Dictionary) -> bool:
	return (site["system"] as int) == state.current_system or his(state, site) > 0.0 or near_home(state, site["system"] as int)


## One message for what happened since the last one. `news`: [{"site", "done", "partner"}], oldest first; of one site
## only the last counts.
static func news_text(state: GameState, news: Array[Dictionary]) -> String:
	if news.size() == 1:
		var n := news[0]
		var site := n["site"] as Dictionary
		var what := "%s in %s" % [FactionSites.title(site), state.galaxy.get_system(site["system"] as int).name]
		if not (n["done"] as bool):
			return "%s: stage %d of %d is built" % [what, site["stage"], FactionSites.STAGES]
		return "%s is finished. %s" % [what, "You are a partner now." if (n["partner"] as bool) else "You are not a partner."]
	var parts := PackedStringArray()
	for n: Dictionary in news.slice(0, NEWS_SHOWN):
		var site := n["site"] as Dictionary
		var what := "%s in %s" % [FactionSites.title(site), state.galaxy.get_system(site["system"] as int).name]
		parts.append("%s finished" % what if (n["done"] as bool) else "%s at stage %d of %d" % [what, site["stage"], FactionSites.STAGES])
	if news.size() > NEWS_SHOWN:
		parts.append("%d more" % (news.size() - NEWS_SHOWN))
	return "Building sites: %s" % ", ".join(parts)


## The chronicle's line of a finished one.
static func chronicle_text(state: GameState, site: Dictionary) -> String:
	var e := _done_entry(state, site)
	var share := percent(e.get("his", 0.0) as float, e.get("worth", 0.0) as float)
	var part := "You brought nothing."
	if (e.get("his", 0.0) as float) > 0.0:
		part = "Your share was %d %%%s." % [share, ", you are a partner" if (site["partner"] as bool) else ""]
	return "%s finished in %s. %s" % [FactionSites.title(site), state.galaxy.get_system(site["system"] as int).name, part]


static func finished_at(state: GameState, site: Dictionary) -> float:
	var e := _done_entry(state, site)
	return state.world_time if e.is_empty() else float(e["t"] as int)
