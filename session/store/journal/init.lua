-- journal/init.lua — Fachada do journal append-only e snapshots versionados.
local log = require("session.store.journal.log")
local snapshot = require("session.store.journal.snapshot")
local M = {}
M.append = log.append
M.read = log.read
M.close_all = log.close_all
M.write_snapshot = snapshot.write
M.read_best_snapshot = snapshot.read_best
return M
