-- Only issued checkpoints are kept. Restoring an earlier backup removes
-- newer marks even if the replacement history has reached the same cursor.
CREATE TABLE sync_marks (
  owner uuid NOT NULL REFERENCES accounts(id),
  cursor bigint NOT NULL,
  mark uuid NOT NULL,
  PRIMARY KEY (owner, cursor)
);
