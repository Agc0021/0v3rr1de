extends Node3D

@export var terrain_seed: int = 42
@export var grid_width: int = 800      # 800 x 640 = 512,000 bytes (500 KB)
@export var grid_depth: int = 640
@export var max_height: float = 6.0
@export var rock_height: float = 4.0
@export var hill_frequency: float = 0.008

@export_group("Render Bubble")
@export var chunk_size: int = 12
@export var render_radius: float = 48.0

@export_group("Terrain Colors")
@export var grass_color: Color = Color(0.22, 0.52, 0.18)
@export var rock_color: Color = Color(0.45, 0.43, 0.40)

@export_group("Grass Scatter")
@export_range(0.0, 100.0, 1.0) var grass_coverage_percent: float = 50.0
@export var grass_scale: float = 0.003
@export var grass_mesh: Mesh # Drag Trava Kolosok.obj here

@export_group("Rock Scatter (Below 4.0m)")
@export_range(0.0, 100.0, 1.0) var rock_coverage_percent: float = 4.0
@export var rock_size: float = 0.8 # Longest side of an average rock, in meters
@export var rock_sink_offset: float = 0.15 # Sinks rock base into slopes so none float
@export var rock_meshes: Array[Mesh] = [] # Set Size to 5 and drag rock1.obj - rock5.obj here

@export_group("Biome Trees (Below 4.0m)")
@export var trees_per_chunk: int = 2
@export var tree_height: float = 4.5
@export var biome_frequency: float = 0.0025
@export var pine_mesh: Mesh
@export var oak_mesh: Mesh
@export var autumn_mesh: Mesh

var temp_noise: FastNoiseLite = FastNoiseLite.new()
var moisture_noise: FastNoiseLite = FastNoiseLite.new()

var height_bytes: PackedByteArray = PackedByteArray()
var active_chunks: Dictionary = {}
var terrain_mat: ShaderMaterial
var grass_mat: StandardMaterial3D
var rock_mat: StandardMaterial3D
var simplified_rock_shapes: Array[Shape3D] = []
var patch_noise: FastNoiseLite = FastNoiseLite.new()
var player: Node3D

func _ready() -> void:
	var ground_shader: Shader = Shader.new()
	ground_shader.code = """
	shader_type spatial;

	void fragment() {
		ALBEDO = COLOR.rgb;
		ROUGHNESS = 0.92;
	}
	"""
	terrain_mat = ShaderMaterial.new()
	terrain_mat.shader = ground_shader

	grass_mat = StandardMaterial3D.new()
	grass_mat.vertex_color_use_as_albedo = true
	grass_mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	rock_mat = StandardMaterial3D.new()
	rock_mat.vertex_color_use_as_albedo = true
	rock_mat.roughness = 0.9

	simplified_rock_shapes.clear()
	for m: Mesh in rock_meshes:
		if m != null:
			simplified_rock_shapes.append(m.create_convex_shape(true, true))
		else:
			simplified_rock_shapes.append(null)

	patch_noise.seed = terrain_seed + 100
	temp_noise.seed = terrain_seed + 200
	temp_noise.frequency = biome_frequency
	moisture_noise.seed = terrain_seed + 300
	moisture_noise.frequency = biome_frequency
	patch_noise.frequency = 0.04

	generate_byte_terrain()

	_find_local_player()
	if player:
		player.global_position = Vector3(0.0, get_exact_ground_height(0.0, 0.0) + 2.0, 0.0)

	update_render_bubble()

func _process(_delta: float) -> void:
	if player == null or not is_instance_valid(player):
		_find_local_player()
	update_render_bubble()

func _find_local_player() -> void:
	if get_parent() == null:
		return
	for child: Node in get_parent().get_children():
		if child is CharacterBody3D and child.is_multiplayer_authority():
			player = child
			break

