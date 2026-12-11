std = "lua51"

read_globals = {
  rex = { other_fields = true },
}

exclude_files = {
  "meta/**",
}

-- Line length is enforced by StyLua (which preserves unbreakable string literals).
max_line_length = false
