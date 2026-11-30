use ente_auth_watch as watch;

pub enum WatchPhase {
    Setup,
    Approval,
    Pending,
    Synced,
    Retiring,
    Disabled,
    Failed,
    Replacement,
    Ambiguous,
}

pub enum WatchPhoneError {
    InvalidData,
    PayloadTooLarge,
    WrongEnrollment,
    StaleVault,
}

pub struct WatchSeenStatus {
    pub connected: bool,
    pub data: Vec<u8>,
}

pub struct WatchPhoneUpdate {
    pub record: Option<Vec<u8>>,
    pub phase: WatchPhase,
    pub enrollment_id: Option<String>,
    pub request_id: Option<String>,
    pub envelope: Option<Vec<u8>>,
}

pub fn watch_refresh(
    record: Option<Vec<u8>>,
    epoch: String,
    statuses: Vec<WatchSeenStatus>,
) -> Result<WatchPhoneUpdate, WatchPhoneError> {
    convert(watch::refresh(record.as_deref(), &epoch, &seen(statuses)))
}

pub fn watch_approve(
    record: Option<Vec<u8>>,
    epoch: String,
    statuses: Vec<WatchSeenStatus>,
    enrollment_id: String,
) -> Result<WatchPhoneUpdate, WatchPhoneError> {
    convert(watch::approve(
        record.as_deref(),
        &epoch,
        &seen(statuses),
        &enrollment_id,
    ))
}

pub fn watch_publish(
    record: Option<Vec<u8>>,
    epoch: String,
    statuses: Vec<WatchSeenStatus>,
    snapshot: Vec<u8>,
    enrollment_id: String,
    vault_epoch: String,
) -> Result<WatchPhoneUpdate, WatchPhoneError> {
    convert(watch::publish(
        record.as_deref(),
        &epoch,
        &seen(statuses),
        &snapshot,
        &enrollment_id,
        &vault_epoch,
    ))
}

pub fn watch_disable(
    record: Option<Vec<u8>>,
    epoch: String,
    statuses: Vec<WatchSeenStatus>,
    enrollment_id: String,
) -> Result<WatchPhoneUpdate, WatchPhoneError> {
    convert(watch::disable(
        record.as_deref(),
        &epoch,
        &seen(statuses),
        &enrollment_id,
    ))
}

fn seen(statuses: Vec<WatchSeenStatus>) -> Vec<watch::SeenStatus> {
    statuses
        .into_iter()
        .map(|status| watch::SeenStatus {
            connected: status.connected,
            data: status.data,
        })
        .collect()
}

fn convert(update: watch::Result<watch::PhoneUpdate>) -> Result<WatchPhoneUpdate, WatchPhoneError> {
    let update = update.map_err(|error| match error {
        watch::Error::InvalidData => WatchPhoneError::InvalidData,
        watch::Error::PayloadTooLarge => WatchPhoneError::PayloadTooLarge,
        watch::Error::WrongEnrollment => WatchPhoneError::WrongEnrollment,
        watch::Error::StaleVault => WatchPhoneError::StaleVault,
    })?;
    Ok(WatchPhoneUpdate {
        record: update.record,
        phase: match update.state.phase {
            watch::Phase::Setup => WatchPhase::Setup,
            watch::Phase::Approval => WatchPhase::Approval,
            watch::Phase::Pending => WatchPhase::Pending,
            watch::Phase::Synced => WatchPhase::Synced,
            watch::Phase::Retiring => WatchPhase::Retiring,
            watch::Phase::Disabled => WatchPhase::Disabled,
            watch::Phase::Failed => WatchPhase::Failed,
            watch::Phase::Replacement => WatchPhase::Replacement,
            watch::Phase::Ambiguous => WatchPhase::Ambiguous,
        },
        enrollment_id: update.state.enrollment_id,
        request_id: update.state.request_id,
        envelope: update.state.envelope,
    })
}