func generate_byte_terrain() -> void:
	var noise: FastNoiseLite = FastNoiseLite.new()
	noise.seed = terrain_seed
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	noise.frequency = hill_frequency
	noise.fractal_octaves = 3

	height_bytes.resize(grid_width * grid_depth)
	for z: int in range(grid_depth):
		for x: int in range(grid_width):
			var n: float = (noise.get_noise_2d(x, z) + 1.0) * 0.5
			height_bytes[z * grid_width + x] = clampi(int(round(n * 255.0)), 0, 255)

func get_exact_ground_height(wx: float, wz: float) -> float:
	var gx: float = clampf(wx + grid_width * 0.5, 0.0, float(grid_width - 1))
	var gz: float = clampf(wz + grid_depth * 0.5, 0.0, float(grid_depth - 1))

	var x0: int = int(floor(gx))
	var z0: int = int(floor(gz))
	var x1: int = mini(x0 + 1, grid_width - 1)
	var z1: int = mini(z0 + 1, grid_depth - 1)

	var fx: float = gx - x0
	var fz: float = gz - z0
	var height_scale: float = max_height / 255.0

	var h00: float = height_bytes[z0 * grid_width + x0] * height_scale
	var h10: float = height_bytes[z0 * grid_width + x1] * height_scale
	var h01: float = height_bytes[z1 * grid_width + x0] * height_scale
	var h11: float = height_bytes[z1 * grid_width + x1] * height_scale

	var h0: float = lerpf(h00, h10, fx)
	var h1: float = lerpf(h01, h11, fx)
	return lerpf(h0, h1, fz)

func update_render_bubble() -> void:
	var center_pos: Vector3 = player.global_position if player else Vector3.ZERO
	var offset_x: float = grid_width * 0.5
	var offset_z: float = grid_depth * 0.5

	var px: float = center_pos.x + offset_x
	var pz: float = center_pos.z + offset_z

	var chunk_radius: int = int(ceil(render_radius / chunk_size))
	var center_cx: int = int(floor(px / chunk_size))
	var center_cz: int = int(floor(pz / chunk_size))

	var needed_chunks: Dictionary = {}

	for dz: int in range(-chunk_radius, chunk_radius + 1):
		for dx: int in range(-chunk_radius, chunk_radius + 1):
			var cx: int = center_cx + dx
			var cz: int = center_cz + dz

			if cx < 0 or cz < 0 or cx * chunk_size >= grid_width - 1 or cz * chunk_size >= grid_depth - 1:
				continue

			var chunk_center_x: float = (cx + 0.5) * chunk_size
			var chunk_center_z: float = (cz + 0.5) * chunk_size
			if Vector2(px, pz).distance_to(Vector2(chunk_center_x, chunk_center_z)) > render_radius:
				continue

			var coord: Vector2i = Vector2i(cx, cz)
			needed_chunks[coord] = true

			if not active_chunks.has(coord):
				active_chunks[coord] = build_chunk(cx, cz)

	for coord: Vector2i in active_chunks.keys():
		if not needed_chunks.has(coord):
			var old_chunk: Node3D = active_chunks[coord]
			old_chunk.queue_free()
			active_chunks.erase(coord)

func get_tile_color(h: float) -> Color:
	var blend: float = clampf((h - (rock_height - 0.4)) / 0.6, 0.0, 1.0)
	return grass_color.lerp(rock_color, blend)

