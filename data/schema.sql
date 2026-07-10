-- World database schema.
-- One .db file is one complete world. WorldGenerator creates it, the running
-- sim loads it fully into memory and flushes back on save/quit.
-- Milestone 2 adds player_inventory (see bottom); SimWorld.load_from_db also
-- creates it on the fly so Milestone 1 worlds stay loadable.
-- Determinism contract: every dynamic value the sim reads must round-trip
-- through this schema exactly (including rng_state and id counters), so a
-- saved world resumes tick-for-tick identically.

CREATE TABLE world_state (
    id                  INTEGER PRIMARY KEY CHECK (id = 1),
    current_tick        INTEGER NOT NULL DEFAULT 0,
    world_seed          INTEGER NOT NULL,
    days_since_outbreak INTEGER NOT NULL DEFAULT 0,
    ingame_datetime     TEXT    NOT NULL DEFAULT 'Day 0 06:00',
    rng_state           INTEGER NOT NULL DEFAULT 0,
    next_noise_id       INTEGER NOT NULL DEFAULT 1,
    next_horde_id       INTEGER NOT NULL DEFAULT 1,
    -- Milestone 4: conservation extends to the dead. At any instant:
    -- ambient + hordes + drifters + embodied == initial_zombies - zombies_killed.
    initial_zombies     REAL    NOT NULL DEFAULT 0,
    zombies_killed      INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE regions (
    id             INTEGER PRIMARY KEY,
    name           TEXT NOT NULL,
    kind           TEXT NOT NULL,              -- commercial | residential | rural
    center_x       REAL NOT NULL,
    center_y       REAL NOT NULL,
    radius         REAL NOT NULL,
    zombie_density REAL NOT NULL DEFAULT 0     -- ambient zombies, a continuous quantity
);

CREATE TABLE buildings (
    id            INTEGER PRIMARY KEY,
    type          TEXT NOT NULL,               -- house | supermarket | pharmacy | gunshop | gas_station
    x             REAL NOT NULL,
    y             REAL NOT NULL,
    region_id     INTEGER NOT NULL REFERENCES regions(id),
    initial_stock INTEGER NOT NULL DEFAULT 0   -- total item count at generation, for map fade
);

CREATE TABLE containers (
    id             INTEGER PRIMARY KEY,
    building_id    INTEGER NOT NULL REFERENCES buildings(id),
    container_type TEXT NOT NULL
);

CREATE TABLE item_catalog (
    id       INTEGER PRIMARY KEY,
    name     TEXT NOT NULL UNIQUE,
    category TEXT NOT NULL,                    -- food | medical | ammo | fuel | tool | comfort
    weight   REAL NOT NULL,
    spoils   INTEGER NOT NULL DEFAULT 0
);

-- The finite loot pool. Total contents at generation time are the entire
-- world supply of everything; the sim only ever MOVES quantities.
CREATE TABLE container_items (
    container_id INTEGER NOT NULL REFERENCES containers(id),
    item_id      INTEGER NOT NULL REFERENCES item_catalog(id),
    quantity     INTEGER NOT NULL,
    PRIMARY KEY (container_id, item_id)
);

CREATE TABLE npc_groups (
    id                   INTEGER PRIMARY KEY,
    name                 TEXT NOT NULL,
    archetype            TEXT NOT NULL,        -- scavengers | family | opportunists
    home_region          INTEGER NOT NULL REFERENCES regions(id),
    home_building_id     INTEGER NOT NULL REFERENCES buildings(id),
    member_count         INTEGER NOT NULL,
    aggression           REAL NOT NULL,
    desperation          REAL NOT NULL,
    x                    REAL NOT NULL,
    y                    REAL NOT NULL,
    state                TEXT NOT NULL DEFAULT 'idle',
    target_building_id   INTEGER,
    raid_target_group_id INTEGER,
    action_ticks_left    INTEGER NOT NULL DEFAULT 0,
    next_decision_tick   INTEGER NOT NULL DEFAULT 0,
    trip_start_weight    REAL    NOT NULL DEFAULT 0  -- inventory weight when the current haul began
);

CREATE TABLE group_inventory (
    group_id INTEGER NOT NULL REFERENCES npc_groups(id),
    item_id  INTEGER NOT NULL REFERENCES item_catalog(id),
    quantity INTEGER NOT NULL,
    PRIMARY KEY (group_id, item_id)
);

CREATE TABLE noise_events (
    id           INTEGER PRIMARY KEY,
    x            REAL NOT NULL,
    y            REAL NOT NULL,
    magnitude    REAL NOT NULL,
    initial_mag  REAL NOT NULL,
    tick_created INTEGER NOT NULL,
    drifters     REAL NOT NULL DEFAULT 0       -- ambient zombies currently drifting toward this noise
);

CREATE TABLE hordes (
    id                   INTEGER PRIMARY KEY,
    x                    REAL NOT NULL,
    y                    REAL NOT NULL,
    size                 REAL NOT NULL,
    target_x             REAL,
    target_y             REAL,
    has_target           INTEGER NOT NULL DEFAULT 0,
    ticks_since_stimulus INTEGER NOT NULL DEFAULT 0
);

-- Append-only history of everything notable. This is how we verify emergence.
CREATE TABLE event_log (
    id         INTEGER PRIMARY KEY,
    tick       INTEGER NOT NULL,
    event_type TEXT NOT NULL,                  -- loot | noise | horde | raid | group | day
    message    TEXT NOT NULL,
    data       TEXT
);

CREATE INDEX idx_buildings_region ON buildings(region_id);
CREATE INDEX idx_containers_building ON containers(building_id);
CREATE INDEX idx_event_log_tick ON event_log(tick);

-- Player inventories (Milestone 2). The player is just another party moving
-- items around the same finite pool. player_id 1 is the host player; clients
-- use their session peer id until persistent identity arrives later.
CREATE TABLE IF NOT EXISTS player_inventory (
    player_id INTEGER NOT NULL,
    item_id   INTEGER NOT NULL REFERENCES item_catalog(id),
    quantity  INTEGER NOT NULL,
    PRIMARY KEY (player_id, item_id)
);

-- Door states (Milestone 3). Streamed geometry is a disposable view of the
-- database; a door someone opened must survive the building streaming out.
-- Rows exist only for doors that have been touched — scenario defaults from
-- the deterministic assembler apply otherwise. Host-authoritative.
CREATE TABLE IF NOT EXISTS door_states (
    building_id INTEGER NOT NULL REFERENCES buildings(id),
    door_index  INTEGER NOT NULL,
    open        INTEGER NOT NULL,
    PRIMARY KEY (building_id, door_index)
);

-- The condition stack (Milestone 5). No health bars anywhere: a player is a
-- set of body locations accumulating conditions with mechanical effects.
-- location: head | torso | left_arm | right_arm | left_leg | right_leg
-- condition: scratch | laceration | bleeding | fracture | sprain | bite |
--            wound_infection | fever | amputation
-- (trauma is session shock, host memory only — it is not a persisted wound)
CREATE TABLE IF NOT EXISTS player_conditions (
    id           INTEGER PRIMARY KEY,
    player_id    INTEGER NOT NULL,
    location     TEXT    NOT NULL,
    condition    TEXT    NOT NULL,
    severity     INTEGER NOT NULL DEFAULT 1,
    tick_applied INTEGER NOT NULL,
    treated      INTEGER NOT NULL DEFAULT 0
);

-- The zombie infection chain (Milestone 5). HOST-ONLY TRUTH: this table is
-- never replicated to any client, including the bitten player's own — the
-- client knows it was bitten (the wound is a player_conditions row) but never
-- whether the infection took. Everything a client ever sees is symptoms.
CREATE TABLE IF NOT EXISTS infection_state (
    player_id     INTEGER PRIMARY KEY,
    established   INTEGER NOT NULL,             -- the immediate hidden roll's outcome
    stage         INTEGER NOT NULL DEFAULT 0,   -- 0 incubating .. 4 terminal
    bite_tick     INTEGER NOT NULL,
    bite_location TEXT    NOT NULL,
    stage_tick    INTEGER NOT NULL              -- tick of the last stage change
);

-- Consumption ledger (Milestone 5). Items may now leave the world — but only
-- through this append-only log, so conservation stays exact:
--   containers + groups + players + logged consumption == generation.
CREATE TABLE IF NOT EXISTS consumption_log (
    id       INTEGER PRIMARY KEY,
    tick     INTEGER NOT NULL,
    owner    TEXT    NOT NULL,                  -- 'player:N' or 'group:N'
    item_id  INTEGER NOT NULL REFERENCES item_catalog(id),
    quantity INTEGER NOT NULL,
    reason   TEXT    NOT NULL                   -- 'treatment' | 'gunshot' | ...
);
