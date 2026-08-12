CREATE TABLE station (
    id      TEXT NOT NULL,
    name    TEXT NOT NULL,
    line_no SMALLINT NOT NULL,
    lat     DOUBLE PRECISION NOT NULL,
    lon     DOUBLE PRECISION NOT NULL,
    PRIMARY KEY (id),
    CHECK (line_no BETWEEN 1 AND 8)
);