func build_chunk(cx: int, cz: int) -> Node3D:
	var chunk_root: Node3D = Node3D.new()
	var st: SurfaceTool = SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

	var offset_x: float = grid_width * 0.5
	var offset_z: float = grid_depth * 0.5
	var height_scale: float = max_height / 255.0

	var start_x: int = cx * chunk_size
	var start_z: int = cz * chunk_size
	var end_x: int = mini(start_x + chunk_size, grid_width - 1)
	var end_z: int = mini(start_z + chunk_size, grid_depth - 1)

	var green_tiles: Array[Vector2i] = []

	for z: int in range(start_z, end_z):
		var row_0: int = z * grid_width
		var row_1: int = (z + 1) * grid_width
		var z0: float = z - offset_z
		var z1: float = (z + 1) - offset_z

		for x: int in range(start_x, end_x):
			var x0: float = x - offset_x
			var x1: float = (x + 1) - offset_x
			var h00: float = height_bytes[row_0 + x] * height_scale
			var h10: float = height_bytes[row_0 + x + 1] * height_scale
			var h01: float = height_bytes[row_1 + x] * height_scale
			var h11: float = height_bytes[row_1 + x + 1] * height_scale

			if h00 < rock_height - 0.3:
				green_tiles.append(Vector2i(x, z))

			var c00: Color = get_tile_color(h00)
			var c10: Color = get_tile_color(h10)
			var c01: Color = get_tile_color(h01)
			var c11: Color = get_tile_color(h11)

			st.set_color(c00); st.add_vertex(Vector3(x0, h00, z0))
			st.set_color(c10); st.add_vertex(Vector3(x1, h10, z0))
			st.set_color(c01); st.add_vertex(Vector3(x0, h01, z1))

			st.set_color(c10); st.add_vertex(Vector3(x1, h10, z0))
			st.set_color(c11); st.add_vertex(Vector3(x1, h11, z1))
			st.set_color(c01); st.add_vertex(Vector3(x0, h01, z1))

	st.generate_normals()
	var chunk_mesh: ArrayMesh = st.commit()

	var mesh_inst: MeshInstance3D = MeshInstance3D.new()
	mesh_inst.mesh = chunk_mesh
	mesh_inst.material_override = terrain_mat
	chunk_root.add_child(mesh_inst)

	var body: StaticBody3D = StaticBody3D.new()
	var col: CollisionShape3D = CollisionShape3D.new()
	col.shape = chunk_mesh.create_trimesh_shape()
	body.add_child(col)
	chunk_root.add_child(body)

	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = hash(Vector3i(cx, cz, terrain_seed))

	# 1. Scatter Grass on Green Tiles (< 4.0m)
	if grass_mesh and green_tiles.size() > 0:
		var grass_target: int = int(round(green_tiles.size() * (grass_coverage_percent / 100.0)))
		if grass_target > 0:
			var grass_pool: Array[Vector2i] = green_tiles.duplicate()
			_shuffle_tiles(grass_pool, rng)

			var mm: MultiMesh = MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.use_colors = true
			mm.mesh = grass_mesh
			mm.instance_count = grass_target

			var dry_tint: Color = Color(0.75, 0.82, 0.45)
			var lush_tint: Color = Color(0.42, 0.82, 0.40)

			for i: int in range(grass_target):
				var tile: Vector2i = grass_pool[i]
				var wx: float = (tile.x - offset_x) + rng.randf_range(-0.35, 0.35)
				var wz: float = (tile.y - offset_z) + rng.randf_range(-0.35, 0.35)
				var exact_y: float = get_exact_ground_height(wx, wz)

				var n: float = (patch_noise.get_noise_2d(tile.x, tile.y) + 1.0) * 0.5
				var s_xz: float = grass_scale * rng.randf_range(0.8, 1.3)
				var s_y: float = grass_scale * lerpf(0.6, 1.6, n)
				var g_basis: Basis = Basis.IDENTITY.rotated(Vector3.UP, rng.randf_range(0.0, TAU))
				g_basis = g_basis * Basis.from_scale(Vector3(s_xz, s_y, s_xz))

				mm.set_instance_transform(i, Transform3D(g_basis, Vector3(wx, exact_y, wz)))
				mm.set_instance_color(i, dry_tint.lerp(lush_tint, n))

			var mm_inst: MultiMeshInstance3D = MultiMeshInstance3D.new()
			mm_inst.multimesh = mm
			mm_inst.material_override = grass_mat
			chunk_root.add_child(mm_inst)

	# 2. Scatter All 5 Rocks on Ground + Simplified StaticBody3D Sibling
	var valid_indices: Array[int] = []
	for idx: int in range(rock_meshes.size()):
		if rock_meshes[idx] != null:
			valid_indices.append(idx)

	if valid_indices.size() > 0 and green_tiles.size() > 0:
		var rock_target: int = int(round(green_tiles.size() * (rock_coverage_percent / 100.0)))
		if rock_target > 0:
			var rock_pool: Array[Vector2i] = green_tiles.duplicate()
			_shuffle_tiles(rock_pool, rng)

			var buckets: Array[Array] = []
			for idx: int in range(rock_meshes.size()):
				buckets.append([])

			for i: int in range(rock_target):
				var chosen_idx: int = valid_indices[rng.randi_range(0, valid_indices.size() - 1)]
				buckets[chosen_idx].append(rock_pool[i])

			var light_stone: Color = Color(0.58, 0.56, 0.53)
			var dark_stone: Color = Color(0.35, 0.34, 0.32)

			var rock_static_sibling: StaticBody3D = StaticBody3D.new()
			rock_static_sibling.name = "RockColliders"

			for m_idx: int in valid_indices:
				var tiles_for_mesh: Array = buckets[m_idx]
				if tiles_for_mesh.is_empty():
					continue

				var rock_mesh: Mesh = rock_meshes[m_idx]
				var aabb: AABB = rock_mesh.get_aabb()
				var longest: float = maxf(aabb.size.x, maxf(aabb.size.y, aabb.size.z))
				var base_scale: float = rock_size / longest

				var r_mm: MultiMesh = MultiMesh.new()
				r_mm.transform_format = MultiMesh.TRANSFORM_3D
				r_mm.use_colors = true
				r_mm.mesh = rock_mesh
				r_mm.instance_count = tiles_for_mesh.size()

				var col_shape: Shape3D = null
				if m_idx < simplified_rock_shapes.size():
					col_shape = simplified_rock_shapes[m_idx]

				for j: int in range(tiles_for_mesh.size()):
					var tile: Vector2i = tiles_for_mesh[j]
					var wx: float = (tile.x - offset_x) + rng.randf_range(-0.4, 0.4)
					var wz: float = (tile.y - offset_z) + rng.randf_range(-0.4, 0.4)
					var n: float = (patch_noise.get_noise_2d(tile.x, tile.y) + 1.0) * 0.5

					var s: float = base_scale * rng.randf_range(0.5, 1.4)
					var sy: float = s * rng.randf_range(0.7, 1.2)

					var r_basis: Basis = Basis.IDENTITY
					r_basis = r_basis.rotated(Vector3.UP, rng.randf_range(0.0, TAU))
					r_basis = r_basis.rotated(Vector3.RIGHT, rng.randf_range(-0.2, 0.2))
					r_basis = r_basis * Basis.from_scale(Vector3(s, sy, s))

					# Find the real lowest point and center of the rotated, scaled mesh
					var min_y: float = INF
					for c: int in range(8):
						var corner: Vector3 = r_basis * aabb.get_endpoint(c)
						min_y = minf(min_y, corner.y)
					var center: Vector3 = r_basis * aabb.get_center()

					var ground_y: float = get_exact_ground_height(wx, wz)
					var origin: Vector3 = Vector3(
						wx - center.x,
						ground_y - min_y - rock_sink_offset * sy,
						wz - center.z
					)

					var xform: Transform3D = Transform3D(r_basis, origin)
					r_mm.set_instance_transform(j, xform)
					r_mm.set_instance_color(j, dark_stone.lerp(light_stone, n))

					if col_shape != null:
						var r_col: CollisionShape3D = CollisionShape3D.new()
						r_col.shape = col_shape
						r_col.transform = xform
						rock_static_sibling.add_child(r_col)

				var r_inst: MultiMeshInstance3D = MultiMeshInstance3D.new()
				r_inst.multimesh = r_mm
				r_inst.material_override = rock_mat
				chunk_root.add_child(r_inst)

			chunk_root.add_child(rock_static_sibling)
	# 3. Scatter Biome Trees (~trees_per_chunk based on biome density)
	if green_tiles.size() > 0 and trees_per_chunk > 0:
		var tree_pool: Array[Vector2i] = green_tiles.duplicate()
		_shuffle_tiles(tree_pool, rng)

		var pine_xforms: Array[Transform3D] = []
		var oak_xforms: Array[Transform3D] = []
		var autumn_xforms: Array[Transform3D] = []

		var max_candidates: int = mini(trees_per_chunk * 2, tree_pool.size())
		for i: int in range(max_candidates):
			var tile: Vector2i = tree_pool[i]
			var wx: float = (tile.x - offset_x) + rng.randf_range(-0.35, 0.35)
			var wz: float = (tile.y - offset_z) + rng.randf_range(-0.35, 0.35)
			var ground_y: float = get_exact_ground_height(wx, wz)

			var temp: float = (temp_noise.get_noise_2d(wx, wz) + 1.0) * 0.5
			var moist: float = (moisture_noise.get_noise_2d(wx, wz) + 1.0) * 0.5

			# Choose species & spawn chance by Minecraft-style climate
			var chosen_mesh: Mesh = null
			var spawn_chance: float = 0.0
			if moist < 0.35:
				chosen_mesh = oak_mesh
				spawn_chance = 0.10   # Plains: rare lone oak
			elif temp < 0.38:
				chosen_mesh = pine_mesh
				spawn_chance = 0.65   # Taiga: dense pines
			elif temp > 0.65:
				chosen_mesh = autumn_mesh
				spawn_chance = 0.55   # Autumn Woods
			else:
				chosen_mesh = oak_mesh
				spawn_chance = 0.55   # Oak Forest

			if chosen_mesh == null or rng.randf() > spawn_chance:
				continue

			var aabb: AABB = chosen_mesh.get_aabb()
			var base_scale: float = tree_height / maxf(aabb.size.y, 0.001)
			var s: float = base_scale * rng.randf_range(0.8, 1.3)

			var t_basis: Basis = Basis.IDENTITY.rotated(Vector3.UP, rng.randf_range(0.0, TAU))
			t_basis = t_basis * Basis.from_scale(Vector3(s, s, s))

			var center: Vector3 = t_basis * aabb.get_center()
			var min_y: float = (t_basis * aabb.position).y
			var origin: Vector3 = Vector3(wx - center.x, ground_y - min_y - 0.1, wz - center.z)
			var xform: Transform3D = Transform3D(t_basis, origin)

			if chosen_mesh == pine_mesh:
				pine_xforms.append(xform)
			elif chosen_mesh == autumn_mesh:
				autumn_xforms.append(xform)
			else:
				oak_xforms.append(xform)

		_spawn_tree_group(chunk_root, pine_mesh, pine_xforms)
		_spawn_tree_group(chunk_root, oak_mesh, oak_xforms)
		_spawn_tree_group(chunk_root, autumn_mesh, autumn_xforms)
	add_child(chunk_root)
	return chunk_root

