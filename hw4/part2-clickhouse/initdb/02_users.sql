-- Profile with readonly=1, max_memory_usage=2GB, max_execution_time=30s
CREATE SETTINGS PROFILE IF NOT EXISTS analyst_ro_profile
SETTINGS
    readonly = 1,
    max_memory_usage = 2147483648,
    max_execution_time = 30;

-- User analyst_ro with SHA-256 hashed password (AnalystRoPass2026!)
CREATE USER IF NOT EXISTS analyst_ro
IDENTIFIED WITH sha256_hash BY '210701f8c349a85996a89b0ad6304538356e0dc8f4bcf7a4820ae8781adcae4e'
SETTINGS PROFILE 'analyst_ro_profile';

GRANT SELECT ON default.events TO analyst_ro;

-- Quota: max 100 queries per hour
CREATE QUOTA IF NOT EXISTS analyst_ro_quota
FOR INTERVAL 1 HOUR MAX queries = 100
TO analyst_ro;
