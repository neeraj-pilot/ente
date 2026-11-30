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

#[derive(Debug)]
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

pub struct WatchCode {
    pub id: String,
    pub record: String,
}

pub struct WatchSnapshot {
    pub data: Vec<u8>,
    pub omitted: u32,
}

pub fn watch_snapshot(codes: Vec<WatchCode>) -> Result<WatchSnapshot, WatchPhoneError> {
    let (snapshot, omitted) = ente_auth::code::snapshot(
        codes
            .iter()
            .map(|code| (code.id.clone(), code.record.as_str())),
    );
    Ok(WatchSnapshot {
        data: snapshot
            .encode()
            .map_err(|_| WatchPhoneError::InvalidData)?,
        omitted,
    })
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

#[cfg(test)]
mod tests {
    use super::*;

    fn seen(status: &[u8]) -> Vec<WatchSeenStatus> {
        vec![WatchSeenStatus {
            connected: true,
            data: status.to_vec(),
        }]
    }

    #[test]
    fn drives_a_watch_through_pairing_sync_and_retire() {
        let (key, enrollment) = watch::generate_key();
        let id = enrollment.id();
        let status = watch::read(Some(&key), None)
            .unwrap()
            .status(false)
            .unwrap();
        let phone = watch_refresh(None, "e".into(), seen(&status)).unwrap();
        assert!(matches!(phone.phase, WatchPhase::Approval));

        let phone = watch_approve(phone.record, "e".into(), seen(&status), id.clone()).unwrap();
        let snapshot = watch_snapshot(vec![
            WatchCode {
                id: "7".into(),
                record:
                    r#""otpauth://totp/Ente:a?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Ente""#
                        .into(),
            },
            WatchCode {
                id: "8".into(),
                record: r#""otpauth://hotp/b?secret=MY&counter=1""#.into(),
            },
        ])
        .unwrap();
        assert_eq!(snapshot.omitted, 1);
        assert!(matches!(
            watch_publish(
                phone.record.clone(),
                "e".into(),
                seen(&status),
                snapshot.data.clone(),
                id.clone(),
                "old".into()
            ),
            Err(WatchPhoneError::StaleVault)
        ));
        let phone = watch_publish(
            phone.record,
            "e".into(),
            seen(&status),
            snapshot.data,
            id.clone(),
            "e".into(),
        )
        .unwrap();
        let envelope = phone.envelope.unwrap();
        let read = watch::read(Some(&key), Some(&envelope)).unwrap();
        assert_eq!(read.snapshot.entries.len(), 1);
        assert_eq!(read.snapshot.code("7", 59).as_deref(), Some("287082"));
        let status = read.status(false).unwrap();
        let phone = watch_refresh(phone.record, "e".into(), seen(&status)).unwrap();
        assert!(matches!(phone.phase, WatchPhase::Synced));

        let phone = watch_disable(phone.record, "e".into(), seen(&status), id).unwrap();
        let retire = phone.envelope.unwrap();
        let status = watch::read(Some(&key), Some(&retire))
            .unwrap()
            .status(false)
            .unwrap();
        let phone = watch_refresh(phone.record, "e".into(), seen(&status)).unwrap();
        assert!(matches!(phone.phase, WatchPhase::Disabled));
        assert!(phone.envelope.is_none());
    }
}