func _shuffle_tiles(tiles: Array[Vector2i], rng: RandomNumberGenerator) -> void:
	for i: int in range(tiles.size() - 1, 0, -1):
		var j: int = rng.randi_range(0, i)
		var tmp: Vector2i = tiles[i]
		tiles[i] = tiles[j]
		tiles[j] = tmp
		

func _spawn_tree_group(parent: Node3D, mesh: Mesh, transforms: Array[Transform3D]) -> void:
	if mesh == null or transforms.is_empty():
		return
	var mm: MultiMesh = MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = transforms.size()

	var trunk_body: StaticBody3D = StaticBody3D.new()
	var trunk_shape: CylinderShape3D = CylinderShape3D.new()
	trunk_shape.radius = 0.28
	trunk_shape.height = tree_height

	for i: int in range(transforms.size()):
		mm.set_instance_transform(i, transforms[i])
		var col: CollisionShape3D = CollisionShape3D.new()
		col.shape = trunk_shape
		col.position = transforms[i].origin + Vector3(0.0, tree_height * 0.5, 0.0)
		trunk_body.add_child(col)

	var mmi: MultiMeshInstance3D = MultiMeshInstance3D.new()
	mmi.multimesh = mm
	parent.add_child(mmi)
	parent.add_child(trunk_body)
