-- pgck 0.6.0 -> 0.6.1
--
-- The small points that 0.6.0 left over.







-- Keep this last. It puts any function that is new in this version on the Ring-1
-- floor (owner, no PUBLIC execute, pinned search_path).
CALL ckp._enforce_internal_floor();
