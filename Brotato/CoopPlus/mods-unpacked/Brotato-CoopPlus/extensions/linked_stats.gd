extends "res://singletons/linked_stats.gd"

# Vanilla 1.1.15.4 resolves every stat link's source through RunData.get_stat()
# (+ TempStats for non-permanent sources) but never includes the LinkedStats
# contribution of the source stat itself. Any second-order link therefore reads
# a source that is itself link-driven as its base value only. Concrete case:
# Beast Master gains Speed per pet via a stat link, so Power Generator
# (+damage per permanent Speed) sees Speed = base 0 and never adds damage.
# Because the host authoritative-syncs computed stats, remote players suffer
# the most visible breakage. Source values are recomputed as RunData +
# TempStats + LinkedStats so nested links resolve in registration order.

func reset_player(player_index: int) -> void :
	# Grandparent TempStats.reset_player(): clear this singleton's own
	# contributions without re-running the vanilla (base-only) link pass.
	player_stats[player_index] = init_stats()
	Utils.reset_stat_cache(player_index)

	update_for_player_every_half_sec[player_index] = false

	var actual_nb_scaled_cache = {}

	var effects = RunData.get_player_effects(player_index)
	for linked_stat in effects[Keys.stat_links_hash]:
		assert (linked_stat[0] is int)
		var stat_to_tweak: int = linked_stat[0]
		var nb_stat_to_tweak: = int(linked_stat[1])
		assert (linked_stat[2] is int)
		var stat_scaled: int = linked_stat[2]
		var nb_stat_scaled: = int(linked_stat[3])
		var perm_stats_only: bool = linked_stat[4]
		var is_item: bool = Keys.hash_to_string[stat_scaled].begins_with("item_")
		var actual_nb_scaled: = 0.0
		if actual_nb_scaled_cache.has(stat_scaled):
			actual_nb_scaled = actual_nb_scaled_cache[stat_scaled]
		else:
			if stat_scaled == Keys.materials_hash:
				actual_nb_scaled = RunData.get_player_gold(player_index)
				update_for_player_every_half_sec[player_index] = true
			elif stat_scaled == Keys.structure_hash:
				actual_nb_scaled = RunData.get_nb_structures(player_index)
			elif stat_scaled == Keys.stat_pet_hash:
				actual_nb_scaled = RunData.get_nb_pets(player_index)
			elif stat_scaled == Keys.burning_enemy_hash:
				actual_nb_scaled = RunData.current_burning_enemies
				update_for_player_every_half_sec[player_index] = true
			elif stat_scaled == Keys.living_enemy_hash:
				actual_nb_scaled = RunData.current_living_enemies
				update_for_player_every_half_sec[player_index] = true
			elif stat_scaled == Keys.living_tree_hash:
				actual_nb_scaled = RunData.current_living_trees
				update_for_player_every_half_sec[player_index] = true
			elif stat_scaled == Keys.percent_player_missing_health_hash:
				var current_health = RunData.get_player_current_health(player_index)
				var max_health = RunData.get_player_max_health(player_index)
				actual_nb_scaled = WeaponService.apply_inverted_health_bonus(1, 1, current_health, max_health)
				update_for_player_every_half_sec[player_index] = true
			elif stat_scaled == Keys.different_item_hash:
				actual_nb_scaled = RunData.get_nb_different_items_of_tier( - 1, player_index)
			elif stat_scaled == Keys.common_item_hash:
				actual_nb_scaled = RunData.get_nb_different_items_of_tier(Tier.COMMON, player_index)
			elif stat_scaled == Keys.legendary_item_hash:
				actual_nb_scaled = RunData.get_nb_different_items_of_tier(Tier.LEGENDARY, player_index)
			elif stat_scaled == Keys.duplicate_item_hash:
				actual_nb_scaled = RunData.get_duplicate_items_count(player_index)
			elif is_item:
				actual_nb_scaled = RunData.get_nb_item(stat_scaled, player_index)
			elif stat_scaled == Keys.free_weapon_slots_hash:
				actual_nb_scaled = RunData.get_free_weapon_slots(player_index)
			else:
				if effects.has(stat_scaled):
					# Fix: include this singleton's own contribution for the
					# source stat so link-driven sources (character links such
					# as Beast Master's pets -> Speed) resolve for later links.
					if perm_stats_only == true:
						actual_nb_scaled = RunData.get_stat(stat_scaled, player_index) + get_stat(stat_scaled, player_index)
					else:
						actual_nb_scaled = RunData.get_stat(stat_scaled, player_index) + TempStats.get_stat(stat_scaled, player_index) + get_stat(stat_scaled, player_index)
				else:
					continue
			actual_nb_scaled_cache[stat_scaled] = actual_nb_scaled

		var amount_to_add: = int(nb_stat_to_tweak * (actual_nb_scaled / nb_stat_scaled))

		add_stat(stat_to_tweak, amount_to_add, player_index)
