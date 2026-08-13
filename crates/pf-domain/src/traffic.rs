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

pub fn net_flow(obs: &TapObservation) -> i64 {
    i64::from(obs.boardings) - i64::from(obs.alightings)
}

pub fn signed(flow: &Flow) -> i64 {
    match flow {
        Flow::In(n) => *n as i64,
        Flow::Out(n) => -(*n as i64),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn net_flow_is_boardings_minus_alightings() {
        let obs = TapObservation {
            station_id: "228".to_string(),
            hour: 8,
            boardings: 3,
            alightings: 5,
        };

        let result = net_flow(&obs);

        assert_eq!(result, -2);
    }

    #[test]
    fn signed_of_flow_in_is_positive() {
        let flow = Flow::In(3);

        let result = signed(&flow);

        assert_eq!(result, 3);
    }

    #[test]
    fn signed_of_flow_out_is_negative() {
        let flow = Flow::Out(3);

        let result = signed(&flow);

        assert_eq!(result, -3);
    }
}
