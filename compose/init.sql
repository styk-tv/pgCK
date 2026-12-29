-- Runs once, when the data volume is new.
CREATE EXTENSION pgck CASCADE;
CALL ckp.boot();
CALL ckp.load_kernel('/examples/example.kernel.ttl', 'demo');
