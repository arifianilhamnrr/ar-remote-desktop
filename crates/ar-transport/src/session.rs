use crate::TransportError;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionState {
    Idle,
    Discovering,
    Pairing,
    Signaling,
    Connected,
    Disconnected,
}

impl SessionState {
    pub fn can_transition_to(self, next: Self) -> bool {
        use SessionState::*;
        matches!(
            (self, next),
            (Idle, Discovering | Pairing)
                | (Discovering, Idle | Pairing)
                | (Pairing, Idle | Signaling | Disconnected)
                | (Signaling, Connected | Disconnected)
                | (Connected, Disconnected)
                | (Disconnected, Idle | Discovering)
        )
    }

    pub fn transition(&mut self, next: Self) -> Result<(), TransportError> {
        if !self.can_transition_to(next) {
            return Err(TransportError::InvalidTransition(format!("{self:?} -> {next:?}")));
        }
        *self = next;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn happy_path_transitions() {
        let mut state = SessionState::Idle;
        for next in [
            SessionState::Discovering,
            SessionState::Pairing,
            SessionState::Signaling,
            SessionState::Connected,
            SessionState::Disconnected,
            SessionState::Idle,
        ] {
            state.transition(next).unwrap();
            assert_eq!(state, next);
        }
    }

    #[test]
    fn illegal_jumps_are_rejected() {
        let mut state = SessionState::Idle;
        assert!(state.transition(SessionState::Connected).is_err());
        assert_eq!(state, SessionState::Idle);
    }
}
