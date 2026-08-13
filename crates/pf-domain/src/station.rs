#[derive(Debug, Clone, PartialEq)]
pub struct Station {
    pub id: String,
    pub name: String,
    pub line_no: u8,
    pub lat: f64,
    pub lon: f64,
}

pub const MAX_LINE: u8 = 8;

pub fn is_valid_line(line: u8) -> bool {
    line_range().contains(&line)
}

fn line_range() -> std::ops::RangeInclusive<u8> {
    1..=MAX_LINE
}
