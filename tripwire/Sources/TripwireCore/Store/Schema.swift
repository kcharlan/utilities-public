enum Schema {
    static let currentVersion = 4
    static let version4 = [
        "CREATE TABLE seen_links (page_id INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE, destination TEXT NOT NULL, PRIMARY KEY(page_id,destination)) WITHOUT ROWID"
    ]
    static let version3 = [
        "ALTER TABLE pages ADD COLUMN explicit_request INTEGER NOT NULL DEFAULT 0",
        "ALTER TABLE changes ADD COLUMN revision INTEGER NOT NULL DEFAULT 0",
        "CREATE TABLE watch_options (page_id INTEGER PRIMARY KEY REFERENCES pages(id) ON DELETE CASCADE, payload TEXT NOT NULL)",
        "CREATE TABLE observations (page_id INTEGER PRIMARY KEY REFERENCES pages(id) ON DELETE CASCADE, payload TEXT NOT NULL)",
        "CREATE TABLE delivery (page_id INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE, channel TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(page_id,channel))",
        "UPDATE pages SET pending_since=NULL,pending_location_key=NULL,next_check_at=CASE WHEN paused=0 THEN 0 ELSE NULL END WHERE pending_since IS NOT NULL"
    ]
    static let version2 = [
        "ALTER TABLE pages ADD COLUMN position INTEGER NOT NULL DEFAULT 0",
        "UPDATE pages SET position=id",
        "CREATE TABLE cadences (interval_seconds INTEGER PRIMARY KEY, anchor_at REAL NOT NULL)"
    ]
    static let version1 = [
        """
        CREATE TABLE pages (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, url TEXT NOT NULL, mode TEXT NOT NULL, phrase TEXT, interval_seconds INTEGER, paused INTEGER NOT NULL DEFAULT 0, revision INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL, last_check_at REAL, next_check_at REAL, pending_since REAL, pending_location_key TEXT, automatic_noise_location_key TEXT, consecutive_failures INTEGER NOT NULL DEFAULT 0, failure_kind TEXT, failure_detail TEXT, failure_episode_id TEXT, failure_acknowledged INTEGER NOT NULL DEFAULT 0, failure_notified INTEGER NOT NULL DEFAULT 0, CHECK ((pending_since IS NULL) = (pending_location_key IS NULL)))
        """,
        "CREATE TABLE baselines (page_id INTEGER PRIMARY KEY REFERENCES pages(id) ON DELETE CASCADE, captured_at REAL NOT NULL, capture TEXT NOT NULL)",
        "CREATE TABLE noise (page_id INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE, kind TEXT NOT NULL, value TEXT NOT NULL, source TEXT NOT NULL, added_at REAL NOT NULL, PRIMARY KEY (page_id, kind, value))",
        "CREATE TABLE changes (id INTEGER PRIMARY KEY AUTOINCREMENT, page_id INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE, detected_at REAL NOT NULL, updated_at REAL NOT NULL, capture TEXT, captured_at REAL, difference TEXT NOT NULL, closed_at REAL, resolution TEXT)",
        "CREATE UNIQUE INDEX idx_changes_open ON changes (page_id) WHERE closed_at IS NULL",
        "CREATE TABLE events (id INTEGER PRIMARY KEY AUTOINCREMENT, page_id INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE, at REAL NOT NULL, text TEXT NOT NULL)",
        "CREATE INDEX idx_events_page_at ON events (page_id, at)",
        "CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)"
    ]
}
