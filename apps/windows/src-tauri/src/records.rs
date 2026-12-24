use crate::core::{
    clock,
    model::{Punch, Snapshot, TargetSource},
    overtime::{AppliedOvertimeRecord, OvertimeRule, OvertimeRuleSource, OvertimeTemplate},
};
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde::{Deserialize, Serialize};
use std::{collections::BTreeSet, path::PathBuf, time::Duration};

type Result<T> = std::result::Result<T, Box<dyn std::error::Error + Send + Sync>>;

const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS attendance_days (
    account_id TEXT NOT NULL, day TEXT NOT NULL,
    clock_in_ms INTEGER, clock_out_ms INTEGER, planned_end_ms INTEGER,
    snapshot BLOB NOT NULL, PRIMARY KEY (account_id, day)
);
CREATE TABLE IF NOT EXISTS overtime_submissions (
    account_id TEXT NOT NULL, process_code TEXT NOT NULL,
    day TEXT NOT NULL, start_ms INTEGER NOT NULL, end_ms INTEGER NOT NULL,
    initiated_ms INTEGER NOT NULL, instance_id TEXT,
    PRIMARY KEY (account_id, process_code, start_ms, end_ms),
    CHECK (start_ms < end_ms)
);
CREATE TABLE IF NOT EXISTS overtime_applications (
    account_id TEXT NOT NULL, process_code TEXT NOT NULL,
    day TEXT NOT NULL, start_ms INTEGER NOT NULL, end_ms INTEGER NOT NULL,
    instance_id TEXT NOT NULL, status TEXT NOT NULL,
    PRIMARY KEY (account_id, process_code, instance_id, start_ms, end_ms),
    CHECK (start_ms < end_ms)
);
CREATE INDEX IF NOT EXISTS application_days ON overtime_applications(account_id, day);
CREATE TABLE IF NOT EXISTS record_versions (name TEXT PRIMARY KEY, revision INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS overtime_preview (
    account_id TEXT PRIMARY KEY, rule BLOB, process_code TEXT, template_name TEXT
);
PRAGMA user_version = 2;
";

// Also decodes the legacy JSON ledger. No local token, form fields, or approvers are stored.
#[derive(Serialize, Deserialize)]
pub(crate) struct Reservation {
    pub account: String,
    pub process: String,
    pub start: i64,
    pub end: i64,
    pub initiated: i64,
    pub instance: Option<String>,
}

#[derive(Clone)]
pub struct RecordsDatabase {
    path: PathBuf,
}

pub struct OvertimePreview {
    pub rule: OvertimeRule,
    pub template_name: Option<String>,
    pub records: Vec<AppliedOvertimeRecord>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CacheSummary {
    pub statistics_days: usize,
    pub overtime_records: usize,
    pub has_overtime_preview: bool,
}

impl RecordsDatabase {
    pub fn new(path: PathBuf) -> Self {
        Self { path }
    }

    fn connect(&self) -> Result<Connection> {
        if let Some(parent) = self.path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let mut db = Connection::open(&self.path)?;
        db.busy_timeout(Duration::from_secs(5))?;
        db.pragma_update(None, "journal_mode", "WAL")?;
        db.pragma_update(None, "synchronous", "NORMAL")?;
        match db.query_row("PRAGMA user_version", [], |row| row.get::<_, i64>(0))? {
            0 | 1 => {
                let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
                let current: i64 =
                    tx.query_row("PRAGMA user_version", [], |row| row.get(0))?;
                if current == 0 || current == 1 {
                    tx.execute_batch(SCHEMA)?;
                }
                tx.commit()?;
            }
            2 => {}
            _ => return Err("本地数据库版本不兼容".into()),
        }
        Ok(db)
    }

    pub fn save(&self, snapshots: &[Snapshot], importing: bool) -> Result<()> {
        if snapshots.is_empty() {
            return Ok(());
        }
        let mut db = self.connect()?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let mode = if importing { "IGNORE" } else { "REPLACE" };
        {
            let mut statement = tx.prepare(&format!(
                "INSERT OR {mode} INTO attendance_days
                 (account_id, day, clock_in_ms, clock_out_ms, planned_end_ms, snapshot)
                 VALUES (?, ?, ?, ?, ?, ?)"
            ))?;
            for s in snapshots {
                let target = s.target();
                let end = target
                    .as_ref()
                    .filter(|t| t.source != TargetSource::Reference)
                    .map(|t| t.time_ms)
                    .or(s.statistics_planned_end_ms)
                    .or_else(|| target.map(|t| t.time_ms));
                statement.execute(params![
                    s.account_id,
                    s.day,
                    s.punches.get(&Punch::Start),
                    s.punches.get(&Punch::End),
                    end,
                    serde_json::to_vec(s)?
                ])?;
            }
        }
        tx.commit()?;
        Ok(())
    }

    pub fn snapshots(&self, account: &str, first: &str, last: &str) -> Result<Vec<Snapshot>> {
        let db = self.connect()?;
        let mut stmt = db.prepare(
            "SELECT day, snapshot FROM attendance_days
             WHERE account_id = ? AND day BETWEEN ? AND ? ORDER BY day",
        )?;
        let mut query = stmt.query(params![account, first, last])?;
        let mut result = Vec::new();
        while let Some(row) = query.next()? {
            let snapshot: Snapshot = serde_json::from_slice(row.get_ref(1)?.as_blob()?)?;
            if snapshot.account_id != account || snapshot.day != row.get_ref(0)?.as_str()? {
                return Err("本地考勤记录与账号或日期不符".into());
            }
            result.push(snapshot);
        }
        Ok(result)
    }

    fn ledger_revision(db: &Connection) -> rusqlite::Result<Option<i64>> {
        db.query_row(
            "SELECT revision FROM record_versions WHERE name = 'submissions'",
            [],
            |r| r.get(0),
        )
        .optional()
    }

    pub(crate) fn submissions(&self) -> Result<Option<(i64, Vec<Reservation>)>> {
        let db = self.connect()?;
        let Some(revision) = Self::ledger_revision(&db)? else {
            return Ok(None);
        };
        let mut stmt = db.prepare(
            "SELECT account_id, process_code, start_ms, end_ms, initiated_ms, instance_id
             FROM overtime_submissions",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(Reservation {
                account: r.get(0)?,
                process: r.get(1)?,
                start: r.get(2)?,
                end: r.get(3)?,
                initiated: r.get(4)?,
                instance: r.get(5)?,
            })
        })?;
        Ok(Some((revision, rows.collect::<rusqlite::Result<_>>()?)))
    }

    pub(crate) fn save_submissions(
        &self,
        rows: &[Reservation],
        revision: Option<i64>,
    ) -> Result<()> {
        let mut db = self.connect()?;
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        // A stale process must not overwrite another instance's reservations.
        if Self::ledger_revision(&tx)? != revision {
            return Err("本地提交记录已变化，请重启后再试".into());
        }
        tx.execute("DELETE FROM overtime_submissions", [])?;
        {
            let mut stmt = tx.prepare(
                "INSERT INTO overtime_submissions
                 (account_id, process_code, day, start_ms, end_ms, initiated_ms, instance_id)
                 VALUES (?, ?, ?, ?, ?, ?, ?)",
            )?;
            for row in rows {
                stmt.execute(params![
                    row.account,
                    row.process,
                    clock::day(row.start),
                    row.start,
                    row.end,
                    row.initiated,
                    row.instance
                ])?;
            }
        }
        tx.execute(
            "INSERT INTO record_versions VALUES ('submissions', 1)
             ON CONFLICT(name) DO UPDATE SET revision = revision + 1",
            [],
        )?;
        tx.commit()?;
        Ok(())
    }

    pub fn record_applications(
        &self,
        account: &str,
        process: &str,
        records: &[AppliedOvertimeRecord],
        inactive_ids: &BTreeSet<String>,
    ) -> Result<()> {
        if records.is_empty() && inactive_ids.is_empty() {
            return Ok(());
        }
        let mut db = self.connect()?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        {
            let mut stmt = tx.prepare(
                "INSERT OR REPLACE INTO overtime_applications
                 (account_id, process_code, day, start_ms, end_ms, instance_id, status)
                 VALUES (?, ?, ?, ?, ?, ?, ?)",
            )?;
            for r in records {
                stmt.execute(params![
                    account,
                    process,
                    r.day,
                    r.start_ms,
                    r.end_ms,
                    r.instance_id,
                    r.status
                ])?;
            }
        }
        for id in inactive_ids {
            tx.execute("
                INSERT OR IGNORE INTO overtime_applications
                SELECT account_id, process_code, day, start_ms, end_ms, instance_id, 'INACTIVE'
                FROM overtime_submissions WHERE account_id = ? AND process_code = ? AND instance_id = ?",
                params![account, process, id])?;
            tx.execute(
                "UPDATE overtime_applications SET status = 'INACTIVE'
                 WHERE account_id = ? AND process_code = ? AND instance_id = ?",
                params![account, process, id],
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    pub fn save_overtime_preview(
        &self,
        account: &str,
        rule: &OvertimeRule,
        template: Option<&OvertimeTemplate>,
    ) -> Result<()> {
        let data = (rule.source != OvertimeRuleSource::Default)
            .then(|| serde_json::to_vec(rule))
            .transpose()?;
        if data.is_none() && template.is_none() {
            return Ok(());
        }
        self.connect()?.execute(
            "INSERT INTO overtime_preview (account_id, rule, process_code, template_name) VALUES (?, ?, ?, ?)
             ON CONFLICT(account_id) DO UPDATE SET rule = coalesce(excluded.rule, rule),
                process_code = coalesce(excluded.process_code, process_code),
                template_name = coalesce(excluded.template_name, template_name)",
            params![account, data, template.map(|t| &t.process_code), template.map(|t| &t.name)],
        )?;
        Ok(())
    }

    pub fn overtime_preview(
        &self,
        account: &str,
        month: &str,
        process: Option<&str>,
    ) -> Result<OvertimePreview> {
        let db = self.connect()?;
        let (data, code, name): (Option<Vec<u8>>, Option<String>, Option<String>) = db
            .query_row(
                "SELECT rule, process_code, template_name FROM overtime_preview WHERE account_id = ?",
                [account],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()?
            .unwrap_or_default();
        let requested = process.filter(|s| !s.is_empty());
        let saved_code = code.as_deref().filter(|s| !s.is_empty());
        let selected = requested.or(saved_code);
        let mut records = self.application_rows_with_conn(&db, account, month, selected)?;
        records.retain(|r| r.status != "INACTIVE");
        Ok(OvertimePreview {
            rule: data
                .and_then(|bytes| serde_json::from_slice(&bytes).ok())
                .unwrap_or_else(OvertimeRule::fallback),
            template_name: name.filter(|_| saved_code.is_some() && saved_code == selected),
            records,
        })
    }

    pub fn cache_summary(&self, account: &str, before_day: &str) -> Result<CacheSummary> {
        let db = self.connect()?;
        let statistics_days: i64 = db.query_row(
            "SELECT COUNT(*) FROM attendance_days WHERE account_id = ? AND day < ?",
            params![account, before_day],
            |r| r.get(0),
        )?;
        let overtime_records: i64 = db.query_row(
            "SELECT COUNT(*) FROM overtime_applications WHERE account_id = ?",
            [account],
            |r| r.get(0),
        )?;
        let preview_count: i64 = db.query_row(
            "SELECT COUNT(*) FROM overtime_preview WHERE account_id = ?",
            [account],
            |r| r.get(0),
        )?;
        Ok(CacheSummary {
            statistics_days: statistics_days.max(0) as usize,
            overtime_records: overtime_records.max(0) as usize,
            has_overtime_preview: preview_count > 0,
        })
    }

    /// Clears historical statistics snapshots strictly before `before_day`, preserving today and upcoming schedules.
    pub fn clear_statistics_cache(&self, account: &str, before_day: &str) -> Result<usize> {
        let mut db = self.connect()?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let removed = tx.execute(
            "DELETE FROM attendance_days WHERE account_id = ? AND day < ?",
            params![account, before_day],
        )?;
        tx.commit()?;
        Ok(removed)
    }

    /// Clears read-only overtime caches only. Never deletes `overtime_submissions` (anti-duplicate ledger).
    pub fn clear_overtime_cache(&self, account: &str) -> Result<usize> {
        let mut db = self.connect()?;
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let mut removed = tx.execute(
            "DELETE FROM overtime_applications WHERE account_id = ?",
            [account],
        )?;
        removed += tx.execute(
            "DELETE FROM overtime_preview WHERE account_id = ?",
            [account],
        )?;
        tx.commit()?;
        Ok(removed)
    }

    // Read-only history. Never used to certify a live approval check.
    pub fn applications(&self, account: &str, month: &str) -> Result<Vec<AppliedOvertimeRecord>> {
        let db = self.connect()?;
        self.application_rows_with_conn(&db, account, month, None)
    }

    fn application_rows_with_conn(
        &self,
        db: &Connection,
        account: &str,
        month: &str,
        process: Option<&str>,
    ) -> Result<Vec<AppliedOvertimeRecord>> {
        let mut stmt = db.prepare("
            SELECT day, start_ms, end_ms, instance_id, status
            FROM overtime_applications
            WHERE account_id = ?1 AND day BETWEEN ?2 AND ?3
              AND (?4 IS NULL OR process_code = ?4)
            UNION ALL
            SELECT day, start_ms, end_ms, coalesce(instance_id, ''),
                   CASE WHEN instance_id IS NULL THEN 'PENDING' ELSE 'SUBMITTED' END
            FROM overtime_submissions AS s
            WHERE account_id = ?1 AND day BETWEEN ?2 AND ?3
              AND (?4 IS NULL OR process_code = ?4) AND NOT EXISTS (
                SELECT 1 FROM overtime_applications AS a
                WHERE a.account_id = s.account_id AND a.process_code = s.process_code
                  AND a.instance_id = s.instance_id AND a.start_ms = s.start_ms AND a.end_ms = s.end_ms
            )
            ORDER BY start_ms DESC, end_ms DESC")?;
        let rows = stmt.query_map(
            params![
                account,
                format!("{month}-01"),
                format!("{month}-31"),
                process
            ],
            |row| {
                Ok(AppliedOvertimeRecord {
                    day: row.get(0)?,
                    start_ms: row.get(1)?,
                    end_ms: row.get(2)?,
                    instance_id: row.get(3)?,
                    status: row.get(4)?,
                    title: None,
                })
            },
        )?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }
}
