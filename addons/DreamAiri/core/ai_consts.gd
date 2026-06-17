@tool
extends Node

const CMD_CREATE_SCENE          := "create_scene"
const CMD_ADD_NODE              := "add_node"
const CMD_SET_PROPERTY          := "set_property"
const CMD_ATTACH_SCRIPT         := "attach_script"
const CMD_SAVE_SCENE            := "save_scene"
const CMD_OPEN_SCENE            := "open_scene"
const CMD_SELECT_NODE           := "select_node"
const CMD_EDIT_SCRIPT           := "edit_script"
const CMD_EDIT_SCRIPT_PATCH     := "edit_script_patch"

# Project settings / Input Map commands
const CMD_SET_PROJECT_SETTING   := "set_project_setting"
const CMD_CLEAR_PROJECT_SETTING := "clear_project_setting"
const CMD_CONFIGURE_INPUT_ACTION:= "configure_input_action"
const CMD_ENSURE_INPUT_ACTION   := "ensure_input_action"

# Idempotent / declarative ensure commands
const CMD_ENSURE_NODE              := "ensure_node"
const CMD_ENSURE_CHILD_NODE        := "ensure_child_node"
const CMD_ENSURE_COLLISION_SHAPE   := "ensure_collision_shape"
const CMD_ENSURE_SPRITE_TEXTURE    := "ensure_sprite_texture"
const CMD_ENSURE_SIGNAL_CONNECTION := "ensure_signal_connection"
const CMD_ENSURE_SCENE_SAVED       := "ensure_scene_saved"
const CMD_INSTANCE_SCENE           := "instance_scene"

# Scene / node manipulation
const CMD_REMOVE_NODE              := "remove_node"
const CMD_RENAME_NODE              := "rename_node"
const CMD_MOVE_NODE                := "move_node"
const CMD_MANAGE_GROUP             := "manage_group"
const CMD_REMOVE_SIGNAL_CONNECTION := "remove_signal_connection"
const CMD_CONFIGURE_ANIMATION      := "configure_animation"

const VALID_TYPES := [
	CMD_CREATE_SCENE,
	CMD_ADD_NODE,
	CMD_SET_PROPERTY,
	CMD_ATTACH_SCRIPT,
	CMD_SAVE_SCENE,
	CMD_OPEN_SCENE,
	CMD_SELECT_NODE,
	CMD_EDIT_SCRIPT,
	CMD_EDIT_SCRIPT_PATCH,
	CMD_SET_PROJECT_SETTING,
	CMD_CLEAR_PROJECT_SETTING,
	CMD_CONFIGURE_INPUT_ACTION,
	CMD_ENSURE_INPUT_ACTION,
	CMD_ENSURE_NODE,
	CMD_ENSURE_CHILD_NODE,
	CMD_ENSURE_COLLISION_SHAPE,
	CMD_ENSURE_SPRITE_TEXTURE,
	CMD_ENSURE_SIGNAL_CONNECTION,
	CMD_ENSURE_SCENE_SAVED,
	CMD_INSTANCE_SCENE,
	CMD_REMOVE_NODE,
	CMD_RENAME_NODE,
	CMD_MOVE_NODE,
	CMD_MANAGE_GROUP,
	CMD_REMOVE_SIGNAL_CONNECTION,
	CMD_CONFIGURE_ANIMATION,
]
