# DreamAiri (Godot Editor Plugin)

DreamAiri is an in-editor AI assistant for Godot that can:

- chat in a dock panel,
- generate structured editor commands,
- let you review those commands,
- and apply them to the current project/scene.

It supports local providers (Ollama/OpenAI/OpenRouter/Google/other OpenAI-compatible endpoints) and a DreamAiri Cloud mode with server-driven agent turns.

---

## What the plugin is doing, in one minute

1. You type a prompt in the dock.
2. The plugin builds context (scene summary, project file list, active script, recent history).
3. It sends the request to the selected provider.
4. It parses the model response into a command spec (`{"commands":[...]}`).
5. It shows the assistant response and opens a review dialog for commands.
6. You apply selected/all commands.
7. The command engine executes them, validates results, and reports errors/warnings.
8. Run/state/stats metadata is persisted in `user://`.

Important: commands are not auto-applied. The review step is the main safety gate.

---

## High-level architecture

```mermaid
flowchart TD
    A["plugin.gd (EditorPlugin)"] --> B["ai_dock.tscn + ai_dock.gd"]
    B --> C["ai_settings.gd (settings dialog)"]
    B --> D["model_manager.gd (model discovery)"]
    B --> E["ai_executor.gd (request orchestration)"]
    E --> F["core/ai_net.gd (HTTP queue + retry)"]
    E --> G["core/ai_context.gd (scene/project context)"]
    E --> H["core/ai_parser.gd (response unwrap + JSON extraction)"]
    E --> I["core/agent_tools.gd (cloud tool calls)"]
    E --> J["core/ai_cmds.gd (validate + dispatch)"]
    J --> K["cmd_scene.gd"]
    J --> L["cmd_node.gd"]
    J --> M["cmd_scripts.gd"]
    J --> N["cmd_project_settings.gd"]
    B --> O["dock/modules/* (chat/review/history/loading)"]
    B --> P["core/state/request_state_store.gd"]
    B --> Q["core/stats/*_store.gd"]
    C --> R["settings_store.gd (ProjectSettings + user:// keys/config)"]
```

---

## Core files and responsibilities

### Entry and UI

- `plugin.gd`: registers/unregisters the dock in the Godot editor.
- `ai_dock.tscn`: base dock scene (header, chat scroll, prompt, action row).
- `ai_dock.gd`: main coordinator:
  - binds UI,
  - sends requests,
  - renders chat responses,
  - opens command review,
  - applies commands,
  - tracks request state, retry, and run metadata.

### Settings and config

- `ai_settings.gd` (`DASettingsDialog`):
  - provider selection,
  - base URL/model/API keys,
  - DreamAiri license verification,
  - cloud account status + usage view,
  - chat UI preferences.
- `settings_store.gd` (`DASettingsStore`):
  - project-level settings in `ProjectSettings` (`project/dreamairi/*`),
  - per-user secrets/tokens/preferences in `user://dreamairi_keys.cfg`.

### Request + execution pipeline

- `ai_executor.gd`:
  - resolves provider config from settings,
  - routes local provider requests through `ai_net`,
  - routes DreamAiri Cloud requests through `/v1/agent/turn` loop,
  - handles cancellations/session reset,
  - parses responses and forwards command specs.
- `core/ai_net.gd`:
  - request pool + queue,
  - one retry for transient failures,
  - provider-specific request helpers.
- `core/ai_context.gd`:
  - builds scene/project/history/script context payload.
- `core/ai_parser.gd`:
  - unwraps provider response formats and extracts command JSON.
- `core/models/dreamairi_response.gd`:
  - normalizes response/message/meta display data.

### Command application

- `core/ai_cmds.gd`:
  - sanitizes/validates command schema,
  - dispatches command handlers,
  - performs post-apply validation and diagnostics,
  - emits validation reports.
- `core/cmd_components/cmd_scene.gd`: create/open/save scene commands.
- `core/cmd_components/cmd_node.gd`: add/ensure/select/set-property/node-related commands.
- `core/cmd_components/cmd_scripts.gd`: attach/edit/patch scripts with parse checks.
- `core/cmd_components/cmd_project_settings.gd`: project settings + Input Map commands.
- `core/cmd_components/cmd_utils.gd`: property coercion, safe indexed sets, IO helpers.

