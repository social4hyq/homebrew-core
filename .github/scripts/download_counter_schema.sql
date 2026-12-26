CREATE TABLE IF NOT EXISTS download_clicks (
  app TEXT NOT NULL,
  version TEXT NOT NULL,
  source TEXT NOT NULL,
  clicks INTEGER NOT NULL DEFAULT 0,
  updated_at TEXT NOT NULL,
  PRIMARY KEY (app, version, source)
) WITHOUT ROWID
