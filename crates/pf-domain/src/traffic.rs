#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Flow {
    In(u32),
    Out(u32),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TapObservation {
    pub station_id: String,
    pub hour: u8,
    pub boardings: u32,
    pub alightings: u32,
}

pub struct RawCount(pub u32);
