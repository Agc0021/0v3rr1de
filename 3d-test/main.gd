extends Node3D

@export var player_scene: PackedScene # Drag res://player.tscn here in the Inspector
@export var server_address: String = "ws://127.0.0.1:8910"
@export var port: int = 8910

var peer: WebSocketMultiplayerPeer = WebSocketMultiplayerPeer.new()

func _on_host_pressed() -> void:
	var err: Error = peer.create_server(port)
	if err == OK:
		multiplayer.multiplayer_peer = peer
		multiplayer.peer_connected.connect(_add_player)
		multiplayer.peer_disconnected.connect(_remove_player)
	else:
		# Browser tabs block listening server ports; fall back to offline host so you can still play!
		push_warning("Web browser blocked server port (%s) — starting in Local Offline Host mode." % err)
	
	# Spawn player 1 directly
	var p: Node = player_scene.instantiate()
	p.name = "1"
	add_child(p)
	
	# Place player safely above the terrain
	var terrain := get_node_or_null("MeshInstance3D")
	if terrain and terrain.has_method("get_exact_ground_height"):
		p.global_position = Vector3(0.0, terrain.get_exact_ground_height(0.0, 0.0) + 2.0, 0.0)
	
	$CanvasLayer.hide()


func _on_join_pressed() -> void:
	var err: Error = peer.create_client(server_address)
	if err != OK:
		push_error("Failed to connect to server: %s" % err)
		return
	multiplayer.multiplayer_peer = peer
	$CanvasLayer.hide()

func _add_player(id: int = 1) -> void:
	if not multiplayer.is_server() or player_scene == null:
		return
	var player: Node = player_scene.instantiate()
	player.name = str(id)
	call_deferred("add_child", player)

func _remove_player(id: int) -> void:
	var player: Node = get_node_or_null(str(id))
	if player:
		player.queue_free()
