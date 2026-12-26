extends Reference

# A wave is a replaceable entry: retrying wave N discards N and later waves.
# This avoids counting a failed attempt twice in the run total.
var waves = {}
var wave = 0
var elapsed = 0.0
var count = 1
var token = ""

func reset() -> void:
	waves.clear()
	wave = 0
	elapsed = 0.0
	token = ""

func begin(number: int, attempt: String, players: int) -> void:
	if attempt == token:
		return
	for old in waves.keys():
		if int(old) >= number:
			waves.erase(old)
	wave = number
	token = attempt
	count = int(clamp(players, 1, 4))
	elapsed = 0.0
	waves[wave] = {}

func record(player: int, amount: int, category: String, source: String) -> void:
	if token == "" or player < 0 or player >= 4 or amount <= 0:
		return
	count = max(count, player + 1)
	var current = waves[wave]
	if not current.has(player):
		current[player] = {"damage": 0, "sources": {}}
	var entry = current[player]
	entry.damage += amount
	var key = category + "\t" + source
	entry.sources[key] = int(entry.sources.get(key, 0)) + amount

func snapshot(details: bool = false) -> Dictionary:
	var rows = []
	for player in range(count):
		var damage = 0
		var total = 0
		var sources = {}
		for number in waves:
			var entry = waves[number].get(player, {})
			total += int(entry.get("damage", 0))
			if int(number) == wave:
				damage = int(entry.get("damage", 0))
			if details:
				for key in entry.get("sources", {}):
					if not sources.has(key):
						sources[key] = [0, 0]
					var value = int(entry.sources[key])
					sources[key][1] += value
					if int(number) == wave:
						sources[key][0] += value
		var row = {"player": player, "wave": damage, "run": total,
			"dps": float(damage) / max(1.0, elapsed)}
		if details:
			var items = []
			for key in sources:
				var parts = str(key).split("\t", true, 1)
				items.append({"group": parts[0], "name": parts[1],
					"wave": sources[key][0], "run": sources[key][1]})
			items.sort_custom(self, "_sort_sources")
			# Keep the wire payload bounded without losing the totals.
			if items.size() > 48:
				var rest = {"group": "其他", "name": "其余来源合计", "wave": 0, "run": 0}
				for i in range(47, items.size()):
					rest.wave += items[i].wave
					rest.run += items[i].run
				items.resize(47)
				items.append(rest)
			row["sources"] = items
		rows.append(row)
	return {"wave": wave, "elapsed": elapsed, "rows": rows}

func _sort_sources(a: Dictionary, b: Dictionary) -> bool:
	if a.wave != b.wave:
		return a.wave > b.wave
	if a.run != b.run:
		return a.run > b.run
	return str(a.name) < str(b.name)

static func valid_state(value: Dictionary) -> bool:
	if not whole_number(value.get("wave")) or int(value.wave) < 1:
		return false
	if not _number(value.get("elapsed")) or value.elapsed < 0 or is_nan(float(value.elapsed)) or is_inf(float(value.elapsed)):
		return false
	var rows = value.get("rows")
	if typeof(rows) != TYPE_ARRAY or rows.empty() or rows.size() > 4:
		return false
	var seen = []
	for row in rows:
		if typeof(row) != TYPE_DICTIONARY:
			return false
		var player = row.get("player")
		if not whole_number(player) or player < 0 or player > 3 or seen.has(int(player)):
			return false
		seen.append(int(player))
		for key in ["wave", "run"]:
			if not whole_number(row.get(key)) or row[key] < 0:
				return false
		if not _number(row.get("dps")) or row.dps < 0 or is_nan(float(row.dps)) or is_inf(float(row.dps)):
			return false
		var sources = row.get("sources", [])
		if typeof(sources) != TYPE_ARRAY or sources.size() > 48:
			return false
		for item in sources:
			if typeof(item) != TYPE_DICTIONARY:
				return false
			for key in ["group", "name"]:
				if typeof(item.get(key)) != TYPE_STRING or item[key].length() > 96:
					return false
			for key in ["wave", "run"]:
				if not whole_number(item.get(key)) or item[key] < 0:
					return false
	return true

static func _number(value) -> bool:
	return typeof(value) == TYPE_INT or typeof(value) == TYPE_REAL

# six666 transports JSON; Godot 3 parses integral JSON values as TYPE_REAL.
static func whole_number(value) -> bool:
	return _number(value) and not is_nan(float(value)) and not is_inf(float(value)) and abs(float(value)) <= 9007199254740991.0 and floor(float(value)) == float(value)
