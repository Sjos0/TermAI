-- file_ops.lua — Fachada das operações de mutação do transcript.
local M = {}
M.write_header = require("session.store.writer.file_ops.header")
M.delete_file = require("session.store.writer.file_ops.delete")
M.rewrite_compacted_session = require("session.store.writer.file_ops.compact")
return M
