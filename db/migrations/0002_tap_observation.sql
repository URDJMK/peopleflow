CREATE TABLE tap_observation (
    station_id    TEXT NOT NULL REFERENCES station(id),
    service_month CHAR(6) NOT NULL,
    hour          SMALLINT NOT NULL,
    boardings     INTEGER NOT NULL,
    alightings    INTEGER NOT NULL,
    PRIMARY KEY (station_id, service_month, hour),
    CHECK (hour BETWEEN 0 AND 23),
    CHECK (boardings >= 0),
    CHECK (alightings >= 0)
);
