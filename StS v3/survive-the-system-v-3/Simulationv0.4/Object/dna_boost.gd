class_name DnaBoosts
## DNA boosts: bring a species to the DnaMachine to discover its DNA (shared by every
## player, saved: SceneMemory.dna), then buy its DNA fruit at the shop and eat it to get its
## boost. A player's boosts stay across scenes and saves (they're agent values), and go
## at death (a new character starts without). Not cumulative: each boost once.
##
## Boosts are bits in the species' `boosts` array (CATRONAUTE). Effects:
##   HP_UP       max health + hp_amount        (TREE)        } one or the other: the last
##   HP_DOWN     max health - hp_amount        (CLOVERMOSS)  } eaten replaces the other
##   CARRY       carrying power = carry_power  (BUGSHEEP, like the power fruit)
##   SPEED       move speed x speed_mult       (SPIDERCRAB)
##   DASH        dash longer, cooldown shorter (CATRONAUTE, NPC)
##   DOUBLE_JUMP one more jump in the air      (JELLYBEE)
##   DEFENSE     every hit - defense_amount    (SPIKYFLOWER)
##   ENERGY      max energy + energy_amount    (GRASS)

enum { NONE, HP_UP, CARRY, SPEED, DASH, DOUBLE_JUMP, DEFENSE, ENERGY, HP_DOWN }

## Every boost, in the shop's order (the count of the "x / n discovered").
const ALL := [HP_UP, CARRY, SPEED, DASH, DOUBLE_JUMP, DEFENSE, ENERGY, HP_DOWN]

## species_name (upper case) -> the boost its DNA unlocks.
const SOURCES := {
	"TREE": HP_UP, "BUGSHEEP": CARRY, "SPIDERCRAB": SPEED, "CATRONAUTE": DASH, "NPC": DASH,
	"JELLYBEE": DOUBLE_JUMP, "SPIKYFLOWER": DEFENSE, "GRASS": ENERGY, "CLOVERMOSS": HP_DOWN,
}

const NAMES := {
	HP_UP: "Max health +20",
	CARRY: "Carry power up",
	SPEED: "Move speed up",
	DASH: "Longer dash, shorter cooldown",
	DOUBLE_JUMP: "Double jump",
	DEFENSE: "Defence +20",
	ENERGY: "Max energy +20",
	HP_DOWN: "Max health -20",
}

## What the shop and the DNA machine call each one (the effect is only told when eaten).
const FRUIT_NAMES := {
	HP_UP: "Tree DNA fruit", CARRY: "Sheep DNA fruit", SPEED: "Crab DNA fruit",
	DASH: "Cat DNA fruit", DOUBLE_JUMP: "Jellybee DNA fruit", DEFENSE: "Spiky DNA fruit",
	ENERGY: "Grass DNA fruit", HP_DOWN: "Clover DNA fruit",
}

const COLORS := {
	HP_UP: Color(0.9, 0.3, 0.3), CARRY: Color(0.85, 0.85, 0.85), SPEED: Color(0.95, 0.55, 0.2),
	DASH: Color(1.0, 0.85, 0.3), DOUBLE_JUMP: Color(0.6, 0.8, 1.0), DEFENSE: Color(0.8, 0.4, 0.9),
	ENERGY: Color(0.4, 0.9, 0.4), HP_DOWN: Color(0.35, 0.45, 0.25),
}

# Amounts (change them here)
static var hp_amount := 20.0
static var carry_power := 50
static var speed_mult := 1.3
static var dash_time_mult := 1.6               # dash lasts longer: goes further
static var dash_cooldown_mult := 0.5           # and comes back sooner
static var defense_amount := 20.0
static var energy_amount := 20.0


static func bit(id: int) -> int:
	return 1 << id


## Has agent i of sp this boost?
static func has(sp, i: int, id: int) -> bool:
	return sp != null and "boosts" in sp and i >= 0 and i < sp.boosts.size() \
			and sp.boosts[i] & bit(id) != 0


static func mask(sp, i: int) -> int:
	return sp.boosts[i] if sp != null and "boosts" in sp and i >= 0 and i < sp.boosts.size() else 0


static func boost_name(id: int) -> String:
	return NAMES.get(id, "?")


static func fruit_name(id: int) -> String:
	return FRUIT_NAMES.get(id, "DNA fruit")


## The boost the DNA of species `species_name` unlocks (NONE: nothing in it).
static func source_of(species_name: String) -> int:
	return SOURCES.get(species_name.to_upper(), NONE)


static func is_unlocked(id: int) -> bool:
	return SceneMemory.dna.has(id)


static func unlocked_count() -> int:
	var n := 0
	for id in ALL:
		if SceneMemory.dna.has(id):
			n += 1
	return n


## Agent i of sp eats the fruit of boost `id` (host / solo). Returns the message to show.
static func give(sp, i: int, id: int) -> String:
	if not ("boosts" in sp) or i >= sp.boosts.size() or id == NONE:
		return "Nothing happens"
	if has(sp, i, id):
		return "Boost already acquired"
	var m: int = sp.boosts[i] | bit(id)
	if id == HP_UP:
		m &= ~bit(HP_DOWN)                    # the tree heals the moss rot...
	elif id == HP_DOWN:
		m &= ~bit(HP_UP)                      # ...and the moss undoes the tree
	sp.boosts[i] = m
	apply_stats(sp, i)
	send(sp, i)
	return "Boost acquired: %s" % boost_name(id)


## Stats kept in the agent's arrays (max health, carry power), from its boosts.
static func apply_stats(sp, i: int) -> void:
	var mod := 0.0
	if has(sp, i, HP_UP):
		mod = hp_amount
	elif has(sp, i, HP_DOWN):
		mod = -hp_amount
	var new_max: float = maxf(sp.max_health + mod, 1.0)
	sp.current_max_health[i] = new_max
	sp.current_health[i] = minf(sp.current_health[i], new_max)
	if has(sp, i, CARRY) and "carrying_power" in sp and i < sp.carrying_power.size():
		sp.carrying_power[i] = maxi(sp.carrying_power[i], carry_power)


## Host: the player of agent i gets its boosts (its client predicts with them: speed,
## dash, double jump).
static func send(sp, i: int) -> void:
	if not ("pilot_id" in sp) or i >= sp.pilot_id.size() or sp.pilot_id[i] < 0:
		return
	var pl = sp.get_pilot(i)
	if pl != null:
		Network.send_boosts(pl.peer_id, mask(sp, i))


# --- Used by the species (ALIFE helpers) ----------------------------------------------------

static func speed_factor(sp, i: int) -> float:
	return speed_mult if has(sp, i, SPEED) else 1.0


static func dash_time_factor(sp, i: int) -> float:
	return dash_time_mult if has(sp, i, DASH) else 1.0


static func dash_cooldown_factor(sp, i: int) -> float:
	return dash_cooldown_mult if has(sp, i, DASH) else 1.0


static func defense(sp, i: int) -> float:
	return defense_amount if has(sp, i, DEFENSE) else 0.0


static func energy_bonus(sp, i: int) -> float:
	return energy_amount if has(sp, i, ENERGY) else 0.0
