class_name SimDB
extends RefCounted
## Thin wrapper around the godot-sqlite GDExtension.
## All SQL the sim executes goes through here; schema DDL lives in data/schema.sql.

var db
var is_open := false


func open(p_path: String) -> bool:
	db = SQLite.new()
	db.path = p_path
	db.verbosity_level = SQLite.QUIET
	db.foreign_keys = true
	is_open = db.open_db()
	if not is_open:
		push_error("SimDB: failed to open %s: %s" % [p_path, db.error_message])
	return is_open


func close() -> void:
	if is_open:
		db.close_db()
		is_open = false


func exec(sql: String, args: Array = []) -> bool:
	var success: bool
	if args.is_empty():
		success = db.query(sql)
	else:
		success = db.query_with_bindings(sql, args)
	if not success:
		push_error("SimDB: query failed: %s -- %s" % [sql, db.error_message])
	return success


func rows(sql: String, args: Array = []) -> Array:
	exec(sql, args)
	return db.query_result


## First column of the first row, or `default` when the query returns nothing.
func scalar(sql: String, args: Array = [], default = null):
	var result := rows(sql, args)
	if result.is_empty():
		return default
	for key in result[0]:
		return result[0][key]
	return default


## Executes a multi-statement script. Strips `--` comments first (they may
## contain semicolons); no semicolons or `--` inside string literals allowed.
func run_script(sql_text: String) -> void:
	var lines := []
	for line in sql_text.split("\n"):
		var comment := line.find("--")
		lines.append(line.substr(0, comment) if comment != -1 else line)
	for statement in "\n".join(lines).split(";"):
		var stripped := statement.strip_edges()
		if stripped != "":
			exec(stripped)


func begin() -> void:
	exec("BEGIN")


func commit() -> void:
	exec("COMMIT")
