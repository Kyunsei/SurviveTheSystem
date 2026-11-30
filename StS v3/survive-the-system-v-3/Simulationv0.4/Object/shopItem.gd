class_name ShopItem
extends Resource
## One line of a shop's catalog (Shop.items). In the Inspector, drag the lines of the
## list to reorder the menu.

## Species sold (species_name), e.g. "VACUUM". Money: "MONEY:100" = a coin worth 100.
@export var species := ""
@export var price := 0
## Optional picture (empty: the species' own sprite).
@export var icon: Texture2D
## Off: hidden from the menu, without deleting the line.
@export var enabled := true
