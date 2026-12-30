//! The signature of a new version. The program and its installer both check it, each by itself.

use openssl::ec::{EcGroup, EcKey, EcPoint};
use openssl::ecdsa::EcdsaSig;
use openssl::error::ErrorStack;
use openssl::nid::Nid;

/// The public half of the key that signs every version, the same as on macOS. The private half is not in the repository.
const KEY: &str = "BO/UHpA3zQq5Cj11Z2KEImeP9E7VrfvXG/YB7ltEcgoWV2nc4gHgTtq3V0UT/VA1uPp/oyyK/7BzKbh2PXBSCLI=";

/// Whether the author signed exactly these bytes: ECDSA on the curve P-256 with SHA-256, in the X9.62 form.
pub fn is_signed(file: &[u8], signature: &[u8]) -> bool {
    openssl::base64::decode_block(KEY).and_then(|key| is_signed_with(&key, file, signature)).unwrap_or(false)
}

pub fn is_signed_with(key: &[u8], file: &[u8], signature: &[u8]) -> Result<bool, ErrorStack> {
    let group = EcGroup::from_curve_name(Nid::X9_62_PRIME256V1)?;
    let point = EcPoint::from_bytes(&group, key, &mut *openssl::bn::BigNumContext::new()?)?;
    let key = EcKey::from_public_key(&group, &point)?;
    key.check_key()?;
    let signed = EcdsaSig::from_der(signature)?;
    // Reading alone would pass over anything that follows the signature
    Ok(signed.to_der()? == signature && signed.verify(&openssl::sha::sha256(file), &key)?)
}
