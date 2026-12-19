use chrono::{DateTime, Datelike, FixedOffset, NaiveDate, NaiveDateTime, TimeZone, Timelike, Utc};

pub fn beijing_offset() -> FixedOffset {
    FixedOffset::east_opt(8 * 3600).expect("valid UTC+8 offset")
}

pub fn now_ms() -> i64 {
    Utc::now().timestamp_millis()
}

pub fn to_beijing(ms: i64) -> DateTime<FixedOffset> {
    let offset = beijing_offset();
    DateTime::<Utc>::from_timestamp_millis(ms)
        .unwrap_or_else(Utc::now)
        .with_timezone(&offset)
}

pub fn day(ms: i64) -> String {
    let dt = to_beijing(ms);
    format!("{:04}-{:02}-{:02}", dt.year(), dt.month(), dt.day())
}

pub fn time(ms: i64, with_seconds: bool) -> String {
    let dt = to_beijing(ms);
    if with_seconds {
        format!("{:02}:{:02}:{:02}", dt.hour(), dt.minute(), dt.second())
    } else {
        format!("{:02}:{:02}", dt.hour(), dt.minute())
    }
}

pub fn format_date_time(ms: i64) -> String {
    let dt = to_beijing(ms);
    format!(
        "{:04}-{:02}-{:02} {:02}:{:02}",
        dt.year(),
        dt.month(),
        dt.day(),
        dt.hour(),
        dt.minute()
    )
}

pub fn truncate_to_minute_ms(ms: i64) -> i64 {
    ms.div_euclid(60_000) * 60_000
}

pub fn clock_time(ms: i64) -> String {
    let dt = to_beijing(ms);
    time(ms, dt.second() != 0)
}

pub fn header_date(ms: i64) -> String {
    let dt = to_beijing(ms);
    let wd = match dt.weekday() {
        chrono::Weekday::Mon => "周一",
        chrono::Weekday::Tue => "周二",
        chrono::Weekday::Wed => "周三",
        chrono::Weekday::Thu => "周四",
        chrono::Weekday::Fri => "周五",
        chrono::Weekday::Sat => "周六",
        chrono::Weekday::Sun => "周日",
    };
    format!("{}月{}日 {}", dt.month(), dt.day(), wd)
}

pub fn normalize_manual_time(input: &str) -> Option<String> {
    let mut mapped = String::with_capacity(input.len());
    let mut last_was_space = false;
    for ch in input.trim().chars() {
        if ('\u{FF10}'..='\u{FF19}').contains(&ch) {
            let ascii = ((ch as u32 - 0xFF10) as u8 + b'0') as char;
            mapped.push(ascii);
            last_was_space = false;
        } else if ch == '：' || ch == '.' || ch == '。' {
            mapped.push(':');
            last_was_space = false;
        } else if ch.is_whitespace() {
            if !last_was_space {
                mapped.push(' ');
                last_was_space = true;
            }
        } else {
            mapped.push(ch);
            last_was_space = false;
        }
    }

    let mut mapped = mapped
        .replace(" :", ":")
        .replace(": ", ":")
        .trim()
        .to_string();

    if !mapped.contains(':') {
        let space_parts: Vec<&str> = mapped.split(' ').collect();
        if space_parts.len() == 2
            && !space_parts[0].is_empty()
            && !space_parts[1].is_empty()
            && space_parts
                .iter()
                .all(|p| p.bytes().all(|b| b.is_ascii_digit()))
        {
            mapped = format!("{}:{}", space_parts[0], space_parts[1]);
        }
    }

    let (hour, minute): (u32, u32) = if mapped.contains(':') {
        let parts: Vec<&str> = mapped.split(':').collect();
        if parts.len() != 2
            || !(1..=2).contains(&parts[0].len())
            || parts[1].len() != 2
            || !parts
                .iter()
                .all(|p| p.bytes().all(|b| b.is_ascii_digit()))
        {
            return None;
        }
        (parts[0].parse().ok()?, parts[1].parse().ok()?)
    } else {
        if !(3..=4).contains(&mapped.len()) || !mapped.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        let split_at = mapped.len() - 2;
        (
            mapped[..split_at].parse().ok()?,
            mapped[split_at..].parse().ok()?,
        )
    };

    if hour >= 24 || minute >= 60 {
        return None;
    }
    Some(format!("{hour:02}:{minute:02}"))
}

pub fn duration(seconds: i64) -> String {
    let s = seconds.max(0);
    format!("{:02}:{:02}:{:02}", s / 3600, (s / 60) % 60, s % 60)
}

pub fn ceil_seconds(diff_ms: i64) -> i64 {
    if diff_ms <= 0 {
        0
    } else {
        (diff_ms + 999) / 1000
    }
}

pub fn countdown(target_ms: i64, now_ms: i64) -> String {
    duration(ceil_seconds(target_ms - now_ms))
}

pub fn date_on_day(value: &str, day_str: &str) -> Option<i64> {
    let parts: Vec<&str> = value.split(':').collect();
    if !(2..=3).contains(&parts.len()) {
        return None;
    }
    if !parts
        .iter()
        .all(|p| p.len() == 2 && p.bytes().all(|b| b.is_ascii_digit()))
    {
        return None;
    }
    let hour: u32 = parts[0].parse().ok()?;
    let minute: u32 = parts[1].parse().ok()?;
    let second: u32 = if parts.len() == 3 {
        parts[2].parse().ok()?
    } else {
        0
    };
    if hour >= 24 || minute >= 60 || second >= 60 {
        return None;
    }
    let formatted = format!("{day_str} {hour:02}:{minute:02}:{second:02}");
    parse_absolute(&formatted)
}

pub fn parse_absolute(value: &str) -> Option<i64> {
    if let Ok(number) = value.parse::<f64>() {
        if number.is_finite() && number >= 1_000_000_000.0 {
            let seconds = if number >= 1_000_000_000_000.0 {
                number / 1000.0
            } else {
                number
            };
            if seconds < 4_102_444_800.0 {
                return Some((seconds * 1000.0).round() as i64);
            }
            return None;
        }
    }

    if let Ok(dt) = DateTime::parse_from_rfc3339(value) {
        return Some(dt.timestamp_millis());
    }

    let local = value.replace('T', " ");
    let formats = [
        ("%Y-%m-%d %H:%M:%S%.3f", 23usize),
        ("%Y-%m-%d %H:%M:%S", 19usize),
        ("%Y-%m-%d %H:%M", 16usize),
        ("%Y-%m-%d", 10usize),
    ];

    let offset = beijing_offset();
    for (fmt, expected_len) in formats {
        if local.len() != expected_len {
            continue;
        }
        if expected_len == 10 {
            if let Ok(d) = NaiveDate::parse_from_str(&local, fmt) {
                let ndt = d.and_hms_opt(0, 0, 0)?;
                if let Some(dt) = offset.from_local_datetime(&ndt).single() {
                    return Some(dt.timestamp_millis());
                }
            }
        } else if let Ok(ndt) = NaiveDateTime::parse_from_str(&local, fmt) {
            if let Some(dt) = offset.from_local_datetime(&ndt).single() {
                return Some(dt.timestamp_millis());
            }
        }
    }

    None
}
