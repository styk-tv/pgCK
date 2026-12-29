-- pgck 0.4.113 -> 0.5.1
--
-- Opens the 0.5.1 line. No schema change yet: everything 0.5.1 adds goes in this
-- file until v0.5.1 is tagged.

-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
