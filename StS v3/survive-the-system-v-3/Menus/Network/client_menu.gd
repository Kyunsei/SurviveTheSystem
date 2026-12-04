extends Control

var IP_ADDRESS = "192.168.0.1"#"127.0.0.1"
var Local_address = "192.168.0.1"#"127.0.0.1"
var V_address ="" 
var K_address = "http://192.168.1.175"
var newIP = ""
#var tried_already = false
var PORT = 10000

var peer: ENetMultiplayerPeer

var isconnected = false

signal client_started
signal simulation_started

func _ready() -> void:
		#connect signal of connection with function
	#multiplayer.peer_connected.connect(on_connection)
	
	#multiplayer.server_disconnected.connect(on_server_disconnected)
	#multiplayer.connected_to_server.connect(on_client_connection)
	#multiplayer.connection_failed.connect(on_connection_failed)
	pass

	#connect_to_server(IP_ADDRESS, PORT)



func check_connection():
	if multiplayer.multiplayer_peer:
		match multiplayer.multiplayer_peer.get_connection_status():
			MultiplayerPeer.CONNECTION_CONNECTED:
				$Label_server.text = "Connected to server"
			MultiplayerPeer.CONNECTION_CONNECTING:
				$Label_server.text = "Connecting..."
			MultiplayerPeer.CONNECTION_DISCONNECTED:
				$Label_server.text = "Disconnected"


func _process(_delta: float) -> void:
	pass
	'get_server_readiness.rpc_id(1)

	if GlobalSimulationParameter.server_ready:
		$VBoxContainer/Button_Play.disabled = false
	else:
			$VBoxContainer/Button_Play.disabled = true'

	#check_connection()

func connect_to_server(IP_ADDRESSv, PORTv):
	peer = ENetMultiplayerPeer.new()
	print(IP_ADDRESSv, PORTv)
	peer.create_client(IP_ADDRESSv, PORTv)
	multiplayer.multiplayer_peer = peer
	$Label_server.text = "Connecting..."

@rpc("any_peer","call_local")
func get_server_readiness():
	set_server_readiness.rpc(GlobalSimulationParameter.server_ready) 

@rpc("any_peer","call_local")
func set_server_readiness(v):
	GlobalSimulationParameter.server_ready = v



func on_client_connection():
	pass
	$Label_server.text = "Connected to server"
	get_server_readiness.rpc_id(1)
	if GlobalSimulationParameter.server_ready:

		$VBoxContainer/Button_Play.disabled = false

func on_connection_failed():
	'if tried_already == false:
		newIP =V_address
		connect_to_server(newIP, PORT)
	else:
		pass'
	$Label_server.text = "Connection failed"
	$VBoxContainer/Button_Play.disabled = true


	
func on_server_disconnected():
	$Label_server.text = "Server OFFLINE"
	$VBoxContainer/Button_Play.disabled = true
	GlobalSimulationParameter.server_ready = false
	show()
	Input.set_mouse_mode(Input.MOUSE_MODE_VISIBLE)
	#print("here SERVER")
	connect_to_server(IP_ADDRESS, PORT)


func _on_button_play_pressed() -> void:
	hide()
	client_started.emit()
	print("client started emit")
	#get_tree().change_scene_to_file("res://main_game.tscn")




func _on_button_localconnect_pressed() -> void:
	connect_to_server(Local_address, PORT)


func _on_button_onlineconnect_pressed() -> void:
	newIP =K_address
	connect_to_server(newIP, PORT)


func _on_button_onlineconnect_2_pressed() -> void:
	newIP =V_address
	connect_to_server(newIP, PORT)


func _on_button_online_pressed() -> void:
	print(IP_ADDRESS)
	print(PORT)
	connect_to_server(IP_ADDRESS, PORT)


func _on_port_text_changed(new_text: String) -> void:
	PORT = int(new_text)


func _on_ip_text_changed(new_text: String) -> void:
	IP_ADDRESS = new_text


###############################################New menu

func _on_button_quit_pressed() -> void:
	get_tree().quit()


func _on_button_join_game_pressed() -> void:
	$JoinGame_menu.show()
	$JoinGame_menu.init()


func _on_button_host_game_pressed() -> void:
	$HostGame_menu.show()
	$HostGame_menu.init()

@onready var settings: SettingsPanel = $Settings   # its path in your menu scene

func _on_button_settings_pressed() -> void:
	settings.open_panel()


func _on_button_credits_pressed() -> void:
	pass # Replace with function body.


func _on_button_pressed() -> void:
	get_tree().change_scene_to_file("res://Z_TEST/alife_pref_test.tscn")


func _on_button_2_pressed() -> void:
	#get_tree().change_scene_to_file("res://Simulationv0.4/world/Creative/new_simulation_manager.tscn")
	SceneMemory.play_creative(get_tree(), creative_scene)        # never saved


## Where a new game starts.
@export_file("*.tscn") var new_game_scene := "res://Simulationv0.4/world/cat_station/main_cat_station.tscn"
## Where creative mode starts (can be the same scene).
@export_file("*.tscn") var creative_scene := "res://Simulationv0.4/world/cat_station/main_cat_station.tscn"
@export_file("*.tscn") var survival_scene := "res://Simulationv0.4/world/cat_station/main_cat_station.tscn"


func _on_creative_debug_2_pressed() -> void:	
	
	SceneMemory.play_continue(get_tree(), new_game_scene)        # the save, or a new game

	'var path := SceneMemory.continue_path()
	if path == "":
		path = "res://Simulationv0.4/world/cat_station/main_cat_station.tscn"   # new game
	Network.change_scene(path)'


func _on_reset_pressed() -> void:
	SceneMemory.reset(get_tree())
	pass # Replace with function body.


func _on_survival_pressed() -> void:
	#get_tree().change_scene_to_file("res://Simulationv0.4/world/survival/main_survival.tscn")
	SceneMemory.play_survival(get_tree(), survival_scene)
