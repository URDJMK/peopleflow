CREATE TABLE hourly_profile (
    station_id     TEXT NOT NULL REFERENCES station(id),
    hour           SMALLINT NOT NULL,
    avg_boardings  DOUBLE PRECISION,
    avg_alightings DOUBLE PRECISION,
    n_obs          INTEGER NOT NULL,
    PRIMARY KEY (station_id, hour),
    CHECK (hour BETWEEN 0 AND 23)
);

COMMENT ON TABLE hourly_profile IS
    'Average across the month, not average weekday — the source API has no day-of-week breakdown (see L03).';
