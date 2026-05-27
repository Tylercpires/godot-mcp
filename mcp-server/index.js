#!/usr/bin/env node

// T. Pires - index.js - MCP server that bridges Claude to a running Godot editor instance over TCP.
// Created 2026-05-27
// Last Updated 2026-05-27

import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import net from "net";

// ─── Godot TCP client ──────────────────────────────────────────────────────────

class GodotClient {
  constructor(host = "127.0.0.1", port = 6400) {
    this.host = host;
    this.port = port;
    this.socket = null;
    this.buffer = "";
    this.pending = new Map(); // id -> { resolve, reject }
    this.nextId = 1;
    this.connected = false;
    this._tryConnect();
  }

  _tryConnect() {
    const socket = new net.Socket();
    socket.connect(this.port, this.host, () => {
      this.socket = socket;
      this.connected = true;
    });
    socket.on("data", (chunk) => {
      this.buffer += chunk.toString("utf8");
      let nl;
      while ((nl = this.buffer.indexOf("\n")) !== -1) {
        const line = this.buffer.slice(0, nl).trim();
        this.buffer = this.buffer.slice(nl + 1);
        if (line) this._onMessage(line);
      }
    });
    socket.on("error", () => {
      /* will retry on next send */
    });
    socket.on("close", () => {
      this.connected = false;
      this.socket = null;
      // Reject any in-flight calls
      for (const [, p] of this.pending) {
        p.reject(new Error("Godot connection closed"));
      }
      this.pending.clear();
      // Auto-reconnect after 2 s
      setTimeout(() => this._tryConnect(), 2000);
    });
  }

  _onMessage(line) {
    let msg;
    try {
      msg = JSON.parse(line);
    } catch {
      return;
    }
    const prom = this.pending.get(msg.id);
    if (!prom) return;
    this.pending.delete(msg.id);
    if (msg.ok) prom.resolve(msg.result);
    else prom.reject(new Error(msg.error?.message ?? "Godot error"));
  }

  send(action, params = {}) {
    return new Promise((resolve, reject) => {
      if (!this.connected || !this.socket) {
        return reject(
          new Error(
            "Not connected to Godot. Make sure the GodotMCP plugin is enabled in your project."
          )
        );
      }
      const id = this.nextId++;
      this.pending.set(id, { resolve, reject });
      this.socket.write(JSON.stringify({ id, action, params }) + "\n", "utf8");
    });
  }
}

const godot = new GodotClient();

// ─── MCP server setup ──────────────────────────────────────────────────────────

const server = new McpServer({
  name: "godot-mcp",
  version: "1.0.0",
});

// Helper: wrap every tool so errors surface as readable MCP errors
function tool(name, description, schema, handler) {
  server.tool(name, description, schema, async (args) => {
    try {
      return await handler(args);
    } catch (err) {
      return {
        content: [{ type: "text", text: `Error: ${err.message}` }],
        isError: true,
      };
    }
  });
}

function json(obj) {
  return { content: [{ type: "text", text: JSON.stringify(obj, null, 2) }] };
}

function text(str) {
  return { content: [{ type: "text", text: String(str) }] };
}

// ─── Tools ────────────────────────────────────────────────────────────────────

tool(
  "get_scene_tree",
  "Return the full scene tree of the scene currently open in the Godot editor.",
  {},
  async () => {
    const result = await godot.send("get_scene_tree");
    return json(result);
  }
);

tool(
  "get_node_properties",
  "Get all editor-visible properties (and their current values) for a specific node.",
  {
    path: z
      .string()
      .describe(
        "Absolute node path as reported by get_scene_tree, e.g. /root/Main/Player"
      ),
  },
  async ({ path }) => {
    const result = await godot.send("get_node_properties", { path });
    return json(result);
  }
);

tool(
  "set_node_property",
  "Set a property on a node. Use get_node_properties first to see valid property names and types.",
  {
    path: z.string().describe("Node path"),
    property: z.string().describe("Property name, e.g. position, speed, visible"),
    value: z
      .union([z.string(), z.number(), z.boolean(), z.null(), z.array(z.any()), z.record(z.any())])
      .describe("New value (must be JSON-serialisable)"),
  },
  async ({ path, property, value }) => {
    const result = await godot.send("set_node_property", { path, property, value });
    return text(`Set ${result.path}.${result.property}`);
  }
);

