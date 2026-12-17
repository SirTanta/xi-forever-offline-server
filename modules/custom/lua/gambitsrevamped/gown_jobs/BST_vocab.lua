-----------------------------------
-- Gambits Revamped: BST job pack, the vocabulary the Beastmaster rows need that gown_rows.lua (the Core) does not have.
-- The words are the shared G2 kit's (gown_jobs/G2_kit.lua: targets, conditions and actions of the four jobs BST SMN BLU COR); this job gets its own
-- overlay copy, so its ids are private to its load like every other job's.
-----------------------------------
local K = require('modules/custom/lua/gambitsrevamped/gown_jobs/G2_kit')

local V = {}
V.vocab = K.vocab()
function V.forget(id) K.forget(id) end

return V