### Cloud agent tools

- `core/agent_tools.gd` implements server-requested tool calls:
  - `list_files`
  - `read_file`
  - `write_file`
  - `get_scene_tree`
  - `run_project`

### Supporting modules

- `dock/modules/dock_chat.gd`: message rendering, retry/copy/report actions.
- `dock/modules/dock_review.gd`: command review dialog with per-command selection.
- `dock/modules/dock_history.gd`: session chat history dialog.
- `dock/modules/dock_loading.gd`: loading indicator and button disable/enable.
- `core/state/request_state_store.gd`: request lifecycle state machine.
- `core/stats/dreamairi_runs_store.gd`: persists run history.
- `core/stats/dreamairi_stats_store.gd`: persists latest usage/billing snapshot.

---

## Request lifecycle (detailed)

### 1) Send

- `_on_send_pressed()` in `ai_dock.gd`:
  - checks settings readiness (`license` is mandatory for all providers),
  - builds prompt with optional file attachments,
  - updates chat/run/state UI,
  - calls `executor.run_request_from_settings(...)`.

### 2) Provider routing

- `ai_executor.gd` chooses provider path:
  - `ollama` -> `/api/chat` style,
  - `openai` -> `/v1/chat/completions`,
  - `openrouter` -> normalized OpenRouter chat endpoint,
  - `google` -> Gemini `generateContent`,
  - `other` -> generic OpenAI-compatible chat endpoint,
  - `dreamairi` -> cloud agent turn loop (`/v1/agent/turn`).

### 3) Parse + normalize response

- raw provider payload is unwrapped in `core/ai_parser.gd`,
- response object is normalized in `core/models/dreamairi_response.gd`.

### 4) Review stage

- if commands exist, `dock/modules/dock_review.gd` opens a review dialog,
- you choose selected commands or apply all.

### 5) Apply stage

- `ai_dock.gd` applies commands sequentially (one at a time),
- `ai_executor.apply_commands_with_raw()` -> `core/ai_cmds.gd.apply_commands()`.

### 6) Validation + diagnostics

`core/ai_cmds.gd` reports:

- command-level success/failure,
- script parse diagnostics,
- resource warnings (missing texture/shape),
- integrity warnings,
- editor log error extraction.

Validation result updates state UI and run outcome.

---

## Command system

Supported command types are centralized in `core/ai_consts.gd`.

### Scene and node operations

- `create_scene`
- `open_scene`
- `save_scene`
- `ensure_scene_saved`
- `add_node`
- `ensure_node`
- `ensure_child_node`
- `set_property`
- `select_node`
- `ensure_collision_shape`
- `ensure_sprite_texture`
- `ensure_signal_connection`

### Script operations

- `attach_script`
- `edit_script`
- `edit_script_patch` (normalized to patch mode)

`edit_script` modes:

- `append`
- `replace_file`
- `patch`

Patch kinds include:

- `replace`
- `insert_after`
- `insert_before`
- `replace_function`
- `insert_function_after`

### Project/Input operations

- `set_project_setting`
- `clear_project_setting`
- `configure_input_action`
- `ensure_input_action`

---

## Provider behavior and expectations

### Local providers (Ollama/OpenAI/OpenRouter/Google/Other)

- use `core/ai_context.gd` *lite* prompt mode in executor,
- prompt restricts fallback output to script-focused commands (`attach_script`, `edit_script`, `edit_script_patch`),
- response still passes through parser/validator before apply.

### DreamAiri Cloud

- uses `/v1/agent/turn`,
- sends structured context payload from `core/ai_context.gd.build_server_context()`,
- supports iterative tool-call turns (up to `MAX_AGENT_TURNS = 24`),
- supports execution modes:
  - `Planning mode`: plan -> user review/approval -> execute -> verify/fix -> create walkthrough,
  - `Fast mode`: direct execute -> verify/fix, no plan-review pause, no walkthrough generation.
