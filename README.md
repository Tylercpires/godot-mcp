# godot-mcp

An MCP server that allows Claude to interface with Godot. Inspect the scene tree, modify nodes, read and write project files, play/stop scenes, and more.

---

## How it works

```
Claude Code / Claude Desktop
        │  MCP (stdio)
        ▼
  mcp-server/index.js   (Node.js: started automatically by Claude)
        │  TCP 127.0.0.1:6400
        ▼
  addons/godot_mcp/plugin.gd   (EditorPlugin running inside Godot)
        │
        ▼
  Godot 4 Editor
```

There are two components that must both be present:

| Component | Location | Role |
|---|---|---|
| **Godot Plugin** | `godot-plugin/addons/godot_mcp/` | Runs inside the Godot editor as an `EditorPlugin`. Opens a TCP server on `127.0.0.1:6400` and handles incoming JSON commands: reading the scene tree, modifying nodes, reading/writing files, etc. |
| **MCP Server** | `mcp-server/index.js` | A Node.js process launched automatically by Claude via stdio. Connects to the plugin over TCP, exposes each Godot action as an MCP tool, and forwards requests/responses between Claude and Godot. |

Claude never talks to Godot directly. It talks to the MCP server, which relays commands to the plugin over a persistent TCP connection.

---

## Repository structure

```
godot-mcp/
├── godot-plugin/
│   └── addons/
│       └── godot_mcp/
│           ├── plugin.cfg      # Plugin metadata (name, author, version)
│           └── plugin.gd       # EditorPlugin: TCP server + all action handlers
└── mcp-server/
    ├── index.js                # MCP server: tool definitions + Godot TCP client
    ├── package.json
    └── node_modules/           # Dependencies (after npm install)
```

---

## Prerequisites

- **Godot 4.x** (tested on 4.6.3)
- **Node.js 18+**
- **Claude Code** (CLI) or **Claude Desktop**

---

## Setup

### Step 1: Install the Godot plugin

Copy the `godot-plugin/addons/godot_mcp/` folder into your Godot project's `addons/` directory:

```
your-godot-project/
└── addons/
    └── godot_mcp/
        ├── plugin.cfg
        └── plugin.gd
```

Then enable it in Godot:

**Project → Project Settings → Plugins → GodotMCP → Enable**

Once enabled, you should see the following in the Godot **Output** panel:

```
GodotMCP: listening on 127.0.0.1:6400
```

> The plugin must be enabled in every Godot project you want to use with Claude. It only needs to be installed once per project.

---

### Step 2: Install MCP server dependencies

```bash
cd mcp-server
npm install
```

---

### Step 3: Register the MCP server with Claude

#### Claude Code (CLI)

Run the following command from anywhere:

```bash
claude mcp add godot -- node "/absolute/path/to/godot-mcp/mcp-server/index.js"
```

This writes the server entry into `~/.claude.json` automatically. Replace the path with your actual path, for example:

**Windows:**
```bash
claude mcp add godot -- node "C:\Users\YourName\godot-mcp\mcp-server\index.js"
```

**macOS / Linux:**
```bash
claude mcp add godot -- node "/Users/yourname/godot-mcp/mcp-server/index.js"
```

