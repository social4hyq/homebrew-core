//! OHOS implementation of [`SecureStorage`] backed by Asset Store Kit.
//!
//! Asset Store limits each secret value to a short blob (under 1 KiB), while
//! some Warp secrets (for example the persisted Firebase user JSON) are larger.
//! Values are therefore split into bounded chunks, each stored as its own
//! alias in Asset Store and reassembled on read.

use std::mem::ManuallyDrop;

use anyhow::anyhow;
use ohos_asset_binding::{
    AssetAccessibility, AssetAttr, AssetAuthType, AssetConflictResolution, AssetResultCode,
    AssetReturnType, AssetSyncType, AssetTag, AssetValue, asset_add, asset_query, asset_remove,
};

use super::Error;

/// Keep chunks comfortably below Asset Store's 1024-byte secret limit.
const CHUNK_SIZE: usize = 512;

pub struct SecureStorage {
    service_name: String,
}

impl SecureStorage {
    pub fn new(service_name: &str) -> Self {
        Self {
            service_name: service_name.to_owned(),
        }
    }

    fn alias(&self, key: &str, index: usize) -> Vec<u8> {
        format!("{}:{key}:{index}", self.service_name).into_bytes()
    }

    fn alias_attr(alias: &[u8]) -> AssetAttr {
        AssetAttr {
            tag: AssetTag::AssetTagAlias,
            value: AssetValue::Blob(ManuallyDrop::new(alias.to_vec())),
        }
    }

    fn map_error(code: AssetResultCode) -> Error {
        match code {
            AssetResultCode::NotFound => Error::NotFound,
            code => Error::Unknown(anyhow!("OHOS Asset Store error: {code}")),
        }
    }

    fn write_chunk(&self, key: &str, index: usize, bytes: &[u8]) -> Result<(), Error> {
        let alias = self.alias(key, index);
        let attrs = vec![
            Self::alias_attr(&alias),
            AssetAttr {
                tag: AssetTag::AssetTagSecret,
                value: AssetValue::Blob(ManuallyDrop::new(bytes.to_vec())),
            },
            AssetAttr {
                tag: AssetTag::AssetTagAccessibility,
                value: AssetValue::U32IntT(
                    AssetAccessibility::AssetAccessibilityDeviceFirstUnlocked.into(),
                ),
            },
            AssetAttr {
                tag: AssetTag::AssetTagAuthType,
                value: AssetValue::U32IntT(AssetAuthType::AssetAuthTypeNone.into()),
            },
            AssetAttr {
                tag: AssetTag::AssetTagSyncType,
                value: AssetValue::U32IntT(AssetSyncType::AssetSyncTypeNever.into()),
            },
            AssetAttr {
                tag: AssetTag::AssetTagConflictResolution,
                value: AssetValue::U32IntT(AssetConflictResolution::AssetConflictOverwrite.into()),
            },
        ];
        match asset_add(attrs) {
            AssetResultCode::Success => Ok(()),
            code => Err(Self::map_error(code)),
        }
    }

    fn read_chunk(&self, key: &str, index: usize) -> Result<Vec<u8>, Error> {
        let alias = self.alias(key, index);
        let attrs = vec![
            Self::alias_attr(&alias),
            AssetAttr {
                tag: AssetTag::AssetTagReturnType,
                value: AssetValue::U32IntT(AssetReturnType::AssetReturnAll.into()),
            },
        ];
        let result_set = asset_query(attrs).map_err(Self::map_error)?;
        let result = result_set
            .result
            .into_iter()
            .next()
            .ok_or(Error::NotFound)?;
        for attr in &result.attrs {
            if matches!(attr.tag, AssetTag::AssetTagSecret)
                && let AssetValue::Blob(blob) = &attr.value
            {
                return Ok(blob.as_slice().to_vec());
            }
        }
        Err(Error::Unknown(anyhow!(
            "OHOS Asset Store secret attribute missing for key {key}"
        )))
    }

    fn read_all_chunks(&self, key: &str) -> Result<Vec<u8>, Error> {
        let mut bytes = Vec::new();
        let mut index = 0;
        loop {
            match self.read_chunk(key, index) {
                Ok(chunk) => {
                    if chunk.is_empty() {
                        break;
                    }
                    bytes.extend_from_slice(&chunk);
                    index += 1;
                }
                Err(Error::NotFound) if index > 0 => break,
                Err(err) => return Err(err),
            }
        }
        Ok(bytes)
    }

    fn chunk_count(&self, key: &str) -> usize {
        let mut count = 0;
        while self.read_chunk(key, count).is_ok() {
            count += 1;
        }
        count
    }

    fn remove_chunk(&self, key: &str, index: usize) -> Result<(), Error> {
        let alias = self.alias(key, index);
        match asset_remove(vec![Self::alias_attr(&alias)]) {
            AssetResultCode::Success | AssetResultCode::NotFound => Ok(()),
            code => Err(Self::map_error(code)),
        }
    }
}

impl super::SecureStorage for SecureStorage {
    fn write_value(&self, key: &str, value: &str) -> Result<(), Error> {
        if value.is_empty() {
            return self.remove_all_chunks(key);
        }
        let old_count = self.chunk_count(key);
        let chunks: Vec<&[u8]> = value.as_bytes().chunks(CHUNK_SIZE).collect();
        for (index, chunk) in chunks.iter().enumerate() {
            self.write_chunk(key, index, chunk)?;
        }
        for index in chunks.len()..old_count {
            self.remove_chunk(key, index)?;
        }
        Ok(())
    }

    fn read_value(&self, key: &str) -> Result<String, Error> {
        let bytes = self.read_all_chunks(key)?;
        if bytes.is_empty() {
            return Err(Error::NotFound);
        }
        String::from_utf8(bytes).map_err(|err| Error::DecodeError(err.utf8_error()))
    }

    fn remove_value(&self, key: &str) -> Result<(), Error> {
        self.remove_all_chunks(key)
    }
}

impl SecureStorage {
    fn remove_all_chunks(&self, key: &str) -> Result<(), Error> {
        let count = self.chunk_count(key);
        for index in 0..count {
            self.remove_chunk(key, index)?;
        }
        Ok(())
    }
}
