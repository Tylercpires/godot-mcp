# T. Pires - plugin.gd - EditorPlugin that opens a TCP server and handles MCP action commands from Claude.
# Created 2026-05-27
# Last Updated 2026-05-27

@tool
extends EditorPlugin

# ─── Config ────────────────────────────────────────────────────────────────────

const PORT := 6400
const POLL_INTERVAL := 0.05

# ─── State ─────────────────────────────────────────────────────────────────────

var _server: TCPServer = null
var _peers: Array = []   # Array of {stream: StreamPeerTCP, buf: String}
var _timer: Timer = null

# ─── Lifecycle ─────────────────────────────────────────────────────────────────

func _enter_tree() -> void:
	_server = TCPServer.new()
	var err := _server.listen(PORT, "127.0.0.1")
	if err != OK:
		printerr("GodotMCP: failed to listen on port %d (err %d)" % [PORT, err])
		return
	print("GodotMCP: listening on 127.0.0.1:%d" % PORT)

	_timer = Timer.new()
	_timer.name = "GodotMCPTimer"
	_timer.wait_time = POLL_INTERVAL
	_timer.autostart = true
	_timer.timeout.connect(_poll)
	add_child(_timer)

func _exit_tree() -> void:
	if _timer:
		_timer.queue_free()
		_timer = null
	for p in _peers:
		var s := p["stream"] as StreamPeerTCP
		s.disconnect_from_host()
	_peers.clear()
	if _server:
		_server.stop()
		_server = null
	print("GodotMCP: stopped")

# ─── Polling ───────────────────────────────────────────────────────────────────

func _poll() -> void:
	if not _server or not _server.is_listening():
		return

	while _server.is_connection_available():
		var stream: StreamPeerTCP = _server.take_connection()
		_peers.append({ "stream": stream, "buf": "" })
		print("GodotMCP: client connected")

	var dead: Array = []
	for p in _peers:
		var s := p["stream"] as StreamPeerTCP
		s.poll()
		var status := s.get_status()
		if status == StreamPeerTCP.STATUS_NONE or status == StreamPeerTCP.STATUS_ERROR:
			dead.append(p)
			continue
		var n := s.get_available_bytes()
		if n > 0:
			p["buf"] = p["buf"] + s.get_utf8_string(n)
			var buf := p["buf"] as String
			while "\n" in buf:
				var nl := buf.find("\n")
				var line := buf.left(nl).strip_edges()
				buf = buf.substr(nl + 1)
				p["buf"] = buf
				if line != "":
					_dispatch(s, line)
	for p in dead:
		_peers.erase(p)

# ─── Dispatch ──────────────────────────────────────────────────────────────────

func _dispatch(s: StreamPeerTCP, raw: String) -> void:
	var j := JSON.new()
	if j.parse(raw) != OK:
		_err(s, null, "parse_error", "Invalid JSON")
		return
	var msg: Dictionary = j.get_data()
	var id = msg.get("id", null)
	var action: String = msg.get("action", "")
	var params: Dictionary = msg.get("params", {})

	match action:
		"get_scene_tree":
			_act_get_scene_tree(s, id)
		"get_node_properties":
			_act_get_node_properties(s, id, params)
		"set_node_property":
			_act_set_node_property(s, id, params)
		"add_node":
			_act_add_node(s, id, params)
		"remove_node":
			_act_remove_node(s, id, params)
		"read_file":
			_act_read_file(s, id, params)
		"write_file":
			_act_write_file(s, id, params)
		"list_dir":
			_act_list_dir(s, id, params)
		"play_scene":
			_act_play_scene(s, id)
		"stop_scene":
			_act_stop_scene(s, id)
		"get_selection":
			_act_get_selection(s, id)
		"select_node":
			_act_select_node(s, id, params)
		"run_expression":
			_act_run_expression(s, id, params)
		_:
			_err(s, id, "unknown_action", "Unknown action: " + action)

# ─── Response helpers ──────────────────────────────────────────────────────────

func _ok(s: StreamPeerTCP, id, result) -> void:
	var msg := JSON.stringify({ "id": id, "ok": true, "result": result }) + "\n"
	s.put_data(msg.to_utf8_buffer())

func _err(s: StreamPeerTCP, id, code: String, message: String) -> void:
	var msg := JSON.stringify({ "id": id, "ok": false, "error": { "code": code, "message": message } }) + "\n"
	s.put_data(msg.to_utf8_buffer())

# ─── Scene helpers ─────────────────────────────────────────────────────────────

func _scene_root() -> Node:
	return get_editor_interface().get_edited_scene_root()

func _node_at(path: String) -> Node:
	var root := _scene_root()
	if root == null:
		return null
	var root_path := str(root.get_path())
	if path == "/" or path == root_path:
		return root
	var rel := path.trim_prefix(root_path + "/")
	return root.get_node_or_null(rel)

func _serialize_node(n: Node) -> Dictionary:
	var children: Array = []
	for c in n.get_children():
		children.append(_serialize_node(c))
	return {
		"name": n.name,
		"type": n.get_class(),
		"path": str(n.get_path()),
		"children": children,
	}

func _safe_value(val) -> Variant:
	if val == null or val is bool or val is int or val is float or val is String:
		return val
	if val is Array:
		var out: Array = []
		for v in val:
			out.append(_safe_value(v))
		return out
	if val is Dictionary:
		var out: Dictionary = {}
		for k in val:
			out[str(k)] = _safe_value(val[k])
		return out
	if val is Object:
		return "<Object:%s>" % val.get_class()
	return str(val)