Alternatively, you can add it manually by editing `~/.claude.json` and adding the following under the `"mcpServers"` key (create it if it doesn't exist):

```json
"mcpServers": {
  "godot": {
    "type": "stdio",
    "command": "node",
    "args": ["/absolute/path/to/godot-mcp/mcp-server/index.js"],
    "env": {}
  }
}
```

Restart Claude Code after editing this file.

---

#### Claude Desktop

Add the following to your `claude_desktop_config.json`:

- **Windows:** `%APPDATA%\Claude\claude_desktop_config.json`
- **macOS:** `~/Library/Application Support/Claude/claude_desktop_config.json`

```json
{
  "mcpServers": {
    "godot": {
      "command": "node",
      "args": ["/absolute/path/to/godot-mcp/mcp-server/index.js"]
    }
  }
}
```

Restart Claude Desktop. The Godot tools will appear in the tools panel.

---

### Step 4: Verify the connection

With Godot open and the plugin enabled, ask Claude:

```
What nodes are in my current scene?
```

Claude will call `get_scene_tree` and return the full node hierarchy. You should also see `GodotMCP: client connected` appear in the Godot Output panel when Claude first calls a tool.

---

## Available tools

| Tool | Parameters | What it does |
|---|---|---|
| `get_scene_tree` | — | Returns the full scene tree of the currently open scene as JSON, including node names, types, paths, and children. |
| `get_node_properties` | `path` | Returns all editor-visible properties and their current values for the node at the given path. |
| `set_node_property` | `path`, `property`, `value` | Sets a property on a node. Use `get_node_properties` first to see valid names and types. |
| `add_node` | `parent_path`, `type`, `name` (optional) | Adds a new child node of any Godot class to the specified parent. |
| `remove_node` | `path` | Removes a node and all of its children from the scene. |
| `read_file` | `path` | Reads any file in the project using a `res://` path. |
| `write_file` | `path`, `content` | Writes (or overwrites) a file in the project and triggers an editor filesystem rescan. |
| `list_dir` | `path` (default: `res://`) | Lists files and subdirectories in a project directory. `.import` files are filtered out. |
| `play_scene` | — | Plays the current scene (equivalent to pressing F5 in the editor). |
| `stop_scene` | — | Stops the currently running scene. |
| `get_selection` | — | Returns the nodes currently selected in the editor. |
| `select_node` | `path` | Selects a node in the editor by its path. |
| `run_expression` | `code`, `context_path` (optional) | Evaluates a GDScript expression on a node using Godot's `Expression` class. Returns the result. |

---

## Example prompts

```
Look at my scene tree and tell me if the node structure makes sense for a platformer.
```

```
Read res://scripts/player.gd and refactor the movement code to use CharacterBody2D properly.
```

```
Add a CollisionShape2D as a child of /root/Main/Player and set its shape to a capsule.
```

```
What is the current position of /root/Main/Player?
```

```
Run the expression "get_child_count()" on /root/Main and tell me how many children it has.
```

---

## Removing the MCP server

### Step 1: Remove the registration from Claude

**Claude Code (CLI):**

```bash
claude mcp remove godot
```

Or manually remove the `"godot"` entry from the `"mcpServers"` section of `~/.claude.json`.

**Claude Desktop:**

Open `claude_desktop_config.json` (see path above) and delete the `"godot"` block from `"mcpServers"`. Restart Claude Desktop.

---

### Step 2: Remove the Godot plugin from your project

1. In Godot, go to **Project → Project Settings → Plugins**, find **GodotMCP**, and set it to **Disabled**.
2. Delete the `addons/godot_mcp/` folder from your Godot project directory.

---

### Step 3: Delete the repository

Once the above steps are done, you can safely delete the `godot-mcp` repository folder from your machine.

---

## Notes

- **Godot 4 only.** The plugin uses Godot 4 APIs and is not compatible with Godot 3.
- **`run_expression`** uses GDScript's built-in `Expression` class, which supports single expressions only, not multi-line scripts. To run a script, use `write_file` to write a `.gd` file and attach or reload it.
- The MCP server **auto-reconnects** to Godot every 2 seconds if the TCP connection drops (e.g. if Godot is restarted).
- **Port 6400** is hardcoded in both `plugin.gd` and `index.js`. To change it, update `PORT` in `plugin.gd` and `port` in the `GodotClient` constructor in `index.js`.
- The plugin only affects the **editor**. It is not included in exported builds.
- The MCP server has only been tested with Claude. While it *should* support other MCP-compatible client, compatibility is not guaranteed, and will likely require additional configuration.

---

## Disclaimer

This project is an independent, community-developed tool and is in no way affiliated with, endorsed by, or associated with [Godot Engine](https://godotengine.org/) or [Anthropic](https://www.anthropic.com/). All trademarks and registered trademarks are the property of their respective owners.