tool(
  "add_node",
  "Add a new child node to the scene. The node is added as a child of parent_path.",
  {
    parent_path: z.string().describe("Path of the parent node"),
    type: z
      .string()
      .describe(
        "Godot class name, e.g. Node2D, CharacterBody2D, Label, Sprite2D, CollisionShape2D"
      ),
    name: z.string().optional().describe("Node name. Defaults to the class name."),
  },
  async ({ parent_path, type, name }) => {
    const result = await godot.send("add_node", { parent_path, type, name });
    return text(`Created node at ${result.path}`);
  }
);

tool(
  "remove_node",
  "Remove a node (and all its children) from the scene. This cannot be undone via this tool.",
  {
    path: z.string().describe("Path of the node to remove"),
  },
  async ({ path }) => {
    const result = await godot.send("remove_node", { path });
    return text(`Removed ${result.removed}`);
  }
);

tool(
  "read_file",
  "Read any file in the Godot project. Use res:// paths, e.g. res://scripts/player.gd",
  {
    path: z.string().describe("Project-relative path, e.g. res://scripts/player.gd"),
  },
  async ({ path }) => {
    const result = await godot.send("read_file", { path });
    return text(result.content);
  }
);

tool(
  "write_file",
  "Write (or overwrite) a file in the Godot project. Triggers an editor filesystem scan after writing.",
  {
    path: z
      .string()
      .describe("Project-relative path, e.g. res://scripts/enemy.gd"),
    content: z.string().describe("Full file content to write"),
  },
  async ({ path, content }) => {
    const result = await godot.send("write_file", { path, content });
    return text(`Wrote ${result.bytes} bytes to ${result.path}`);
  }
);

tool(
  "list_dir",
  "List files and subdirectories in a project directory. .import files are filtered out.",
  {
    path: z
      .string()
      .default("res://")
      .describe("Directory path, e.g. res:// or res://scripts"),
  },
  async ({ path }) => {
    const result = await godot.send("list_dir", { path });
    const lines = result.entries.map(
      (e) => `${e.is_dir ? "📁" : "📄"} ${e.name}`
    );
    return text(lines.join("\n") || "(empty)");
  }
);

tool(
  "play_scene",
  "Start playing the current scene in the Godot editor (equivalent to pressing F5).",
  {},
  async () => {
    await godot.send("play_scene");
    return text("Scene started.");
  }
);

tool(
  "stop_scene",
  "Stop the currently running scene in the Godot editor.",
  {},
  async () => {
    await godot.send("stop_scene");
    return text("Scene stopped.");
  }
);

tool(
  "get_selection",
  "Get the list of nodes currently selected in the Godot editor scene tree.",
  {},
  async () => {
    const result = await godot.send("get_selection");
    return json(result);
  }
);

tool(
  "select_node",
  "Select a node in the Godot editor (highlights it in the scene tree and inspector).",
  {
    path: z.string().describe("Node path to select"),
  },
  async ({ path }) => {
    const result = await godot.send("select_node", { path });
    return text(`Selected: ${result.selected}`);
  }
);

tool(
  "run_expression",
  `Evaluate a GDScript expression in the context of a scene node.
Useful for reading live values or calling methods. Examples:
  - code: "position.x", context_path: "/root/Main/Player"
  - code: "get_child_count()", context_path: "/root/Main"
  - code: "2 + 2"
Note: this uses Godot's Expression class, so full statements (var, if, for) are not supported.`,
  {
    code: z.string().describe("GDScript expression to evaluate"),
    context_path: z
      .string()
      .optional()
      .describe(
        "Node path to use as 'self' in the expression. Defaults to the scene root."
      ),
  },
  async ({ code, context_path }) => {
    const result = await godot.send("run_expression", { code, context_path });
    return text(result.result);
  }
);

// ─── Start ─────────────────────────────────────────────────────────────────────

const transport = new StdioServerTransport();
await server.connect(transport);