- session ID + idempotency headers are managed client-side,
- cloud bearer token is access token if available, otherwise license key (or `dev` fallback for local cloud base).

---

## UI/UX behavior

### Main dock flow

- chat stream in scroll container,
- prompt box + `Planning/Fast` mode selector, `Undo`, `Send/Cancel`,
- status bar for request lifecycle + elapsed time,
- retry button on failures.

### Command review flow

- command list with checkboxes,
- per-command JSON preview,
- `Apply Selected` or `Apply All`.

### File attachments with `@`

- typing `@` in prompt opens a file popup from:
  - current scene file,
  - currently open scripts.
- selected files are appended to final prompt inside fenced blocks.

---

## Persistence model

### Project-wide (shared via project settings)

- `project/dreamairi/provider`
- `project/dreamairi/base_url`
- `project/dreamairi/model`

### Per-user local (`user://`)

- `dreamairi_keys.cfg`
  - provider keys,
  - DreamAiri license key,
  - cloud access/refresh tokens + expiry,
  - cloud account cache,
  - session id,
  - UI preferences.
- `dreamairi_runs.json` (run history snapshot, up to 50 runs).
- `dreamairi_stats.json` (latest usage/billing snapshot from response meta).

---

## Safety and trust boundaries

- Server/license/tier is source-of-truth; client UI is not trusted.
- Commands are schema-validated before execution.
- Most command handlers include guard checks and warnings.
- Script writes are parse-checked for GDScript before committing in key paths.
- Cloud tool calls are constrained by allowed extensions and limits:
  - read/write extension allowlists,
  - max file/list/log limits,
  - bounded run duration for `run_project`.

---

## Known limitations and code-level quirks

1. Undo is currently disabled in command executor (`undo_last_action()` returns false).
2. RAG retriever exists (`rag/docs_retriever.gd`) but is not wired into active request flow.
3. Runs/Stats tab builders exist in `ai_dock.gd`, but tab creation wiring is currently partial in the default scene path.
4. Some chat preference fields (friendly/advanced view behavior) are persisted but not fully surfaced in current chat rendering.
5. `Ctrl+Enter` is shown in tooltip, but keybinding handler is not implemented in current dock script.
6. Local provider mode is intentionally constrained by prompt contract and may feel more limited than cloud agent mode.

---

## Setup and usage quick start

1. Put this folder at `res://addons/DreamAiri`.
2. Enable plugin in Godot: `Project -> Project Settings -> Plugins`.
3. Open the DreamAiri dock.
4. Open settings (gear icon):
   - add DreamAiri license key,
   - choose provider,
   - set base URL/model,
   - add provider API key if required.
5. Choose `Planning mode` or `Fast mode`.
6. Send prompt.
7. In Planning mode, review/approve the generated plan, then execute.
8. In Fast mode, the agent executes directly and verifies/fixes without plan review.

---

## Troubleshooting

### “Complete setup in Settings before sending”

- Check license key is set (required for all providers),
- check provider-specific key/base URL requirements:
  - Ollama: base URL required,
  - OpenAI/Google/OpenRouter: API key required,
  - Other: base URL + key required,
  - DreamAiri: provider selected + license required (base has default fallback).

### “No commands applied / validation failed”

- Open review dialog and verify commands were generated,
- check validation summary in chat/status,
- inspect Godot log output for script parse errors.

### Cloud 401 / stale session behavior

- re-verify license in settings,
- use “Refresh Cloud” in settings,
- use “New Chat” to reset local session id and request session reset.

---

## Repo extras

- `data_set/`: dataset tooling and JSONL files used for data prep workflows.
- `DreamAiri_0.9.0.txt`, `DreamAiri_0.9.1.txt`: code export snapshots.
- `export_dreamairi.py`: helper script that generates code export snapshots.

---

## Version note

`plugin.cfg` currently reports version `0.9.0`, while cloud payload metadata in executor uses `client_version: 0.9.1`. Keep this in mind when diagnosing backend/client compatibility.
