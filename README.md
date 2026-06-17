# DreamAiri — Godot Editor Plugin

DreamAiri is an AI agent that works **inside the Godot 4 editor**. Describe what you
want in plain English — it reads your project, writes scripts and scenes, runs the
game to check its work, and builds it. You review every change before it lands.

- Made for Godot 4 — understands scenes, nodes, GDScript, and project structure.
- Works on a blank project or your existing game, in 2D and 3D.
- Agentic: it plans, edits files, runs the scene, sees errors, and fixes them.
- You stay in control — review proposed changes before they're applied.

> Not affiliated with the Godot Engine project. AI-generated — always review changes
> before shipping.

## Install

1. Download the latest `dreamairi-plugin-vX.Y.Z.zip` from the
   [Releases page](https://github.com/agamairi/dreamairi-plugin/releases).
2. Unzip it. Copy the `addons/DreamAiri` folder into your Godot 4 project's
   `addons/` folder (create `addons/` if it doesn't exist).
3. In Godot: **Project → Project Settings → Plugins**, and enable **DreamAiri**.
4. The DreamAiri dock appears in the editor.

## Sign in

In the dock, enter your email and the one-time code sent to you. No passwords, no
license keys to manage. Create an account and manage your plan at
[dreamairi.com](https://dreamairi.com).

## How it works

DreamAiri runs a multi-turn agent loop: it reads files, writes scripts and scenes,
runs the project, reads the errors, and fixes them — the same way a developer
iterates. Every change is shown for review before it's applied, with an undo stack.

## Requirements

- Godot **4.x**
- A DreamAiri account (free Community tier available) — or point the plugin at a
  capable local model via Ollama.

## Support

Questions or issues: support@dreamairi.com