# ─── Actions ───────────────────────────────────────────────────────────────────

func _act_get_scene_tree(s: StreamPeerTCP, id) -> void:
	var root := _scene_root()
	if root != null:
		_ok(s, id, _serialize_node(root))
	else:
		_ok(s, id, null)

func _act_get_node_properties(s: StreamPeerTCP, id, p: Dictionary) -> void:
	var node := _node_at(p.get("path", ""))
	if node == null:
		_err(s, id, "not_found", "Node not found: " + str(p.get("path", "")))
		return
	var props: Dictionary = {}
	for prop in node.get_property_list():
		if prop.usage & PROPERTY_USAGE_EDITOR:
			props[prop.name] = _safe_value(node.get(prop.name))
	_ok(s, id, { "path": str(node.get_path()), "type": node.get_class(), "properties": props })

func _act_set_node_property(s: StreamPeerTCP, id, p: Dictionary) -> void:
	var node := _node_at(p.get("path", ""))
	if node == null:
		_err(s, id, "not_found", "Node not found")
		return
	var prop: String = p.get("property", "")
	node.set(prop, p.get("value", null))
	_ok(s, id, { "path": str(node.get_path()), "property": prop })

func _act_add_node(s: StreamPeerTCP, id, p: Dictionary) -> void:
	var parent := _node_at(p.get("parent_path", ""))
	if parent == null:
		_err(s, id, "not_found", "Parent not found")
		return
	var type: String = p.get("type", "Node")
	if not ClassDB.class_exists(type):
		_err(s, id, "invalid_type", "Unknown class: " + type)
		return
	var node := ClassDB.instantiate(type) as Node
	if node == null:
		_err(s, id, "invalid_type", "Cannot instantiate: " + type)
		return
	node.name = p.get("name", type)
	parent.add_child(node)
	node.owner = _scene_root()
	_ok(s, id, { "path": str(node.get_path()) })

func _act_remove_node(s: StreamPeerTCP, id, p: Dictionary) -> void:
	var node := _node_at(p.get("path", ""))
	if node == null:
		_err(s, id, "not_found", "Node not found")
		return
	var path := str(node.get_path())
	node.get_parent().remove_child(node)
	node.queue_free()
	_ok(s, id, { "removed": path })

func _act_read_file(s: StreamPeerTCP, id, p: Dictionary) -> void:
	var path: String = p.get("path", "")
	if not FileAccess.file_exists(path):
		_err(s, id, "not_found", "File not found: " + path)
		return
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		_err(s, id, "io_error", "Cannot open: " + path)
		return
	var content := f.get_as_text()
	f.close()
	_ok(s, id, { "path": path, "content": content })

func _act_write_file(s: StreamPeerTCP, id, p: Dictionary) -> void:
	var path: String = p.get("path", "")
	var content: String = p.get("content", "")
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		_err(s, id, "io_error", "Cannot write: " + path)
		return
	f.store_string(content)
	f.close()
	get_editor_interface().get_resource_filesystem().scan()
	_ok(s, id, { "path": path, "bytes": content.length() })

func _act_list_dir(s: StreamPeerTCP, id, p: Dictionary) -> void:
	var path: String = p.get("path", "res://")
	var da := DirAccess.open(path)
	if da == null:
		_err(s, id, "not_found", "Cannot open dir: " + path)
		return
	var entries: Array = []
	da.list_dir_begin()
	var fname := da.get_next()
	while fname != "":
		if not fname.begins_with(".") and not fname.ends_with(".import"):
			entries.append({ "name": fname, "is_dir": da.current_is_dir() })
		fname = da.get_next()
	da.list_dir_end()
	_ok(s, id, { "path": path, "entries": entries })

func _act_play_scene(s: StreamPeerTCP, id) -> void:
	get_editor_interface().play_current_scene()
	_ok(s, id, { "playing": true })

func _act_stop_scene(s: StreamPeerTCP, id) -> void:
	get_editor_interface().stop_playing_scene()
	_ok(s, id, { "playing": false })

func _act_get_selection(s: StreamPeerTCP, id) -> void:
	var sel := get_editor_interface().get_selection()
	var nodes: Array = []
	for n in sel.get_selected_nodes():
		nodes.append({ "name": n.name, "type": n.get_class(), "path": str(n.get_path()) })
	_ok(s, id, { "selected": nodes })

func _act_select_node(s: StreamPeerTCP, id, p: Dictionary) -> void:
	var node := _node_at(p.get("path", ""))
	if node == null:
		_err(s, id, "not_found", "Node not found")
		return
	var sel := get_editor_interface().get_selection()
	sel.clear()
	sel.add_node(node)
	_ok(s, id, { "selected": str(node.get_path()) })

func _act_run_expression(s: StreamPeerTCP, id, p: Dictionary) -> void:
	var code: String = p.get("code", "")
	var ctx_path: String = p.get("context_path", "")
	var ctx: Node
	if ctx_path != "":
		ctx = _node_at(ctx_path)
	else:
		ctx = _scene_root()

	var expr := Expression.new()
	if expr.parse(code) != OK:
		_err(s, id, "parse_error", expr.get_error_text())
		return
	var result = expr.execute([], ctx)
	if expr.has_execute_failed():
		_err(s, id, "exec_error", expr.get_error_text())
		return
	_ok(s, id, { "result": _safe_value(result) })