use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum AppSkin {
    #[default]
    #[serde(rename = "default")]
    Standard,
    #[serde(rename = "christmas")]
    Christmas,
    #[serde(rename = "springFestival")]
    SpringFestival,
}

impl AppSkin {
    pub fn resolve(raw: Option<&str>) -> Self {
        match raw {
            Some("christmas") => Self::Christmas,
            Some("springFestival") => Self::SpringFestival,
            _ => Self::Standard,
        }
    }

    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Standard => "default",
            Self::Christmas => "christmas",
            Self::SpringFestival => "springFestival",
        }
    }
}
